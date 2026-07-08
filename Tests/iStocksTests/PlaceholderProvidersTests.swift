//
//  PlaceholderProvidersTests.swift
//  iStocksTests
//
//  验证港 / 日 / 韩股 Provider 骨架（任务 6.3）：
//  - 每个 Provider 声明正确的 supportedMarket。
//  - 在真实数据源就绪前，所有接口（search / quote / candles / fundamentals）
//    都抛出 `MarketDataError.providerUnavailable(market)`（而非崩溃或返回假数据），
//    以便上层触发缓存回退 / 空状态处理。
//  - 通过 ProviderRouter 注册后，路由行为符合预期。
//

import XCTest
@testable import Models
@testable import Data

final class PlaceholderProvidersTests: XCTestCase {

    // MARK: - supportedMarket

    /// 三个骨架 Provider 各自声明正确的市场。
    func testSupportedMarkets() {
        XCTAssertEqual(HKStockProvider().supportedMarket, .hk)
        XCTAssertEqual(JPStockProvider().supportedMarket, .jp)
        XCTAssertEqual(KRStockProvider().supportedMarket, .kr)
    }

    // MARK: - 通用断言：四个接口均抛出 .providerUnavailable(market)

    /// 断言给定 Provider 的全部接口都抛出 `.providerUnavailable(expectedMarket)`。
    private func assertAllMethodsUnavailable(
        _ provider: some MarketDataProvider,
        expectedMarket: Market
    ) async {
        await assertThrowsProviderUnavailable(expectedMarket) {
            _ = try await provider.search(query: "any")
        }
        await assertThrowsProviderUnavailable(expectedMarket) {
            _ = try await provider.fetchQuote(symbol: "0001")
        }
        await assertThrowsProviderUnavailable(expectedMarket) {
            _ = try await provider.fetchCandles(symbol: "0001", period: .daily)
        }
        await assertThrowsProviderUnavailable(expectedMarket) {
            _ = try await provider.fetchFundamentals(symbol: "0001")
        }
    }

    /// 断言一段异步操作抛出 `MarketDataError.providerUnavailable(expectedMarket)`。
    private func assertThrowsProviderUnavailable(
        _ expectedMarket: Market,
        _ operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("应抛出 .providerUnavailable(\(expectedMarket)) 而非成功返回", file: file, line: line)
        } catch let error as MarketDataError {
            XCTAssertEqual(error, .providerUnavailable(expectedMarket), file: file, line: line)
        } catch {
            XCTFail("应抛出 MarketDataError.providerUnavailable，实际抛出：\(error)", file: file, line: line)
        }
    }

    // MARK: - 各市场骨架行为

    func testHKProviderMethodsAreUnavailable() async {
        await assertAllMethodsUnavailable(HKStockProvider(), expectedMarket: .hk)
    }

    func testJPProviderMethodsAreUnavailable() async {
        await assertAllMethodsUnavailable(JPStockProvider(), expectedMarket: .jp)
    }

    func testKRProviderMethodsAreUnavailable() async {
        await assertAllMethodsUnavailable(KRStockProvider(), expectedMarket: .kr)
    }

    // MARK: - 与 ProviderRouter 集成

    /// 骨架 Provider 注册进 Router 后可被正确路由，且行情请求向上抛出 .providerUnavailable。
    func testRouterRoutesToSkeletonProvidersAndSurfacesError() async throws {
        let router = ProviderRouter(providers: [
            HKStockProvider(),
            JPStockProvider(),
            KRStockProvider()
        ])

        XCTAssertEqual(router.registeredMarkets, [.hk, .jp, .kr])

        let hkStock = Stock(symbol: "00700", name: "腾讯控股", market: .hk)
        do {
            _ = try await router.quote(for: hkStock)
            XCTFail("骨架 Provider 应抛出 .providerUnavailable")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .providerUnavailable(.hk))
        }
    }

    /// 指定市场搜索时，骨架 Provider 抛出的错误应向上传播（触发空态）。
    func testSpecificMarketSearchSurfacesUnavailable() async {
        let router = ProviderRouter(providers: [JPStockProvider()])
        do {
            _ = try await router.search(query: "Toyota", market: .jp)
            XCTFail("骨架 Provider 应抛出 .providerUnavailable")
        } catch {
            XCTAssertEqual(error as? MarketDataError, .providerUnavailable(.jp))
        }
    }

    /// 跨市场聚合搜索（market == nil）时，骨架 Provider 的错误被 Router 忽略，
    /// 不影响其余可用市场（此处全部为骨架，故聚合结果为空且不抛错）。
    func testAggregateSearchIgnoresSkeletonErrors() async throws {
        let router = ProviderRouter(providers: [
            HKStockProvider(),
            JPStockProvider(),
            KRStockProvider()
        ])
        let results = try await router.search(query: "x", market: nil)
        XCTAssertTrue(results.isEmpty)
    }
}
