//
//  IndicatorEnginePropertyTests.swift
//  iStocksTests
//
//  IndicatorEngine 的属性测试（任务 3.3），对应设计文档「Correctness Properties」：
//   - Property 1（指标长度一致性）：任意指标输出数组长度 = 输入 K 线数量。
//   - Property 2（RSI 有界性）：∀ 输入，非 nil 的 RSI ∈ [0, 100]。
//   - Property 3（BOLL 带序）：∀ 三分量均非 nil 的点，lower ≤ mid ≤ upper。
//   - Property 4（MA 均值正确性）：∀ 完整窗口，MA[i] = 该窗口收盘价算术平均（浮点容差内）。
//
//  这些性质针对既有的正确实现（feature spec，非 bugfix），故属性测试应全部通过。
//  使用工程内置的零依赖属性测试工具（Gen / forAll，见 PropertyTesting/PropertyTesting.swift）。
//
//  _Requirements: 3.2_
//

import XCTest
@testable import Models
@testable import Domain

final class IndicatorEnginePropertyTests: XCTestCase {

    // MARK: - 生成器（Generators）

    /// 生成一根「结构合法」的 K 线：high ≥ max(open, close)，low ≤ min(open, close)，volume ≥ 0。
    ///
    /// 指标引擎仅消费 `close`，但我们仍生成自洽的开高低收，使样本更贴近真实数据。
    /// 收盘价刻意覆盖较宽区间 [1, 1000]，以放大浮点误差、增强 Property 4 的说服力。
    private static let candleGen = Gen<Candle> { rng in
        let close = Double.random(in: 1.0...1000.0, using: &rng)
        let open = Double.random(in: 1.0...1000.0, using: &rng)
        let high = max(open, close) + Double.random(in: 0.0...50.0, using: &rng)
        let low = max(0.0, min(open, close) - Double.random(in: 0.0...50.0, using: &rng))
        let volume = Double.random(in: 0.0...1_000_000.0, using: &rng)
        let date = Date(timeIntervalSince1970: Double.random(in: 0.0...1_000_000.0, using: &rng))
        return Candle(date: date, open: open, high: high, low: low, close: close, volume: volume)
    }

    /// 指标输入样本：任意长度的 K 线序列（含空序列）与任意正周期。
    private struct IndicatorInput: CustomStringConvertible {
        let candles: [Candle]
        let period: Int

        var description: String {
            "IndicatorInput(count: \(candles.count), period: \(period), closes: \(candles.map { $0.close }))"
        }
    }

    /// 组合生成器：K 线数量 ∈ [0, 120]，周期 ∈ [1, 30]。
    /// 覆盖 period > count（数据不足，应全 nil）、period == count、period < count 等各种关系。
    private static let inputGen = Gen<IndicatorInput> { rng in
        let candles = Gen.array(of: candleGen, count: 0...120).generate(&rng)
        let period = Gen.int(in: 1...30).generate(&rng)
        return IndicatorInput(candles: candles, period: period)
    }

    /// 迭代次数：兼顾覆盖率与运行时间。
    private static let iterations = 200

    // MARK: - Property 1：指标长度一致性
    //
    // 任意 K 线序列与任意周期下，每个指标（ma / ema / macd 三分量 / rsi / boll 三分量）
    // 的输出数组长度都必须等于输入 K 线数量。
    //
    // **Validates: Requirements 3.2**
    func testProperty1_OutputLengthEqualsInputCount() {
        forAll(iterations: Self.iterations, Self.inputGen) { input in
            let n = input.candles.count
            let p = input.period

            let ma = IndicatorEngine.ma(input.candles, period: p)
            let ema = IndicatorEngine.ema(input.candles, period: p)
            let (macd, signal, hist) = IndicatorEngine.macd(input.candles)
            let rsi = IndicatorEngine.rsi(input.candles, period: p)
            let (upper, mid, lower) = IndicatorEngine.boll(input.candles, period: p)

            return ma.count == n
                && ema.count == n
                && macd.count == n
                && signal.count == n
                && hist.count == n
                && rsi.count == n
                && upper.count == n
                && mid.count == n
                && lower.count == n
        }
    }

    // MARK: - Property 2：RSI 有界性
    //
    // 任意输入下，所有非 nil 的 RSI 值都必须落在 [0, 100]（含端点）。
    // 使用极小的浮点容差以吸收数值噪声。
    //
    // **Validates: Requirements 3.2**
    func testProperty2_RSIWithinZeroToHundred() {
        let epsilon = 1e-9
        forAll(iterations: Self.iterations, Self.inputGen) { input in
            let rsi = IndicatorEngine.rsi(input.candles, period: input.period)
            for case let value? in rsi {
                if value < -epsilon || value > 100.0 + epsilon {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Property 3：BOLL 带序
    //
    // 任意输入下，在三分量（upper / mid / lower）均非 nil 的每个索引处，
    // 必须满足 lower ≤ mid ≤ upper。
    //
    // **Validates: Requirements 3.2**
    func testProperty3_BollingerBandOrdering() {
        let epsilon = 1e-9
        forAll(iterations: Self.iterations, Self.inputGen) { input in
            let (upper, mid, lower) = IndicatorEngine.boll(input.candles, period: input.period)
            for i in 0..<upper.count {
                guard let u = upper[i], let m = mid[i], let l = lower[i] else { continue }
                if !(l <= m + epsilon && m <= u + epsilon) {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Property 4：MA 均值正确性
    //
    // 任意输入下，对每个完整窗口（MA[i] 非 nil），MA[i] 必须等于最近 period 个收盘价的
    // 算术平均（在相对浮点容差内）。引擎使用滑动窗口和递推，故用相对容差吸收累积误差。
    //
    // **Validates: Requirements 3.2**
    func testProperty4_MovingAverageEqualsArithmeticMean() {
        let relativeTolerance = 1e-9
        forAll(iterations: Self.iterations, Self.inputGen) { input in
            let period = input.period
            let closes = input.candles.map { $0.close }
            let ma = IndicatorEngine.ma(input.candles, period: period)

            for i in 0..<ma.count {
                guard let actual = ma[i] else { continue }
                // 非 nil 意味着 i 处存在完整窗口 [i - period + 1, i]。
                let window = closes[(i - period + 1)...i]
                let expected = window.reduce(0.0, +) / Double(period)
                let allowed = relativeTolerance * max(1.0, abs(expected))
                if abs(actual - expected) > allowed {
                    return false
                }
            }
            return true
        }
    }
}
