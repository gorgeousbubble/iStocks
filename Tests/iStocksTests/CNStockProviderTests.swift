//
//  CNStockProviderTests.swift
//  iStocksTests
//
//  验证 A 股 Provider（Tushare Pro 适配）的：
//  - search 客户端过滤并解码为 Stock；
//  - candles 从列式 fields/items 解码并按时间升序；
//  - quote 由最新一根日线派生；
//  - daily_basic + stock_basic 映射为 Fundamentals（含 total_mv 万元→元换算）；
//  - Tushare code!=0 且信息含 token → .invalidAPIKey；含频率 → .rateLimited；缺失/空 token → .invalidAPIKey；
//  - 瞬时（网络）错误按指数退避重试。
//
//  全部使用 Mock HTTPClient（预置 Tushare JSON），不发起真实网络；退避/节流休眠注入为无操作，测试快速。
//

import XCTest
@testable import Models
@testable import Data

// MARK: - Mock HTTPClient

/// 可编排的 HTTP 客户端：按队列逐次返回预置响应或抛出网络错误。
private actor MockCNHTTPClient: HTTPClient {
    enum Step {
        case respond(Data, status: Int)
        case failNetwork
    }

    private var queue: [Step]
    private let whenEmpty: Step
    private(set) var callCount = 0
    private(set) var lastBody: Data?

    init(queue: [Step], whenEmpty: Step = .failNetwork) {
        self.queue = queue
        self.whenEmpty = whenEmpty
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        callCount += 1
        lastBody = request.httpBody
        let step = queue.isEmpty ? whenEmpty : queue.removeFirst()
        switch step {
        case .failNetwork:
            throw URLError(.notConnectedToInternet)
        case .respond(let data, let status):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "http://api.tushare.pro")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (data, response)
        }
    }
}

/// 始终抛出的 token 提供者（模拟 Keychain 中无 token）。
private struct ThrowingCNKeyProvider: APIKeyProviding {
    struct Missing: Error {}
    func apiKey() throws -> String { throw Missing() }
}

// MARK: - Canned Tushare JSON

private enum CNJSON {
    /// stock_basic：三只股票，用于验证搜索的客户端过滤。
    static let stockBasic = Data("""
    { "code": 0, "msg": null, "data": {
        "fields": ["ts_code", "symbol", "name", "area", "industry", "market"],
        "items": [
            ["600519.SH", "600519", "贵州茅台", "贵州", "白酒", "主板"],
            ["000858.SZ", "000858", "五粮液", "四川", "白酒", "主板"],
            ["601318.SH", "601318", "中国平安", "深圳", "保险", "主板"]
        ]
    } }
    """.utf8)

    /// daily：两根日线，乱序（降序），用于验证升序输出与最新行派生。
    static let daily = Data("""
    { "code": 0, "msg": null, "data": {
        "fields": ["ts_code", "trade_date", "open", "high", "low", "close", "vol", "amount", "pct_chg", "change", "pre_close"],
        "items": [
            ["600519.SH", "20240105", 1710.0, 1725.0, 1700.0, 1720.0, 30000.0, 5.1e8, 1.5, 25.4, 1694.6],
            ["600519.SH", "20240104", 1680.0, 1700.0, 1670.0, 1694.6, 28000.0, 4.7e8, 0.8, 13.5, 1681.1]
        ]
    } }
    """.utf8)

    /// daily_basic：估值行（含 total_mv，单位万元）。
    static let dailyBasic = Data("""
    { "code": 0, "msg": null, "data": {
        "fields": ["ts_code", "trade_date", "pe", "pb", "dv_ratio", "total_mv"],
        "items": [
            ["600519.SH", "20240105", 30.5, 9.8, 1.2, 216000000.0]
        ]
    } }
    """.utf8)

    /// stock_basic 单只（用于 fundamentals 的公司资料）。
    static let stockBasicSingle = Data("""
    { "code": 0, "msg": null, "data": {
        "fields": ["ts_code", "symbol", "name", "area", "industry", "market"],
        "items": [
            ["600519.SH", "600519", "贵州茅台", "贵州", "白酒", "主板"]
        ]
    } }
    """.utf8)

    /// Tushare token 错误：code!=0 且信息含 token。
    static let tokenError = Data("""
    { "code": 2002, "msg": "抱歉，您的token不正确，无法访问接口", "data": null }
    """.utf8)

