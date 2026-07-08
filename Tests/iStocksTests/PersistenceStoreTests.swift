//
//  PersistenceStoreTests.swift
//  iStocksTests
//
//  针对本地持久化（任务 7）的单元测试，被测实现为 `InMemoryPersistenceStore`
//  （纯 Swift，可在任意工具链运行）。覆盖：
//  - 自选增删改查：添加、幂等、末尾排序、删除、按 sortOrder 读取；
//  - 自选重排：reorderWatchlist 依据传入顺序重写 sortOrder，含部分列表容错；
//  - 提醒 CRUD（需求 6.1）：upsert 新增/更新、删除、稳定排序；
//  - 设置存取（需求 8.2）：默认值、保存后读取一致。
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

import XCTest
@testable import Models
@testable import Data

final class PersistenceStoreTests: XCTestCase {

    // MARK: - 测试数据

    private func stock(_ symbol: String, _ market: Market = .us) -> Stock {
        Stock(symbol: symbol, name: symbol, market: market)
    }

    private func makeStore() -> InMemoryPersistenceStore {
        // 递增时钟，保证 addedAt 单调，便于验证「末尾排序」等确定性行为。
        var t = 0.0
        return InMemoryPersistenceStore(now: {
            t += 1
            return Date(timeIntervalSince1970: t)
        })
    }

    // MARK: - 自选：添加与读取

    func testAddToWatchlistAppendsInOrder() throws {
        let store = makeStore()
        try store.addToWatchlist(stock("AAPL"))
        try store.addToWatchlist(stock("MSFT"))
        try store.addToWatchlist(stock("GOOG"))

        let list = try store.watchlist()
        XCTAssertEqual(list.map { $0.symbol }, ["AAPL", "MSFT", "GOOG"])
        XCTAssertEqual(list.map { $0.sortOrder }, [0, 1, 2])
    }

    func testAddIsIdempotentBySameStock() throws {
        let store = makeStore()
        let first = try store.addToWatchlist(stock("AAPL"))
        let again = try store.addToWatchlist(stock("AAPL"))

        XCTAssertEqual(first, again, "重复添加同一股票应返回既有条目")
        XCTAssertEqual(try store.watchlist().count, 1, "不应产生重复条目")
    }

    func testSameSymbolDifferentMarketsAreDistinct() throws {
        let store = makeStore()
        try store.addToWatchlist(stock("700", .hk))
        try store.addToWatchlist(stock("700", .cn))

        XCTAssertEqual(try store.watchlist().count, 2, "同代码不同市场应视为不同标的")
    }

    // MARK: - 自选：删除

    func testRemoveFromWatchlist() throws {
        let store = makeStore()
        try store.addToWatchlist(stock("AAPL"))
        try store.addToWatchlist(stock("MSFT"))

        let aaplID = Stock.makeID(market: .us, symbol: "AAPL")
        try store.removeFromWatchlist(id: aaplID)

        XCTAssertEqual(try store.watchlist().map { $0.symbol }, ["MSFT"])
    }

    func testRemoveNonexistentIsNoOp() throws {
        let store = makeStore()
        try store.addToWatchlist(stock("AAPL"))
        try store.removeFromWatchlist(id: "does:not-exist")
        XCTAssertEqual(try store.watchlist().count, 1)
    }

    // MARK: - 自选：重排

    func testReorderWatchlistPersistsNewOrder() throws {
        let store = makeStore()
        for s in ["AAPL", "MSFT", "GOOG", "AMZN"] { try store.addToWatchlist(stock(s)) }

        let ids = try store.watchlist().map { $0.id }
        // 反转顺序。
        let reversed = Array(ids.reversed())
        try store.reorderWatchlist(orderedIDs: reversed)

        let reloaded = try store.watchlist().map { $0.id }
        XCTAssertEqual(reloaded, reversed)
        // sortOrder 应为连续 0..<n。
        XCTAssertEqual(try store.watchlist().map { $0.sortOrder }, [0, 1, 2, 3])
    }

