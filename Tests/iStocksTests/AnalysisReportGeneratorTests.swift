//
//  AnalysisReportGeneratorTests.swift
//  iStocksTests
//
//  AnalysisReportGenerator 的规则输出单元测试（任务 8.3）。
//
//  覆盖：
//   - 技术信号规则：MACD 金叉/死叉、RSI 超买/超卖、价格相对均线、布林带触轨（Req 5.2）。
//   - 基本面评估规则：高 PE「估值偏高」、负 PE 亏损、破净、股息率、财务趋势（Req 5.3）。
//   - 风险提示：数据缺失、超买超卖、通用时效性提示（Req 5.1 / 5.4）。
//   - 合规：任何输入（含空输入）报告都携带固定免责声明（Req 5.4）。
//
//  _Requirements: 5.1, 5.2, 5.3, 5.4_
//

import XCTest
@testable import Models
@testable import Domain

final class AnalysisReportGeneratorTests: XCTestCase {

    private let generator = AnalysisReportGenerator()

    // MARK: - 辅助

    /// 由收盘价序列构造 K 线（其余字段用 close 占位）。
    private func makeCandles(closes: [Double]) -> [Candle] {
        closes.enumerated().map { index, close in
            Candle(
                date: Date(timeIntervalSince1970: Double(index) * 86_400),
                open: close,
                high: close,
                low: close,
                close: close,
                volume: 0
            )
        }
    }

    private func emptyFundamentals() -> Fundamentals {
        Fundamentals()
    }

    // MARK: - 免责声明恒定存在（Req 5.4）

    func testDisclaimerAlwaysPresentForEmptyInputs() {
        let report = generator.generate(candles: [], fundamentals: emptyFundamentals())
        XCTAssertEqual(report.disclaimer, "本内容仅供参考，不构成投资建议")
        XCTAssertFalse(report.disclaimer.isEmpty)
    }

    func testDisclaimerAlwaysPresentForRichInputs() {
        let candles = makeCandles(closes: (1...60).map(Double.init))
        let f = Fundamentals(peRatio: 25, pbRatio: 3, dividendYield: 0.02)
        let report = generator.generate(candles: candles, fundamentals: f)
        XCTAssertEqual(report.disclaimer, AnalysisReportGenerator.disclaimer)
        XCTAssertFalse(report.disclaimer.isEmpty)
    }

    func testEmptyInputsDoNotCrashAndReturnReport() {
        let report = generator.generate(candles: [], fundamentals: emptyFundamentals())
        XCTAssertTrue(report.technicalSignals.isEmpty)
        XCTAssertEqual(report.fundamentalSummary, "暂无足够基本面数据进行评估。")
        XCTAssertFalse(report.riskNotes.isEmpty, "空输入应至少给出数据缺失类风险提示")
    }

    // MARK: - 技术信号：MACD（Req 5.2）

    func testMACDGoldenCrossProducesBullishSignal() {
        // 构造：先持续下跌（DIF 位于 DEA 之下），随后强劲反弹（DIF 上穿 DEA）→ 金叉。
        var closes = stride(from: 100.0, through: 60.0, by: -1.0).map { $0 } // 41 根下跌
        closes += stride(from: 61.0, through: 110.0, by: 1.0).map { $0 }     // 50 根上涨
        let candles = makeCandles(closes: closes)

        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        let macd = report.technicalSignals.first { $0.title == "MACD 金叉" }
        XCTAssertNotNil(macd, "上穿后应产生 MACD 金叉信号")
        XCTAssertEqual(macd?.bias, .bullish)
    }

    func testMACDDeathCrossProducesBearishSignal() {
        // 构造：先持续上涨（DIF 位于 DEA 之上），随后大幅回落（DIF 下穿 DEA）→ 死叉。
        var closes = stride(from: 60.0, through: 110.0, by: 1.0).map { $0 }   // 51 根上涨
        closes += stride(from: 109.0, through: 60.0, by: -1.0).map { $0 }     // 50 根下跌
        let candles = makeCandles(closes: closes)

        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        let macd = report.technicalSignals.first { $0.title == "MACD 死叉" }
        XCTAssertNotNil(macd, "下穿后应产生 MACD 死叉信号")
        XCTAssertEqual(macd?.bias, .bearish)
    }

    // MARK: - 技术信号：RSI（Req 5.2）

    func testRSIOverboughtProducesBearishSignal() {
        // 严格递增 → RSI = 100（超买）。
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())

