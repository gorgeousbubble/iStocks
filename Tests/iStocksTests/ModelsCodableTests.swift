//
//  ModelsCodableTests.swift
//  iStocksTests
//
//  核心数据模型的编解码（Codable）单元测试与属性测试。
//  验证 Market / Stock / Quote / Candle / CandlePeriod / Fundamentals /
//  FinancialPeriod 的 JSON 编解码往返（round-trip）一致性，以及若干模型不变量。
//
//  _Requirements: 1.1, 2.1, 3.1, 4.1_
//

import XCTest
@testable import Models

final class ModelsCodableTests: XCTestCase {

    // MARK: - 辅助

    /// 使用固定策略的编码器：ISO8601 日期，保证跨平台可复现。
    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// 与编码器匹配的解码器。
    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// 通用往返断言：编码后再解码应与原值相等。
    private func assertRoundTrip<T: Codable & Equatable>(
        _ value: T,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let data = try makeEncoder().encode(value)
        let decoded = try makeDecoder().decode(T.self, from: data)
        XCTAssertEqual(decoded, value, "round-trip 后的值应与原值相等", file: file, line: line)
    }

    // MARK: - Market

    func testMarketRoundTripForAllCases() throws {
        for market in Market.allCases {
            try assertRoundTrip(market)
        }
    }

    func testMarketRawValueMapping() {
        XCTAssertEqual(Market.us.rawValue, "us")
        XCTAssertEqual(Market.jp.rawValue, "jp")
        XCTAssertEqual(Market.kr.rawValue, "kr")
        XCTAssertEqual(Market.hk.rawValue, "hk")
        XCTAssertEqual(Market.cn.rawValue, "cn")
    }

    func testMarketDisplayNameAndIdentifier() {
        XCTAssertEqual(Market.us.displayName, "美股")
        XCTAssertEqual(Market.jp.displayName, "日股")
        XCTAssertEqual(Market.kr.displayName, "韩股")
        XCTAssertEqual(Market.hk.displayName, "港股")
        XCTAssertEqual(Market.cn.displayName, "A股")

        for market in Market.allCases {
            XCTAssertEqual(market.identifier, market.rawValue)
        }
    }

    func testMarketEncodesAsRawString() throws {
        let data = try makeEncoder().encode(Market.hk)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(json, "\"hk\"")
    }

    // MARK: - Stock

    func testStockRoundTrip() throws {
        let stock = Stock(symbol: "AAPL", name: "Apple Inc.", market: .us)
        try assertRoundTrip(stock)
    }

    func testStockIDGeneration() {
        let stock = Stock(symbol: "600519", name: "贵州茅台", market: .cn)
        XCTAssertEqual(stock.id, "cn:600519")
        XCTAssertEqual(Stock.makeID(market: .cn, symbol: "600519"), "cn:600519")
    }

    func testStockExplicitIDInitializer() throws {
        let stock = Stock(id: "custom-id", symbol: "7203", name: "Toyota", market: .jp)
        XCTAssertEqual(stock.id, "custom-id")
        try assertRoundTrip(stock)
    }

    // MARK: - Quote

    func testQuoteRoundTrip() throws {
        let quote = Quote(
            symbol: "00700",
            market: .hk,
            price: 320.5,
            change: -4.5,
            changePercent: -1.39,
            open: 325.0,
            high: 326.0,
            low: 318.0,
            volume: 12_345_678,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isDelayed: true
        )
        try assertRoundTrip(quote)
    }

    // MARK: - CandlePeriod

    func testCandlePeriodRoundTripForAllCases() throws {
        for period in CandlePeriod.allCases {
            try assertRoundTrip(period)
        }
    }

    func testCandlePeriodDisplayNames() {
        XCTAssertEqual(CandlePeriod.intraday.displayName, "分时")
        XCTAssertEqual(CandlePeriod.daily.displayName, "日")
        XCTAssertEqual(CandlePeriod.weekly.displayName, "周")
        XCTAssertEqual(CandlePeriod.monthly.displayName, "月")
    }

    // MARK: - Candle

    func testCandleRoundTrip() throws {
        let candle = Candle(
            date: Date(timeIntervalSince1970: 1_699_900_000),
            open: 100.0,
            high: 105.0,
            low: 99.5,
            close: 103.2,
            volume: 5_000_000
        )
        try assertRoundTrip(candle)
    }

    // MARK: - FinancialPeriod

