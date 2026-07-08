//
//  WatchlistServiceTests.swift
//  iStocksTests
//
//  针对领域服务 `WatchlistService`（任务 8.1）的单元测试。被测持久化实现为
//  `InMemoryPersistenceStore`（纯 Swift，可在任意工具链运行）。覆盖：
//  - add：追加并发布到 items；
//  - 幂等：重复添加同一标的不产生重复；
//  - remove：更新已发布列表（按条目 / 按 id）；
//  - reorder / move：持久化新顺序并按新序重新发布；
//  - reload：从存储刷新 items；
//  - 「重启」持久化：基于同一 store 新建服务能恢复列表与排序（需求 7.2）。
//
//  _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 7.1, 7.2_
//

import XCTest
@testable import Models
@testable import Data
@testable import Domain

final class WatchlistServiceTests: XCTestCase {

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

    // MARK: - add：追加并发布

    func testInitReloadsEmpty() {
        let service = WatchlistService(store: makeStore())
        XCTAssertTrue(service.items.isEmpty)
    }

    func testAddAppendsAndPublishes() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))

        XCTAssertEqual(service.items.map { $0.symbol }, ["AAPL", "MSFT"])
        XCTAssertEqual(service.items.map { $0.sortOrder }, [0, 1])
    }

    func testAddReturnsEntry() {
        let service = WatchlistService(store: makeStore())
        let entry = service.add(stock("AAPL"))
        XCTAssertEqual(entry?.symbol, "AAPL")
        XCTAssertEqual(entry?.id, Stock.makeID(market: .us, symbol: "AAPL"))
    }

    // MARK: - 幂等

    func testDuplicateAddIsIdempotent() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("AAPL"))

        XCTAssertEqual(service.items.count, 1)
        XCTAssertEqual(service.items.first?.symbol, "AAPL")
    }

    // MARK: - remove：更新发布列表

    func testRemoveByEntryUpdatesPublishedList() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        let msft = service.add(stock("MSFT"))!
        service.remove(msft)

        XCTAssertEqual(service.items.map { $0.symbol }, ["AAPL"])
    }

    func testRemoveByIDUpdatesPublishedList() {
        let service = WatchlistService(store: makeStore())
        service.add(stock("AAPL"))
        service.add(stock("MSFT"))
        service.remove(id: Stock.makeID(market: .us, symbol: "AAPL"))

        XCTAssertEqual(service.items.map { $0.symbol }, ["MSFT"])
    }

    // MARK: - reorder / move：持久化并按新序发布

    func testReorderPersistsAndRepublishesInNewOrder() {
        let service = WatchlistService(store: makeStore())
        for s in ["AAPL", "MSFT", "GOOG", "AMZN"] { service.add(stock(s)) }

        let reversed = Array(service.items.map { $0.id }.reversed())
        service.reorder(to: reversed)

        XCTAssertEqual(service.items.map { $0.id }, reversed)
        XCTAssertEqual(service.items.map { $0.sortOrder }, [0, 1, 2, 3])
    }

    func testMoveReordersUsingOffsets() {
        let service = WatchlistService(store: makeStore())
        for s in ["A", "B", "C"] { service.add(stock(s)) }

        // 把首项 A 移到末尾。
        service.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        XCTAssertEqual(service.items.map { $0.symbol }, ["B", "C", "A"])
    }

    // MARK: - reload：从存储刷新

    func testReloadReflectsStore() throws {
        let store = makeStore()
        let service = WatchlistService(store: store)
        // 直接写入存储（绕过服务），再 reload。
        try store.addToWatchlist(stock("AAPL"))
        try store.addToWatchlist(stock("MSFT"))
        XCTAssertTrue(service.items.isEmpty, "reload 前 items 尚未反映直接写入")

        service.reload()
        XCTAssertEqual(service.items.map { $0.symbol }, ["AAPL", "MSFT"])
    }

    // MARK: - 「重启」持久化（需求 7.2）

    func testFreshServiceOverSameStoreRestoresList() {
        let store = makeStore()
        let first = WatchlistService(store: store)
        for s in ["AAPL", "MSFT", "GOOG"] { first.add(stock(s)) }
        // 重排后模拟「重启」。
        let reversed = Array(first.items.map { $0.id }.reversed())
        first.reorder(to: reversed)

        // 用同一 store 新建服务：应恢复列表与排序。
        let restored = WatchlistService(store: store)
        XCTAssertEqual(restored.items.map { $0.symbol }, ["GOOG", "MSFT", "AAPL"])
        XCTAssertEqual(restored.items.map { $0.sortOrder }, [0, 1, 2])
    }
}
