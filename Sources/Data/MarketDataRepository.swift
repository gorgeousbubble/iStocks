//
//  MarketDataRepository.swift
//  iStocks — Data 层
//
//  数据层统一入口的实现。协调 `ProviderRouter`（取远程数据）与 `CacheStore`
//  （缓存读写 + 失败回退），对上层（领域层）呈现 `MarketDataRepositoryProtocol`。
//
//  核心行为（对应设计文档「数据流示例」「Error Handling」与 Property 6）：
//  - 成功：调用 Router 取到远程数据后写入缓存，直接返回新鲜数据。
//  - 失败：远程抛错时回退到最近一次缓存（忽略是否过期）；
//    · 行情（Quote）回退时强制 `isDelayed=true`，且其余字段等于最近缓存
//      （需求 2.4 / 7.3、Property 6）；
//    · K 线 / 基本面回退时直接返回最近缓存；
//    · 无缓存可回退时，重新抛出原始错误。
//  - 搜索：搜索结果不缓存，直接委托 Router；失败原样抛出。
//

import Foundation
import Models

/// `MarketDataRepositoryProtocol` 的具体实现：协调 Router 与 Cache。
///
/// 以 `final class` 实现即可满足线程安全：其两个依赖 `ProviderRouter`（值类型、
/// `Sendable`）与 `CacheStore`（`actor`）本身都可安全地跨并发上下文访问，
/// Repository 自身不持有可变状态。
public final class MarketDataRepository: MarketDataRepositoryProtocol {

    /// 按市场路由远程请求的分发器。
    private let router: ProviderRouter
    /// 两级缓存（内存 + 磁盘）。
    private let cache: CacheStore

    /// 以现成的 Router 与 Cache 构造。
    public init(router: ProviderRouter, cache: CacheStore) {
        self.router = router
        self.cache = cache
    }

    // MARK: - 搜索

    /// 搜索股票。搜索结果不缓存，直接委托 Router；失败原样向上抛出。
    public func search(query: String, market: Market?) async throws -> [Stock] {
        try await router.search(query: query, market: market)
    }

    // MARK: - 行情（Quote）

    /// 获取行情。
    ///
    /// 成功：写入缓存并返回新鲜行情（`isDelayed` 保持远程原值）。
    /// 失败：回退到最近一次缓存（忽略过期）；命中则返回强制 `isDelayed=true`
    /// 的副本（其余字段等于缓存），未命中则重新抛出原始错误。
    public func quote(for stock: Stock) async throws -> Quote {
        do {
            let quote = try await router.quote(for: stock)
            await cache.setQuote(quote, for: stock)
            return quote
        } catch {
            guard let cached = await cache.quote(for: stock) else {
                throw error
            }
            return cached.value.markingDelayed()
        }
    }

    // MARK: - K 线（[Candle]）

    /// 获取 K 线序列。
    ///
    /// 成功写缓存并返回；失败时回退到最近一次缓存（忽略过期），
    /// 无缓存则重新抛出原始错误。
    public func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] {
        do {
            let candles = try await router.candles(for: stock, period: period)
            await cache.setCandles(candles, for: stock, period: period)
            return candles
        } catch {
            guard let cached = await cache.candles(for: stock, period: period) else {
                throw error
            }
            return cached.value
        }
    }

    // MARK: - 基本面（Fundamentals）

    /// 获取基本面。
    ///
    /// 成功写缓存并返回；失败时回退到最近一次缓存（忽略过期），
    /// 无缓存则重新抛出原始错误。
    public func fundamentals(for stock: Stock) async throws -> Fundamentals {
        do {
            let fundamentals = try await router.fundamentals(for: stock)
            await cache.setFundamentals(fundamentals, for: stock)
            return fundamentals
        } catch {
            guard let cached = await cache.fundamentals(for: stock) else {
                throw error
            }
            return cached.value
        }
    }
}

// MARK: - Quote 回退辅助

extension Quote {
    /// 返回一个除 `isDelayed` 被强制为 `true` 外、其余字段与 `self` 完全相同的副本。
    ///
    /// 由于 `Quote` 的字段均为 `let`，缓存回退时需要构造新实例以标记「数据可能延迟」。
    /// 该辅助保证回退行情满足 Property 6：`isDelayed == true` 且其余字段等于最近缓存。
    func markingDelayed() -> Quote {
        Quote(
            symbol: symbol,
            market: market,
            price: price,
            change: change,
            changePercent: changePercent,
            open: open,
            high: high,
            low: low,
            volume: volume,
            timestamp: timestamp,
            isDelayed: true
        )
    }
}
