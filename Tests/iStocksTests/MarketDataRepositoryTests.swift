//
//  MarketDataRepositoryTests.swift
//  iStocksTests
//
//  验证 MarketDataRepository 对 Router + Cache 的协调，重点覆盖失败回退：
//  - 成功路径：远程成功时写入缓存并返回新鲜数据（isDelayed 保持原值）。
//  - 失败无缓存：远程失败且无缓存时，重新抛出原始错误。
//  - 失败有缓存：远程失败但缓存存在时，返回缓存并标记 isDelayed=true。
//  - Property 6（缓存回退，属性测试）：对任意 Quote，先成功（写缓存）后失败，
//    返回的 Quote 必然 isDelayed=true 且除 isDelayed 外各字段等于最近缓存。
//
//  使用可切换失败的 Mock Provider + 指向临时目录的真实 CacheStore，不发起网络请求。
//

import XCTest
@testable import Models
@testable import Data

// MARK: - 可切换失败的 Mock Provider

/// 测试用数据源：可通过 `setShouldFail` 在运行期切换成功/失败，
/// 并可注入固定的返回 Quote，用于属性测试中「先成功后失败」的场景。
private final class ToggleableMockProvider: MarketDataProvider, @unchecked Sendable {
    let supportedMarket: Market

    private let lock = NSLock()
    private var _shouldFail: Bool
    private var _quote: Quote?
    private var _candles: [Candle]?
    private var _fundamentals: Fundamentals?

    init(
        market: Market,
        shouldFail: Bool = false,
        quote: Quote? = nil,
        candles: [Candle]? = nil,
        fundamentals: Fundamentals? = nil
    ) {
        self.supportedMarket = market
        self._shouldFail = shouldFail
        self._quote = quote
        self._candles = candles
        self._fundamentals = fundamentals
    }

    func setShouldFail(_ value: Bool) {
        lock.lock(); _shouldFail = value; lock.unlock()
    }

    func setQuote(_ quote: Quote) {
        lock.lock(); _quote = quote; lock.unlock()
    }

    private var shouldFail: Bool {
        lock.lock(); defer { lock.unlock() }; return _shouldFail
    }

    private func failIfNeeded() throws {
        if shouldFail { throw MarketDataError.network("mock failure") }
    }

    func search(query: String) async throws -> [Stock] {
        try failIfNeeded()
        return [Stock(symbol: query, name: query, market: supportedMarket)]
    }

    func fetchQuote(symbol: String) async throws -> Quote {
        try failIfNeeded()
        lock.lock(); let injected = _quote; lock.unlock()
        if let injected { return injected }
        return Quote(symbol: symbol, market: supportedMarket, price: 100, change: 1,
                     changePercent: 1, open: 99, high: 101, low: 98, volume: 1000,
                     timestamp: Date(timeIntervalSince1970: 0), isDelayed: false)
    }

    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] {
        try failIfNeeded()
        lock.lock(); let injected = _candles; lock.unlock()
        if let injected { return injected }
        return [Candle(date: Date(timeIntervalSince1970: 0), open: 1, high: 2,
                       low: 0.5, close: 1.5, volume: 10)]
    }

    func fetchFundamentals(symbol: String) async throws -> Fundamentals {
        try failIfNeeded()
        lock.lock(); let injected = _fundamentals; lock.unlock()
        if let injected { return injected }
        return Fundamentals(marketCap: 42, sector: supportedMarket.displayName)
    }
}

// MARK: - Tests

final class MarketDataRepositoryTests: XCTestCase {

    private var tempDir: URL!
    private let stock = Stock(symbol: "AAPL", name: "Apple", market: .us)

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarketDataRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    private func makeRepository(provider: ToggleableMockProvider) -> (MarketDataRepository, CacheStore) {
        let router = ProviderRouter(providers: [provider])
        let cache = CacheStore(directory: tempDir)
        return (MarketDataRepository(router: router, cache: cache), cache)
    }

    // MARK: - 成功路径：写缓存并返回新鲜数据

