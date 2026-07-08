//
//  WatchlistViewModelTests.swift
//  iStocksTests
//
//  针对自选列表 ViewModel（任务 9.2）`WatchlistViewModel` 的单元测试。覆盖：
//  - reload / 订阅反映 `WatchlistService` 的条目（需求 1.4）；
//  - refreshQuotes 填充行情，且逐条容错——单条抓取失败仅使该行缺价，其它行照常填充（需求 1.4）；
//  - remove 删除自选（需求 1.5）；
//  - move 重排并持久化（基于同一 store 新建服务仍反映新序，需求 1.6 / 7.2）。
//
//  被测持久化实现为 `InMemoryPersistenceStore`（纯 Swift）；数据源使用可注入
//  桩行情/失败集合的 `MockQuoteRepository`。VM 依赖 Combine（`ObservableObject`），
//  故整文件以 `#if canImport(Combine)` 守护，仅在 Apple 工具链上编译运行。
//
//  _Requirements: 1.3, 1.4, 1.5, 1.6_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

/// 记录调用、可按代码返回桩行情或抛错的 Mock 仓库。
private final class MockQuoteRepository: MarketDataRepositoryProtocol, @unchecked Sendable {

    /// 会导致 `quote(for:)` 抛错的股票代码集合（模拟单条抓取失败）。
    var failingSymbols: Set<String> = []

    func quote(for stock: Stock) async throws -> Quote {
        if failingSymbols.contains(stock.symbol) {
            throw MarketDataError.network("stub failure for \(stock.symbol)")
        }
        return Quote(
            symbol: stock.symbol,
            market: stock.market,
            price: 100,
            change: 1,
            changePercent: 1.5,
            open: 99,
            high: 101,
            low: 98,
            volume: 1000,
            timestamp: Date(timeIntervalSince1970: 0),
            isDelayed: false
        )
    }

    // 未在本任务中使用的接口：返回明确错误即可。
    func search(query: String, market: Market?) async throws -> [Stock] { [] }
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle] { throw MarketDataError.notFound }
    func fundamentals(for stock: Stock) async throws -> Fundamentals { throw MarketDataError.notFound }
}

@MainActor
final class WatchlistViewModelTests: XCTestCase {

    // MARK: - 测试数据

    private func stock(_ symbol: String, _ market: Market = .us) -> Stock {
        Stock(symbol: symbol, name: symbol, market: market)
    }

    private func makeStore() -> InMemoryPersistenceStore {
        // 递增时钟，保证 addedAt 单调、行为确定。
        var t = 0.0
        return InMemoryPersistenceStore(now: {
            t += 1
            return Date(timeIntervalSince1970: t)
        })
    }

    // MARK: - reload / 订阅反映服务条目（需求 1.4）

    func testRowsReflectServiceItems() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))

        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        // 订阅在 init 时即投递当前值，rows 应立即反映条目与顺序。
        XCTAssertEqual(vm.rows.map { $0.symbol }, ["AAPL", "MSFT"])
        XCTAssertEqual(vm.rows.map { $0.market }, [.us, .us])
        // 尚未刷新行情，均无价。
        XCTAssertTrue(vm.rows.allSatisfy { $0.quote == nil })
    }

    func testAddAfterInitReflectsInRows() {
        let service = WatchlistService(store: makeStore())
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())
        XCTAssertTrue(vm.rows.isEmpty)

        service.add(stock("AAPL"))
        XCTAssertEqual(vm.rows.map { $0.symbol }, ["AAPL"])
    }

    // MARK: - refreshQuotes 填充行情并逐条容错（需求 1.4）

    func testRefreshQuotesPopulatesAllRows() async {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        await vm.refreshQuotes()

        XCTAssertEqual(vm.rows.count, 2)
        XCTAssertTrue(vm.rows.allSatisfy { $0.quote != nil })
        XCTAssertEqual(vm.rows.map { $0.price }, [100, 100])
        XCTAssertEqual(vm.rows.map { $0.changePercent }, [1.5, 1.5])
    }

    func testRefreshQuotesToleratesPerItemFailure() async {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        service.add(stock("GOOG"))

        let repo = MockQuoteRepository()
        repo.failingSymbols = ["MSFT"] // 仅 MSFT 抓取失败
        let vm = WatchlistViewModel(watchlistService: service, repository: repo)

        await vm.refreshQuotes()

        let bySymbol = Dictionary(uniqueKeysWithValues: vm.rows.map { ($0.symbol, $0) })
        XCTAssertNotNil(bySymbol["AAPL"]?.quote, "AAPL 应正常填充行情")
        XCTAssertNotNil(bySymbol["GOOG"]?.quote, "GOOG 应正常填充行情")
        XCTAssertNil(bySymbol["MSFT"]?.quote, "失败的 MSFT 应缺价（quote == nil）")
    }

    // MARK: - remove 删除（需求 1.5）

    func testRemoveAtOffsetsDeletesEntry() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        vm.remove(at: IndexSet(integer: 0)) // 删除 AAPL

        XCTAssertEqual(vm.rows.map { $0.symbol }, ["MSFT"])
        XCTAssertEqual(service.items.map { $0.symbol }, ["MSFT"])
    }

    func testRemoveEntryDeletes() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        let entry = service.add(stock("MSFT"))!
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        vm.remove(entry: entry)

        XCTAssertEqual(vm.rows.map { $0.symbol }, ["AAPL"])
    }

    // MARK: - move 重排并持久化（需求 1.6 / 7.2）

    func testMoveReordersRows() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        service.add(stock("GOOG"))
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        // 把首项 AAPL 移到末尾：[MSFT, GOOG, AAPL]。
        vm.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        XCTAssertEqual(vm.rows.map { $0.symbol }, ["MSFT", "GOOG", "AAPL"])
    }

    func testMovePersistsOrderAcrossReload() {
        let store = makeStore()
        let service = WatchlistService(store: store)
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        service.add(stock("GOOG"))
        let vm = WatchlistViewModel(watchlistService: service, repository: MockQuoteRepository())

        vm.move(fromOffsets: IndexSet(integer: 0), toOffset: 3) // [MSFT, GOOG, AAPL]

        // 基于同一 store 新建服务（模拟重启），顺序应被持久化保留。
        let reloadedService = WatchlistService(store: store)
        XCTAssertEqual(reloadedService.items.map { $0.symbol }, ["MSFT", "GOOG", "AAPL"])
    }
}

#endif
