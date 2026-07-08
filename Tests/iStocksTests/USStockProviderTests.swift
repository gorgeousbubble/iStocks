//
//  USStockProviderTests.swift
//  iStocksTests
//
//  验证美股 Provider（Finnhub 适配）的：
//  - search / quote / candles / fundamentals JSON 正确解码为 Models 类型；
//  - HTTP 429 → .rateLimited；401/403 或缺失/空 Key → .invalidAPIKey；
//  - 指数退避重试：失败 N 次后成功 / 次数用尽后放弃；
//  - 请求节流：RateLimiter 在间隔不足时挂起补足。
//
//  全部使用 Mock HTTPClient（预置 JSON），不发起真实网络；退避/节流休眠注入为无操作，测试快速。
//

import XCTest
@testable import Models
@testable import Data

// MARK: - Mock HTTPClient

/// 可编排的 HTTP 客户端：按队列逐次返回预置响应或抛出网络错误。
private actor MockHTTPClient: HTTPClient {
    enum Step {
        /// 返回给定响应体与 HTTP 状态码。
        case respond(Data, status: Int)
        /// 模拟 URLSession 抛出的网络错误。
        case failNetwork
    }

    private var queue: [Step]
    private let whenEmpty: Step
    private(set) var callCount = 0
    private(set) var lastURL: URL?

    init(queue: [Step], whenEmpty: Step = .failNetwork) {
        self.queue = queue
        self.whenEmpty = whenEmpty
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        callCount += 1
        lastURL = request.url
        let step = queue.isEmpty ? whenEmpty : queue.removeFirst()
        switch step {
        case .failNetwork:
            throw URLError(.notConnectedToInternet)
        case .respond(let data, let status):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://example.com")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (data, response)
        }
    }
}

/// 始终抛出的 Key 提供者（模拟 Keychain 中无 Key）。
private struct ThrowingKeyProvider: APIKeyProviding {
    struct Missing: Error {}
    func apiKey() throws -> String { throw Missing() }
}

// MARK: - Canned JSON

private enum JSON {
    static let search = Data("""
    { "count": 2, "result": [
        { "symbol": "AAPL", "description": "APPLE INC", "displaySymbol": "AAPL", "type": "Common Stock" },
        { "symbol": "AAPL.SW", "description": "APPLE INC", "type": "Common Stock" }
    ] }
    """.utf8)

    static let quote = Data("""
    { "c": 150.0, "d": 2.5, "dp": 1.69, "o": 148.0, "h": 151.0, "l": 147.5, "pc": 147.5, "t": 1700000000 }
    """.utf8)

    static let candles = Data("""
    { "s": "ok",
      "t": [1700000000, 1700086400],
      "o": [100, 101], "h": [105, 106], "l": [99, 100], "c": [104, 103], "v": [1000, 1100] }
    """.utf8)

    static let candlesNoData = Data("""
    { "s": "no_data" }
    """.utf8)

    static let profile = Data("""
    { "name": "Apple Inc", "finnhubIndustry": "Technology", "marketCapitalization": 2500000.0 }
    """.utf8)

    static let metric = Data("""
    { "metric": { "peTTM": 28.5, "pbAnnual": 45.2, "dividendYieldIndicatedAnnual": 0.55 } }
    """.utf8)

    static let malformed = Data("{ this is not json ".utf8)
}

// MARK: - Helpers

private extension USStockProvider {
    /// 构造一个测试专用 Provider：无节流等待、退避休眠为无操作。
    static func makeForTest(
        client: HTTPClient,
        key: APIKeyProviding = StaticAPIKeyProvider(key: "test-key"),
        retryPolicy: RetryPolicy = .none
    ) -> USStockProvider {
        USStockProvider(
            client: client,
            keyProvider: key,
            baseURL: URL(string: "https://finnhub.io/api/v1")!,
            rateLimiter: RateLimiter(minInterval: 0, sleep: { _ in }),
            retryPolicy: retryPolicy,
            sleep: { _ in }
        )
    }
}

// MARK: - Tests

final class USStockProviderTests: XCTestCase {

    // MARK: 解码

