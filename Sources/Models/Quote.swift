//
//  Quote.swift
//  iStocks — Models 层
//
//  实时行情快照：某只股票在某一时刻的价格与关键指标。
//

import Foundation

/// 行情快照。
///
/// `isDelayed` 标记该行情是否来自缓存回退（远程失败时返回最近缓存并置为 `true`），
/// UI 据此提示「数据可能延迟」。
public struct Quote: Codable, Hashable, Sendable {
    /// 股票代码。
    public let symbol: String
    /// 所属市场。
    public let market: Market
    /// 最新价。
    public let price: Double
    /// 涨跌额。
    public let change: Double
    /// 涨跌幅（百分比，如 1.23 表示 +1.23%）。
    public let changePercent: Double
    /// 开盘价。
    public let open: Double
    /// 最高价。
    public let high: Double
    /// 最低价。
    public let low: Double
    /// 成交量。
    public let volume: Double
    /// 行情时间戳。
    public let timestamp: Date
    /// 是否为延迟/缓存数据。
    public let isDelayed: Bool

    public init(
        symbol: String,
        market: Market,
        price: Double,
        change: Double,
        changePercent: Double,
        open: Double,
        high: Double,
        low: Double,
        volume: Double,
        timestamp: Date,
        isDelayed: Bool
    ) {
        self.symbol = symbol
        self.market = market
        self.price = price
        self.change = change
        self.changePercent = changePercent
        self.open = open
        self.high = high
        self.low = low
        self.volume = volume
        self.timestamp = timestamp
        self.isDelayed = isDelayed
    }
}
