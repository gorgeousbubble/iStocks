//
//  CacheStoreTests.swift
//  iStocksTests
//
//  验证 CacheStore（两级缓存）的核心行为：
//  - 写入后读取命中内存；
//  - 过期语义：新鲜（fresh）与含过期（stale）两种取值；
//  - 磁盘往返：用指向同一临时目录的两个实例，证明磁盘持久化生效；
//  - clear() 同时清空内存与磁盘。
//
//  磁盘测试使用临时目录（temporaryDirectory + UUID），并在结束时清理。
//

import XCTest
@testable import Models
@testable import Data

final class CacheStoreTests: XCTestCase {

    // MARK: 临时目录管理

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    // MARK: 测试数据

    private let stock = Stock(symbol: "AAPL", name: "Apple", market: .us)

    private func makeQuote(price: Double = 100, delayed: Bool = false) -> Quote {
        Quote(symbol: "AAPL", market: .us, price: price, change: 1, changePercent: 1,
              open: 99, high: 101, low: 98, volume: 1000,
              timestamp: Date(timeIntervalSince1970: 0), isDelayed: delayed)
    }

    private func makeCandles() -> [Candle] {
        [Candle(date: Date(timeIntervalSince1970: 0), open: 1, high: 2, low: 0.5, close: 1.5, volume: 10),
         Candle(date: Date(timeIntervalSince1970: 86_400), open: 1.5, high: 3, low: 1, close: 2.5, volume: 20)]
    }

    private func makeFundamentals() -> Fundamentals {
        Fundamentals(marketCap: 3_000, peRatio: 28, pbRatio: 45, dividendYield: 0.005,
                     sector: "Technology", description: "Apple Inc.",
                     financials: [FinancialPeriod(period: "2023", revenue: 383_000, netIncome: 97_000, grossMargin: 0.44)])
    }

    // MARK: - 写后读（内存命中）

    func testSetThenGetQuoteReturnsFreshValue() async {
        let cache = CacheStore(directory: tempDir)
        await cache.setQuote(makeQuote(price: 123), for: stock)

        let cached = await cache.quote(for: stock)
        XCTAssertNotNil(cached)
        XCTAssertEqual(cached?.value.price, 123)
        XCTAssertEqual(cached?.isExpired, false)

        let fresh = await cache.freshQuote(for: stock)
        XCTAssertEqual(fresh?.price, 123)
    }

    func testSetThenGetCandlesAndFundamentals() async {
        let cache = CacheStore(directory: tempDir)
        await cache.setCandles(makeCandles(), for: stock, period: .daily)
        await cache.setFundamentals(makeFundamentals(), for: stock)

        let candles = await cache.candles(for: stock, period: .daily)
        XCTAssertEqual(candles?.value.count, 2)
        XCTAssertEqual(candles?.isExpired, false)

        let fundamentals = await cache.fundamentals(for: stock)
        XCTAssertEqual(fundamentals?.value.marketCap, 3_000)
        XCTAssertEqual(fundamentals?.value.sector, "Technology")
    }

    func testMissReturnsNil() async {
        let cache = CacheStore(directory: tempDir)
        let quote = await cache.quote(for: stock)
        XCTAssertNil(quote)
        XCTAssertNil(await cache.freshQuote(for: stock))
    }

    // MARK: - K 线按周期区分键

    func testCandlesAreKeyedByPeriod() async {
        let cache = CacheStore(directory: tempDir)
        await cache.setCandles(makeCandles(), for: stock, period: .daily)

        // 未写入的 weekly 周期应为未命中。
        let weekly = await cache.candles(for: stock, period: .weekly)
        XCTAssertNil(weekly)

        let daily = await cache.candles(for: stock, period: .daily)
        XCTAssertEqual(daily?.value.count, 2)
    }

    // MARK: - 过期语义：新鲜 vs 含过期回退

