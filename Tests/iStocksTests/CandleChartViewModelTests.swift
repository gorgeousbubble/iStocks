//
//  CandleChartViewModelTests.swift
//  iStocksTests
//
//  针对详情页 K 线图表区 ViewModel（任务 10.2）`CandleChartViewModel` 的单元测试。
//  被测数据源为可注入桩 K 线 / 失败的 `MockCandleRepository`（纯 Swift），按周期返回
//  确定性序列。覆盖：
//  - `load()` 按当前周期填充 `candles`（需求 3.1）；
//  - `setPeriod(_:)` 触发以新周期重新取数（仓库以新周期被调用，需求 3.1）；
//  - 指标叠加序列长度恒等于 `candles.count` 且与 `IndicatorEngine` 输出一致（需求 3.2）；
//  - `readout(at:)` 在合法索引返回正确的价格/指标读数、越界返回 nil（需求 3.3）；
//  - 错误路径清空数据并设置 `errorMessage`。
//
//  VM 依赖 Combine（`ObservableObject`），故整文件以 `#if canImport(Combine)` 守护，
//  仅在 Apple 工具链上编译运行。异步测试直接 await，无真实等待。
//
//  _Requirements: 3.1, 3.2, 3.3, 3.4_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 可注入桩 K 线 / 失败并记录调用周期的 Mock 仓库。
private final class MockCandleRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    /// 为 true 时 `candles(for:period:)` 抛错。
    var shouldFail = false
    /// 记录每次取数所用的周期，供断言重新取数。
    private(set) var requestedPeriods: [CandlePeriod] = []
    /// 每次返回的 K 线根数。
    var candleCount = 40

    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] {
        requestedPeriods.append(period)
        if shouldFail { throw MarketDataError.network("stub failure") }
        return Self.makeCandles(count: candleCount, period: period)
    }

    /// 生成确定性 K 线：收盘价按周期偏移，便于区分不同周期的数据。
    static func makeCandles(count: Int, period: CandlePeriod) -> [Candle] {
        let base: Double
        switch period {
        case .intraday: base = 10
        case .daily: base = 100
        case .weekly: base = 200
        case .monthly: base = 300
        }
        let start = Date(timeIntervalSince1970: 0)
        return (0..<count).map { i in
            let close = base + Double(i)
            return Candle(
                date: start.addingTimeInterval(Double(i) * 86_400),
                open: close - 0.5,
                high: close + 1,
                low: close - 1,
                close: close,
                volume: 1_000 + Double(i)
            )
        }
    }

    // 未在本任务中使用的接口。
    func search(query: String, market: Market?) async throws -> [Stock] { [] }
    func quote(for stock: Stock) async throws -> Quote { throw MarketDataError.notFound }
    func fundamentals(for stock: Stock) async throws -> Fundamentals { throw MarketDataError.notFound }
}

@MainActor
final class CandleChartViewModelTests: XCTestCase {

    private func stock() -> Stock { Stock(symbol: "AAPL", name: "Apple", market: .us) }

    private func makeVM(
        repository: MockCandleRepository,
        period: CandlePeriod = .daily,
        indicators: Set<ChartIndicator> = []
    ) -> CandleChartViewModel {
        CandleChartViewModel(
            stock: stock(),
            repository: repository,
            period: period,
            selectedIndicators: indicators
        )
    }

    // MARK: - load 按当前周期填充 candles（需求 3.1）

