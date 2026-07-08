//
//  Market.swift
//  iStocks — Models 层
//
//  股票所属交易市场。覆盖美股、日股、韩股、港股、A 股 5 个市场。
//

import Foundation

/// 交易市场枚举。
///
/// 原始值（`rawValue`）作为该市场的稳定标识，用于持久化、路由到对应
/// 数据源 Provider，以及构成 `Stock.id`。
public enum Market: String, Codable, CaseIterable, Hashable, Sendable {
    /// 美股
    case us
    /// 日股
    case jp
    /// 韩股
    case kr
    /// 港股
    case hk
    /// A 股
    case cn

    /// 市场标识（稳定的字符串键，等同于 `rawValue`）。
    ///
    /// 用于路由、持久化、缓存键与 `Stock.id` 构成，保证跨版本稳定。
    public var identifier: String { rawValue }

    /// 面向用户的市场展示名（中文）。
    public var displayName: String {
        switch self {
        case .us: return "美股"
        case .jp: return "日股"
        case .kr: return "韩股"
        case .hk: return "港股"
        case .cn: return "A股"
        }
    }

    /// 市场对应的交易货币代码（ISO 4217）。
    public var currencyCode: String {
        switch self {
        case .us: return "USD"
        case .jp: return "JPY"
        case .kr: return "KRW"
        case .hk: return "HKD"
        case .cn: return "CNY"
        }
    }
}