    func testQuoteSuccessCachesAndReturnsFresh() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, cache) = makeRepository(provider: provider)

        let quote = try await repo.quote(for: stock)
        XCTAssertEqual(quote.isDelayed, false, "远程成功时应返回新鲜数据")
        XCTAssertEqual(quote.price, 100)

        // 已写入缓存。
        let cached = await cache.quote(for: stock)
        XCTAssertEqual(cached?.value.price, 100)
    }

    func testCandlesSuccessCachesAndReturnsFresh() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, cache) = makeRepository(provider: provider)

        let candles = try await repo.candles(for: stock, period: .daily)
        XCTAssertEqual(candles.count, 1)

        let cached = await cache.candles(for: stock, period: .daily)
        XCTAssertEqual(cached?.value.count, 1)
    }

    func testFundamentalsSuccessCachesAndReturnsFresh() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, cache) = makeRepository(provider: provider)

        let fundamentals = try await repo.fundamentals(for: stock)
        XCTAssertEqual(fundamentals.marketCap, 42)

        let cached = await cache.fundamentals(for: stock)
        XCTAssertEqual(cached?.value.marketCap, 42)
    }

    // MARK: - 失败且无缓存：重新抛出原始错误

    func testQuoteFailureWithNoCacheRethrows() async {
        let provider = ToggleableMockProvider(market: .us, shouldFail: true)
        let (repo, _) = makeRepository(provider: provider)

        do {
            _ = try await repo.quote(for: stock)
            XCTFail("远程失败且无缓存时应抛出错误")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .network("mock failure"))
        }
    }

    func testCandlesFailureWithNoCacheRethrows() async {
        let provider = ToggleableMockProvider(market: .us, shouldFail: true)
        let (repo, _) = makeRepository(provider: provider)

        do {
            _ = try await repo.candles(for: stock, period: .daily)
            XCTFail("远程失败且无缓存时应抛出错误")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .network("mock failure"))
        }
    }

    func testFundamentalsFailureWithNoCacheRethrows() async {
        let provider = ToggleableMockProvider(market: .us, shouldFail: true)
        let (repo, _) = makeRepository(provider: provider)

        do {
            _ = try await repo.fundamentals(for: stock)
            XCTFail("远程失败且无缓存时应抛出错误")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .network("mock failure"))
        }
    }

    // MARK: - 失败且有缓存：返回缓存并标记 isDelayed=true

    func testQuoteFailureWithCacheReturnsDelayed() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, _) = makeRepository(provider: provider)

        // 首次成功：写入缓存。
        let fresh = try await repo.quote(for: stock)
        XCTAssertFalse(fresh.isDelayed)

        // 切换为失败：应回退缓存并标记延迟。
        provider.setShouldFail(true)
        let delayed = try await repo.quote(for: stock)
        XCTAssertTrue(delayed.isDelayed, "回退行情必须标记 isDelayed=true")
        XCTAssertEqual(delayed.price, fresh.price)
        XCTAssertEqual(delayed.symbol, fresh.symbol)
    }

    func testCandlesFailureWithCacheReturnsCached() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, _) = makeRepository(provider: provider)

        let fresh = try await repo.candles(for: stock, period: .daily)
        provider.setShouldFail(true)
        let cached = try await repo.candles(for: stock, period: .daily)
        XCTAssertEqual(cached, fresh, "回退应返回最近缓存的 K 线")
    }

    func testFundamentalsFailureWithCacheReturnsCached() async throws {
        let provider = ToggleableMockProvider(market: .us)
        let (repo, _) = makeRepository(provider: provider)

        let fresh = try await repo.fundamentals(for: stock)
        provider.setShouldFail(true)
        let cached = try await repo.fundamentals(for: stock)
        XCTAssertEqual(cached, fresh, "回退应返回最近缓存的基本面")
    }

    // MARK: - Property 6：缓存回退
    //
    // 对任意 Quote：先成功（写缓存）后失败，返回的 Quote 必然 isDelayed=true，
    // 且除 isDelayed 外各字段等于最近一次缓存。
    // Validates: Requirements 2.4, 7.3

    func testProperty6_FailureFallbackReturnsMostRecentCacheMarkedDelayed() {
        forAll(iterations: 200, quoteGen) { generated in
            // 每个样本用独立临时目录，隔离缓存。
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("Prop6-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let stock = Stock(symbol: generated.symbol, name: generated.symbol, market: generated.market)
            let provider = ToggleableMockProvider(market: generated.market, quote: generated)
            let router = ProviderRouter(providers: [provider])
            let cache = CacheStore(directory: dir)
            let repo = MarketDataRepository(router: router, cache: cache)

            // 同步执行 async 流程并取回结果。
            let result: Quote? = runBlocking {
                // 1) 远程成功：应写入缓存并返回新鲜数据。
                _ = try? await repo.quote(for: stock)
                // 2) 远程失败：应回退缓存。
                provider.setShouldFail(true)
                return try? await repo.quote(for: stock)
            }

            guard let fallback = result else { return false }

            // Property 6：回退 Quote isDelayed=true 且除 isDelayed 外等于最近缓存。
            return fallback.isDelayed == true
                && fallback == generated.markingDelayed()
        }
    }

    // MARK: - 生成器与工具

    /// 任意 Quote 生成器（价格/量等在合理范围内，市场随机，isDelayed 随机以证明回退强制置真）。
    private var quoteGen: Gen<Quote> {
        Gen<Quote> { rng in
            let markets = Market.allCases
            let market = markets[Int.random(in: 0..<markets.count, using: &rng)]
            let symbol = "SYM\(Int.random(in: 0...9_999, using: &rng))"
            let price = Double.random(in: 0.01...100_000, using: &rng)
            let change = Double.random(in: -1_000...1_000, using: &rng)
            let changePercent = Double.random(in: -100...100, using: &rng)
            let open = Double.random(in: 0.01...100_000, using: &rng)
            let high = Double.random(in: 0.01...100_000, using: &rng)
            let low = Double.random(in: 0.01...100_000, using: &rng)
            let volume = Double.random(in: 0...1_000_000, using: &rng)
            let ts = Date(timeIntervalSince1970: Double.random(in: 0...2_000_000_000, using: &rng))
            let delayed = Bool.random(using: &rng)
            return Quote(symbol: symbol, market: market, price: price, change: change,
                         changePercent: changePercent, open: open, high: high, low: low,
                         volume: volume, timestamp: ts, isDelayed: delayed)
        }
    }
}

// MARK: - 同步执行 async 闭包的测试工具

/// 在同步上下文中阻塞执行一个 async 闭包并返回其结果。
///
/// 属性测试 `forAll` 的性质闭包是同步的，而 Repository API 为 async；
/// 该工具用信号量把 async 结果桥接回同步世界，便于在 `forAll` 内断言。
private func runBlocking<T>(_ operation: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task {
        let value = await operation()
        box.value = value
        semaphore.signal()
    }
    semaphore.wait()
    return box.value!
}

private final class ResultBox<T>: @unchecked Sendable {
    var value: T?
}
