//
//  QuoteOverviewViewModelTests.swift
//  iStocksTests
//
//  针对详情页行情概览 ViewModel（任务 10.1）`QuoteOverviewViewModel` 的单元测试。
//  被测数据源为可注入桩行情 / 失败的 `MockQuoteRepository`（纯 Swift）；交易日历与
//  `now` 均注入，使开 / 闭市判断、下次开盘时间可确定性地验证。覆盖：
//  - start / refreshOnce 后取数一次并把最新 `Quote` 转发进 VM（需求 2.1）；
//  - `isMarketOpen` 反映注入的日历（开市 / 收盘，需求 2.5）；
//  - 收盘时 `nextOpenDate` / `nextOpenText` 有值且严格晚于 `now`；开市时为 nil（需求 2.5）；
//  - `isDelayed` 从缓存 / 延迟行情透传（需求 2.4）。
//
//  VM 依赖 Combine（`ObservableObject`），故整文件以 `#if canImport(Combine)` 守护，
//  仅在 Apple 工具链上编译运行。所有异步测试无真实等待（`refreshOnce` 直接 await）。
//
//  _Requirements: 2.1, 2.4, 2.5_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 可注入桩行情 / 失败与 `isDelayed` 标志的 Mock 仓库。
private final class MockQuoteRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    /// 返回行情的 `isDelayed` 标志（模拟缓存回退，需求 2.4）。
    var delayed = false
    /// 为 true 时 `quote(for:)` 抛错。
    var shouldFail = false
    private(set) var quoteCallCount = 0

    func quote(for stock: Stock) async throws -> Quote {
        quoteCallCount += 1
        if shouldFail { throw MarketDataError.network("stub failure") }
        return Quote(
            symbol: stock.symbol,
            market: stock.market,
            price: 123.45,
            change: 2.34,
            changePercent: 1.93,
            open: 121.00,
            high: 124.00,
            low: 120.50,
            volume: 1_234_567,
            timestamp: Date(timeIntervalSince1970: 0),
            isDelayed: delayed
        )
    }

    // 未在本任务中使用的接口。
    func search(query: String, market: Market?) async throws -> [Stock] { [] }
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] { throw MarketDataError.notFound }
    func fundamentals(for stock: Stock) async throws -> Fundamentals { throw MarketDataError.notFound }
}

@MainActor
final class QuoteOverviewViewModelTests: XCTestCase {

    // MARK: - 固定日历与时刻

    /// 全天开盘的日历（UTC 00:00–23:59）：配合工作日 `now` 即视为交易时段。
    private func openCalendar() -> MarketCalendar {
        MarketCalendar(configs: [
            .us: MarketCalendar.MarketConfig(
                timeZone: TimeZone(identifier: "UTC")!,
                sessions: [MarketCalendar.Session(startHour: 0, startMinute: 0, endHour: 23, endMinute: 59)]
            )
        ])
    }

    /// 常规美股时段（09:30–16:00, America/New_York），用于验证收盘时的 nextOpen。
    private func regularUSCalendar() -> MarketCalendar {
        MarketCalendar(configs: [
            .us: MarketCalendar.MarketConfig(
                timeZone: TimeZone(identifier: "America/New_York")!,
                sessions: [MarketCalendar.Session(startHour: 9, startMinute: 30, endHour: 16, endMinute: 0)]
            )
        ])
    }