    /// Tushare 限流错误：code!=0 且信息含频率。
    static let rateLimitError = Data("""
    { "code": 40203, "msg": "抱歉，您每分钟最多访问该接口500次，权限的具体详情访问频率超限", "data": null }
    """.utf8)

    static let malformed = Data("{ this is not json ".utf8)
}

// MARK: - Helpers

private extension CNStockProvider {
    /// 构造一个测试专用 Provider：无节流等待、退避休眠为无操作。
    static func makeForTest(
        client: HTTPClient,
        key: APIKeyProviding = StaticAPIKeyProvider(key: "test-token"),
        retryPolicy: RetryPolicy = .none
    ) -> CNStockProvider {
        CNStockProvider(
            client: client,
            keyProvider: key,
            baseURL: URL(string: "http://api.tushare.pro")!,
            rateLimiter: RateLimiter(minInterval: 0, sleep: { _ in }),
            retryPolicy: retryPolicy,
            sleep: { _ in }
        )
    }
}

// MARK: - Tests

final class CNStockProviderTests: XCTestCase {

    // MARK: 搜索

    func testSearchReturnsEmptyWhenNoMatch() async throws {
        // 过滤基于 ts_code / symbol / name；"白酒" 只在 industry 列，不参与匹配。
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.stockBasic, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "白酒")

