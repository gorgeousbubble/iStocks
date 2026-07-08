//
//  PersistenceModels.swift
//  iStocks — Data 层 / 持久化
//
//  本地持久化的领域值类型（value types）。这些结构与枚举是持久化层对外的
//  「纯 Swift」表示，独立于具体存储引擎（SwiftData / 内存）。SwiftData 实现
//  会把它们映射到 `@Model` 类，内存实现则直接持有它们。
//
//  设计要点：
//  - 全部为值类型且尽量 `Codable`/`Hashable`/`Sendable`，便于测试、快照与跨层传递。
//  - `WatchlistEntry` 通过 `sortOrder` 表达自选顺序，是「Property 5：自选顺序
//    稳定性」的核心（重排后重新加载，顺序与保存时一致）。
//  - 与设计文档「本地持久化（SwiftData）」一节对应：
//      WatchlistItem  ←→ WatchlistEntry
//      PriceAlert     ←→ PriceAlert（同名值类型）
//      AppSettings    ←→ AppSettings（同名值类型）
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

import Foundation
import Models

// MARK: - 自选条目（Watchlist）

/// 单条自选记录的纯值表示。
///
/// `sortOrder` 决定其在自选列表中的显示顺序（升序）。`id` 与 `Stock.id`
/// 一致（`"<market>:<symbol>"`），在全部市场范围内唯一，作为增删改的稳定键。
public struct WatchlistEntry: Codable, Hashable, Sendable, Identifiable {
    /// 唯一标识：`Stock.makeID(market:symbol:)`（`"<market>:<symbol>"`）。
    public let id: String
    /// 股票代码。
    public let symbol: String
    /// 所属市场。
    public let market: Market
    /// 排序序号（升序显示）。
    public var sortOrder: Int
    /// 加入自选的时间。
    public let addedAt: Date

    public init(id: String, symbol: String, market: Market, sortOrder: Int, addedAt: Date) {
        self.id = id
        self.symbol = symbol
        self.market = market
        self.sortOrder = sortOrder
        self.addedAt = addedAt
    }

    /// 由 `Stock` 构造，自动生成稳定 `id`。
    public init(stock: Stock, sortOrder: Int, addedAt: Date) {
        self.id = Stock.makeID(market: stock.market, symbol: stock.symbol)
        self.symbol = stock.symbol
        self.market = stock.market
        self.sortOrder = sortOrder
        self.addedAt = addedAt
    }
}

// MARK: - 价格提醒（Price Alert）

/// 价格提醒的触发条件类型。
public enum AlertCondition: String, Codable, CaseIterable, Hashable, Sendable {
    /// 价格高于阈值时触发。
    case priceAbove
    /// 价格低于阈值时触发。
    case priceBelow
    /// 涨跌幅（百分比）触及阈值时触发。
    case percentChange

    /// 面向用户的展示名（中文）。
    public var displayName: String {
        switch self {
        case .priceAbove: return "价格高于"
        case .priceBelow: return "价格低于"
        case .percentChange: return "涨跌幅达到"
        }
    }
}

/// 单条价格提醒规则的纯值表示。
///
/// `id` 为稳定主键（默认随机 UUID）。`threshold` 的含义由 `condition` 决定：
/// 对 `priceAbove` / `priceBelow` 表示价格；对 `percentChange` 表示百分比。
public struct PriceAlert: Codable, Hashable, Sendable, Identifiable {
    /// 唯一主键。
    public let id: UUID
    /// 股票代码。
    public let symbol: String
    /// 所属市场。
    public let market: Market
    /// 触发条件类型。
    public var condition: AlertCondition
    /// 阈值（含义由 `condition` 决定）。
    public var threshold: Double
    /// 是否启用。
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        symbol: String,
        market: Market,
        condition: AlertCondition,
        threshold: Double,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.symbol = symbol
        self.market = market
        self.condition = condition
        self.threshold = threshold
        self.isEnabled = isEnabled
    }
}

// MARK: - 应用设置（App Settings）

/// 涨跌配色方案。
public enum ColorSchemePreference: String, Codable, CaseIterable, Hashable, Sendable {
    /// 红涨绿跌（中国大陆惯例）。
    case redUpGreenDown
    /// 绿涨红跌（欧美惯例）。
    case greenUpRedDown

    /// 面向用户的展示名（中文）。
    public var displayName: String {
        switch self {
        case .redUpGreenDown: return "红涨绿跌"
        case .greenUpRedDown: return "绿涨红跌"
        }
    }
}

/// 应用设置的纯值表示。
///
/// 对应需求 8.1（提供刷新间隔、涨跌配色、默认市场等选项）与 8.2（修改即时生效并持久化）。
public struct AppSettings: Codable, Hashable, Sendable {
    /// 行情刷新间隔（秒）。
    public var refreshInterval: TimeInterval
    /// 涨跌配色方案。
    public var colorScheme: ColorSchemePreference
    /// 默认市场（`nil` 表示「全部/不限」）。
    public var defaultMarket: Market?

    public init(
        refreshInterval: TimeInterval = 15,
        colorScheme: ColorSchemePreference = .redUpGreenDown,
        defaultMarket: Market? = nil
    ) {
        self.refreshInterval = refreshInterval
        self.colorScheme = colorScheme
        self.defaultMarket = defaultMarket
    }

    /// 默认设置：15s 刷新、红涨绿跌、无默认市场。
    public static let `default` = AppSettings()
}
