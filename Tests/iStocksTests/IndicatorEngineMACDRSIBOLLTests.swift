//
//  IndicatorEngineMACDRSIBOLLTests.swift
//  iStocksTests
//
//  IndicatorEngine.macd / .rsi / .boll 的单元测试（任务 3.2 的基础正确性验证）。
//  这里覆盖已知数值的合理性检查（sanity checks）与关键边界；完整的属性测试
//  （Property 1 长度一致性、Property 2 RSI∈[0,100]、Property 3 BOLL 带序）见任务 3.3。
//
//  _Requirements: 3.2_
//

import XCTest
@testable import Models
@testable import Domain

final class IndicatorEngineMACDRSIBOLLTests: XCTestCase {

    // MARK: - 辅助

    /// 仅关注 close 的测试辅助方法，其余字段填充占位值。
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

    /// 参考实现：对纯数值序列计算 EMA（种子为前 period 项 SMA），用于交叉验证 MACD。
    private func referenceEMA(_ values: [Double], period: Int) -> [Double?] {
        let count = values.count
        var result = [Double?](repeating: nil, count: count)
        guard period > 0, count > 0, period <= count else { return result }
        let k = 2.0 / (Double(period) + 1.0)
        var prev = values[0..<period].reduce(0, +) / Double(period)
        result[period - 1] = prev
        if period < count {
            for i in period..<count {
                prev = values[i] * k + prev * (1 - k)
                result[i] = prev
            }
        }
        return result
    }

    // MARK: - MACD

    func testMACDLengthEqualsInput() {
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let (macd, signal, hist) = IndicatorEngine.macd(candles)
        XCTAssertEqual(macd.count, candles.count)
        XCTAssertEqual(signal.count, candles.count)
        XCTAssertEqual(hist.count, candles.count)
    }

    func testMACDDIFEqualsEMA12MinusEMA26() {
        // DIF = EMA(12) - EMA(26)，与参考 EMA 逐点比对。
        let closes = (1...60).map { Double($0) + sin(Double($0)) }
        let candles = makeCandles(closes: closes)
        let (macd, _, _) = IndicatorEngine.macd(candles)

        let ema12 = referenceEMA(closes, period: 12)
        let ema26 = referenceEMA(closes, period: 26)
        for i in 0..<closes.count {
            if let f = ema12[i], let s = ema26[i] {
                XCTAssertNotNil(macd[i])
                XCTAssertEqual(macd[i]!, f - s, accuracy: 1e-9, "DIF 索引 \(i) 不匹配")
            } else {
                XCTAssertNil(macd[i], "索引 \(i) 应为 nil")
            }
        }
    }

    func testMACDFirstValidIndices() {
        // DIF 最早在索引 25（EMA26 就绪），DEA 最早在索引 25 + 8 = 33。
        let candles = makeCandles(closes: (1...40).map(Double.init))
        let (macd, signal, hist) = IndicatorEngine.macd(candles)

        for i in 0..<25 { XCTAssertNil(macd[i], "DIF 索引 \(i) 应为 nil") }
        XCTAssertNotNil(macd[25], "DIF 索引 25 应有值")

        for i in 0..<33 { XCTAssertNil(signal[i], "DEA 索引 \(i) 应为 nil") }
        XCTAssertNotNil(signal[33], "DEA 索引 33 应有值")

        // hist 有效性与 signal 对齐。
        for i in 0..<33 { XCTAssertNil(hist[i]) }
        XCTAssertNotNil(hist[33])
    }

    func testMACDHistEqualsDIFMinusDEA() {
        let candles = makeCandles(closes: (1...50).map { Double($0) * 1.3 })
        let (macd, signal, hist) = IndicatorEngine.macd(candles)
        for i in 0..<candles.count {
            if let d = macd[i], let s = signal[i] {
                XCTAssertNotNil(hist[i])
                XCTAssertEqual(hist[i]!, d - s, accuracy: 1e-9, "hist 索引 \(i) 不匹配")
            } else {
                XCTAssertNil(hist[i], "hist 索引 \(i) 应为 nil")
            }
        }
    }

    func testMACDConstantSeriesIsZero() {
        // 常数序列：EMA 恒等于常数 -> DIF/DEA/柱 全为 0（在有效区）。
        let candles = makeCandles(closes: Array(repeating: 100.0, count: 40))
        let (macd, signal, hist) = IndicatorEngine.macd(candles)
        XCTAssertEqual(macd[25]!, 0.0, accuracy: 1e-9)
        XCTAssertEqual(signal[33]!, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hist[33]!, 0.0, accuracy: 1e-9)
    }

