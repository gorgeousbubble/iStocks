//
//  SearchViewModelTests.swift
//  iStocksTests
//
//  针对搜索 ViewModel（任务 9.1）`SearchViewModel` 的单元测试。覆盖：
//  - 搜索填充结果（需求 1.1）；
//  - 空查询清空结果、不打仓库；
//  - 市场筛选被透传给仓库（需求 1.2）；
//  - 错误路径设置 errorMessage 并清空结果；
//  - add() 将股票加入自选（经 WatchlistService → InMemoryPersistenceStore）。
//
//  被测持久化实现为 `InMemoryPersistenceStore`（纯 Swift）；数据源使用记录调用的
//  `MockSearchRepository`。VM 依赖 Combine（`ObservableObject`），故整文件以
//  `#if canImport(Combine)` 守护，仅在 Apple 工具链上编译运行。
//
//  _Requirements: 1.1, 1.2_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 记录调用参数、可注入桩结果或错误的 Mock 仓库。
private final class MockSearchRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    var stubResults: [Stock] = []
    var stubError: Error?

    private(set) var searchCallCount = 0
    private(set) var receivedQuery: String?
    private(set) var receivedMarket: Market?
    private(set) var didReceiveMarketArgument = false

    func search(query: String, market: Market?) async throws -> [Stock] {
        searchCallCount += 1
        receivedQuery = query
        receivedMarket = market
        didReceiveMarketArgument = true
        if let stubError { throw stubError }
        return stubResults
    }

    // 未在本任务中使用的接口：返回明确错误即可。
    func quote(for stock: Stock) async throws -> Quote { throw MarketDataError.notFound }
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] { throw MarketDataError.notFound }
    func fundamentals(for stock: Stock) async throws -> Fundamentals { throw MarketDataError.notFound }
}

@MainActor
final class SearchViewModelTests: XCTestCase {

    private func makeWatchlist() -> WatchlistService {
        WatchlistService(store: InMemoryPersistenceStore())
    }

    private func stock(_ symbol: String, _ name: String, _ market: Market = .us) -> Stock {
        Stock(symbol: symbol, name: name, market: market)
    }

    // MARK: - 搜索填充结果（需求 1.1）

    func testSearchPopulatesResults() async {
        let repo = MockSearchRepository()
        repo.stubResults = [stock("AAPL", "Apple"), stock("MSFT", "Microsoft")]
        let vm = SearchViewModel(repository: repo, watchlistService: makeWatchlist())

        vm.query = "app"
        await vm.search()

        XCTAssertEqual(vm.results.map { $0.symbol }, ["AAPL", "MSFT"])
        XCTAssertFalse(vm.isLoading)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(repo.receivedQuery, "app")
    }

    // MARK: - 空查询清空结果、不打仓库

    func testEmptyQueryClearsResultsWithoutCallingRepository() async {
        let repo = MockSearchRepository()
        repo.stubResults = [stock("AAPL", "Apple")]
        let vm = SearchViewModel(repository: repo, watchlistService: makeWatchlist())

        // 先做一次成功搜索填充结果。
        vm.query = "app"
        await vm.search()
        XCTAssertFalse(vm.results.isEmpty)

        // 再把查询清空（含仅空白），应清空结果且不再调用仓库。
        let callsBefore = repo.searchCallCount
        vm.query = "   "
        await vm.search()

        XCTAssertTrue(vm.results.isEmpty)
        XCTAssertNil(vm.errorMessage)
        XCTAssertFalse(vm.isLoading)
        XCTAssertEqual(repo.searchCallCount, callsBefore, "空查询不应调用仓库")
    }

    // MARK: - 市场筛选透传（需求 1.2）

    func testSelectedMarketIsPassedToRepository() async {
        let repo = MockSearchRepository()
        let vm = SearchViewModel(repository: repo, watchlistService: makeWatchlist())

        vm.query = "700"
        vm.selectedMarket = .hk
        await vm.search()

        XCTAssertEqual(repo.receivedMarket, .hk)
    }

    func testNilMarketMeansAllIsPassedToRepository() async {
        let repo = MockSearchRepository()
        let vm = SearchViewModel(repository: repo, watchlistService: makeWatchlist())

        vm.query = "600519"
        vm.selectedMarket = nil // 全部
        await vm.search()

        XCTAssertTrue(repo.didReceiveMarketArgument)
        XCTAssertNil(repo.receivedMarket, "全部筛选应以 nil 透传给仓库")
    }

    // MARK: - 错误路径

    func testErrorPathSetsErrorMessageAndClearsResults() async {
        let repo = MockSearchRepository()
        repo.stubResults = [stock("AAPL", "Apple")]
        let vm = SearchViewModel(repository: repo, watchlistService: makeWatchlist())

        // 先成功一次以有结果。
        vm.query = "app"
        await vm.search()
        XCTAssertFalse(vm.results.isEmpty)

        // 让仓库抛错，重新搜索。
        repo.stubError = MarketDataError.network("timeout")
        await vm.search()

        XCTAssertTrue(vm.results.isEmpty)
        XCTAssertFalse(vm.isLoading)
        XCTAssertEqual(vm.errorMessage, MarketDataError.network("timeout").message)
    }

    // MARK: - add() 加入自选

    func testAddAddsToWatchlist() async {
        let repo = MockSearchRepository()
        let watchlist = makeWatchlist()
        let vm = SearchViewModel(repository: repo, watchlistService: watchlist)

        let apple = stock("AAPL", "Apple")
        let entry = vm.add(apple)

        XCTAssertEqual(entry?.symbol, "AAPL")
        XCTAssertEqual(watchlist.items.map { $0.id }, [Stock.makeID(market: .us, symbol: "AAPL")])
    }
}

#endif
