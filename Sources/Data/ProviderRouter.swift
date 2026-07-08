//
//  ProviderRouter.swift
//  iStocks — Data 层
//
//  按市场路由：持有 [Market: MarketDataProvider] 映射，把请求分发到对应 Provider。
//  搜索在 market == nil 时跨全部已注册 Provider 并发聚合。
//

import Foundation
import Models

/// 按市场把数据请求路由到对应 `MarketDataProvider` 的分发器。
///
/// Router 内部维护一张 `[Market: MarketDataProvider]` 映射表。上层的
/// `MarketDataRepository` 借助它选择正确的数据源；当某市场没有注册 Provider 时，
/// 相关调用抛出 `MarketDataError.providerUnavailable`。
public struct ProviderRouter: Sendable {
    /// 市场到 Provider 的映射。
    private let providers: [Market: MarketDataProvider]

    /// 以 Provider 数组构造，按各自的 `supportedMarket` 建立映射。
    ///
    /// 若数组中存在多个 Provider 声明同一市场，后者覆盖前者。
    public init(providers: [MarketDataProvider]) {
        var map: [Market: MarketDataProvider] = [:]
        for provider in providers {
            map[provider.supportedMarket] = provider
        }
        self.providers = map
    }

    /// 以现成的 `[Market: MarketDataProvider]` 映射构造。
    public init(providers: [Market: MarketDataProvider]) {
        self.providers = providers
    }

    /// 当前已注册的市场集合。
    public var registeredMarkets: Set<Market> {
        Set(providers.keys)
    }

    /// 返回指定市场对应的 Provider；未注册时抛出 `.providerUnavailable`。
    public func provider(for market: Market) throws -> MarketDataProvider {
        guard let provider = providers[market] else {
            throw MarketDataError.providerUnavailable(market)
        }
        return provider
    }

    // MARK: - 便捷路由方法

    /// 搜索股票。
    ///
    /// - 当 `market` 指定某一市场时，路由到该市场的 Provider。
    /// - 当 `market` 为 `nil` 时，跨全部已注册 Provider 并发搜索并聚合结果；
    ///   单个 Provider 失败不影响其余结果（其错误被忽略，返回可用结果）。
    public func search(query: String, market: Market?) async throws -> [Stock] {
        if let market {
            return try await provider(for: market).search(query: query)
        }
        return await aggregateSearch(query: query)
    }

    /// 获取行情：路由到 `stock.market` 对应的 Provider。
    public func quote(for stock: Stock) async throws -> Quote {
        try await provider(for: stock.market).fetchQuote(symbol: stock.symbol)
    }

    /// 获取 K 线：路由到 `stock.market` 对应的 Provider。
    public func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] {
        try await provider(for: stock.market).fetchCandles(symbol: stock.symbol, period: period)
    }

    /// 获取基本面：路由到 `stock.market` 对应的 Provider。
    public func fundamentals(for stock: Stock) async throws -> Fundamentals {
        try await provider(for: stock.market).fetchFundamentals(symbol: stock.symbol)
    }

    // MARK: - 私有辅助

    /// 跨全部已注册 Provider 并发搜索并聚合结果。
    ///
    /// 使用任务组并发发起各市场搜索；任一 Provider 抛错时忽略其结果，
    /// 保证部分市场不可用时仍能返回其余市场的匹配项。
    private func aggregateSearch(query: String) async -> [Stock] {
        let allProviders = Array(providers.values)
        return await withTaskGroup(of: [Stock].self) { group in
            for provider in allProviders {
                group.addTask {
                    (try? await provider.search(query: query)) ?? []
                }
            }
            var aggregated: [Stock] = []
            for await results in group {
                aggregated.append(contentsOf: results)
            }
            return aggregated
        }
    }
}