    func testLoadPopulatesCandlesForCurrentPeriod() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)

        XCTAssertTrue(vm.candles.isEmpty)

        await vm.load()

        XCTAssertEqual(repo.requestedPeriods, [.daily])
        XCTAssertEqual(vm.candles.count, 40)
        XCTAssertFalse(vm.isLoading)
        XCTAssertNil(vm.errorMessage)
        // 日线的确定性 base = 100，首根收盘价 = 100。
        XCTAssertEqual(vm.candles.first?.close, 100)
    }

    func testDefaultPeriodIsDaily() {
        let vm = makeVM(repository: MockCandleRepository())
        XCTAssertEqual(vm.period, .daily)
    }

    // MARK: - setPeriod 触发以新周期重新取数（需求 3.1）

    func testSetPeriodReloadsWithNewPeriod() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)

        await vm.load()
        XCTAssertEqual(repo.requestedPeriods, [.daily])

        await vm.setPeriod(.weekly)

        XCTAssertEqual(vm.period, .weekly)
        XCTAssertEqual(repo.requestedPeriods, [.daily, .weekly], "切换周期后应以新周期重新取数")
        // 周线 base = 200。
        XCTAssertEqual(vm.candles.first?.close, 200)
    }

    func testSetPeriodSamePeriodDoesNotReload() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)

        await vm.load()
        await vm.setPeriod(.daily) // 相同周期

        XCTAssertEqual(repo.requestedPeriods, [.daily], "相同周期不应重新取数")
    }

    // MARK: - 指标叠加序列与 IndicatorEngine 一致、长度等于 candles.count（需求 3.2）

    func testIndicatorSeriesMatchEngineAndLength() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)
        await vm.load()

        let n = vm.candles.count

        let ma = vm.maSeries(period: 5)
        XCTAssertEqual(ma.count, n)
        XCTAssertEqual(ma.map { $0 }, IndicatorEngine.ma(vm.candles, period: 5).map { $0 })

        let ema = vm.emaSeries(period: 12)
        XCTAssertEqual(ema.count, n)
        XCTAssertEqual(ema.map { $0 }, IndicatorEngine.ema(vm.candles, period: 12).map { $0 })

        let rsi = vm.rsiSeries(period: 14)
        XCTAssertEqual(rsi.count, n)
        XCTAssertEqual(rsi.map { $0 }, IndicatorEngine.rsi(vm.candles, period: 14).map { $0 })

        let boll = vm.bollSeries(period: 20)
        XCTAssertEqual(boll.upper.count, n)
        XCTAssertEqual(boll.mid.count, n)
        XCTAssertEqual(boll.lower.count, n)

        let macd = vm.macdSeries
        XCTAssertEqual(macd.macd.count, n)
        XCTAssertEqual(macd.signal.count, n)
        XCTAssertEqual(macd.hist.count, n)
    }

    // MARK: - 十字光标读数（需求 3.3）

    func testReadoutReturnsValuesAtValidIndex() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily, indicators: [.ma(5)])
        await vm.load()

        let index = 10
        let readout = vm.readout(at: index)
        XCTAssertNotNil(readout)

        let candle = vm.candles[index]
        XCTAssertEqual(readout?.index, index)
        XCTAssertEqual(readout?.close, candle.close)
        XCTAssertEqual(readout?.open, candle.open)
        XCTAssertEqual(readout?.high, candle.high)
        XCTAssertEqual(readout?.low, candle.low)

        // 选中 MA5：应包含一条 MA5 读数，值等于引擎在该索引处的值。
        let maEntry = readout?.indicators.first { $0.label == "MA5" }
        XCTAssertNotNil(maEntry)
        XCTAssertEqual(maEntry?.value, IndicatorEngine.ma(vm.candles, period: 5)[index])
    }

    func testReadoutOutOfRangeReturnsNil() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)
        await vm.load()

        XCTAssertNil(vm.readout(at: -1))
        XCTAssertNil(vm.readout(at: vm.candles.count))
        XCTAssertNil(vm.readout(at: vm.candles.count + 100))
    }

    func testReadoutExpandsMultiComponentIndicators() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily, indicators: [.macd, .boll(20)])
        await vm.load()

        let readout = vm.readout(at: 35)
        XCTAssertNotNil(readout)
        let labels = readout?.indicators.map { $0.label } ?? []
        // BOLL 展开为 UP/MID/LOW，MACD 展开为 DIF/DEA/MACD。
        XCTAssertTrue(labels.contains("UP"))
        XCTAssertTrue(labels.contains("MID"))
        XCTAssertTrue(labels.contains("LOW"))
        XCTAssertTrue(labels.contains("DIF"))
        XCTAssertTrue(labels.contains("DEA"))
        XCTAssertTrue(labels.contains("MACD"))
    }

    func testCurrentReadoutFollowsCrosshairIndex() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)
        await vm.load()

        XCTAssertNil(vm.currentReadout, "未设置十字光标时无读数")

        vm.crosshairIndex = 12
        XCTAssertEqual(vm.currentReadout?.index, 12)
        XCTAssertEqual(vm.currentReadout?.close, vm.candles[12].close)
    }

    // MARK: - 切换周期清空越界十字光标（需求 3.3）

    func testCrosshairClearedOnPeriodChange() async {
        let repo = MockCandleRepository()
        let vm = makeVM(repository: repo, period: .daily)
        await vm.load()

        vm.crosshairIndex = 20
        await vm.setPeriod(.monthly)

        XCTAssertNil(vm.crosshairIndex, "切换周期应清空十字光标")
    }

    // MARK: - 指标开关（需求 3.2）

    func testToggleIndicatorAddsAndRemoves() {
        let vm = makeVM(repository: MockCandleRepository())

        XCTAssertFalse(vm.selectedIndicators.contains(.rsi(14)))
        vm.toggleIndicator(.rsi(14))
        XCTAssertTrue(vm.selectedIndicators.contains(.rsi(14)))
        vm.toggleIndicator(.rsi(14))
        XCTAssertFalse(vm.selectedIndicators.contains(.rsi(14)))
    }

    func testSortedSelectedIndicatorsStableOrder() {
        let vm = makeVM(repository: MockCandleRepository(), indicators: [.rsi(14), .ma(20), .ma(5), .macd, .ema(12)])
        let ordered = vm.sortedSelectedIndicators
        // 期望顺序：MA5, MA20, EMA12, MACD, RSI14（MA→EMA→BOLL→MACD→RSI，同类按周期升序）。
        XCTAssertEqual(ordered, [.ma(5), .ma(20), .ema(12), .macd, .rsi(14)])
    }

    // MARK: - 错误路径（需求 3.1 空/错误态）

    func testLoadErrorSetsMessageAndClearsCandles() async {
        let repo = MockCandleRepository()
        repo.shouldFail = true
        let vm = makeVM(repository: repo, period: .daily)

        await vm.load()

        XCTAssertTrue(vm.candles.isEmpty)
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertFalse(vm.isLoading)
        XCTAssertNil(vm.crosshairIndex)
    }

    func testChartIndicatorOverlayClassification() {
        XCTAssertTrue(ChartIndicator.ma(5).isPriceOverlay)
        XCTAssertTrue(ChartIndicator.ema(12).isPriceOverlay)
        XCTAssertTrue(ChartIndicator.boll(20).isPriceOverlay)
        XCTAssertTrue(ChartIndicator.macd.isSeparatePane)
        XCTAssertTrue(ChartIndicator.rsi(14).isSeparatePane)
    }
}

#endif
