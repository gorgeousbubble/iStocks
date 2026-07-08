//
//  AnalysisViewModelTests.swift
//  iStocksTests
//
//  针对深度分析标签页 ViewModel（任务 10.4）`AnalysisViewModel` 的单元测试。
//  被测数据源为可注入桩 K 线 / 基本面或失败的 `MockAnalysisRepository`（纯 Swift）；
//  报告生成器使用真实的 `AnalysisReportGenerator`（确定性规则引擎）。覆盖：
//  - load 后产出报告且**始终**携带免责声明（需求 5.4）；
//  - 报告技术面信号反映精心构造的上升 K 线数据集（需求 5.2）；
//  - 基本面评估文本由注入基本面驱动（需求 5.3）；
//  - 即便仓库对 K 线和 / 或基本面抛错，仍优雅降级产出带免责声明的报告（需求 5.4）。
//
//  VM 依赖 Combine（`ObservableObject`），故整文件以 `#if canImport(Combine)` 守护，
//  仅在 Apple 工具链上编译运行。异步测试直接 await `load()`，无真实等待。
//
//  _Requirements: 5.1, 5.2, 5.3, 5.4_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 可注入桩 K 线 / 基本面或失败的 Mock 仓库。
private final class MockAnalysisRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    var candlesResult: [Candle] = []
    var fundamentalsResult = Fundamentals()
    var candlesShouldFail = false
    var fundamentalsShouldFail = false
    private(set) var candlesCallCount = 0
    private(set) var fundamentalsCallCount = 0

    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] {
        candlesCallCount += 1
        if candlesShouldFail { throw MarketDataError.network("stub candles failure") }
        return candlesResult
    }

    func fundamentals(for stock: Stock) async throws -> Fundamentals {
        fundamentalsCallCount += 1
        if fundamentalsShouldFail { throw MarketDataError.network("stub fundamentals failure") }
        return fundamentalsResult
    }

    // 未在本任务中使用的接口。
    func search(query: String, market: Market?) async throws -> [Stock] { [] }
    func quote(for stock: Stock) async throws -> Quote { throw MarketDataError.notFound }
}

@MainActor
final class AnalysisViewModelTests: XCTestCase {

    private func stock() -> Stock { Stock(symbol: "AAPL", name: "Apple", market: .us) }

    private func makeVM(_ repo: MockAnalysisRepository) -> AnalysisViewModel {
        AnalysisViewModel(stock: stock(), repository: repo)
    }

    /// 构造一段单调上升的日线序列（收盘价持续走高），足够长以触发指标计算。
    private func risingCandles(count: Int = 40) -> [Candle] {
        var candles: [Candle] = []
        var base = 100.0
        let start = Date(timeIntervalSince1970: 0)
        for i in 0..<count {
            let close = base
            let open = base - 0.5
            let high = base + 1.0
            let low = base - 1.0
            candles.append(Candle(
                date: start.addingTimeInterval(Double(i) * 86_400),
                open: open, high: high, low: low, close: close, volume: 1_000
            ))
            base += 2.0 // 稳定上升
        }
        return candles
    }

    // MARK: - load 产出报告且始终包含免责声明（需求 5.4）

    func testLoadProducesReportWithDisclaimer() async {
        let repo = MockAnalysisRepository()
        repo.candlesResult = risingCandles()
        repo.fundamentalsResult = Fundamentals(peRatio: 25, pbRatio: 3)
        let vm = makeVM(repo)

        XCTAssertNil(vm.report, "初始应无报告")

        await vm.load()

        XCTAssertEqual(repo.candlesCallCount, 1)
        XCTAssertEqual(repo.fundamentalsCallCount, 1)
        let report = vm.report
        XCTAssertNotNil(report, "load 后应有报告")
        XCTAssertFalse(report?.disclaimer.isEmpty ?? true, "报告必须携带非空免责声明")
        XCTAssertEqual(report?.disclaimer, AnalysisReportGenerator.disclaimer)
        XCTAssertFalse(vm.isLoading, "load 完成后不应处于加载态")
        XCTAssertNil(vm.errorMessage, "全部成功时不应有错误信息")
    }

