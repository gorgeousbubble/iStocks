//
//  QuoteServiceTests.swift
//  iStocksTests
//
//  针对领域服务 `QuoteService`（任务 8.2）的单元测试。被测仓库为可记录调用次数、
//  返回预置行情的 `MockQuoteRepository`（纯 Swift，可在任意工具链运行）；交易日历、
//  `now` 与 `sleep` 均注入，使多次「tick」可零等待、确定性地驱动。覆盖：
//  - 启动即取数一次（无论开 / 闭市）；
//  - 交易时段内按间隔反复刷新（N 次 tick ⇒ 仓库被调用 ~N 次，`quote` 随之更新）；
//  - 非交易时段：立即取数一次后，后续 tick 跳过实时取数（不持续打网络）；
//  - `tick` 在收盘时段直接跳过、在交易时段取数；
//  - `stop()` 终止后台轮询，不再取数；
//  - 取数失败时保留上一份行情并记录 `lastError`。
//
//  所有测试均不进行真实等待（注入的 `sleep` 立即返回或抛出以驱动 / 终止循环）。
//
//  _Requirements: 2.1, 2.2, 2.3_
//

import XCTest
@testable import Models
@testable import Data
@testable import Domain

final class QuoteServiceTests: XCTestCase {

    // MARK: - 测试替身

    /// 记录调用次数并返回递增价格的 Mock 仓库。可切换失败以验证错误处理。
    private final class MockQuoteRepository: MarketDataRepositoryProtocol, @unchecked Sendable {
        private(set) var quoteCallCount = 0
        var shouldFail = false

        func quote(for stock: Stock) async throws -> Quote {
            quoteCallCount += 1
            if shouldFail { throw MarketDataError.network("mock failure") }
            let n = Double(quoteCallCount)
            return Quote(
                symbol: stock.symbol,
                market: stock.market,
                price: n,               // 递增价格，便于断言「最新」已发布
                change: 0,
                changePercent: 0,
                open: 0,
                high: 0,
                low: 0,
                volume: 0,
                timestamp: Date(timeIntervalSince1970: n),
                isDelayed: false
            )
        }

