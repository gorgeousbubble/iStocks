//
//  SwiftDataPersistenceStore.swift
//  iStocks — Data 层 / 持久化
//
//  `PersistenceStore` 的 SwiftData 实现（仅 Apple 平台 / 支持 SwiftData 的工具链）。
//  用 `#if canImport(SwiftData)` 守护，确保 Data 目标在不支持 SwiftData 的工具链
//  （如 Windows / 旧版 Swift）上仍能编译——那些环境下由 `InMemoryPersistenceStore`
//  承担被测职责。
//
//  本文件包含：
//  - 三个 `@Model` 持久化类：`WatchlistItem`、`PriceAlertRecord`、`AppSettingsRecord`，
//    对应设计文档「本地持久化（SwiftData）」一节。
//  - `SwiftDataPersistenceStore`：把 `@Model` 类映射到/自 `PersistenceModels` 的值类型，
//    并实现协议的增删改查。
//  - `ModelContainer` 工厂（支持内存容器，便于测试）。
//
//  枚举以 `rawValue`（String）持久化，读取时还原；避免直接依赖枚举的 SwiftData 支持差异。
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

#if canImport(SwiftData)

import Foundation
import SwiftData
import Models

// MARK: - @Model 持久化类

/// 自选条目的 SwiftData 持久化模型。对应值类型 `WatchlistEntry`。
@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@Model
public final class WatchlistItem {
    /// 唯一标识（`"<market>:<symbol>"`）。
    @Attribute(.unique) public var id: String
    public var symbol: String
    /// 市场原始值（`Market.rawValue`）。
    public var marketRaw: String
    public var sortOrder: Int
    public var addedAt: Date

    public init(id: String, symbol: String, marketRaw: String, sortOrder: Int, addedAt: Date) {
        self.id = id
        self.symbol = symbol
        self.marketRaw = marketRaw
        self.sortOrder = sortOrder
        self.addedAt = addedAt
    }
}

/// 价格提醒的 SwiftData 持久化模型。对应值类型 `PriceAlert`。
@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@Model
public final class PriceAlertRecord {
    @Attribute(.unique) public var id: UUID
    public var symbol: String
    public var marketRaw: String
    /// 触发条件原始值（`AlertCondition.rawValue`）。
    public var conditionRaw: String
    public var threshold: Double
    public var isEnabled: Bool

    public init(id: UUID, symbol: String, marketRaw: String, conditionRaw: String, threshold: Double, isEnabled: Bool) {
        self.id = id
        self.symbol = symbol
        self.marketRaw = marketRaw
        self.conditionRaw = conditionRaw
        self.threshold = threshold
        self.isEnabled = isEnabled
    }
}

/// 应用设置的 SwiftData 持久化模型（单例记录）。对应值类型 `AppSettings`。
@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@Model
public final class AppSettingsRecord {
    /// 固定单例键，保证全库仅一条设置记录。
    @Attribute(.unique) public var key: String
    public var refreshInterval: TimeInterval
    /// 配色原始值（`ColorSchemePreference.rawValue`）。
    public var colorSchemeRaw: String
    /// 默认市场原始值（`Market.rawValue`），`nil` 表示不限。
    public var defaultMarketRaw: String?

    /// 单例记录使用的固定键。
    public static let singletonKey = "app_settings"

    public init(
        key: String = AppSettingsRecord.singletonKey,
        refreshInterval: TimeInterval,
        colorSchemeRaw: String,
        defaultMarketRaw: String?
    ) {
        self.key = key
        self.refreshInterval = refreshInterval
        self.colorSchemeRaw = colorSchemeRaw
        self.defaultMarketRaw = defaultMarketRaw
    }
}

// MARK: - ModelContainer 工厂

@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
public enum PersistenceContainerFactory {

    /// 本应用持久化 schema 涉及的全部 `@Model` 类型。
    public static var models: [any PersistentModel.Type] {
        [WatchlistItem.self, PriceAlertRecord.self, AppSettingsRecord.self]
    }

    /// 创建 `ModelContainer`。
    ///
    /// - Parameter inMemory: 为 `true` 时使用内存存储（不落盘），适合测试。
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(models)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

// MARK: - SwiftDataPersistenceStore

/// 基于 SwiftData 的 `PersistenceStore` 实现。
@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
public final class SwiftDataPersistenceStore: PersistenceStore, @unchecked Sendable {

    private let context: ModelContext
    private let now: () -> Date

    /// 以既有 `ModelContext` 构造。
    public init(context: ModelContext, now: @escaping () -> Date = { Date() }) {
        self.context = context
        self.now = now
    }

    /// 以 `ModelContainer` 构造（内部创建主上下文）。
    public convenience init(container: ModelContainer, now: @escaping () -> Date = { Date() }) {
        self.init(context: ModelContext(container), now: now)
    }

    // MARK: - WatchlistStore

    @discardableResult
    public func addToWatchlist(_ stock: Stock) throws -> WatchlistEntry {
        let id = Stock.makeID(market: stock.market, symbol: stock.symbol)

        // 幂等：已存在则返回既有条目。
        if let existing = try fetchWatchlistItem(id: id) {
            return entry(from: existing)
        }

        let items = try fetchAllWatchlistItems()
        let nextOrder = (items.map { $0.sortOrder }.max() ?? -1) + 1
        let item = WatchlistItem(
            id: id,
            symbol: stock.symbol,
            marketRaw: stock.market.rawValue,
            sortOrder: nextOrder,
            addedAt: now()
        )
        context.insert(item)
        try save()
        return entry(from: item)
    }

