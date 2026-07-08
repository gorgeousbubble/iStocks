//
//  QuoteService.swift
//  iStocks — Domain 层 / 领域服务
//
//  行情（Quote）领域服务：为「股票详情页」跟踪单只股票的实时行情，并按可配置的
//  间隔在交易时段内轮询刷新。对外发布一个「可观察」的最新行情，供表现层订阅。
//
//  设计要点：
//  - 依赖注入 `MarketDataRepositoryProtocol`（Data 层统一入口），因此可在测试中
//    用 Mock 仓库、在生产中用真实 `MarketDataRepository`。仓库自身已负责失败回退
//    到缓存并标记 `isDelayed=true`（需求 2.4），本服务只负责「何时刷新、如何发布」。
//  - 注入 `MarketCalendar` 判断交易时段（需求 2.3）；`now` 与 `sleep` 均可注入，
//    使测试可在无真实等待下确定性地驱动多次「tick」。
//  - **主线程外执行（非功能性需求：刷新不阻塞主线程）**：轮询循环运行在后台
//    `Task` 中，网络取数通过仓库的 `async` 接口完成；仅在把结果写回可观察的
//    `quote`（UI 状态）时跳回主线程（`@MainActor`）。取数本身不阻塞主线程。
//  - 跨平台可观察：当 Combine 可用（SwiftUI 场景）时，本类型是 `ObservableObject`，
//    以 `@Published private(set) var quote` 发布变化；当 Combine 不可用（如某些
//    非 Apple 工具链）时，退化为普通 `final class`，仍以 `quote` 暴露状态并提供
//    可选的 `onChange` 回调。核心刷新逻辑在共享扩展中，可在任意工具链上测试。
//
//  轮询行为（明确约定，便于测试验证）：
//   1. `start(for:interval:)` 后**立即取数一次**（无论开闭），使 UI 尽快展示最新价
//      或收盘价（配合需求 2.5「非交易时段显示收盘状态」）。
//   2. 随后进入循环：每次 `sleep(interval)` 后进行一次 `tick`。
//   3. `tick` 时若该市场处于交易时段（`calendar.isOpen(market, at: now())`）则取数
//      并发布新行情；若处于收盘时段则**跳过**该次实时取数（不持续打网络）。
//   4. `stop()`（或 `Task` 被取消）会终止循环，不再取数。
//
//  测试可直接 `await runLoop(...)` 或调用 `refreshOnce` / `tick`，无需真实等待。
//
//  _Requirements: 2.1, 2.2, 2.3_
//

import Foundation
import Models
import Data

#if canImport(Combine)
import Combine

/// 行情领域服务（Combine / SwiftUI 版本）。
///
/// 作为 `ObservableObject`，SwiftUI 视图可 `@StateObject` / `@ObservedObject` 持有它，
/// 并在 `quote` 变化时自动刷新。
public final class QuoteService: ObservableObject {

    /// 最新行情快照。仅可由本服务内部（主线程）更新。
    @Published public private(set) var quote: Quote?

    /// 最近一次取数失败的错误（如仓库无缓存且远程失败）。仅供调试 / UI 参考。
    @Published public private(set) var lastError: Error?

    let repository: MarketDataRepositoryProtocol
    let calendar: MarketCalendar
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) async throws -> Void

    /// 后台轮询任务；`start` 创建、`stop` 取消。
    var loopTask: Task<Void, Never>?

    /// - Parameters:
    ///   - repository: 数据层统一入口（取行情、内部处理缓存回退）。
    ///   - calendar: 交易日历，用于判断是否处于交易时段（默认内置各市场时段）。
    ///   - now: 当前时刻提供者（可注入以便测试控制开 / 闭市）。
    ///   - sleep: 休眠实现（可注入以便测试零等待地驱动多次 tick）。
    public init(
        repository: MarketDataRepositoryProtocol,
        calendar: MarketCalendar = MarketCalendar(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = QuoteService.defaultSleep
    ) {
        self.repository = repository
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
    }

    /// 在主线程更新已发布的行情。
    @MainActor
    func setQuote(_ quote: Quote) {
        self.quote = quote
        self.lastError = nil
    }

    /// 在主线程记录取数错误（保留上一份 `quote` 不变）。
    @MainActor
    func setError(_ error: Error) {
        self.lastError = error
    }
}

#else

/// 行情领域服务（无 Combine 的回退版本）。
///
/// 方法体与 Combine 版本完全一致；通过可选的 `onChange` 回调向上层通知变化。
public final class QuoteService {