        // 未使用的接口：满足协议即可。
        func search(query: String, market: Market?) async throws -> [Stock] { [] }
        func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] { [] }
        func fundamentals(for stock: Stock) async throws -> Fundamentals {
            throw MarketDataError.network("not used")
        }
    }

    /// 注入用休眠：记录调用次数，达到 `throwAfter` 次时抛出以终止循环（模拟取消 / 停止）。
    private final class CountingSleep: @unchecked Sendable {
        private(set) var count = 0
        let throwAfter: Int
        init(throwAfter: Int) { self.throwAfter = throwAfter }
        func sleep(_ seconds: TimeInterval) async throws {
            count += 1
            if count >= throwAfter { throw CancellationError() }
        }
    }

    // MARK: - 固定日历与时刻

    /// 全天开盘的日历（UTC，00:00–23:59）：配合工作日 `now` 即视为交易时段。
    private func openCalendar() -> MarketCalendar {
        MarketCalendar(configs: [
            .us: MarketCalendar.MarketConfig(
                timeZone: TimeZone(identifier: "UTC")!,
                sessions: [MarketCalendar.Session(startHour: 0, startMinute: 0, endHour: 23, endMinute: 59)]
            )
        ])
    }

    /// 无交易时段的日历：`isOpen` 恒为 false（模拟收盘 / 未配置）。
    private func closedCalendar() -> MarketCalendar {
        MarketCalendar(configs: [
            .us: MarketCalendar.MarketConfig(timeZone: TimeZone(identifier: "UTC")!, sessions: [])
        ])
    }

    /// 一个确定的工作日时刻：2024-01-03（周三）12:00 UTC。
    private func weekdayNoon() -> Date {
        var components = DateComponents()
        components.year = 2024; components.month = 1; components.day = 3
        components.hour = 12; components.minute = 0
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: components)!
    }

    private func stock() -> Stock { Stock(symbol: "AAPL", name: "Apple", market: .us) }

    // MARK: - 启动即取数一次

    func testRunLoopFetchesImmediatelyOnStart() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        // throwAfter = 1：进入循环的第一次 sleep 即抛出 → 只保留启动时的立即取数。
        let sleeper = CountingSleep(throwAfter: 1)
        let service = QuoteService(
            repository: repo,
            calendar: openCalendar(),
            now: { now },
            sleep: sleeper.sleep
        )

        await service.runLoop(for: stock(), interval: 5)

        XCTAssertEqual(repo.quoteCallCount, 1, "启动应立即取数一次")
        XCTAssertEqual(service.quote?.symbol, "AAPL")
        XCTAssertEqual(service.quote?.price, 1)
    }

    // MARK: - 交易时段内反复刷新

    func testRunLoopRefreshesRepeatedlyWhileOpen() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        // throwAfter = 4：立即取数(1) + sleep1→tick(2) + sleep2→tick(3) + sleep3→tick(4)，
        // 第 4 次 sleep 抛出终止。共 4 次取数。
        let sleeper = CountingSleep(throwAfter: 4)
        let service = QuoteService(
            repository: repo,
            calendar: openCalendar(),
            now: { now },
            sleep: sleeper.sleep
        )

        await service.runLoop(for: stock(), interval: 5)

        XCTAssertEqual(repo.quoteCallCount, 4, "开市时应在每次 tick 刷新")
        XCTAssertEqual(service.quote?.price, 4, "quote 应更新为最新一次取数")
    }

    // MARK: - 非交易时段不持续实时取数

    func testRunLoopDoesNotLiveFetchWhileClosed() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        // 多次 tick，但收盘 → 除启动时的立即取数外不再取数。
        let sleeper = CountingSleep(throwAfter: 5)
        let service = QuoteService(
            repository: repo,
            calendar: closedCalendar(),
            now: { now },
            sleep: sleeper.sleep
        )

        await service.runLoop(for: stock(), interval: 5)

        XCTAssertEqual(repo.quoteCallCount, 1, "收盘时应仅立即取数一次，后续 tick 不实时取数")
        XCTAssertEqual(service.quote?.price, 1)
    }

    // MARK: - tick 的分段行为

    func testTickFetchesWhenOpen() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        let service = QuoteService(repository: repo, calendar: openCalendar(), now: { now })

        let fetched = await service.tick(for: stock())

        XCTAssertTrue(fetched)
        XCTAssertEqual(repo.quoteCallCount, 1)
        XCTAssertEqual(service.quote?.price, 1)
    }

    func testTickSkipsWhenClosed() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        let service = QuoteService(repository: repo, calendar: closedCalendar(), now: { now })

        let fetched = await service.tick(for: stock())

        XCTAssertFalse(fetched)
        XCTAssertEqual(repo.quoteCallCount, 0, "收盘时 tick 不应取数")
        XCTAssertNil(service.quote)
    }

    // MARK: - stop() 终止轮询

    func testStopHaltsFurtherFetching() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()

        // 进入循环的 sleep 会阻塞直到任务被取消，从而可精确验证 stop 之后不再取数。
        let entered = expectation(description: "进入 sleep（立即取数已完成）")
        let gate = GateSleep { entered.fulfill() }

        let service = QuoteService(
            repository: repo,
            calendar: openCalendar(),
            now: { now },
            sleep: gate.sleep
        )

        service.start(for: stock(), interval: 1)

        await fulfillment(of: [entered], timeout: 2)
        // 进入 sleep 前必已完成立即取数。
        XCTAssertEqual(repo.quoteCallCount, 1)

        service.stop()                      // 取消后台任务 → sleep 抛出 → 循环终止
        await Task.yield()

        XCTAssertEqual(repo.quoteCallCount, 1, "stop 之后不应再取数")
        XCTAssertNil(service.loopTask, "stop 应清空后台任务引用")
    }

    /// 首次 sleep 时发信号，然后阻塞直到任务被取消。
    private final class GateSleep: @unchecked Sendable {
        private let onEnter: @Sendable () -> Void
        private var signalled = false
        init(onEnter: @escaping @Sendable () -> Void) { self.onEnter = onEnter }
        func sleep(_ seconds: TimeInterval) async throws {
            if !signalled { signalled = true; onEnter() }
            while !Task.isCancelled { await Task.yield() }
            throw CancellationError()
        }
    }

    // MARK: - 失败处理

    func testFetchFailureKeepsLastQuoteAndRecordsError() async {
        let repo = MockQuoteRepository()
        let now = weekdayNoon()
        let service = QuoteService(repository: repo, calendar: openCalendar(), now: { now })

        // 首次成功：quote 被设置。
        await service.refreshOnce(for: stock())
        XCTAssertEqual(service.quote?.price, 1)
        XCTAssertNil(service.lastError)

        // 再次取数失败：保留上一份 quote，并记录 lastError。
        repo.shouldFail = true
        await service.refreshOnce(for: stock())

        XCTAssertEqual(service.quote?.price, 1, "失败时应保留上一份行情")
        XCTAssertNotNil(service.lastError)
    }
}