        XCTAssertTrue(stocks.isEmpty, "行业字段不参与搜索匹配，应无结果")
    }

    func testSearchMatchesNameSubstring() async throws {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.stockBasic, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "茅台")

        XCTAssertEqual(stocks.count, 1)
        XCTAssertEqual(stocks.first?.symbol, "600519.SH")
        XCTAssertEqual(stocks.first?.name, "贵州茅台")
        XCTAssertEqual(stocks.first?.market, .cn)
    }

    func testSearchMatchesCodeSubstring() async throws {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.stockBasic, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "000858")

        XCTAssertEqual(stocks.count, 1)
        XCTAssertEqual(stocks.first?.symbol, "000858.SZ")
        XCTAssertEqual(stocks.first?.name, "五粮液")
    }

    func testSearchEmptyQuerySkipsNetwork() async throws {
        let client = MockCNHTTPClient(queue: [])
        let provider = CNStockProvider.makeForTest(client: client)

        let stocks = try await provider.search(query: "   ")

        XCTAssertTrue(stocks.isEmpty)
        let calls = await client.callCount
        XCTAssertEqual(calls, 0, "空查询不应发起请求")
    }

    // MARK: K 线

    func testCandlesDecodeAndSortAscending() async throws {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.daily, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        let candles = try await provider.fetchCandles(symbol: "600519.SH", period: .daily)

        XCTAssertEqual(candles.count, 2)
        // 升序：20240104 在前，20240105 在后。
        XCTAssertEqual(candles[0].date, CNStockProvider.parseTradeDate("20240104"))
        XCTAssertEqual(candles[1].date, CNStockProvider.parseTradeDate("20240105"))
        XCTAssertEqual(candles[0].close, 1694.6, accuracy: 0.0001)
        XCTAssertEqual(candles[1].open, 1710.0, accuracy: 0.0001)
        XCTAssertEqual(candles[1].high, 1725.0, accuracy: 0.0001)
        XCTAssertEqual(candles[1].volume, 30000.0, accuracy: 0.0001)
    }

    // MARK: 行情（由最新日线派生）

    func testQuoteDerivesFromLatestDailyBar() async throws {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.daily, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        let quote = try await provider.fetchQuote(symbol: "600519.SH")

        XCTAssertEqual(quote.symbol, "600519.SH")
        XCTAssertEqual(quote.market, .cn)
        // 最新为 20240105。
        XCTAssertEqual(quote.price, 1720.0, accuracy: 0.0001)
        XCTAssertEqual(quote.change, 25.4, accuracy: 0.0001)
        XCTAssertEqual(quote.changePercent, 1.5, accuracy: 0.0001)
        XCTAssertEqual(quote.open, 1710.0, accuracy: 0.0001)
        XCTAssertEqual(quote.high, 1725.0, accuracy: 0.0001)
        XCTAssertEqual(quote.low, 1700.0, accuracy: 0.0001)
        XCTAssertEqual(quote.volume, 30000.0, accuracy: 0.0001)
        XCTAssertFalse(quote.isDelayed)
        XCTAssertEqual(quote.timestamp, CNStockProvider.parseTradeDate("20240105"))
    }

    func testQuoteEmptyDataMapsToNotFound() async {
        let empty = Data("""
        { "code": 0, "msg": null, "data": { "fields": ["ts_code","trade_date","close"], "items": [] } }
        """.utf8)
        let client = MockCNHTTPClient(queue: [.respond(empty, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "999999.SH")) { error in
            XCTAssertEqual(error as? MarketDataError, .notFound)
        }
    }

    // MARK: 基本面

    func testFundamentalsMapsDailyBasicAndStockBasic() async throws {
        // 顺序：先 stock_basic（资料）再 daily_basic（估值）。
        let client = MockCNHTTPClient(queue: [
            .respond(CNJSON.stockBasicSingle, status: 200),
            .respond(CNJSON.dailyBasic, status: 200)
        ])
        let provider = CNStockProvider.makeForTest(client: client)

        let f = try await provider.fetchFundamentals(symbol: "600519.SH")

        XCTAssertEqual(f.peRatio, 30.5)
        XCTAssertEqual(f.pbRatio, 9.8)
        XCTAssertEqual(f.dividendYield, 1.2)
        // total_mv 216000000 万元 → 元 = * 10000。
        XCTAssertEqual(f.marketCap ?? 0, 216000000.0 * 10_000, accuracy: 1.0)
        XCTAssertEqual(f.sector, "白酒")
        XCTAssertEqual(f.description, "贵州茅台")

        let calls = await client.callCount
        XCTAssertEqual(calls, 2, "基本面应发起 stock_basic 与 daily_basic 两次请求")
    }

    // MARK: 错误映射

    func testTokenErrorMapsToInvalidKey() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.tokenError, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client, retryPolicy: .none)

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
    }

    func testRateLimitMessageMapsToRateLimited() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.rateLimitError, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client, retryPolicy: .none)

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            XCTAssertEqual(error as? MarketDataError, .rateLimited)
        }
    }

    func testEmptyTokenMapsToInvalidKey() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.daily, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client, key: StaticAPIKeyProvider(key: ""))

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
        let calls = await client.callCount
        XCTAssertEqual(calls, 0, "无效 token 不应发起请求")
    }

    func testMissingTokenMapsToInvalidKey() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.daily, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client, key: ThrowingCNKeyProvider())

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            XCTAssertEqual(error as? MarketDataError, .invalidAPIKey)
        }
    }

    func testMalformedJSONMapsToDecoding() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.malformed, status: 200)])
        let provider = CNStockProvider.makeForTest(client: client)

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            guard case .decoding = (error as? MarketDataError) else {
                return XCTFail("期望 .decoding，实际 \(error)")
            }
        }
    }

    // MARK: 重试（指数退避）

    func testRetriesThenSucceedsOnTransientError() async throws {
        // 前两次网络失败，第三次成功。
        let client = MockCNHTTPClient(queue: [
            .failNetwork,
            .failNetwork,
            .respond(CNJSON.daily, status: 200)
        ])
        let provider = CNStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 3, baseDelay: 0, multiplier: 2)
        )

        let quote = try await provider.fetchQuote(symbol: "600519.SH")
        XCTAssertEqual(quote.price, 1720.0, accuracy: 0.0001)

        let calls = await client.callCount
        XCTAssertEqual(calls, 3, "应在两次失败后于第三次成功")
    }

    func testGivesUpAfterMaxRetries() async {
        let client = MockCNHTTPClient(queue: [], whenEmpty: .failNetwork)
        let provider = CNStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 2, baseDelay: 0, multiplier: 2)
        )

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { error in
            guard case .network = (error as? MarketDataError) else {
                return XCTFail("期望 .network，实际 \(error)")
            }
        }
        let calls = await client.callCount
        XCTAssertEqual(calls, 3, "1 次首发 + 2 次重试 = 3 次")
    }

    func testDecodingErrorIsNotRetried() async {
        let client = MockCNHTTPClient(queue: [.respond(CNJSON.malformed, status: 200)])
        let provider = CNStockProvider.makeForTest(
            client: client,
            retryPolicy: RetryPolicy(maxRetries: 3, baseDelay: 0, multiplier: 2)
        )

        await XCTAssertThrowsErrorAsyncCN(try await provider.fetchQuote(symbol: "600519.SH")) { _ in }
        let calls = await client.callCount
        XCTAssertEqual(calls, 1, "解码错误不重试，仅 1 次请求")
    }
}

// MARK: - 测试辅助

/// async 版本的 XCTAssertThrowsError。
private func XCTAssertThrowsErrorAsyncCN<T>(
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
