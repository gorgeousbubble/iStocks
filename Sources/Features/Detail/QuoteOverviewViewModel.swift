//
//  QuoteOverviewViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「行情概览区」的 ViewModel（任务 10.1）。负责：
//  - 借助领域服务 `QuoteService` 跟踪单只股票的实时行情，并把最新 `Quote`
//    转发为可观察状态供 `QuoteOverviewView` 渲染（最新价、涨跌额/幅、开高低、
//    成交量 —— 需求 2.1）；
//  - 依据 `MarketCalendar` 判断该股票所属市场当前是否处于交易时段
//    （`isMarketOpen`），并在收盘时给出下次开盘时间（`nextOpenDate` /
//    `nextOpenText` —— 需求 2.5）；
//  - 暴露 `isDelayed`（来自 `quote.isDelayed`）供视图提示「数据可能延迟」
//    （需求 2.4；仓库在远程失败回退缓存时会置该标志为 true）。
//
//  设计要点（沿用 Search / Watchlist 的 MVVM + 守护约定）：
//  - 类型标注 `@MainActor`：所有状态发布都在主线程完成。真正的网络取数发生在
//    注入的 `QuoteService` 内部（`await` 让出主 actor，在协作线程池上执行），
//    因此刷新本身不阻塞主线程。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject` +
//    订阅 `QuoteService.$quote`），故用 `#if canImport(Combine)` 守护，从而可在
//    导入 Combine 的 Apple 工具链上被测试，无需实例化任何 SwiftUI 视图。
//  - `now` 可注入：开 / 闭市判断与下次开盘时间都基于 `now()`，测试可注入固定时刻
//    以确定性地验证交易时段状态。
//
//  _Requirements: 2.1, 2.4, 2.5_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 详情页行情概览 ViewModel。
///
/// 用法：注入目标 `Stock` 与已构造的 `QuoteService`（或用「仓库」便捷构造器由内部
/// 创建一个 `QuoteService`），以及 `MarketCalendar`、刷新间隔与可注入的 `now`。
/// 视图在出现时调用 `start()` 开始轮询、消失时调用 `stop()` 停止。
@MainActor
public final class QuoteOverviewViewModel: ObservableObject {

    /// 当前最新行情快照（从注入的 `QuoteService.$quote` 转发）。
    /// 尚未加载时为 `nil`，视图据此展示加载 / 空态。
    /// _Requirements: 2.1_
    @Published public private(set) var quote: Quote?

    /// 目标股票。
    public let stock: Stock

    private let quoteService: QuoteService
    private let calendar: MarketCalendar
    private let refreshInterval: TimeInterval
    private let now: () -> Date

    private var cancellables: Set<AnyCancellable> = []

    /// 以现成的 `QuoteService` 构造（便于测试注入 Mock 仓库/日历/now）。
    ///
    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - quoteService: 行情领域服务（负责轮询取数并发布 `quote`）。
    ///   - calendar: 交易日历，用于判断开 / 闭市与下次开盘时间（默认内置各市场时段）。
    ///   - refreshInterval: 轮询间隔（秒），默认 15s（完整设置接入见任务 12/13）。
    ///   - now: 当前时刻提供者（可注入以便测试确定性地控制开 / 闭市）。
    public init(
        stock: Stock,
        quoteService: QuoteService,
        calendar: MarketCalendar = MarketCalendar(),
        refreshInterval: TimeInterval = 15,
        now: @escaping () -> Date = { Date() }
    ) {
        self.stock = stock
        self.quoteService = quoteService
        self.calendar = calendar
        self.refreshInterval = refreshInterval
        self.now = now

        // 转发服务的行情到本 VM 的可观察状态。sink 会立即投递当前值。
        quoteService.$quote
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newQuote in
                self?.quote = newQuote
            }
            .store(in: &cancellables)
    }

    /// 以数据层「仓库」便捷构造：内部创建并持有一个 `QuoteService`。
    ///
    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - repository: 数据层统一入口，用于取行情（内部处理缓存回退，需求 2.4）。
    ///   - calendar: 交易日历（默认内置各市场时段）。
    ///   - refreshInterval: 轮询间隔（秒），默认 15s。
    ///   - now: 当前时刻提供者（可注入以便测试）。
    public convenience init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        calendar: MarketCalendar = MarketCalendar(),
        refreshInterval: TimeInterval = 15,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let service = QuoteService(repository: repository, calendar: calendar, now: now)
        self.init(
            stock: stock,
            quoteService: service,
            calendar: calendar,
            refreshInterval: refreshInterval,
            now: now
        )
    }

    // MARK: - 派生状态

    /// 行情是否为延迟 / 缓存数据（来自 `quote.isDelayed`）。视图据此显示「数据可能延迟」。
    /// 尚无行情时视为不延迟（`false`）。
    /// _Requirements: 2.4_
    public var isDelayed: Bool { quote?.isDelayed ?? false }

    /// 该股票所属市场当前（`now()`）是否处于交易时段。
    /// _Requirements: 2.5_
    public var isMarketOpen: Bool { calendar.isOpen(stock.market, at: now()) }

    /// 收盘时的下次开盘时刻；当前处于交易时段时为 `nil`。
    /// _Requirements: 2.5_
    public var nextOpenDate: Date? {
        guard !isMarketOpen else { return nil }
        return calendar.nextOpen(stock.market, after: now())
    }

    /// 收盘时的下次开盘时间文本（本地化格式）；交易时段内为 `nil`。
    /// _Requirements: 2.5_
    public var nextOpenText: String? {
        guard let date = nextOpenDate else { return nil }
        return Self.nextOpenFormatter.string(from: date)
    }

    /// 面向用户的市场状态文案：交易时段显示「交易中」，否则显示
    /// 「已收盘 · 下次开盘 <时间>」（需求 2.5）。
    public var marketStatusText: String {
        if isMarketOpen { return "交易中" }
        if let text = nextOpenText { return "已收盘 · 下次开盘 \(text)" }
        return "已收盘"
    }

    // MARK: - 生命周期

    /// 开始轮询刷新行情（视图出现时调用）。委托 `QuoteService`：先立即取数一次，
    /// 随后在交易时段内按 `refreshInterval` 反复刷新（需求 2.1、2.2）。
    public func start() {
        quoteService.start(for: stock, interval: refreshInterval)
    }

    /// 停止轮询（视图消失时调用）。
    public func stop() {
        quoteService.stop()
    }

    /// 强制刷新一次（用于手动下拉刷新或测试确定性驱动）。
    public func refreshOnce() async {
        await quoteService.refreshOnce(for: stock)
    }

    /// 单次 tick：仅在交易时段内取数（用于测试确定性驱动）。
    /// - Returns: 若进行了实时取数返回 `true`，收盘跳过返回 `false`。
    @discardableResult
    public func tick() async -> Bool {
        await quoteService.tick(for: stock)
    }

    // MARK: - 私有

    /// 下次开盘时间的展示格式：中等日期 + 短时间（含时区，便于跨市场理解）。
    private static let nextOpenFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

#endif
