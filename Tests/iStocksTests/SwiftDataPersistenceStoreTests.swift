//
//  SwiftDataPersistenceStoreTests.swift
//  iStocksTests
//
//  针对 SwiftData 实现（`SwiftDataPersistenceStore`）的冒烟测试。整文件以
//  `#if canImport(SwiftData)` 守护，并要求 iOS 17 / macOS 14+，因此仅在支持
//  SwiftData 的 Apple 工具链上编译运行；在 Windows / 旧工具链上被跳过（编译单元为空）。
//
//  使用内存 ModelContainer（isStoredInMemoryOnly: true），验证 SwiftData 实现与
//  内存实现语义一致：自选增删/重排、提醒 CRUD、设置存取。
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

#if canImport(SwiftData)

import XCTest
import SwiftData
@testable import Models
@testable import Data

@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
final class SwiftDataPersistenceStoreTests: XCTestCase {

    private func makeStore() throws -> SwiftDataPersistenceStore {
        let container = try PersistenceContainerFactory.makeContainer(inMemory: true)
        return SwiftDataPersistenceStore(container: container)
    }

    private func stock(_ symbol: String, _ market: Market = .us) -> Stock {
        Stock(symbol: symbol, name: symbol, market: market)
    }

    func testWatchlistAddRemoveAndOrder() throws {
        let store = try makeStore()
        try store.addToWatchlist(stock("AAPL"))
        try store.addToWatchlist(stock("MSFT"))
        try store.addToWatchlist(stock("AAPL")) // 幂等

        XCTAssertEqual(try store.watchlist().map { $0.symbol }, ["AAPL", "MSFT"])

        try store.removeFromWatchlist(id: Stock.makeID(market: .us, symbol: "AAPL"))
        XCTAssertEqual(try store.watchlist().map { $0.symbol }, ["MSFT"])
    }

    func testReorderPersistsAcrossReload() throws {
        let container = try PersistenceContainerFactory.makeContainer(inMemory: true)
        let store = SwiftDataPersistenceStore(container: container)
        for s in ["A", "B", "C"] { try store.addToWatchlist(stock(s)) }

        let ids = try store.watchlist().map { $0.id }
        let reversed = Array(ids.reversed())
        try store.reorderWatchlist(orderedIDs: reversed)

        // 用同一 container 的新 store 重新加载，验证顺序已持久化。
        let reopened = SwiftDataPersistenceStore(container: container)
        XCTAssertEqual(try reopened.watchlist().map { $0.id }, reversed)
    }

    func testAlertCRUD() throws {
        let store = try makeStore()
        let alert = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 200)
        try store.upsertAlert(alert)

        var updated = alert
        updated.threshold = 250
        try store.upsertAlert(updated)

        XCTAssertEqual(try store.alerts().count, 1)
        XCTAssertEqual(try store.alerts().first?.threshold, 250)

        try store.removeAlert(id: alert.id)
        XCTAssertTrue(try store.alerts().isEmpty)
    }

    func testSettingsSaveLoad() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.loadSettings(), .default)

        let settings = AppSettings(refreshInterval: 30, colorScheme: .greenUpRedDown, defaultMarket: .hk)
        try store.saveSettings(settings)
        XCTAssertEqual(try store.loadSettings(), settings)
    }
}

#endif