    // MARK: - 技术面信号反映上升 K 线数据集（需求 5.2）

    func testReportReflectsTechnicalSignalsForRisingData() async {
        let repo = MockAnalysisRepository()
        repo.candlesResult = risingCandles()
        let vm = makeVM(repo)

        await vm.load()

        let signals = vm.report?.technicalSignals ?? []
        XCTAssertFalse(signals.isEmpty, "上升数据集应产生技术面信号")
        // 单调上升序列：最新价应高于 MA20，产出对应偏多信号。
        XCTAssertTrue(
            signals.contains { $0.title.contains("MA") && $0.bias == .bullish },
            "持续上升应给出「价格位于 MA 之上」的偏多信号"
        )
        // 应包含一条多空倾向摘要。
        XCTAssertTrue(signals.contains { $0.title == "多空倾向" }, "应附多空倾向摘要")
    }

    // MARK: - 基本面评估由注入基本面驱动（需求 5.3）

    func testFundamentalSummaryPopulatedFromFundamentals() async {
        let repo = MockAnalysisRepository()
        repo.candlesResult = risingCandles()
        // 低市盈率应触发「估值相对偏低」类描述。
        repo.fundamentalsResult = Fundamentals(peRatio: 8)
        let vm = makeVM(repo)

        await vm.load()

        let summary = vm.report?.fundamentalSummary ?? ""
        XCTAssertFalse(summary.isEmpty, "基本面评估不应为空")
        XCTAssertTrue(summary.contains("市盈率"), "评估应反映注入的市盈率")
    }

    func testFundamentalSummaryShowsNoDataWhenEmpty() async {
        let repo = MockAnalysisRepository()
        repo.candlesResult = risingCandles()
        repo.fundamentalsResult = Fundamentals() // 全部缺失
        let vm = makeVM(repo)

        await vm.load()

        let summary = vm.report?.fundamentalSummary ?? ""
        XCTAssertTrue(summary.contains("暂无"), "无基本面数据时应显示「暂无」类文本")
    }

    // MARK: - 取数失败时优雅降级，仍产出带免责声明的报告（需求 5.4）

    func testCandlesFailureStillProducesReportWithDisclaimer() async {
        let repo = MockAnalysisRepository()
        repo.candlesShouldFail = true
        repo.fundamentalsResult = Fundamentals(peRatio: 20)
        let vm = makeVM(repo)

        await vm.load()

        let report = vm.report
        XCTAssertNotNil(report, "K 线失败也应产出报告")
        XCTAssertEqual(report?.disclaimer, AnalysisReportGenerator.disclaimer, "免责声明必须仍在")
        XCTAssertNotNil(vm.errorMessage, "应记录取数失败诊断信息")
    }

    func testFundamentalsFailureStillProducesReportWithDisclaimer() async {
        let repo = MockAnalysisRepository()
        repo.candlesResult = risingCandles()
        repo.fundamentalsShouldFail = true
        let vm = makeVM(repo)

        await vm.load()

        let report = vm.report
        XCTAssertNotNil(report, "基本面失败也应产出报告")
        XCTAssertEqual(report?.disclaimer, AnalysisReportGenerator.disclaimer)
        XCTAssertNotNil(vm.errorMessage)
    }

    func testBothFailuresStillProduceReportWithDisclaimer() async {
        let repo = MockAnalysisRepository()
        repo.candlesShouldFail = true
        repo.fundamentalsShouldFail = true
        let vm = makeVM(repo)

        await vm.load()

        let report = vm.report
        XCTAssertNotNil(report, "K 线与基本面均失败仍应产出报告，保证免责声明恒定可见（需求 5.4）")
        XCTAssertFalse(report?.disclaimer.isEmpty ?? true)
        XCTAssertEqual(report?.disclaimer, AnalysisReportGenerator.disclaimer)
        XCTAssertNotNil(vm.errorMessage)
    }
}

#endif
