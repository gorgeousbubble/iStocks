//
//  ProviderRouterTests.swift
//  iStocksTests
//
//  验证 ProviderRouter 的按市场路由、未注册时抛错，以及多市场搜索聚合。
//  使用 Mock Provider（不发起真实网络请求）。
//

import XCTest
@testable import Models
@testable import Data

// MARK: - Mock Provider

/// 测试用数据源：为指定市场返回可预测的数据；可配置为抛出错误。
private struct MockProvider: MarketDataProvider {
    let supportedMarket: Market
    /// search 返回的结果；默认根据市场生成一条。
    var searchResults: [Stock]?
    /// 若为 true，则所有接口都抛出 `.network`。
    var shouldFail: Bool = false

    private func failIfNeeded() throws {
        if shouldFail { throw MarketDataError.network("mock failure") }
    }

    func search(query: String) async throws -> [Stock] {
        try failIfNeeded()
        if let searchResults { return searchResults }
        return [Stock(symbol: "\(supportedMarket.rawValue.uppercased())-\(query)",
                      name: "\(supportedMarket.displayName) \(query)",
                      market: supportedMarket)]
    }

    func fetchQuote(symbol: String) async throws -> Quote {
        try failIfNeeded()
        return Quote(symbol: symbol, market: supportedMarket, price: 100, change: 1,
                     changePercent: 1, open: 99, high: 101, low: 98, volume: 1000,
                     timestamp: Date(timeIntervalSince1970: 0), isDelayed: false)
    }

    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] {
        try failIfNeeded()
        return [Candle(date: Date(timeIntervalSince1970: 0), open: 1, high: 2,
                       low: 0.5, close: 1.5, volume: 10)]
    }

    func fetchFundamentals(symbol: String) async throws -> Fundamentals {
        try failIfNeeded()
        return Fundamentals(marketCap: 42, sector: supportedMarket.displayName)
    }
}

// MARK: - Tests

final class ProviderRouterTests: XCTestCase {

    /// quote/candles/fundamentals 均路由到 stock.market 对应的 Provider。
    func testRoutesToCorrectProviderByMarket() async throws {
        let router = ProviderRouter(providers: [
            MockProvider(supportedMarket: .us),
            MockProvider(supportedMarket: .cn)
        ])

        let usStock = Stock(symbol: "AAPL", name: "Apple", market: .us)
        let cnStock = Stock(symbol: "600519", name: "贵州茅台", market: .cn)

        let usQuote = try await router.quote(for: usStock)
        let cnQuote = try await router.quote(for: cnStock)
        XCTAssertEqual(usQuote.market, .us)
        XCTAssertEqual(usQuote.symbol, "AAPL")
        XCTAssertEqual(cnQuote.market, .cn)
        XCTAssertEqual(cnQuote.symbol, "600519")

        let fundamentals = try await router.fundamentals(for: cnStock)
        XCTAssertEqual(fundamentals.sector, Market.cn.displayName)

        let candles = try await router.candles(for: usStock, period: .daily)
        XCTAssertEqual(candles.count, 1)
    }

    /// provider(for:) 对已注册市场返回对应 Provider。
    func testProviderForRegisteredMarket() throws {
        let router = ProviderRouter(providers: [MockProvider(supportedMarket: .hk)])
        let provider = try router.provider(for: .hk)
        XCTAssertEqual(provider.supportedMarket, .hk)
    }

    /// 未注册市场时，provider(for:) 抛出 .providerUnavailable。
    func testThrowsWhenNoProviderRegistered() async {
        let router = ProviderRouter(providers: [MockProvider(supportedMarket: .us)])

        XCTAssertThrowsError(try router.provider(for: .jp)) { error in
            XCTAssertEqual(error as? MarketDataError, .providerUnavailable(.jp))
        }

        let jpStock = Stock(symbol: "7203", name: "Toyota", market: .jp)
        do {
            _ = try await router.quote(for: jpStock)
            XCTFail("应针对未注册市场抛出错误")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .providerUnavailable(.jp))
        }
    }

    /// 指定市场搜索时，仅路由到该市场的 Provider。
    func testSearchWithSpecificMarketRoutesToThatProvider() async throws {
        let router = ProviderRouter(providers: [
            MockProvider(supportedMarket: .us),
            MockProvider(supportedMarket: .cn)
        ])
        let results = try await router.search(query: "x", market: .cn)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.allSatisfy { $0.market == .cn })
    }

    /// market == nil 时，跨全部已注册 Provider 聚合搜索结果。
    func testSearchWithNilMarketAggregatesAcrossProviders() async throws {
        let router = ProviderRouter(providers: [
            MockProvider(supportedMarket: .us),
            MockProvider(supportedMarket: .cn),
            MockProvider(supportedMarket: .hk)
        ])
        let results = try await router.search(query: "q", market: nil)

        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(Set(results.map { $0.market }), [.us, .cn, .hk])
    }

    /// 聚合搜索时，单个 Provider 失败不影响其余结果。
    func testAggregateSearchIgnoresFailingProviders() async throws {
        let router = ProviderRouter(providers: [
            MockProvider(supportedMarket: .us),
            MockProvider(supportedMarket: .cn, shouldFail: true)
        ])
        let results = try await router.search(query: "q", market: nil)

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.market, .us)
    }
}
