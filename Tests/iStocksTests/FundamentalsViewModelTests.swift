//
//  FundamentalsViewModelTests.swift
//  iStocksTests
//
//  针对详情页基本面标签页 ViewModel（任务 10.3）`FundamentalsViewModel` 的单元测试。
//  被测数据源为可注入桩基本面 / 失败的 `MockFundamentalsRepository`（纯 Swift）。覆盖：
//  - `load()` 拉取并发布 `fundamentals`（需求 4.1）；
//  - 文本辅助对存在值正确格式化、对 nil 字段返回「暂无数据」（需求 4.1 / 4.3）；
//  - 财务趋势数组仅含非 nil 点且保持原始顺序（需求 4.2）；
//  - 错误路径清空数据并设置 `errorMessage`。
//
//  VM 依赖 Combine（`ObservableObject`），故整文件以 `#if canImport(Combine)` 守护，
//  仅在 Apple 工具链上编译运行。异步测试直接 await，无真实等待。
//
//  _Requirements: 4.1, 4.2, 4.3_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 可注入桩基本面 / 失败的 Mock 仓库。
private final class MockFundamentalsRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    /// 为 true 时 `fundamentals(for:)` 抛错。
    var shouldFail = false
    /// 返回的桩基本面数据。
    var stub: Fundamentals = .init()
    private(set) var fundamentalsCallCount = 0

    func fundamentals(for stock: Stock) async throws -> Fundamentals {
        fundamentalsCallCount += 1
        if shouldFail { throw MarketDataError.network("stub failure") }
        return stub
    }

    // 未在本任务中使用的接口。
    func search(query: String, market: Market?) async throws -> [Stock] { [] }
    func quote(for stock: Stock) async throws -> Quote { throw MarketDataError.notFound }
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] { throw MarketDataError.notFound }
}

@MainActor
final class FundamentalsViewModelTests: XCTestCase {

    private func stock() -> Stock { Stock(symbol: "AAPL", name: "Apple", market: .us) }

    private func makeVM(repository: MockFundamentalsRepository) -> FundamentalsViewModel {
        FundamentalsViewModel(stock: stock(), repository: repository)
    }

    /// 全字段齐备的桩基本面。
    private func fullFundamentals() -> Fundamentals {
        Fundamentals(
            marketCap: 2_500_000_000_000,   // 2.5 万亿
            peRatio: 28.5,
            pbRatio: 12.34,
            dividendYield: 0.0055,           // 0.55%
            sector: "科技",
            description: "苹果公司",
            financials: [
                FinancialPeriod(period: "2021", revenue: 3_000_000_000, netIncome: 900_000_000, grossMargin: 0.41),
                FinancialPeriod(period: "2022", revenue: 3_500_000_000, netIncome: 1_000_000_000, grossMargin: 0.43),
                FinancialPeriod(period: "2023", revenue: 3_800_000_000, netIncome: 1_100_000_000, grossMargin: 0.44)
            ]
        )
    }

    // MARK: - load 发布 fundamentals（需求 4.1）

    func testLoadPublishesFundamentals() async {
        let repo = MockFundamentalsRepository()
        repo.stub = fullFundamentals()
        let vm = makeVM(repository: repo)

        XCTAssertNil(vm.fundamentals, "初始应无基本面")

        await vm.load()

        XCTAssertEqual(repo.fundamentalsCallCount, 1)
        XCTAssertNotNil(vm.fundamentals)
        XCTAssertEqual(vm.fundamentals?.sector, "科技")
        XCTAssertFalse(vm.isLoading)
        XCTAssertNil(vm.errorMessage)
    }

    // MARK: - 文本辅助格式化存在值（需求 4.1）

    func testTextHelpersFormatPresentValues() async {
        let repo = MockFundamentalsRepository()
        repo.stub = fullFundamentals()
        let vm = makeVM(repository: repo)
        await vm.load()

        XCTAssertEqual(vm.descriptionText, "苹果公司")
        XCTAssertEqual(vm.sectorText, "科技")
        XCTAssertEqual(vm.marketText, "美股")
        XCTAssertEqual(vm.marketCapText, "2.50万亿")
        XCTAssertEqual(vm.peText, "28.50")
        XCTAssertEqual(vm.pbText, "12.34")
        XCTAssertEqual(vm.dividendYieldText, "0.55%")
    }

    // MARK: - nil 字段返回「暂无数据」（需求 4.3）

    func testTextHelpersReturnPlaceholderForNilFields() async {
        let repo = MockFundamentalsRepository()
        repo.stub = Fundamentals() // 全部为 nil，financials 为空
        let vm = makeVM(repository: repo)
        await vm.load()

        let missing = "暂无数据"
        XCTAssertEqual(vm.descriptionText, missing)
        XCTAssertEqual(vm.sectorText, missing)
        XCTAssertEqual(vm.marketCapText, missing)
        XCTAssertEqual(vm.peText, missing)
        XCTAssertEqual(vm.pbText, missing)
        XCTAssertEqual(vm.dividendYieldText, missing)
        // 市场名始终可用（来自 Stock.market），不应为占位。
        XCTAssertEqual(vm.marketText, "美股")
    }