    func testExpiredValueIsStillRetrievableButMarkedExpired() async {
        // 用可控时钟：TTL=60s，写入时刻 t=0，读取时刻 t=120（已过期）。
        let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
        let cache = CacheStore(
            directory: tempDir,
            ttl: CacheTTL(quote: 60),
            now: { clock.current }
        )

        await cache.setQuote(makeQuote(price: 50), for: stock)

        // 时间推进到超过 TTL。
        clock.current = Date(timeIntervalSince1970: 120)

        // 「含过期」取值：仍能拿到最近缓存，但被标记为已过期（供仓库回退用）。
        let stale = await cache.quote(for: stock)
        XCTAssertNotNil(stale)
        XCTAssertEqual(stale?.value.price, 50)
        XCTAssertEqual(stale?.isExpired, true)

        // 「仅新鲜」取值：过期后返回 nil。
        let fresh = await cache.freshQuote(for: stock)
        XCTAssertNil(fresh)
    }

    func testValueWithinTTLIsFresh() async {
        let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
        let cache = CacheStore(
            directory: tempDir,
            ttl: CacheTTL(quote: 60),
            now: { clock.current }
        )
        await cache.setQuote(makeQuote(price: 77), for: stock)

        clock.current = Date(timeIntervalSince1970: 30) // 仍在 TTL 内
        let cached = await cache.quote(for: stock)
        XCTAssertEqual(cached?.isExpired, false)
        XCTAssertEqual(await cache.freshQuote(for: stock)?.price, 77)
    }

    // MARK: - 磁盘往返（不同实例，同一目录）

    func testDiskPersistenceAcrossInstances() async {
        // 实例 A 写入，随后用指向同一目录的实例 B 读取，证明磁盘持久化生效。
        let a = CacheStore(directory: tempDir)
        await a.setQuote(makeQuote(price: 999), for: stock)
        await a.setCandles(makeCandles(), for: stock, period: .monthly)
        await a.setFundamentals(makeFundamentals(), for: stock)

        let b = CacheStore(directory: tempDir)
        let quote = await b.quote(for: stock)
        XCTAssertEqual(quote?.value.price, 999, "新实例应能从磁盘恢复行情")

        let candles = await b.candles(for: stock, period: .monthly)
        XCTAssertEqual(candles?.value.count, 2, "新实例应能从磁盘恢复 K 线")

        let fundamentals = await b.fundamentals(for: stock)
        XCTAssertEqual(fundamentals?.value.peRatio, 28, "新实例应能从磁盘恢复基本面")
    }

    // MARK: - clear()

    func testClearRemovesMemoryAndDisk() async {
        let a = CacheStore(directory: tempDir)
        await a.setQuote(makeQuote(price: 5), for: stock)
        await a.setCandles(makeCandles(), for: stock, period: .daily)

        await a.clear()

        // 内存被清空。
        XCTAssertNil(await a.quote(for: stock))
        XCTAssertNil(await a.candles(for: stock, period: .daily))

        // 磁盘也被清空：新实例读不到任何数据。
        let b = CacheStore(directory: tempDir)
        XCTAssertNil(await b.quote(for: stock))
    }

    // MARK: - 磁盘读写错误优雅降级

    func testUnreadableDirectoryIsTreatedAsMiss() async {
        // 指向一个不存在且无法创建的路径不现实做跨平台断言，
        // 这里验证：即使目录被外部清掉，读取只是未命中而不崩溃。
        let cache = CacheStore(directory: tempDir)
        await cache.setQuote(makeQuote(price: 1), for: stock)

        // 外部删除整个目录。
        try? FileManager.default.removeItem(at: tempDir)

        // 内存仍在，读取命中内存不受影响。
        let cached = await cache.quote(for: stock)
        XCTAssertEqual(cached?.value.price, 1)

        // 新实例（无内存）读取磁盘：目录不存在 -> 未命中而非崩溃。
        let fresh = CacheStore(directory: tempDir)
        XCTAssertNil(await fresh.quote(for: stock))
    }
}

// MARK: - 测试辅助：可变时钟

/// 供测试控制「当前时间」的线程安全可变时钟。
private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _current: Date

    init(start: Date) { self._current = start }

    var current: Date {
        get { lock.lock(); defer { lock.unlock() }; return _current }
        set { lock.lock(); _current = newValue; lock.unlock() }
    }
}