    /// 一个确定的工作日时刻：2024-01-03（周三）12:00 UTC。
    private func weekdayNoonUTC() -> Date {
        var components = DateComponents()
        components.year = 2024; components.month = 1; components.day = 3
        components.hour = 12; components.minute = 0
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: components)!
    }

    private func stock() -> Stock { Stock(symbol: "AAPL", name: "Apple", market: .us) }

    private func makeVM(
        repository: MockQuoteRepository,
        calendar: MarketCalendar,
        now: Date
    ) -> QuoteOverviewViewModel {
        QuoteOverviewViewModel(
            stock: stock(),
            repository: repository,
            calendar: calendar,
            refreshInterval: 15,
            now: { now }
        )
    }

    // MARK: - 取数并转发最新行情（需求 2.1）

    func testRefreshOnceMirrorsQuoteIntoViewModel() async {
        let repo = MockQuoteRepository()
        let vm = makeVM(repository: repo, calendar: openCalendar(), now: weekdayNoonUTC())

        XCTAssertNil(vm.quote, "初始应无行情")

        await vm.refreshOnce()

        XCTAssertEqual(repo.quoteCallCount, 1)
        XCTAssertEqual(vm.quote?.symbol, "AAPL")
        XCTAssertEqual(vm.quote?.price, 123.45)
        XCTAssertEqual(vm.quote?.open, 121.00)
        XCTAssertEqual(vm.quote?.high, 124.00)
        XCTAssertEqual(vm.quote?.low, 120.50)
        XCTAssertEqual(vm.quote?.volume, 1_234_567)
    }

    // MARK: - 开 / 闭市状态反映注入的日历（需求 2.5）

    func testIsMarketOpenReflectsCalendarWhenOpen() {
        let vm = makeVM(repository: MockQuoteRepository(), calendar: openCalendar(), now: weekdayNoonUTC())
        XCTAssertTrue(vm.isMarketOpen, "全天开盘日历 + 工作日应判定为交易中")
        XCTAssertEqual(vm.marketStatusText, "交易中")
        XCTAssertNil(vm.nextOpenDate, "交易时段内不应给出下次开盘时间")
        XCTAssertNil(vm.nextOpenText)
    }

    func testIsMarketOpenReflectsCalendarWhenClosed() {
        // 12:00 UTC = 07:00 America/New_York，早于美股 09:30 开盘 → 收盘。
        let vm = makeVM(repository: MockQuoteRepository(), calendar: regularUSCalendar(), now: weekdayNoonUTC())
        XCTAssertFalse(vm.isMarketOpen, "开盘前应判定为收盘")
    }

    // MARK: - 收盘时计算下次开盘（需求 2.5）

    func testNextOpenComputedWhenClosed() {
        let now = weekdayNoonUTC() // 07:00 ET，收盘
        let vm = makeVM(repository: MockQuoteRepository(), calendar: regularUSCalendar(), now: now)

        XCTAssertFalse(vm.isMarketOpen)
        let nextOpen = try? XCTUnwrap(vm.nextOpenDate)
        XCTAssertNotNil(nextOpen, "收盘时应计算下次开盘时间")
        if let nextOpen {
            XCTAssertGreaterThan(nextOpen, now, "下次开盘应严格晚于当前时刻")
        }
        XCTAssertNotNil(vm.nextOpenText, "应给出下次开盘时间文本")
        XCTAssertTrue(vm.marketStatusText.contains("已收盘"), "收盘文案应含「已收盘」")
    }

    // MARK: - 延迟标志透传（需求 2.4）

    func testIsDelayedSurfacesFromCachedQuote() async {
        let repo = MockQuoteRepository()
        repo.delayed = true // 模拟仓库远程失败回退缓存，返回 isDelayed = true
        let vm = makeVM(repository: repo, calendar: openCalendar(), now: weekdayNoonUTC())

        XCTAssertFalse(vm.isDelayed, "尚无行情时应视为不延迟")

        await vm.refreshOnce()

        XCTAssertEqual(vm.quote?.isDelayed, true)
        XCTAssertTrue(vm.isDelayed, "延迟 / 缓存行情应透传为 isDelayed")
    }

    func testIsNotDelayedForFreshQuote() async {
        let repo = MockQuoteRepository()
        repo.delayed = false
        let vm = makeVM(repository: repo, calendar: openCalendar(), now: weekdayNoonUTC())

        await vm.refreshOnce()

        XCTAssertFalse(vm.isDelayed, "实时行情不应标记为延迟")
    }

    // MARK: - tick 分段行为（间接验证开 / 闭市驱动取数）

    func testTickFetchesWhenOpenAndMirrors() async {
        let repo = MockQuoteRepository()
        let vm = makeVM(repository: repo, calendar: openCalendar(), now: weekdayNoonUTC())

        let fetched = await vm.tick()

        XCTAssertTrue(fetched)
        XCTAssertEqual(repo.quoteCallCount, 1)
        XCTAssertEqual(vm.quote?.price, 123.45)
    }

    func testTickSkipsWhenClosed() async {
        let repo = MockQuoteRepository()
        let vm = makeVM(repository: repo, calendar: regularUSCalendar(), now: weekdayNoonUTC())

        let fetched = await vm.tick()

        XCTAssertFalse(fetched, "收盘时 tick 不应实时取数")
        XCTAssertEqual(repo.quoteCallCount, 0)
        XCTAssertNil(vm.quote)
    }
}

#endif