    func testTextHelpersReturnPlaceholderForBlankStrings() async {
        let repo = MockFundamentalsRepository()
        repo.stub = Fundamentals(sector: "   ", description: "\n\t ")
        let vm = makeVM(repository: repo)
        await vm.load()

        XCTAssertEqual(vm.sectorText, "暂无数据", "全空白行业应视为缺失")
        XCTAssertEqual(vm.descriptionText, "暂无数据", "全空白简介应视为缺失")
    }

    func testPlaceholderBeforeLoad() {
        // 尚未 load 时 fundamentals 为 nil，所有值应为占位。
        let vm = makeVM(repository: MockFundamentalsRepository())
        XCTAssertEqual(vm.marketCapText, "暂无数据")
        XCTAssertEqual(vm.peText, "暂无数据")
        XCTAssertFalse(vm.hasFinancialTrends)
    }

    // MARK: - 财务趋势数组保序且仅含非 nil 点（需求 4.2）

    func testFinancialTrendsIncludeAllPointsInOrder() async {
        let repo = MockFundamentalsRepository()
        repo.stub = fullFundamentals()
        let vm = makeVM(repository: repo)
        await vm.load()

        XCTAssertTrue(vm.hasFinancialTrends)

        XCTAssertEqual(vm.revenueTrend.map { $0.period }, ["2021", "2022", "2023"])
        XCTAssertEqual(vm.revenueTrend.map { $0.value }, [3_000_000_000, 3_500_000_000, 3_800_000_000])

        XCTAssertEqual(vm.netIncomeTrend.map { $0.value }, [900_000_000, 1_000_000_000, 1_100_000_000])
        XCTAssertEqual(vm.grossMarginTrend.map { $0.value }, [0.41, 0.43, 0.44])
    }

    func testFinancialTrendsFilterNilPointsPreservingOrder() async {
        let repo = MockFundamentalsRepository()
        repo.stub = Fundamentals(
            financials: [
                FinancialPeriod(period: "2021", revenue: 100, netIncome: nil, grossMargin: 0.4),
                FinancialPeriod(period: "2022", revenue: nil, netIncome: 50, grossMargin: nil),
                FinancialPeriod(period: "2023", revenue: 300, netIncome: 70, grossMargin: 0.45)
            ]
        )
        let vm = makeVM(repository: repo)
        await vm.load()

        // 营收：2022 缺失 → 仅 2021, 2023，且保持顺序。
        XCTAssertEqual(vm.revenueTrend.map { $0.period }, ["2021", "2023"])
        XCTAssertEqual(vm.revenueTrend.map { $0.value }, [100, 300])

        // 净利润：2021 缺失 → 仅 2022, 2023。
        XCTAssertEqual(vm.netIncomeTrend.map { $0.period }, ["2022", "2023"])
        XCTAssertEqual(vm.netIncomeTrend.map { $0.value }, [50, 70])

        // 毛利率：2022 缺失 → 仅 2021, 2023。
        XCTAssertEqual(vm.grossMarginTrend.map { $0.period }, ["2021", "2023"])
        XCTAssertEqual(vm.grossMarginTrend.map { $0.value }, [0.4, 0.45])
    }

    func testHasFinancialTrendsFalseWhenAllNil() async {
        let repo = MockFundamentalsRepository()
        repo.stub = Fundamentals(
            financials: [
                FinancialPeriod(period: "2021"),
                FinancialPeriod(period: "2022")
            ]
        )
        let vm = makeVM(repository: repo)
        await vm.load()

        XCTAssertFalse(vm.hasFinancialTrends, "所有财务字段为 nil 时不应有趋势数据")
        XCTAssertTrue(vm.revenueTrend.isEmpty)
        XCTAssertTrue(vm.netIncomeTrend.isEmpty)
        XCTAssertTrue(vm.grossMarginTrend.isEmpty)
    }

    // MARK: - 错误路径（需求 4.3：不报错，转为可读信息 + 空态）

    func testLoadErrorSetsMessageAndClearsFundamentals() async {
        let repo = MockFundamentalsRepository()
        repo.shouldFail = true
        let vm = makeVM(repository: repo)

        await vm.load()

        XCTAssertNil(vm.fundamentals)
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertFalse(vm.isLoading)
        // 错误态下文本辅助仍安全返回占位。
        XCTAssertEqual(vm.peText, "暂无数据")
    }

    func testErrorClearedOnSubsequentSuccess() async {
        let repo = MockFundamentalsRepository()
        repo.shouldFail = true
        let vm = makeVM(repository: repo)
        await vm.load()
        XCTAssertNotNil(vm.errorMessage)

        // 恢复成功。
        repo.shouldFail = false
        repo.stub = fullFundamentals()
        await vm.load()

        XCTAssertNil(vm.errorMessage, "成功取数后应清空错误信息")
        XCTAssertNotNil(vm.fundamentals)
    }
}

#endif