    func testFinancialPeriodRoundTripFull() throws {
        let fp = FinancialPeriod(
            period: "2023",
            date: Date(timeIntervalSince1970: 1_704_000_000),
            revenue: 383_285_000_000,
            netIncome: 96_995_000_000,
            grossMargin: 0.44
        )
        try assertRoundTrip(fp)
    }

    func testFinancialPeriodRoundTripWithNils() throws {
        let fp = FinancialPeriod(period: "2022")
        XCTAssertNil(fp.revenue)
        XCTAssertNil(fp.netIncome)
        XCTAssertNil(fp.grossMargin)
        XCTAssertNil(fp.date)
        try assertRoundTrip(fp)
    }

    // MARK: - Fundamentals

    func testFundamentalsRoundTripFull() throws {
        let fundamentals = Fundamentals(
            marketCap: 3_000_000_000_000,
            peRatio: 30.5,
            pbRatio: 45.2,
            dividendYield: 0.005,
            sector: "Technology",
            description: "Designs and sells consumer electronics.",
            financials: [
                FinancialPeriod(period: "2022", revenue: 394_000_000_000, netIncome: 99_000_000_000, grossMargin: 0.43),
                FinancialPeriod(period: "2023", revenue: 383_000_000_000, netIncome: 97_000_000_000, grossMargin: 0.44)
            ]
        )
        try assertRoundTrip(fundamentals)
    }

    func testFundamentalsRoundTripWithMissingData() throws {
        let fundamentals = Fundamentals()
        XCTAssertNil(fundamentals.marketCap)
        XCTAssertNil(fundamentals.peRatio)
        XCTAssertTrue(fundamentals.financials.isEmpty)
        try assertRoundTrip(fundamentals)
    }

    // MARK: - 属性测试（往返一致性）

    /// 对任意随机 Stock，JSON 往返恒等。
    func testStockRoundTripProperty() {
        let markets = Market.allCases
        let gen = Gen<Stock> { rng in
            let market = markets[Int.random(in: 0..<markets.count, using: &rng)]
            let symbolLen = Int.random(in: 1...6, using: &rng)
            let symbol = String((0..<symbolLen).map { _ in
                "ABCDEFGHIJ0123456789".randomElement(using: &rng)!
            })
            let name = "Name-\(Int.random(in: 0...9999, using: &rng))"
            return Stock(symbol: symbol, name: name, market: market)
        }
        forAll(gen) { stock in
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            guard let data = try? encoder.encode(stock),
                  let decoded = try? decoder.decode(Stock.self, from: data) else {
                return false
            }
            return decoded == stock
        }
    }

    /// 对任意随机 Quote，JSON 往返恒等。
    func testQuoteRoundTripProperty() {
        let markets = Market.allCases
        let gen = Gen<Quote> { rng in
            let market = markets[Int.random(in: 0..<markets.count, using: &rng)]
            return Quote(
                symbol: "SYM\(Int.random(in: 0...999, using: &rng))",
                market: market,
                price: Double.random(in: 0...10_000, using: &rng),
                change: Double.random(in: -500...500, using: &rng),
                changePercent: Double.random(in: -50...50, using: &rng),
                open: Double.random(in: 0...10_000, using: &rng),
                high: Double.random(in: 0...10_000, using: &rng),
                low: Double.random(in: 0...10_000, using: &rng),
                volume: Double.random(in: 0...1_000_000_000, using: &rng),
                timestamp: Date(timeIntervalSince1970: Double.random(in: 0...2_000_000_000, using: &rng)),
                isDelayed: Bool.random(using: &rng)
            )
        }
        forAll(gen) { quote in
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            guard let data = try? encoder.encode(quote),
                  let decoded = try? decoder.decode(Quote.self, from: data) else {
                return false
            }
            return decoded == quote
        }
    }

    /// 对任意随机 Candle，JSON 往返恒等。
    func testCandleRoundTripProperty() {
        let gen = Gen<Candle> { rng in
            Candle(
                date: Date(timeIntervalSince1970: Double.random(in: 0...2_000_000_000, using: &rng)),
                open: Double.random(in: 0...10_000, using: &rng),
                high: Double.random(in: 0...10_000, using: &rng),
                low: Double.random(in: 0...10_000, using: &rng),
                close: Double.random(in: 0...10_000, using: &rng),
                volume: Double.random(in: 0...1_000_000_000, using: &rng)
            )
        }
        forAll(gen) { candle in
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            guard let data = try? encoder.encode(candle),
                  let decoded = try? decoder.decode(Candle.self, from: data) else {
                return false
            }
            return decoded == candle
        }
    }
}