        let rsi = report.technicalSignals.first { $0.title == "RSI 超买" }
        XCTAssertNotNil(rsi, "严格递增序列 RSI 应超买")
        XCTAssertEqual(rsi?.bias, .bearish)
        // 超买应带出相应风险提示。
        XCTAssertTrue(report.riskNotes.contains { $0.contains("超买") })
    }

    func testRSIOversoldProducesBullishSignal() {
        // 严格递减 → RSI = 0（超卖）。
        let candles = makeCandles(closes: (1...40).reversed().map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())

        let rsi = report.technicalSignals.first { $0.title == "RSI 超卖" }
        XCTAssertNotNil(rsi, "严格递减序列 RSI 应超卖")
        XCTAssertEqual(rsi?.bias, .bullish)
        XCTAssertTrue(report.riskNotes.contains { $0.contains("超卖") })
    }

    // MARK: - 技术信号：价格相对均线（Req 5.2）

    func testPriceAboveMAProducesBullishSignal() {
        // 递增序列：最新价高于 MA20。
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(
            report.technicalSignals.contains { $0.title.contains("MA") && $0.bias == .bullish },
            "递增序列最新价应位于均线之上（偏多）"
        )
    }

    func testPriceBelowMAProducesBearishSignal() {
        // 递减序列：最新价低于 MA20。
        let candles = makeCandles(closes: (1...40).reversed().map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(
            report.technicalSignals.contains { $0.title.contains("MA") && $0.bias == .bearish },
            "递减序列最新价应位于均线之下（偏空）"
        )
    }

    // MARK: - 多空倾向摘要

    func testBiasSummaryAppendedWhenSignalsExist() {
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(
            report.technicalSignals.contains { $0.title == "多空倾向" },
            "存在信号时应附多空倾向摘要"
        )
    }

    func testNoBiasSummaryWhenNoSignals() {
        let report = generator.generate(candles: [], fundamentals: emptyFundamentals())
        XCTAssertFalse(report.technicalSignals.contains { $0.title == "多空倾向" })
    }

    // MARK: - 基本面评估（Req 5.3）

    func testHighPEYieldsOvervaluedText() {
        let f = Fundamentals(peRatio: 80)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("估值偏高"),
                      "高 PE 应给出「估值偏高」定性描述，实际：\(report.fundamentalSummary)")
    }

    func testNegativePEYieldsLossText() {
        let f = Fundamentals(peRatio: -12)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("亏损"),
                      "负 PE 应提示亏损，实际：\(report.fundamentalSummary)")
        XCTAssertTrue(report.riskNotes.contains { $0.contains("亏损") })
    }

    func testLowPEYieldsUndervaluedText() {
        let f = Fundamentals(peRatio: 8)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("估值相对偏低"))
    }

    func testLowPBYieldsBreakNetText() {
        let f = Fundamentals(pbRatio: 0.7)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("破净"))
    }

    func testHighDividendYieldMentioned() {
        let f = Fundamentals(dividendYield: 0.05)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("股息率较高"))
    }

    func testNegativeNetIncomeTrendMentioned() {
        let financials = [
            FinancialPeriod(period: "2022", revenue: 1000, netIncome: 100, grossMargin: 0.45),
            FinancialPeriod(period: "2023", revenue: 800, netIncome: -50, grossMargin: 0.30)
        ]
        let f = Fundamentals(financials: financials)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("净利润为负"))
        XCTAssertTrue(report.fundamentalSummary.contains("营收较上期下滑"))
    }

    func testHealthyGrowthTrendMentioned() {
        let financials = [
            FinancialPeriod(period: "2022", revenue: 1000, netIncome: 100, grossMargin: 0.50),
            FinancialPeriod(period: "2023", revenue: 1200, netIncome: 150, grossMargin: 0.52)
        ]
        let f = Fundamentals(financials: financials)
        let report = generator.generate(candles: [], fundamentals: f)
        XCTAssertTrue(report.fundamentalSummary.contains("营收较上期增长"))
        XCTAssertTrue(report.fundamentalSummary.contains("毛利率健康"))
    }

    func testMissingFundamentalsGracefulText() {
        let report = generator.generate(candles: [], fundamentals: emptyFundamentals())
        XCTAssertEqual(report.fundamentalSummary, "暂无足够基本面数据进行评估。")
    }

    // MARK: - 风险提示（Req 5.1 / 5.4）

    func testMissingFundamentalsRiskNote() {
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(report.riskNotes.contains { $0.contains("缺少基本面数据") })
    }

    func testInsufficientCandlesRiskNote() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5])
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(report.riskNotes.contains { $0.contains("K 线样本较少") })
    }

    func testDataDelayRiskNoteAlwaysPresent() {
        let candles = makeCandles(closes: (1...60).map(Double.init))
        let f = Fundamentals(peRatio: 20)
        let report = generator.generate(candles: candles, fundamentals: f)
        XCTAssertTrue(report.riskNotes.contains { $0.contains("可能存在延迟") })
    }

    func testHighVolatilityRiskNote() {
        // 构造高波动序列：收盘价在两值间大幅震荡。
        let closes = (0..<40).map { $0 % 2 == 0 ? 100.0 : 130.0 }
        let candles = makeCandles(closes: closes)
        let report = generator.generate(candles: candles, fundamentals: emptyFundamentals())
        XCTAssertTrue(report.riskNotes.contains { $0.contains("价格波动较大") })
    }

    // MARK: - 报告结构完整性（Req 5.1）

    func testReportContainsThreeSectionsAndDisclaimer() {
        let candles = makeCandles(closes: (1...60).map(Double.init))
        let f = Fundamentals(peRatio: 30, pbRatio: 2, dividendYield: 0.01,
                             financials: [FinancialPeriod(period: "2023", revenue: 1000, netIncome: 200, grossMargin: 0.45)])
        let report = generator.generate(candles: candles, fundamentals: f)

        // 三段内容 + 免责声明齐备。
        XCTAssertFalse(report.technicalSignals.isEmpty, "应包含技术信号")
        XCTAssertFalse(report.fundamentalSummary.isEmpty, "应包含基本面评估")
        XCTAssertFalse(report.riskNotes.isEmpty, "应包含风险提示")
        XCTAssertFalse(report.disclaimer.isEmpty, "应包含免责声明")
    }

    // MARK: - Codable

    func testReportIsCodable() throws {
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let report = generator.generate(candles: candles, fundamentals: Fundamentals(peRatio: 22))
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(AnalysisReport.self, from: data)
        XCTAssertEqual(decoded, report)
    }
}