    /// 最新行情快照。仅可由本服务内部（主线程）更新。
    public private(set) var quote: Quote? {
        didSet { onChange?(quote) }
    }

    /// 最近一次取数失败的错误。
    public private(set) var lastError: Error?

    /// `quote` 变化时的回调（可选）。
    public var onChange: ((Quote?) -> Void)?

    let repository: MarketDataRepositoryProtocol
    let calendar: MarketCalendar
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) async throws -> Void

    /// 后台轮询任务；`start` 创建、`stop` 取消。
    var loopTask: Task<Void, Never>?

    /// - Parameters:
    ///   - repository: 数据层统一入口（取行情、内部处理缓存回退）。
    ///   - calendar: 交易日历，用于判断是否处于交易时段（默认内置各市场时段）。
    ///   - now: 当前时刻提供者（可注入以便测试控制开 / 闭市）。
    ///   - sleep: 休眠实现（可注入以便测试零等待地驱动多次 tick）。
    public init(
        repository: MarketDataRepositoryProtocol,
        calendar: MarketCalendar = MarketCalendar(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = QuoteService.defaultSleep
    ) {
        self.repository = repository
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
    }

    /// 在主线程更新行情。
    @MainActor
    func setQuote(_ quote: Quote) {
        self.quote = quote
        self.lastError = nil
    }

    /// 在主线程记录取数错误（保留上一份 `quote` 不变）。
    @MainActor
    func setError(_ error: Error) {
        self.lastError = error
    }
}

#endif

// MARK: - 共享的轮询 / 刷新逻辑（两分支复用，跨平台一致）

extension QuoteService {

    /// 启动对指定股票的轮询刷新。会先取消已有循环，再在后台 `Task` 中运行新的循环。
    ///
    /// 网络取数与休眠均在后台执行；仅发布 `quote` 时跳回主线程，故不阻塞主线程
    /// （非功能性需求：刷新不阻塞主线程）。
    ///
    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - interval: 轮询间隔（秒），对应设置中的「刷新间隔」（需求 2.2）。
    public func start(for stock: Stock, interval: TimeInterval) {
        stop()
        loopTask = Task { [weak self] in
            await self?.runLoop(for: stock, interval: interval)
        }
    }

    /// 停止轮询：取消后台循环任务，不再取数。
    public func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    /// 轮询主循环。先立即刷新一次，随后按 `interval` 反复 `tick`，直到被取消。
    ///
    /// 该方法为 `async`，测试可直接 `await` 驱动（配合注入的 `sleep` 实现零等待、
    /// 确定性的多次刷新），无需真实的后台计时。
    func runLoop(for stock: Stock, interval: TimeInterval) async {
        // 1) 立即取数一次（无论开 / 闭市）：展示最新价或收盘价。
        await refreshOnce(for: stock)

        // 2) 进入循环：每次休眠后按交易时段决定是否取数。
        while !Task.isCancelled {
            do {
                try await sleep(interval)
            } catch {
                // sleep 抛出（含取消）→ 结束循环。
                break
            }
            if Task.isCancelled { break }
            await tick(for: stock)
        }
    }

    /// 强制刷新一次：无条件取数并发布（用于启动时的首次刷新或手动下拉刷新）。
    public func refreshOnce(for stock: Stock) async {
        await fetchAndPublish(for: stock)
    }

    /// 单次「tick」：仅当该市场处于交易时段时取数并发布（需求 2.3）。
    ///
    /// - Returns: 若本次进行了实时取数返回 `true`；处于收盘时段而跳过则返回 `false`。
    @discardableResult
    public func tick(for stock: Stock) async -> Bool {
        guard calendar.isOpen(stock.market, at: now()) else { return false }
        await fetchAndPublish(for: stock)
        return true
    }

    /// 判断目标股票当前（`now()`）是否处于交易时段。
    public func isOpenNow(_ stock: Stock) -> Bool {
        calendar.isOpen(stock.market, at: now())
    }

    /// 经仓库取数并把结果发布到主线程；失败则记录错误、保留上一份行情。
    private func fetchAndPublish(for stock: Stock) async {
        do {
            let quote = try await repository.quote(for: stock)
            await setQuote(quote)
        } catch {
            await setError(error)
        }
    }

    /// 默认休眠实现：基于 Swift 并发的 `Task.sleep`，不阻塞线程。
    public static func defaultSleep(_ seconds: TimeInterval) async throws {
        let nanos = seconds > 0 ? UInt64(seconds * 1_000_000_000) : 0
        try await Task.sleep(nanoseconds: nanos)
    }
}
