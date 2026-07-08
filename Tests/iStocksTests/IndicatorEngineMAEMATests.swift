//
//  IndicatorEngineMAEMATests.swift
//  iStocksTests
//
//  IndicatorEngine.ma / .ema 的单元测试（任务 3.1 的基础正确性验证）。
//  完整的属性测试（Property 1 长度一致性、Property 4 MA 均值正确性等）见任务 3.3。
//
//  _Requirements: 3.2_
//

import XCTest
@testable import Models
@testable import Domain

final class IndicatorEngineMAEMATests: XCTestCase {

    // MARK: - 辅助：由收盘价数组构造 K 线序列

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

    /// 比较两个 `[Double?]`，在给定容差内相等。
    private func assertApproximatelyEqual(
        _ actual: [Double?],
        _ expected: [Double?],
        accuracy: Double = 1e-9,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.count, expected.count, "长度应一致", file: file, line: line)
        for (i, pair) in zip(actual, expected).enumerated() {
            switch (pair.0, pair.1) {
            case let (a?, e?):
                XCTAssertEqual(a, e, accuracy: accuracy, "索引 \(i) 数值不匹配", file: file, line: line)
            case (nil, nil):
                break
            default:
                XCTFail("索引 \(i) nil 状态不一致：actual=\(String(describing: pair.0)) expected=\(String(describing: pair.1))", file: file, line: line)
            }
        }
    }

    // MARK: - MA 基础用例

    func testMAKnownValues() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5])
        let result = IndicatorEngine.ma(candles, period: 3)
        // 前两个不足窗口 -> nil；随后为 3 元素均值。
        assertApproximatelyEqual(result, [nil, nil, 2.0, 3.0, 4.0])
    }

    func testMALengthEqualsInput() {
        let candles = makeCandles(closes: [10, 20, 30, 40, 50, 60])
        XCTAssertEqual(IndicatorEngine.ma(candles, period: 2).count, candles.count)
    }

    func testMAPeriodOneEqualsCloses() {
        let candles = makeCandles(closes: [7, 8, 9])
        assertApproximatelyEqual(IndicatorEngine.ma(candles, period: 1), [7, 8, 9])
    }

    func testMAFullWindowEqualsMeanOfLastPeriodCloses() {
        // Property 4 的具体化：完整窗口处 MA 等于对应区间算术平均。
        let closes: [Double] = [3, 1, 4, 1, 5, 9, 2, 6]
        let candles = makeCandles(closes: closes)
        let period = 4
        let result = IndicatorEngine.ma(candles, period: period)
        for i in (period - 1)..<closes.count {
            let window = closes[(i - period + 1)...i]
            let mean = window.reduce(0, +) / Double(period)
            XCTAssertEqual(result[i]!, mean, accuracy: 1e-9)
        }
    }

    // MARK: - MA 边界

    func testMAEmptyInput() {
        XCTAssertTrue(IndicatorEngine.ma([], period: 3).isEmpty)
    }

    func testMAPeriodZeroReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.ma(candles, period: 0)
        XCTAssertEqual(result.count, 3)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }

    func testMANegativePeriodReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.ma(candles, period: -2)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }

    func testMAPeriodGreaterThanCountReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.ma(candles, period: 5)
        XCTAssertEqual(result.count, 3)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }

    func testMAPeriodEqualsCountHasSingleValue() {
        let candles = makeCandles(closes: [2, 4, 6])
        let result = IndicatorEngine.ma(candles, period: 3)
        assertApproximatelyEqual(result, [nil, nil, 4.0])
    }

    // MARK: - EMA 基础用例

    func testEMASeedIsSMAOfFirstPeriod() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5])
        let period = 3
        let result = IndicatorEngine.ema(candles, period: period)
        // 索引 0、1 不足窗口 -> nil。
        XCTAssertNil(result[0])
        XCTAssertNil(result[1])
        // 种子 = (1+2+3)/3 = 2。
        XCTAssertEqual(result[2]!, 2.0, accuracy: 1e-9)
    }

    func testEMAKnownRecursion() {
        let candles = makeCandles(closes: [1, 2, 3, 4, 5])
        let period = 3
        let k = 2.0 / (Double(period) + 1.0) // 0.5
        var expected = [Double?](repeating: nil, count: 5)
        expected[2] = 2.0
        expected[3] = 4.0 * k + 2.0 * (1 - k)          // = 3.0
        expected[4] = 5.0 * k + expected[3]! * (1 - k) // = 4.0
        assertApproximatelyEqual(IndicatorEngine.ema(candles, period: period), expected)
    }

    func testEMAConstantSeriesEqualsConstant() {
        // EMA 对常数序列应恒等于该常数（设计文档中 EMA 收敛性质的具体化）。
        let candles = makeCandles(closes: Array(repeating: 42.0, count: 10))
        let result = IndicatorEngine.ema(candles, period: 4)
        for i in 0..<result.count {
            if i < 3 {
                XCTAssertNil(result[i])
            } else {
                XCTAssertEqual(result[i]!, 42.0, accuracy: 1e-9)
            }
        }
    }

    func testEMALengthEqualsInput() {
        let candles = makeCandles(closes: [10, 20, 30, 40, 50, 60])
        XCTAssertEqual(IndicatorEngine.ema(candles, period: 3).count, candles.count)
    }

    func testEMAPeriodOneEqualsCloses() {
        // period = 1 时 k = 1，EMA 退化为收盘价本身。
        let candles = makeCandles(closes: [7, 8, 9])
        assertApproximatelyEqual(IndicatorEngine.ema(candles, period: 1), [7, 8, 9])
    }

    // MARK: - EMA 边界

    func testEMAEmptyInput() {
        XCTAssertTrue(IndicatorEngine.ema([], period: 3).isEmpty)
    }

    func testEMAPeriodZeroReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.ema(candles, period: 0)
        XCTAssertEqual(result.count, 3)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }

    func testEMANegativePeriodReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        XCTAssertTrue(IndicatorEngine.ema(candles, period: -1).allSatisfy { $0 == nil })
    }

    func testEMAPeriodGreaterThanCountReturnsAllNil() {
        let candles = makeCandles(closes: [1, 2, 3])
        let result = IndicatorEngine.ema(candles, period: 10)
        XCTAssertEqual(result.count, 3)
        XCTAssertTrue(result.allSatisfy { $0 == nil })
    }
}
