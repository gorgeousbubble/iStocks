//
//  IndicatorEngine.swift
//  iStocks — Domain 层
//
//  技术指标引擎：基于 K 线（Candle）序列在本地计算 MA/EMA/MACD/RSI/BOLL 等指标。
//  所有方法均为纯函数、无副作用，输出数组长度恒等于输入 K 线数量（不足窗口处为 nil），
//  便于用属性测试验证正确性（对应设计文档 Correctness Property 1–4）。
//
//  本文件实现 MA / EMA（任务 3.1）与 MACD / RSI / BOLL（任务 3.2）。
//
//  约定（对应设计文档 Correctness Property 1–4）：
//   - 所有输出数组长度恒等于输入 K 线数量（Property 1）。
//   - RSI 恒落在 [0, 100] 或为 nil（Property 2）。
//   - BOLL 恒满足 lower ≤ mid ≤ upper（Property 3）。
//   - 数据不足以计算指标的位置一律返回 nil，且在返回的多元组各分量中保持一致。
//
//  _Requirements: 3.2_
//

import Foundation
import Models

/// 技术指标计算引擎。
///
/// 采用无状态的静态方法形式，输入为一段按时间升序排列的 `Candle` 序列，
/// 输出为与输入等长的 `[Double?]`：在窗口数据不足以计算指标的位置返回 `nil`，
/// 其余位置返回对应指标值。
public enum IndicatorEngine {

    // MARK: - 简单移动平均（MA / SMA）

    /// 计算简单移动平均线（Simple Moving Average）。
    ///
    /// 对第 `i` 个位置，若其可向前取满 `period` 个收盘价（即 `i >= period - 1`），
    /// 则 `MA[i]` 为最近 `period` 个收盘价的算术平均；否则为 `nil`。
    ///
    /// - Parameters:
    ///   - candles: 按时间升序排列的 K 线序列。
    ///   - period: 移动平均窗口长度，必须为正整数。
    /// - Returns: 与 `candles` 等长的数组；不足窗口的位置为 `nil`。
    ///   当 `period <= 0` 或 `candles` 为空时，返回与输入等长的全 `nil` 数组。
    public static func ma(_ candles: [Candle], period: Int) -> [Double?] {
        let count = candles.count
        var result = [Double?](repeating: nil, count: count)

        // 边界处理：非法窗口、空输入、窗口超过数据量 → 全 nil。
        guard period > 0, count > 0, period <= count else {
            return result
        }

        let closes = candles.map { $0.close }

        // 使用滑动窗口和（running sum）在 O(n) 时间内计算，避免重复求和。
        var windowSum = 0.0
        for i in 0..<count {
            windowSum += closes[i]
            if i >= period {
                windowSum -= closes[i - period]
            }
            if i >= period - 1 {
                result[i] = windowSum / Double(period)
            }
        }

        return result
    }

    // MARK: - 指数移动平均（EMA）

    /// 计算指数移动平均线（Exponential Moving Average）。
    ///
    /// 平滑系数 `k = 2 / (period + 1)`。首个有效 EMA 落在索引 `period - 1` 处，
    /// 以前 `period` 个收盘价的简单移动平均（SMA）作为种子；此后按
    /// `EMA[i] = close[i] * k + EMA[i-1] * (1 - k)` 递推。索引 `period - 1`
    /// 之前的位置数据不足，返回 `nil`。
    ///
    /// - Parameters:
    ///   - candles: 按时间升序排列的 K 线序列。
    ///   - period: EMA 周期，必须为正整数。
    /// - Returns: 与 `candles` 等长的数组；`period - 1` 之前的位置为 `nil`。
    ///   当 `period <= 0` 或 `candles` 为空、或 `period > count` 时，返回全 `nil` 数组。
    public static func ema(_ candles: [Candle], period: Int) -> [Double?] {
        // 复用纯数值序列的 EMA 实现，避免逻辑重复。
        return ema(values: candles.map { $0.close }, period: period)
    }

    // MARK: - MACD（DIF / DEA / 柱）

