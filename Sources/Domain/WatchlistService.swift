//
//  WatchlistService.swift
//  iStocks — Domain 层 / 领域服务
//
//  自选（Watchlist）领域服务：封装自选的增、删、排序与持久化，并对外发布一个
//  「可观察」的自选列表，供表现层（SwiftUI ViewModel / View）订阅。
//
//  设计要点：
//  - 依赖注入 `WatchlistStore`（Data 层的最小持久化抽象），因此可在测试中用
//    `InMemoryPersistenceStore`，也可在生产中用 `SwiftDataPersistenceStore`。
//  - 每次变更（add/remove/reorder）都先写持久化，再从存储回读，刷新 `items`。
//    这保证 `items` 恒等于持久化状态（按 `sortOrder` 升序），符合「需求 7.2：
//    重新打开 App 恢复自选列表与排序」。
//  - 跨平台可观察：当 Combine 可用（SwiftUI 场景）时，本类型是 `ObservableObject`，
//    以 `@Published private(set) var items` 发布变化；当 Combine 不可用（如某些
//    非 Apple 工具链）时，退化为普通 `final class`，仍以 `items` 暴露状态，并提供
//    可选的 `onChange` 回调。两条分支的方法体完全一致，核心逻辑可在任意工具链上测试。
//
//  _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 7.1, 7.2_
//

import Foundation
import Models
import Data

#if canImport(Combine)
import Combine

/// 自选领域服务（Combine / SwiftUI 版本）。
///
/// 作为 `ObservableObject`，SwiftUI 视图可直接 `@StateObject` / `@ObservedObject`
/// 持有它并在 `items` 变化时自动刷新。
public final class WatchlistService: ObservableObject {

    /// 当前自选列表（按 `sortOrder` 升序）。仅可由本服务内部修改。
    @Published public private(set) var items: [WatchlistEntry] = []

    private let store: WatchlistStore

    /// - Parameter store: 自选持久化存储（增删改查）。
    public init(store: WatchlistStore) {
        self.store = store
        reload()
    }

    // MARK: - 变更操作（先持久化，再刷新 items）

    /// 添加一只股票到自选并持久化。重复添加同一标的为幂等操作。
    /// _Requirements: 1.2, 1.3, 7.1_
    @discardableResult
    public func add(_ stock: Stock) -> WatchlistEntry? {
        let entry = try? store.addToWatchlist(stock)
        reload()
        return entry
    }

    /// 按条目移除自选并持久化。
    /// _Requirements: 1.5, 7.1_
    public func remove(_ entry: WatchlistEntry) {
        remove(id: entry.id)
    }

    /// 按 `id`（`"<market>:<symbol>"`）移除自选并持久化。不存在时静默返回。
    /// _Requirements: 1.5, 7.1_
    public func remove(id: String) {
        try? store.removeFromWatchlist(id: id)
        reload()
    }

    /// 按给定的完整 `id` 顺序重排自选并持久化。
    /// _Requirements: 1.6, 7.2_
    public func reorder(to orderedIDs: [String]) {
        try? store.reorderWatchlist(orderedIDs: orderedIDs)
        reload()
    }

    /// SwiftUI `List` 拖动排序的便捷入口：依据当前 `items` 计算出新顺序后持久化。
    /// 手动实现偏移移动（不依赖 SwiftUI 的集合扩展），保证跨平台可用与可测。
    /// _Requirements: 1.6, 7.2_
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let ordered = WatchlistService.applyMove(to: items, fromOffsets: source, toOffset: destination)
        reorder(to: ordered.map { $0.id })
    }

    /// 从存储重新加载自选到 `items`（按持久化的 `sortOrder` 升序）。
    /// _Requirements: 1.4, 7.2_
    public func reload() {
        items = (try? store.watchlist()) ?? []
    }
}

#else

/// 自选领域服务（无 Combine 的回退版本）。
///
/// 方法体与 Combine 版本完全一致；通过可选的 `onChange` 回调向上层通知变化。
public final class WatchlistService {

    /// 当前自选列表（按 `sortOrder` 升序）。仅可由本服务内部修改。
    public private(set) var items: [WatchlistEntry] = [] {
        didSet { onChange?(items) }
    }

    /// `items` 变化时的回调（可选）。
    public var onChange: (([WatchlistEntry]) -> Void)?

    private let store: WatchlistStore

    /// - Parameter store: 自选持久化存储（增删改查）。
    public init(store: WatchlistStore) {
        self.store = store
        reload()
    }

    // MARK: - 变更操作（先持久化，再刷新 items）

    /// 添加一只股票到自选并持久化。重复添加同一标的为幂等操作。
    /// _Requirements: 1.2, 1.3, 7.1_
    @discardableResult
    public func add(_ stock: Stock) -> WatchlistEntry? {
        let entry = try? store.addToWatchlist(stock)
        reload()
        return entry
    }

    /// 按条目移除自选并持久化。
    /// _Requirements: 1.5, 7.1_
    public func remove(_ entry: WatchlistEntry) {
        remove(id: entry.id)
    }

    /// 按 `id`（`"<market>:<symbol>"`）移除自选并持久化。不存在时静默返回。
    /// _Requirements: 1.5, 7.1_
    public func remove(id: String) {
        try? store.removeFromWatchlist(id: id)
        reload()
    }

    /// 按给定的完整 `id` 顺序重排自选并持久化。
    /// _Requirements: 1.6, 7.2_
    public func reorder(to orderedIDs: [String]) {
        try? store.reorderWatchlist(orderedIDs: orderedIDs)
        reload()
    }

    /// 拖动排序的便捷入口：依据当前 `items` 计算出新顺序后持久化。
    /// 手动实现偏移移动（不依赖 SwiftUI 的集合扩展），保证跨平台可用与可测。
    /// _Requirements: 1.6, 7.2_
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let ordered = WatchlistService.applyMove(to: items, fromOffsets: source, toOffset: destination)
        reorder(to: ordered.map { $0.id })
    }

    /// 从存储重新加载自选到 `items`（按持久化的 `sortOrder` 升序）。
    /// _Requirements: 1.4, 7.2_
    public func reload() {
        items = (try? store.watchlist()) ?? []
    }
}

#endif

// MARK: - 共享的纯逻辑（两分支复用，跨平台一致）

extension WatchlistService {
    /// 依据 SwiftUI `move(fromOffsets:toOffset:)` 的语义，返回移动后的新数组。
    ///
    /// `destination` 是「移除前」原数组中的插入偏移；实现时需扣除位于其前方、
    /// 已被取出的元素数量。此为纯函数，不依赖 SwiftUI，可在任意工具链测试。
    static func applyMove<Element>(
        to array: [Element],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [Element] {
        // 保序取出待移动元素。
        let moving = source.sorted().map { array[$0] }

        // 从高位到低位删除，避免索引位移影响。
        var result = array
        for index in source.sorted(by: >) {
            result.remove(at: index)
        }

        // 插入点 = 目标偏移 - 位于其前方且被移除的元素个数。
        let removedBeforeDestination = source.filter { $0 < destination }.count
        let insertIndex = destination - removedBeforeDestination
        result.insert(contentsOf: moving, at: insertIndex)
        return result
    }
}
