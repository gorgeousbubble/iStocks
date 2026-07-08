//
//  InMemoryPersistenceStore.swift
//  iStocks — Data 层 / 持久化
//
//  `PersistenceStore` 的纯 Swift 内存实现，不依赖 SwiftData / Core Data，
//  因此可在任意工具链上编译与测试。它是「Property 5：自选顺序稳定性」与
//  各项 CRUD 单元测试的主要被测路径（primary tested path）。
//
//  语义与 SwiftData 实现保持一致：
//  - 自选以 `id` 去重；新增排到末尾；`watchlist()` 按 `sortOrder` 升序返回。
//  - `reorderWatchlist` 依据传入顺序重写 `sortOrder`，未列出的条目按原相对顺序追加末尾。
//  - 提醒以 `id`（UUID）为主键 upsert；`alerts()` 稳定排序。
//  - 设置为覆盖式读写；未保存过返回默认值。
//
//  线程安全：以 `NSLock` 保护内部可变状态，允许多线程/异步并发访问。
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

import Foundation
import Models

/// `PersistenceStore` 的内存实现（线程安全）。
public final class InMemoryPersistenceStore: PersistenceStore, @unchecked Sendable {

    private let lock = NSLock()

    /// 自选：id -> 条目。顺序由 `sortOrder` 表达，读取时排序返回。
    private var watchlistItems: [String: WatchlistEntry] = [:]
    /// 提醒：id -> 提醒。
    private var alertItems: [UUID: PriceAlert] = [:]
    /// 应用设置（`nil` 表示从未保存过，读取时返回默认值）。
    private var settings: AppSettings?

    /// 当前时间提供者，便于测试控制 `addedAt`。
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: - WatchlistStore

    @discardableResult
    public func addToWatchlist(_ stock: Stock) throws -> WatchlistEntry {
        lock.lock()
        defer { lock.unlock() }

        let id = Stock.makeID(market: stock.market, symbol: stock.symbol)
        // 幂等：已存在则返回既有条目，不重复添加、不改动顺序。
        if let existing = watchlistItems[id] {
            return existing
        }

        // 新条目排到末尾：sortOrder = 当前最大值 + 1（空列表则为 0）。
        let nextOrder = (watchlistItems.values.map { $0.sortOrder }.max() ?? -1) + 1
        let entry = WatchlistEntry(stock: stock, sortOrder: nextOrder, addedAt: now())
        watchlistItems[id] = entry
        return entry
    }

    public func removeFromWatchlist(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        watchlistItems[id] = nil
    }

    public func watchlist() throws -> [WatchlistEntry] {
        lock.lock()
        defer { lock.unlock() }
        return sortedWatchlistLocked()
    }

    public func reorderWatchlist(orderedIDs: [String]) throws {
        lock.lock()
        defer { lock.unlock() }

        // 现有条目的当前相对顺序，用于安置「未在 orderedIDs 中出现」的条目。
        let currentOrder = sortedWatchlistLocked().map { $0.id }

        // 目标顺序 = 传入顺序中确实存在的 id（去重、保序） + 其余未列出的 id（原相对顺序）。
        var seen = Set<String>()
        var finalOrder: [String] = []
        for id in orderedIDs where watchlistItems[id] != nil && !seen.contains(id) {
            seen.insert(id)
            finalOrder.append(id)
        }
        for id in currentOrder where !seen.contains(id) {
            seen.insert(id)
            finalOrder.append(id)
        }

        // 依据目标顺序重写 sortOrder。
        for (index, id) in finalOrder.enumerated() {
            watchlistItems[id]?.sortOrder = index
        }
    }

    /// 已持锁：返回按 sortOrder 升序（同序以 addedAt、再以 id 稳定）的自选条目。
    private func sortedWatchlistLocked() -> [WatchlistEntry] {
        watchlistItems.values.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.id < rhs.id
        }
    }

    // MARK: - 价格提醒

    public func upsertAlert(_ alert: PriceAlert) throws {
        lock.lock()
        defer { lock.unlock() }
        alertItems[alert.id] = alert
    }

    public func removeAlert(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        alertItems[id] = nil
    }

    public func alerts() throws -> [PriceAlert] {
        lock.lock()
        defer { lock.unlock() }
        return alertItems.values.sorted { lhs, rhs in
            if lhs.symbol != rhs.symbol { return lhs.symbol < rhs.symbol }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    // MARK: - 应用设置

    public func loadSettings() throws -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return settings ?? .default
    }

    public func saveSettings(_ settings: AppSettings) throws {
        lock.lock()
        defer { lock.unlock() }
        self.settings = settings
    }
}