    /// 计算 MACD 指标（Moving Average Convergence Divergence）。
    ///
    /// 采用业界标准参数（快线 12、慢线 26、信号线 9）：
    ///   - `DIF`（快慢线差，即返回的 `macd`）= `EMA(12) − EMA(26)`；
    ///   - `DEA`（信号线，即返回的 `signal`）= `DIF` 序列的 `EMA(9)`；
    ///   - 柱状值（`hist`）= `DIF − DEA`。
    ///
    /// > 说明：柱状值这里采用 `DIF − DEA` 约定（部分行情软件会额外乘以 2 放大显示，
    /// > 本实现不做放大，保持与差值一致，便于测试与下游一致解读）。
    ///
    /// `DIF` 需要 `EMA(26)` 存在，故最早出现在索引 25；`DEA` 是在 `DIF` 有效段上再取
    /// `EMA(9)`，故最早出现在索引 `25 + 8 = 33`。数据不足的位置在三个返回分量中一律为 `nil`。
    ///
    /// - Parameter candles: 按时间升序排列的 K 线序列。
    /// - Returns: 三个与 `candles` 等长的数组 `(macd, signal, hist)`；不足处为 `nil`。
    public static func macd(_ candles: [Candle]) -> (macd: [Double?], signal: [Double?], hist: [Double?]) {
        let count = candles.count
        var difOut = [Double?](repeating: nil, count: count)
        var deaOut = [Double?](repeating: nil, count: count)
        var histOut = [Double?](repeating: nil, count: count)

        guard count > 0 else {
            return (difOut, deaOut, histOut)
        }

        let closes = candles.map { $0.close }
        let fastPeriod = 12
        let slowPeriod = 26
        let signalPeriod = 9

        let ema12 = ema(values: closes, period: fastPeriod)
        let ema26 = ema(values: closes, period: slowPeriod)

        // DIF：两条 EMA 均有效处才有值。
        for i in 0..<count {
            if let fast = ema12[i], let slow = ema26[i] {
                difOut[i] = fast - slow
            }
        }

        // 收集 DIF 的有效（非 nil）连续区段，用于对其求 EMA(9)。
        let validDifIndices = difOut.indices.filter { difOut[$0] != nil }
        guard !validDifIndices.isEmpty else {
            return (difOut, deaOut, histOut)
        }
        let validDif = validDifIndices.map { difOut[$0]! }

        // DEA = DIF 的 EMA(9)，再映射回原始索引位置。
        let deaOnValid = ema(values: validDif, period: signalPeriod)
        for (offset, index) in validDifIndices.enumerated() {
            if let dea = deaOnValid[offset] {
                deaOut[index] = dea
                // 柱 = DIF − DEA（此处 DIF 必然存在）。
                histOut[index] = difOut[index]! - dea
            }
        }

        return (difOut, deaOut, histOut)
    }

    // MARK: - RSI（相对强弱指标）

    /// 计算 RSI（Relative Strength Index），采用 Wilder 平滑法。
    ///
    /// 计算步骤：
    ///   1. 取相邻收盘价差分，得到每期涨幅（gain）与跌幅（loss，取绝对值）。
    ///   2. 首个平均涨/跌幅为前 `period` 期的算术平均，落在索引 `period`。
    ///   3. 此后按 Wilder 平滑递推：
    ///      `avg = (prevAvg * (period − 1) + current) / period`。
    ///   4. `RS = avgGain / avgLoss`，`RSI = 100 − 100 / (1 + RS)`。
    ///
    /// 边界处理（避免除零）：
    ///   - 当 `avgLoss == 0`（区间内无下跌）时，`RSI = 100`；
    ///   - 当 `avgGain == 0`（区间内无上涨）时，`RSI = 0`。
    ///
    /// 计算 RSI 至少需要 `period + 1` 个收盘价，故最早有效值在索引 `period`；
    /// 之前的位置返回 `nil`。返回值恒落在 `[0, 100]`（Property 2）。
    ///
    /// - Parameters:
    ///   - candles: 按时间升序排列的 K 线序列。
    ///   - period: RSI 周期，必须为正整数。
    /// - Returns: 与 `candles` 等长的数组；不足窗口处为 `nil`。
    ///   当 `period <= 0`、`candles` 为空或收盘价数量不足 `period + 1` 时，返回全 `nil` 数组。
    public static func rsi(_ candles: [Candle], period: Int) -> [Double?] {
        let count = candles.count
        var result = [Double?](repeating: nil, count: count)

        // 需要 period 期差分 → 至少 period + 1 个收盘价。
        guard period > 0, count > period else {
            return result
        }

        let closes = candles.map { $0.close }

        // 逐期涨跌幅（长度 count - 1，changes[i] 对应 closes[i+1] - closes[i]）。
        var gains = [Double](repeating: 0, count: count)
        var losses = [Double](repeating: 0, count: count)
        for i in 1..<count {
            let delta = closes[i] - closes[i - 1]
            if delta > 0 {
                gains[i] = delta
            } else if delta < 0 {
                losses[i] = -delta
            }
        }

        // 首个平均涨/跌幅：前 period 期（索引 1...period）的算术平均。
        var avgGain = 0.0
        var avgLoss = 0.0
        for i in 1...period {
            avgGain += gains[i]
            avgLoss += losses[i]
        }
        avgGain /= Double(period)
        avgLoss /= Double(period)

        result[period] = rsiValue(avgGain: avgGain, avgLoss: avgLoss)

        // Wilder 平滑递推。
        if period + 1 < count {
            for i in (period + 1)..<count {
                avgGain = (avgGain * Double(period - 1) + gains[i]) / Double(period)
                avgLoss = (avgLoss * Double(period - 1) + losses[i]) / Double(period)
                result[i] = rsiValue(avgGain: avgGain, avgLoss: avgLoss)
            }
        }

        return result
    }

