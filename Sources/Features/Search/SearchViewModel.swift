//
//  SearchViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票搜索的 ViewModel（任务 9.1）。负责：
//  - 持有搜索关键字（query）与市场筛选（selectedMarket，nil = 全部）；
//  - 调用 `MarketDataRepositoryProtocol.search(query:market:)` 拉取结果；
//  - 维护加载 / 错误 / 结果三态，供 `SearchView` 订阅渲染；
//  - 将「添加到自选」委托给 `WatchlistService`。
//
//  设计要点：
//  - 类型标注 `@MainActor`：所有状态发布都在主线程完成（`@Published` 属性变更
//    发生在主 actor 上），满足「非功能性需求：行情刷新不阻塞主线程」中「UI 状态在
//    主线程更新」的约束。而实际的网络/仓库搜索是 `await repository.search(...)`——
//    仓库并非主 actor 绑定，`await` 会让出主 actor，让搜索在协作线程池上执行，
//    因此搜索本身「不在主线程上」进行。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject`），故用
//    `#if canImport(Combine)` 守护，从而可在导入 Combine 的 Apple 工具链上被测试，
//    无需实例化任何 SwiftUI 视图。
//
//  _Requirements: 1.1, 1.2_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 股票搜索 ViewModel。
///
/// 用法：注入统一数据入口 `MarketDataRepositoryProtocol` 与自选领域服务
/// `WatchlistService`。视图绑定 `query`、`selectedMarket`，在提交/防抖后调用
/// `search()`；点击结果行的「添加」调用 `add(_:)`。
@MainActor
public final class SearchViewModel: ObservableObject {

    /// 搜索关键字（股票代码或名称）。由视图双向绑定。
    @Published public var query: String = ""

    /// 市场筛选：`nil` 表示「全部」（跨全部市场聚合搜索），否则限定单一市场。
    /// _Requirements: 1.2_
    @Published public var selectedMarket: Market?

    /// 当前搜索结果（含代码、名称、市场）。仅由本 VM 内部更新。
    /// _Requirements: 1.1_
    @Published public private(set) var results: [Stock] = []

    /// 是否正在搜索。视图据此显示加载指示。
    @Published public private(set) var isLoading: Bool = false

    /// 最近一次搜索失败的可读信息；成功或空查询时为 `nil`。
    @Published public private(set) var errorMessage: String?

    private let repository: MarketDataRepositoryProtocol
    private let watchlistService: WatchlistService

    /// - Parameters:
    ///   - repository: 数据层统一入口，用于按关键字与市场搜索股票。
    ///   - watchlistService: 自选领域服务，用于将结果添加到自选。
    public init(repository: MarketDataRepositoryProtocol, watchlistService: WatchlistService) {
        self.repository = repository
        self.watchlistService = watchlistService
    }

    /// 执行一次搜索。
    ///
    /// 行为：
    /// - 空白查询：清空结果与错误、结束加载态并直接返回（不打网络）。
    /// - 非空查询：进入加载态，`await` 仓库搜索（在主 actor 之外执行），
    ///   成功则发布结果、失败则清空结果并设置 `errorMessage`；无论成败结束加载态。
    ///
    /// 所有状态发布均发生在主 actor（类型标注 `@MainActor`）。
    /// _Requirements: 1.1, 1.2_
    public func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            errorMessage = nil
            isLoading = false
            return
        }

        isLoading = true
        errorMessage = nil
        let market = selectedMarket

        do {
            let found = try await repository.search(query: trimmed, market: market)
            results = found
        } catch {
            results = []
            errorMessage = (error as? MarketDataError)?.message ?? error.localizedDescription
        }
        isLoading = false
    }

    /// 将某只股票加入自选（委托给 `WatchlistService`，内部会持久化且幂等）。
    /// _Requirements: 1.2_
    @discardableResult
    public func add(_ stock: Stock) -> WatchlistEntry? {
        watchlistService.add(stock)
    }
}

#endif