    func testMACDEmptyInput() {
        let (macd, signal, hist) = IndicatorEngine.macd([])
        XCTAssertTrue(macd.isEmpty)
        XCTAssertTrue(signal.isEmpty)
        XCTAssertTrue(hist.isEmpty)
    }

    func testMACDInsufficientDataAllNil() {
        // 少于 26 根 -> EMA26 全 nil -> 全部 nil，但长度保持。
        let candles = makeCandles(closes: (1...20).map(Double.init))
        let (macd, signal, hist) = IndicatorEngine.macd(candles)
        XCTAssertEqual(macd.count, 20)
        XCTAssertTrue(macd.allSatisfy { $0 == nil })
        XCTAssertTrue(signal.allSatisfy { $0 == nil })
        XCTAssertTrue(hist.allSatisfy { $0 == nil })
    }

    // MARK: - RSI

    func testRSILengthEqualsInput() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(IndicatorEngine.rsi(candles, period: 3).count, candles.count)
    }

    func testRSIMonotonicIncreasingIs100() {
        // 严格递增序列：无下跌 -> avgLoss = 0 -> RSI = 100。
        let candles = makeCandles(closes: [1, 2, 3, 4, 5, 6, 7])
        let result = IndicatorEngine.rsi(candles, period: 3)
        for i in 3..<result.count {
            XCTAssertEqual(result[i]!, 100.0, accuracy: 1e-9, "索引 \(i) 应为 100")
        }
    }

    func testRSIMonotonicDecreasingIs0() {
        // 严格递减序列：无上涨 -> avgGain = 0 -> RSI = 0。
        let candles = makeCandles(closes: [7, 6, 5, 4, 3, 2, 1])
        let result = IndicatorEngine.rsi(candles, period: 3)
        for i in 3..<result.count {
            XCTAssertEqual(result[i]!, 0.0, accuracy: 1e-9, "索引 \(i) 应为 0")
        }
    }

    func testRSIConstantSeriesIs100() {
        // 横盘（无涨无跌）：avgLoss = 0，按惯例记为 100（不触发除零）。
        let candles = makeCandles(closes: Array(repeating: 50.0, count: 8))
        let result = IndicatorEngine.rsi(candles, period: 4)
        for i in 4..<result.count {
            XCTAssertEqual(result[i]!, 100.0, accuracy: 1e-9)
        }
    }

    func testRSIKnownValueWilder() {
        // 使用经典 Wilder 数据集的前段做已知值校验。
        // closes 差分：+1,-1,+1,-1,... 交替，period=2 时首个 RSI 落在索引 2。
        let closes: [Double] = [10, 11, 10, 11, 10, 11]
        let candles = makeCandles(closes: closes)
        let result = IndicatorEngine.rsi(candles, period: 2)
        // 前 2 个为 nil。
        XCTAssertNil(result[0])
        XCTAssertNil(result[1])
        // 索引 2：gains=[_,1,0], losses=[_,0,1] -> avgGain=0.5, avgLoss=0.5 -> RS=1 -> RSI=50。
        XCTAssertEqual(result[2]!, 50.0, accuracy: 1e-9)
        // 所有有效值恒在 [0,100]。
        for v in result.compactMap({ $0 }) {
            XCTAssertGreaterThanOrEqual(v, 0.0)
            XCTAssertLessThanOrEqual(v, 100.0)
        }
    }

    func testRSIWithinBounds() {
        let closes: [Double] = [44, 44.34, 44.09, 44.15, 43.61, 44.33, 44.83, 45.10, 45.42, 45.84, 46.08, 45.89, 46.03, 45.61, 46.28, 46.28]
        let candles = makeCandles(closes: closes)
        let result = IndicatorEngine.rsi(candles, period: 14)
        for v in result.compactMap({ $0 }) {
            XCTAssertGreaterThanOrEqual(v, 0.0)
            XCTAssertLessThanOrEqual(v, 100.0)
        }
        // 索引 14 应有首个有效值。
        XCTAssertNotNil(result[14])
    }

    func testRSIEmptyInput() {
        XCTAssertTrue(IndicatorEngine.rsi([], period: 14).isEmpty)
    }

    func testRSIPeriodZeroAllNil() {
        let candles = makeCandles(closes: [1, 2, 3, 4])
        XCTAssertTrue(IndicatorEngine.rsi(candles, period: 0).allSatisfy { $0 == nil })
    }

    func testRSINegativePeriodAllNil() {
        let candles = makeCandles(closes: [1, 2, 3, 4])
        XCTAssertTrue(IndicatorEngine.rsi(candles, period: -3).allSatisfy { $0 == nil })
    }

    func testRSIInsufficientDataAllNil() {
        // 需要 period + 1 个点；此处 count == period -> 全 nil。
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.rsi(candles, period: 3)
        XCTAssertEqual(result.count, 3)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }

    // MARK: - BOLL

    func testBOLLLengthEqualsInput() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5, 6])
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 3)
        XCTAssertEqual(upper.count, candles.count)
        XCTAssertEqual(mid.count, candles.count)
        XCTAssertEqual(lower.count, candles.count)
    }

    func testBOLLMidEqualsSMA() {
        let candles = makeCandles(closes: [2, 4, 6, 8, 10])
        let (_, mid, _) = IndicatorEngine.boll(candles, period: 3)
        let ma = IndicatorEngine.ma(candles, period: 3)
        for i in 0..<candles.count {
            switch (mid[i], ma[i]) {
            case let (m?, a?):
                XCTAssertEqual(m, a, accuracy: 1e-9, "中轨应等于 SMA，索引 \(i)")
            case (nil, nil):
                break
            default:
                XCTFail("中轨与 SMA 的 nil 状态应一致，索引 \(i)")
            }
        }
    }

    func testBOLLKnownStdDev() {
        // 窗口 [2,4,6]：mean=4，总体方差=((−2)²+0²+2²)/3=8/3，σ=√(8/3)≈1.632993…
        let candles = makeCandles(closes: [2, 4, 6])
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 3, k: 2.0)
        let std = (8.0 / 3.0).squareRoot()
        XCTAssertEqual(mid[2]!, 4.0, accuracy: 1e-9)
        XCTAssertEqual(upper[2]!, 4.0 + 2.0 * std, accuracy: 1e-9)
        XCTAssertEqual(lower[2]!, 4.0 - 2.0 * std, accuracy: 1e-9)
    }

    func testBOLLBandOrderingHolds() {
        // Property 3 的具体化：任意有效点 lower <= mid <= upper。
        let closes: [Double] = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9]
        let candles = makeCandles(closes: closes)
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 5)
        for i in 0..<candles.count {
            if let u = upper[i], let m = mid[i], let l = lower[i] {
                XCTAssertLessThanOrEqual(l, m, "lower <= mid 应成立，索引 \(i)")
                XCTAssertLessThanOrEqual(m, u, "mid <= upper 应成立，索引 \(i)")
            } else {
                // 三分量的 nil 状态应一致。
                XCTAssertNil(upper[i])
                XCTAssertNil(mid[i])
                XCTAssertNil(lower[i])
            }
        }
    }

    func testBOLLConstantSeriesZeroWidth() {
        // 常数序列 σ = 0 -> upper == mid == lower。
        let candles = makeCandles(closes: Array(repeating: 20.0, count: 6))
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 3)
        for i in 2..<candles.count {
            XCTAssertEqual(upper[i]!, 20.0, accuracy: 1e-9)
            XCTAssertEqual(mid[i]!, 20.0, accuracy: 1e-9)
            XCTAssertEqual(lower[i]!, 20.0, accuracy: 1e-9)
        }
    }

    func testBOLLEmptyInput() {
        let (upper, mid, lower) = IndicatorEngine.boll([], period: 3)
        XCTAssertTrue(upper.isEmpty)
        XCTAssertTrue(mid.isEmpty)
        XCTAssertTrue(lower.isEmpty)
    }

    func testBOLLPeriodZeroAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 0)
        XCTAssertTrue(upper.allSatisfy { $0 == nil })
        XCTAssertTrue(mid.allSatisfy { $0 == nil })
        XCTAssertTrue(lower.allSatisfy { $0 == nil })
    }

    func testBOLLPeriodGreaterThanCountAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let (upper, mid, lower) = IndicatorEngine.boll(candles, period: 5)
        XCTAssertEqual(upper.count, 3)
        XCTAssertTrue(upper.allSatisfy { $0 == nil })
        XCTAssertTrue(mid.allSatisfy { $0 == nil })
        XCTAssertTrue(lower.allSatisfy { $0 == nil })
    }
}