    // MARK: - BOLL（布林带）

    /// 计算布林带（Bollinger Bands）。
    ///
    ///   - 中轨 `mid` = `period` 期收盘价的简单移动平均（SMA）；
    ///   - 上轨 `upper` = `mid + k · σ`；
    ///   - 下轨 `lower` = `mid − k · σ`。
    ///
    /// 其中 `σ` 为该窗口收盘价的总体标准差（population standard deviation），
    /// `k` 为带宽系数，默认 2。由于 `σ ≥ 0` 且 `k ≥ 0`，恒满足 `lower ≤ mid ≤ upper`
    /// （Property 3）。不足窗口的位置在三个分量中一律为 `nil`。
    ///
    /// - Parameters:
    ///   - candles: 按时间升序排列的 K 线序列。
    ///   - period: 布林带窗口长度，必须为正整数。
    ///   - k: 带宽系数（标准差倍数），默认 2，须为非负。
    /// - Returns: 三个与 `candles` 等长的数组 `(upper, mid, lower)`；不足处为 `nil`。
    ///   当 `period <= 0`、`candles` 为空或 `period > count` 时，返回全 `nil` 数组。
    public static func boll(_ candles: [Candle], period: Int, k: Double = 2.0) -> (upper: [Double?], mid: [Double?], lower: [Double?]) {
        let count = candles.count
        var upper = [Double?](repeating: nil, count: count)
        var mid = [Double?](repeating: nil, count: count)
        var lower = [Double?](repeating: nil, count: count)

        guard period > 0, count > 0, period <= count, k >= 0 else {
            return (upper, mid, lower)
        }

        let closes = candles.map { $0.close }

        for i in (period - 1)..<count {
            let window = closes[(i - period + 1)...i]
            let mean = window.reduce(0, +) / Double(period)
            let variance = window.reduce(0.0) { acc, x in
                let d = x - mean
                return acc + d * d
            } / Double(period)
            let std = variance.squareRoot()

            mid[i] = mean
            upper[i] = mean + k * std
            lower[i] = mean - k * std
        }

        return (upper, mid, lower)
    }

    // MARK: - 私有辅助

    /// 单点 RSI 计算，内聚除零边界处理，保证结果落在 `[0, 100]`。
    private static func rsiValue(avgGain: Double, avgLoss: Double) -> Double {
        if avgLoss == 0 {
            // 无下跌：若也无上涨（横盘），按惯例视为 100（RS→∞）。
            return 100.0
        }
        if avgGain == 0 {
            return 0.0
        }
        let rs = avgGain / avgLoss
        return 100.0 - 100.0 / (1.0 + rs)
    }

    /// 对一段纯数值序列计算 EMA，语义与 `ema(_:period:)` 一致（种子为前 `period` 项 SMA）。
    ///
    /// 供 MACD 复用：先对收盘价、再对 DIF 序列求 EMA。输出长度等于输入；
    /// 索引 `period - 1` 之前为 `nil`。非法参数（`period <= 0`、空输入、`period > count`）返回全 `nil`。
    private static func ema(values: [Double], period: Int) -> [Double?] {
        let count = values.count
        var result = [Double?](repeating: nil, count: count)

        guard period > 0, count > 0, period <= count else {
            return result
        }

        let k = 2.0 / (Double(period) + 1.0)
        let seedIndex = period - 1
        var seed = 0.0
        for i in 0..<period {
            seed += values[i]
        }
        var prev = seed / Double(period)
        result[seedIndex] = prev

        if seedIndex + 1 < count {
            for i in (seedIndex + 1)..<count {
                let value = values[i] * k + prev * (1.0 - k)
                result[i] = value
                prev = value
            }
        }

        return result
    }
}