    public func removeFromWatchlist(id: String) throws {
        guard let item = try fetchWatchlistItem(id: id) else { return }
        context.delete(item)
        try save()
    }

    public func watchlist() throws -> [WatchlistEntry] {
        try sortedWatchlistItems().map(entry(from:))
    }

    public func reorderWatchlist(orderedIDs: [String]) throws {
        let items = try sortedWatchlistItems()
        var byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let currentOrder = items.map { $0.id }

        var seen = Set<String>()
        var finalOrder: [String] = []
        for id in orderedIDs where byID[id] != nil && !seen.contains(id) {
            seen.insert(id)
            finalOrder.append(id)
        }
        for id in currentOrder where !seen.contains(id) {
            seen.insert(id)
            finalOrder.append(id)
        }

        for (index, id) in finalOrder.enumerated() {
            byID[id]?.sortOrder = index
        }
        try save()
    }

    // MARK: - 价格提醒

    public func upsertAlert(_ alert: PriceAlert) throws {
        if let existing = try fetchAlertRecord(id: alert.id) {
            existing.symbol = alert.symbol
            existing.marketRaw = alert.market.rawValue
            existing.conditionRaw = alert.condition.rawValue
            existing.threshold = alert.threshold
            existing.isEnabled = alert.isEnabled
        } else {
            let record = PriceAlertRecord(
                id: alert.id,
                symbol: alert.symbol,
                marketRaw: alert.market.rawValue,
                conditionRaw: alert.condition.rawValue,
                threshold: alert.threshold,
                isEnabled: alert.isEnabled
            )
            context.insert(record)
        }
        try save()
    }

    public func removeAlert(id: UUID) throws {
        guard let record = try fetchAlertRecord(id: id) else { return }
        context.delete(record)
        try save()
    }

    public func alerts() throws -> [PriceAlert] {
        let descriptor = FetchDescriptor<PriceAlertRecord>(
            sortBy: [SortDescriptor(\.symbol), SortDescriptor(\.id)]
        )
        let records = try context.fetch(descriptor)
        return records.compactMap(alert(from:))
    }

    // MARK: - 应用设置

    public func loadSettings() throws -> AppSettings {
        guard let record = try fetchSettingsRecord() else { return .default }
        return settings(from: record)
    }

    public func saveSettings(_ settings: AppSettings) throws {
        if let record = try fetchSettingsRecord() {
            record.refreshInterval = settings.refreshInterval
            record.colorSchemeRaw = settings.colorScheme.rawValue
            record.defaultMarketRaw = settings.defaultMarket?.rawValue
        } else {
            let record = AppSettingsRecord(
                refreshInterval: settings.refreshInterval,
                colorSchemeRaw: settings.colorScheme.rawValue,
                defaultMarketRaw: settings.defaultMarket?.rawValue
            )
            context.insert(record)
        }
        try save()
    }

    // MARK: - 私有：取值

    private func fetchWatchlistItem(id: String) throws -> WatchlistItem? {
        var descriptor = FetchDescriptor<WatchlistItem>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func fetchAllWatchlistItems() throws -> [WatchlistItem] {
        try context.fetch(FetchDescriptor<WatchlistItem>())
    }

    private func sortedWatchlistItems() throws -> [WatchlistItem] {
        let descriptor = FetchDescriptor<WatchlistItem>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.addedAt), SortDescriptor(\.id)]
        )
        return try context.fetch(descriptor)
    }

    private func fetchAlertRecord(id: UUID) throws -> PriceAlertRecord? {
        var descriptor = FetchDescriptor<PriceAlertRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func fetchSettingsRecord() throws -> AppSettingsRecord? {
        let key = AppSettingsRecord.singletonKey
        var descriptor = FetchDescriptor<AppSettingsRecord>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func save() throws {
        do {
            try context.save()
        } catch {
            throw PersistenceError.storageFailure(String(describing: error))
        }
    }

    // MARK: - 私有：映射（@Model -> 值类型）

    private func entry(from item: WatchlistItem) -> WatchlistEntry {
        WatchlistEntry(
            id: item.id,
            symbol: item.symbol,
            market: Market(rawValue: item.marketRaw) ?? .us,
            sortOrder: item.sortOrder,
            addedAt: item.addedAt
        )
    }

    private func alert(from record: PriceAlertRecord) -> PriceAlert? {
        guard
            let market = Market(rawValue: record.marketRaw),
            let condition = AlertCondition(rawValue: record.conditionRaw)
        else { return nil }
        return PriceAlert(
            id: record.id,
            symbol: record.symbol,
            market: market,
            condition: condition,
            threshold: record.threshold,
            isEnabled: record.isEnabled
        )
    }

    private func settings(from record: AppSettingsRecord) -> AppSettings {
        AppSettings(
            refreshInterval: record.refreshInterval,
            colorScheme: ColorSchemePreference(rawValue: record.colorSchemeRaw) ?? .redUpGreenDown,
            defaultMarket: record.defaultMarketRaw.flatMap(Market.init(rawValue:))
        )
    }
}

#endif
