//
//  WatchlistViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  自选列表的 ViewModel（任务 9.2）。负责：
//  - 从 `WatchlistService` 订阅可观察的自选条目（`items`），映射为可展示的行
//    模型 `WatchlistRow`（自选条目 + 其最新行情快照，若已加载）；
//  - 通过 `MarketDataRepositoryProtocol.quote(for:)` 拉取每条自选的最新价与
//    涨跌幅，逐条容错（单条失败仅使该行缺价，不影响其它行）；
//  - 将左滑删除（需求 1.5）与拖动排序（需求 1.6）委托给 `WatchlistService`
//    并持久化。
//
//  设计要点：
//  - 类型标注 `@MainActor`：所有状态发布（`@Published rows`）都在主线程完成，
//    符合「非功能性需求：行情刷新不阻塞主线程」中「UI 状态在主线程更新」的约束。
//    真正的网络/仓库请求为 `await repository.quote(...)`——仓库并非主 actor 绑定，
//    `await` 会让出主 actor，使抓取在协作线程池上执行，因此刷新本身不在主线程进行。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject` +
//    订阅 `WatchlistService.$items`），故用 `#if canImport(Combine)` 守护，
//    从而可在导入 Combine 的 Apple 工具链上被测试，无需实例化任何 SwiftUI 视图。
//
//  _Requirements: 1.3, 1.4, 1.5, 1.6_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 自选列表的单行展示模型：一条自选条目 + 其最新行情快照（若已加载）。
///
/// `id` 与 `WatchlistEntry.id`（`"<market>:<symbol>"`）一致，便于 SwiftUI `List`
/// 的稳定 diff，以及在条目增删/重排后按 `id` 保留已抓取的行情。
public struct WatchlistRow: Identifiable, Hashable, Sendable {
    /// 稳定标识（等于 `entry.id`）。
    public var id: String { entry.id }
    /// 自选条目（含代码、市场、排序等）。
    public let entry: WatchlistEntry
    /// 最新行情快照；尚未加载或本次抓取失败时为 `nil`。
    public let quote: Quote?

    public init(entry: WatchlistEntry, quote: Quote?) {
        self.entry = entry
        self.quote = quote
    }

    /// 面向用户的展示名。`WatchlistEntry` 不持有公司名，故以代码作为展示名。
    /// _Requirements: 1.4_
    public var displayName: String { entry.symbol }
    /// 股票代码。
    public var symbol: String { entry.symbol }
    /// 所属市场。
    public var market: Market { entry.market }
    /// 最新价（未加载时为 `nil`）。
    public var price: Double? { quote?.price }
    /// 涨跌幅（百分比，未加载时为 `nil`）。
    public var changePercent: Double? { quote?.changePercent }
}

/// 自选列表 ViewModel。
///
/// 用法：注入自选领域服务 `WatchlistService` 与统一数据入口
/// `MarketDataRepositoryProtocol`。视图订阅 `rows` 渲染列表；下拉刷新调用
/// `refreshQuotes()`；左滑删除调用 `remove(at:)`；拖动排序调用
/// `move(fromOffsets:toOffset:)`。
@MainActor
public final class WatchlistViewModel: ObservableObject {

    /// 当前展示的行（自选条目 + 最新行情）。按 `WatchlistService` 的顺序（sortOrder 升序）。
    /// 仅由本 VM 内部更新。
    /// _Requirements: 1.3, 1.4_
    @Published public private(set) var rows: [WatchlistRow] = []

    /// 是否正在刷新行情。视图据此显示加载指示（可选）。
    @Published public private(set) var isRefreshing: Bool = false

    private let watchlistService: WatchlistService
    private let repository: MarketDataRepositoryProtocol

    /// 已抓取的行情快照缓存：`entry.id -> Quote`。在条目增删/重排时用于保留已有行情。
    private var quotesByID: [String: Quote] = [:]

    private var cancellables: Set<AnyCancellable> = []

    /// - Parameters:
    ///   - watchlistService: 自选领域服务，提供可观察的自选条目与增删排序能力。
    ///   - repository: 数据层统一入口，用于抓取每条自选的最新行情。
    public init(watchlistService: WatchlistService, repository: MarketDataRepositoryProtocol) {
        self.watchlistService = watchlistService
        self.repository = repository

        // 订阅自选条目变化：新增/删除/重排都会重建行（携带已缓存的行情）。
        // sink 会立即投递当前值，因此 rows 在 init 时即被填充。
        watchlistService.$items
            .sink { [weak self] entries in
                self?.rebuildRows(from: entries)
            }
            .store(in: &cancellables)
    }

    // MARK: - 加载与刷新

    /// 从 `WatchlistService` 重新拉取自选条目（触发 `$items` 重新发布，进而重建行）。
    /// _Requirements: 1.4_
    public func reload() {
        watchlistService.reload()
    }

    /// 并发抓取当前全部自选条目的最新行情，逐条容错后在主线程发布。
    ///
    /// 行为：
    /// - 在协作线程池上并发抓取（`await` 让出主 actor，不阻塞主线程）；
    /// - 单条抓取失败仅使该行缺价（`quote == nil`），不影响其它行；
    /// - 抓取完成后以最新成功结果整体替换行情缓存，随后重建行并发布。
    /// _Requirements: 1.4_
    public func refreshQuotes() async {
        let entries = watchlistService.items
        guard !entries.isEmpty else {
            quotesByID = [:]
            rebuildRows(from: entries)
            return
        }

        isRefreshing = true
        let repo = repository

        // 并发抓取；每条独立容错（失败返回 nil）。
        let fetched: [String: Quote] = await withTaskGroup(of: (String, Quote?).self) { group in
            for entry in entries {
                group.addTask {
                    let stock = Stock(symbol: entry.symbol, name: entry.symbol, market: entry.market)
                    let quote = try? await repo.quote(for: stock)
                    return (entry.id, quote)
                }
            }
            var result: [String: Quote] = [:]
            for await (id, quote) in group {
                if let quote { result[id] = quote }
            }
            return result
        }

        // 以本次成功结果整体替换缓存：本次失败的条目不再保留旧值（该行缺价）。
        quotesByID = fetched
        rebuildRows(from: watchlistService.items)
        isRefreshing = false
    }

    // MARK: - 删除（需求 1.5）

    /// 左滑删除：按行偏移移除对应自选并持久化。
    /// _Requirements: 1.5_
    public func remove(at offsets: IndexSet) {
        let ids = offsets.compactMap { offset -> String? in
            guard rows.indices.contains(offset) else { return nil }
            return rows[offset].entry.id
        }
        for id in ids {
            quotesByID.removeValue(forKey: id)
            watchlistService.remove(id: id)
        }
    }

    /// 按条目删除自选并持久化。
    /// _Requirements: 1.5_
    public func remove(entry: WatchlistEntry) {
        quotesByID.removeValue(forKey: entry.id)
        watchlistService.remove(entry)
    }

    // MARK: - 排序（需求 1.6）

    /// 拖动排序：委托 `WatchlistService` 重排并持久化新顺序。
    /// _Requirements: 1.6_
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        watchlistService.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: - 私有

    /// 依据自选条目重建行，按 `id` 携带已缓存的行情。
    private func rebuildRows(from entries: [WatchlistEntry]) {
        rows = entries.map { WatchlistRow(entry: $0, quote: quotesByID[$0.id]) }
    }
}

#endif
