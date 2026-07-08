//
//  MarketDataProvider.swift
//  iStocks — Data 层
//
//  数据源协议抽象。每个市场的 Provider 实现 `MarketDataProvider`；
//  上层（领域层）只依赖 `MarketDataRepositoryProtocol`，从而与具体数据源解耦。
//

import Foundation
import Models

/// 单一市场的数据源协议。
///
/// 每个具体 Provider（美股 / A 股 / 港 / 日 / 韩）实现该协议，向上提供
/// 搜索、行情、K 线与基本面能力。`supportedMarket` 声明其负责的市场，
/// `ProviderRouter` 据此把请求路由到正确的实现。
public protocol MarketDataProvider: Sendable {
    /// 该 Provider 负责的市场。
    var supportedMarket: Market { get }

    /// 按关键字（代码或名称）搜索该市场的股票。
    func search(query: String) async throws -> [Stock]

    /// 获取指定代码的最新行情快照。
    func fetchQuote(symbol: String) async throws -> Quote

    /// 获取指定代码、指定周期的 K 线序列。
    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle]

    /// 获取指定代码的基本面数据。
    func fetchFundamentals(symbol: String) async throws -> Fundamentals
}

/// 数据层统一入口协议。
///
/// 领域层仅依赖该协议。其实现（`MarketDataRepository`）负责协调
/// `ProviderRouter` 取远程数据、缓存读写与失败回退。
public protocol MarketDataRepositoryProtocol: Sendable {
    /// 搜索股票；`market` 为 `nil` 时跨全部市场聚合搜索。
    func search(query: String, market: Market?) async throws -> [Stock]

    /// 获取某只股票的最新行情。
    func quote(for stock: Stock) async throws -> Quote

    /// 获取某只股票、指定周期的 K 线序列。
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle]

    /// 获取某只股票的基本面数据。
    func fundamentals(for stock: Stock) async throws -> Fundamentals
}
