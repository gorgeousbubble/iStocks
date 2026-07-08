//
//  Candle.swift
//  iStocks — Models 层
//
//  K 线周期与 K 线数据单元。
//

import Foundation

/// K 线周期。
///
/// `intraday` 为分时，`daily`/`weekly`/`monthly` 分别为日/周/月线。
public enum CandlePeriod: String, Codable, CaseIterable, Hashable, Sendable {
    /// 分时
    case intraday
    /// 日线
    case daily
    /// 周线
    case weekly
    /// 月线
    case monthly

    /// 面向用户的周期展示名（中文）。
    public var displayName: String {
        switch self {
        case .intraday: return "分时"
        case .daily: return "日"
        case .weekly: return "周"
        case .monthly: return "月"
        }
    }
}

/// K 线数据单元：某周期内的开高低收与成交量。
public struct Candle: Codable, Hashable, Sendable {
    /// 该 K 线对应的时间。
    public let date: Date
    /// 开盘价。
    public let open: Double
    /// 最高价。
    public let high: Double
    /// 最低价。
    public let low: Double
    /// 收盘价。
    public let close: Double
    /// 成交量。
    public let volume: Double

    public init(
        date: Date,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double
    ) {
        self.date = date
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }
}