    func testSearchDecodesStocks() async throws {
        let client = MockHTTPClient(queue: [.respond(JSON.search, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "apple")

        XCTAssertEqual(stocks.count, 2)
        XCTAssertEqual(stocks.first?.symbol, "AAPL")
        XCTAssertEqual(stocks.first?.name, "APPLE INC")
        XCTAssertTrue(stocks.allSatisfy { $0.market == .us })
    }

    func testSearchEmptyQuerySkipsNetwork() async throws {
        let client = MockHTTPClient(queue: [])
        let provider = USStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "   ")

        XCTAssertTrue(stocks.isEmpty)
        let calls = await client.callCount
        XCTAssertEqual(calls, 0, "空查询不应发起请求")
    }

    func testQuoteDecodes() async throws {
        let client = MockHTTPClient(queue: [.respond(JSON.quote, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        let quote = try await provider.fetchQuote(symbol: "AAPL")

        XCTAssertEqual(quote.symbol, "AAPL")
        XCTAssertEqual(quote.market, .us)
        XCTAssertEqual(quote.price, 150.0, accuracy: 0.0001)
        XCTAssertEqual(quote.change, 2.5, accuracy: 0.0001)
        XCTAssertEqual(quote.changePercent, 1.69, accuracy: 0.0001)
        XCTAssertEqual(quote.open, 148.0, accuracy: 0.0001)
        XCTAssertEqual(quote.high, 151.0, accuracy: 0.0001)
        XCTAssertEqual(quote.low, 147.5, accuracy: 0.0001)
        XCTAssertFalse(quote.isDelayed)
        XCTAssertEqual(quote.timestamp, Date(timeIntervalSince1970: 1700000000))
    }

    func testQuoteAllZeroMapsToNotFound() async {
        let zero = Data("""
        { "c": 0, "d": 0, "dp": 0, "o": 0, "h": 0, "l": 0, "pc": 0, "t": 0 }
        """.utf8)
        let client = MockHTTPClient(queue: [.respond(zero, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "ZZZZ")) { error in
            XCTAssertEqual(error as? MarketDataError, .notFound)
        }
    }

    func testCandlesDecode() async throws {
        let client = MockHTTPClient(queue: [.respond(JSON.candles, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        let candles = try await provider.fetchCandles(symbol: "AAPL", period: .daily)

        XCTAssertEqual(candles.count, 2)
        XCTAssertEqual(candles[0].open, 100, accuracy: 0.0001)
        XCTAssertEqual(candles[0].close, 104, accuracy: 0.0001)
        XCTAssertEqual(candles[1].high, 106, accuracy: 0.0001)
        XCTAssertEqual(candles[1].volume, 1100, accuracy: 0.0001)
        XCTAssertEqual(candles[0].date, Date(timeIntervalSince1970: 1700000000))
    }

    func testCandlesNoDataReturnsEmpty() async throws {
        let client = MockHTTPClient(queue: [.respond(JSON.candlesNoData, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        let candles = try await provider.fetchCandles(symbol: "AAPL", period: .daily)
        XCTAssertTrue(candles.isEmpty)
    }

    func testFundamentalsCombinesProfileAndMetric() async throws {
        // 顺序：先 profile2 再 metric。
        let client = MockHTTPClient(queue: [
            .respond(JSON.profile, status: 200),
            .respond(JSON.metric, status: 200)
        ])
        let provider = USStockProvider.makeForTest(client: client)

        let f = try await provider.fetchFundamentals(symbol: "AAPL")

        XCTAssertEqual(f.marketCap, 2500000.0)
        XCTAssertEqual(f.sector, "Technology")
        XCTAssertEqual(f.description, "Apple Inc")
        XCTAssertEqual(f.peRatio, 28.5)
        XCTAssertEqual(f.pbRatio, 45.2)
        XCTAssertEqual(f.dividendYield, 0.55)
        let calls = await client.callCount
        XCTAssertEqual(calls, 2, "基本面应发起 profile2 与 metric 两次请求")
    }

    func testMalformedJSONMapsToDecoding() async {
        let client = MockHTTPClient(queue: [.respond(JSON.malformed, status: 200)])
        let provider = USStockProvider.makeForTest(client: client)

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            guard case .decoding = (error as? MarketDataError) else {
                return XCTFail("期望 .decoding，实际 \(error)")
            }
        }
    }

    // MARK: 错误映射

    func testRateLimitedMaps429() async {
        let client = MockHTTPClient(queue: [.respond(Data("{}".utf8), status: 429)])
        let provider = USStockProvider.makeForTest(client: client, retryPolicy: .none)

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            XCTAssertEqual(error as? MarketDataError, .rateLimited)
        }
    }

    func testUnauthorizedMapsToInvalidKey() async {
        let client = MockHTTPClient(queue: [.respond(Data("{}".utf8), status: 401)])
        let provider = USStockProvider.makeForTest(client: client, retryPolicy: .none)

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
    }

    func testEmptyKeyMapsToInvalidKey() async {
        let client = MockHTTPClient(queue: [.respond(JSON.quote, status: 200)])
        let provider = USStockProvider.makeForTest(client: client, key: StaticAPIKeyProvider(key: ""))

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
        let calls = await client.callCount
        XCTAssertEqual(calls, 0, "无效 Key 不应发起请求")
    }

    func testMissingKeyMapsToInvalidKey() async {
        let client = MockHTTPClient(queue: [.respond(JSON.quote, status: 200)])
        let provider = USStockProvider.makeForTest(client: client, key: ThrowingKeyProvider())

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
    }

    // MARK: 重试（指数退避）

    func testRetriesThenSucceeds() async throws {
        // 前两次网络失败，第三次成功；maxRetries=3 足够。
        let client = MockHTTPClient(queue: [
            .failNetwork,
            .failNetwork,
            .respond(JSON.quote, status: 200)
        ])
        let provider = USStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 3, baseDelay: 0, multiplier: 2)
        )

        let quote = try await provider.fetchQuote(symbol: "AAPL")
        XCTAssertEqual(quote.price, 150.0, accuracy: 0.0001)

        let calls = await client.callCount
        XCTAssertEqual(calls, 3, "应在两次失败后于第三次成功")
    }

    func testGivesUpAfterMaxRetries() async {
        // 始终网络失败；maxRetries=2 → 共 3 次尝试后放弃。
        let client = MockHTTPClient(queue: [], whenEmpty: .failNetwork)
        let provider = USStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 2, baseDelay: 0, multiplier: 2)
        )

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { error in
            guard case .network = (error as? MarketDataError) else {
                return XCTFail("期望 .network，实际 \(error)")
            }
        }
        let calls = await client.callCount
        XCTAssertEqual(calls, 3, "1 次首发 + 2 次重试 = 3 次")
    }

    func testDecodingErrorIsNotRetried() async {
        // 解码错误是确定性错误，不应重试。
        let client = MockHTTPClient(queue: [.respond(JSON.malformed, status: 200)])
        let provider = USStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 3, baseDelay: 0, multiplier: 2)
        )

        await XCTAssertThrowsErrorAsync(try await provider.fetchQuote(symbol: "AAPL")) { _ in }
        let calls = await client.callCount
        XCTAssertEqual(calls, 1, "解码错误不重试，仅 1 次请求")
    }

    // MARK: 节流

    func testRateLimiterWaitsWhenIntervalNotElapsed() async throws {
        // 固定时钟：两次连续放行之间应触发一次等待，且等待时长≈minInterval。
        let recorded = SleepRecorder()
        let fixedNow: @Sendable () -> Date = { Date(timeIntervalSince1970: 1000) }
        let limiter = RateLimiter(
            minInterval: 2.0,
            now: fixedNow,
            sleep: { await recorded.record($0) }
        )

        try await limiter.waitForSlot() // 首次：无等待
        try await limiter.waitForSlot() // 第二次：elapsed=0 → 等待 2.0

        let waits = await recorded.durations
        XCTAssertEqual(waits.count, 1, "第二次放行应触发一次等待")
        XCTAssertEqual(waits.first ?? 0, 2.0, accuracy: 0.0001)
    }
}

// MARK: - 测试辅助

/// 记录被请求的休眠时长。
private actor SleepRecorder {
    private(set) var durations: [TimeInterval] = []
    func record(_ d: TimeInterval) { durations.append(d) }
}

/// async 版本的 XCTAssertThrowsError。
private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("期望抛出错误但未抛出。\(message)", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