    func testReorderWithPartialListAppendsMissingAtEnd() throws {
        let store = makeStore()
        for s in ["A", "B", "C"] { try store.addToWatchlist(stock(s)) }
        let idA = Stock.makeID(market: .us, symbol: "A")
        let idC = Stock.makeID(market: .us, symbol: "C")

        // 只指定 C、A 的顺序，B 未列出：B 应按原相对顺序追加到末尾。
        try store.reorderWatchlist(orderedIDs: [idC, idA])

        XCTAssertEqual(try store.watchlist().map { $0.symbol }, ["C", "A", "B"])
    }

    func testReorderIgnoresUnknownIDs() throws {
        let store = makeStore()
        for s in ["A", "B"] { try store.addToWatchlist(stock(s)) }
        let idB = Stock.makeID(market: .us, symbol: "B")

        try store.reorderWatchlist(orderedIDs: ["ghost", idB])
        XCTAssertEqual(try store.watchlist().map { $0.symbol }, ["B", "A"])
    }

    // MARK: - 提醒 CRUD（需求 6.1）

    func testUpsertInsertsAndUpdatesAlert() throws {
        let store = makeStore()
        let id = UUID()
        let alert = PriceAlert(id: id, symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 200)
        try store.upsertAlert(alert)

        XCTAssertEqual(try store.alerts().count, 1)
        XCTAssertEqual(try store.alerts().first?.threshold, 200)

        // 用相同 id upsert 更新阈值与条件。
        var updated = alert
        updated.threshold = 250
        updated.condition = .priceBelow
        updated.isEnabled = false
        try store.upsertAlert(updated)

        let all = try store.alerts()
        XCTAssertEqual(all.count, 1, "相同 id 应更新而非新增")
        XCTAssertEqual(all.first?.threshold, 250)
        XCTAssertEqual(all.first?.condition, .priceBelow)
        XCTAssertEqual(all.first?.isEnabled, false)
    }

    func testRemoveAlert() throws {
        let store = makeStore()
        let a = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 100)
        let b = PriceAlert(symbol: "MSFT", market: .us, condition: .priceBelow, threshold: 300)
        try store.upsertAlert(a)
        try store.upsertAlert(b)

        try store.removeAlert(id: a.id)
        let remaining = try store.alerts()
        XCTAssertEqual(remaining.map { $0.symbol }, ["MSFT"])
    }

    func testAlertsAreStablySorted() throws {
        let store = makeStore()
        try store.upsertAlert(PriceAlert(symbol: "MSFT", market: .us, condition: .priceAbove, threshold: 1))
        try store.upsertAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 1))
        try store.upsertAlert(PriceAlert(symbol: "GOOG", market: .us, condition: .priceAbove, threshold: 1))

        XCTAssertEqual(try store.alerts().map { $0.symbol }, ["AAPL", "GOOG", "MSFT"])
    }

    // MARK: - 设置存取（需求 8.2）

    func testLoadSettingsReturnsDefaultWhenNeverSaved() throws {
        let store = makeStore()
        XCTAssertEqual(try store.loadSettings(), .default)
    }

    func testSaveThenLoadSettings() throws {
        let store = makeStore()
        let settings = AppSettings(refreshInterval: 30, colorScheme: .greenUpRedDown, defaultMarket: .hk)
        try store.saveSettings(settings)

        XCTAssertEqual(try store.loadSettings(), settings)
    }

    func testSaveSettingsOverwrites() throws {
        let store = makeStore()
        try store.saveSettings(AppSettings(refreshInterval: 10))
        try store.saveSettings(AppSettings(refreshInterval: 60, colorScheme: .greenUpRedDown, defaultMarket: .cn))

        let loaded = try store.loadSettings()
        XCTAssertEqual(loaded.refreshInterval, 60)
        XCTAssertEqual(loaded.colorScheme, .greenUpRedDown)
        XCTAssertEqual(loaded.defaultMarket, .cn)
    }
}
