//
//  AnalysisReportGenerator.swift
//  iStocks — Domain 层
//
//  深度分析报告生成器（本地规则引擎）。
//
//  消费技术指标（由 `IndicatorEngine` 基于 K 线计算）与基本面数据（`Fundamentals`），
//  套用一组确定性规则，产出结构化的 `AnalysisReport`：技术面信号、基本面评估、
//  风险提示三部分，并**始终**附带固定免责声明（合规要求）。
//
//  设计要点：
//   - 纯函数、无副作用：相同输入恒得到相同报告，便于单元测试。
//   - 数据不足时优雅降级：不产生信号 / 输出「暂无数据」类描述，而非崩溃。
//   - 免责声明恒定存在：即便输入为空，报告也必然携带免责声明（Property：合规）。
//
//  _Requirements: 5.1, 5.2, 5.3, 5.4_
//

import Foundation
import Models

// MARK: - 信号模型

/// 技术信号的多空倾向。
public enum SignalBias: String, Codable, Hashable, Sendable {
    /// 偏多（看涨）。
    case bullish
    /// 偏空（看跌）。
    case bearish
    /// 中性（无明显方向或需谨慎）。
    case neutral

    /// 面向用户的中文展示名。
    public var displayName: String {
        switch self {
        case .bullish: return "偏多"
        case .bearish: return "偏空"
        case .neutral: return "中性"
        }
    }
}

/// 单条技术信号。
///
/// 例如「MACD 金叉」「RSI 超买」，包含简短标题、可读描述与多空倾向。
public struct Signal: Codable, Hashable, Sendable {
    /// 信号标题（如「MACD 金叉」）。
    public let title: String
    /// 信号说明（可读描述，解释含义或触发条件）。
    public let detail: String
    /// 多空倾向。
    public let bias: SignalBias

    public init(title: String, detail: String, bias: SignalBias) {
        self.title = title
        self.detail = detail
        self.bias = bias
    }
}

// MARK: - 报告模型

/// 深度分析报告。
///
/// 由 `AnalysisReportGenerator` 生成，包含技术面信号、基本面评估、风险提示三段，
/// 以及**恒定存在**的免责声明。
public struct AnalysisReport: Codable, Hashable, Sendable {
    /// 技术面信号列表（可为空，表示数据不足以给出信号）。
    public let technicalSignals: [Signal]
    /// 基本面评估（定性描述，缺数据时给出「暂无数据」类文本）。
    public let fundamentalSummary: String
    /// 风险提示列表。
    public let riskNotes: [String]
    /// 固定免责声明（合规要求，恒定存在且非空）。
    public let disclaimer: String

    public init(
        technicalSignals: [Signal],
        fundamentalSummary: String,
        riskNotes: [String],
        disclaimer: String
    ) {
        self.technicalSignals = technicalSignals
        self.fundamentalSummary = fundamentalSummary
        self.riskNotes = riskNotes
        self.disclaimer = disclaimer
    }
}

// MARK: - 报告生成器

/// 深度分析报告生成器（本地确定性规则引擎）。
///
/// 通过 `generate(candles:fundamentals:)` 产出 `AnalysisReport`。所有规则均基于
/// 已计算指标与基本面字段的**最新可用值**，输出稳定、可测试。
public struct AnalysisReportGenerator {

    // MARK: 规则参数（业界常用默认值）

    /// RSI 计算周期。
    private let rsiPeriod: Int
    /// 均线（MA）周期，用于「价格相对均线」判断。
    private let maPeriod: Int
    /// 布林带周期。
    private let bollPeriod: Int
    /// RSI 超买阈值。
    private let rsiOverbought: Double
    /// RSI 超卖阈值。
    private let rsiOversold: Double

    /// 固定免责声明文案（合规要求）。恒定用于每一份报告。
    public static let disclaimer = "本内容仅供参考，不构成投资建议"

    public init(
        rsiPeriod: Int = 14,
        maPeriod: Int = 20,
        bollPeriod: Int = 20,
        rsiOverbought: Double = 70,
        rsiOversold: Double = 30
    ) {
        self.rsiPeriod = rsiPeriod
        self.maPeriod = maPeriod
        self.bollPeriod = bollPeriod
        self.rsiOverbought = rsiOverbought
        self.rsiOversold = rsiOversold
    }

    /// 生成一份结构化深度分析报告。
    ///
    /// - Parameters:
    ///   - candles: 按时间升序排列的 K 线序列（可为空）。
    ///   - fundamentals: 基本面数据（字段可缺失）。
    /// - Returns: 结构化报告；无论输入是否为空，均携带非空免责声明。
    public func generate(candles: [Candle], fundamentals: Fundamentals) -> AnalysisReport {
        let signals = technicalSignals(from: candles)
        let summary = fundamentalAssessment(fundamentals)
        let risks = riskNotes(candles: candles, fundamentals: fundamentals, signals: signals)

        return AnalysisReport(
            technicalSignals: signals,
            fundamentalSummary: summary,
            riskNotes: risks,
            disclaimer: Self.disclaimer
        )
    }

    // MARK: - 技术面信号（Req 5.2）

    /// 基于指标最新值套用规则，产出技术信号，并在末尾附「多空倾向摘要」。
    ///
    /// 数据不足以计算任何指标时返回空数组（不崩溃）。
    private func technicalSignals(from candles: [Candle]) -> [Signal] {
        guard !candles.isEmpty else { return [] }

        var signals: [Signal] = []
        let latestClose = candles.last!.close

        // MACD 金叉 / 死叉：比较 DIF 与 DEA 最近一次的交叉方向。
        let (dif, dea, _) = IndicatorEngine.macd(candles)
        if let cross = detectMACDCross(dif: dif, dea: dea) {
            switch cross {
            case .golden:
                signals.append(Signal(
                    title: "MACD 金叉",
                    detail: "DIF 上穿 DEA，短期动能转强，偏多信号。",
                    bias: .bullish
                ))
            case .death:
                signals.append(Signal(
                    title: "MACD 死叉",
                    detail: "DIF 下穿 DEA，短期动能转弱，偏空信号。",
                    bias: .bearish
                ))
            }
        }

        // RSI 超买 / 超卖。
        let rsiSeries = IndicatorEngine.rsi(candles, period: rsiPeriod)
        if let rsi = lastValid(rsiSeries) {
            if rsi >= rsiOverbought {
                signals.append(Signal(
                    title: "RSI 超买",
                    detail: String(format: "RSI(%d)=%.1f，已进入超买区，短线注意回调风险。", rsiPeriod, rsi),
                    bias: .bearish
                ))
            } else if rsi <= rsiOversold {
                signals.append(Signal(
                    title: "RSI 超卖",
                    detail: String(format: "RSI(%d)=%.1f，已进入超卖区，可能存在超跌反弹机会。", rsiPeriod, rsi),
                    bias: .bullish
                ))
            }
        }

        // 价格相对关键均线（MA）。
        let maSeries = IndicatorEngine.ma(candles, period: maPeriod)
        if let ma = lastValid(maSeries) {
            if latestClose > ma {
                signals.append(Signal(
                    title: "价格位于 MA\(maPeriod) 之上",
                    detail: String(format: "最新价 %.2f 高于 MA%d（%.2f），中期趋势偏强。", latestClose, maPeriod, ma),
                    bias: .bullish
                ))
            } else if latestClose < ma {
                signals.append(Signal(
                    title: "价格位于 MA\(maPeriod) 之下",
                    detail: String(format: "最新价 %.2f 低于 MA%d（%.2f），中期趋势偏弱。", latestClose, maPeriod, ma),
                    bias: .bearish
                ))
            }
        }

        // 布林带：触及上/下轨。
        let (upper, _, lower) = IndicatorEngine.boll(candles, period: bollPeriod)
        if let up = lastValid(upper), latestClose >= up {
            signals.append(Signal(
                title: "触及布林上轨",
                detail: String(format: "最新价 %.2f 触及/突破布林上轨（%.2f），短线偏热，注意超买。", latestClose, up),
                bias: .bearish
            ))
        } else if let low = lastValid(lower), latestClose <= low {
            signals.append(Signal(
                title: "触及布林下轨",
                detail: String(format: "最新价 %.2f 触及/跌破布林下轨（%.2f），短线偏冷，或有反弹。", latestClose, low),
                bias: .bullish
            ))
        }

        // 多空倾向摘要：汇总各信号的偏向。
        if let summary = biasSummarySignal(from: signals) {
            signals.append(summary)
        }

        return signals
    }

    /// MACD 交叉类型。
    private enum MACDCross {
        case golden  // 金叉：DIF 上穿 DEA
        case death   // 死叉：DIF 下穿 DEA
    }

    /// 检测 DIF 与 DEA 最近一次的交叉。
    ///
    /// 从末尾向前扫描相邻的「两个都有效」的点对，找到差值 `DIF − DEA` 由负转正
    /// （金叉）或由正转负（死叉）的最近一次穿越；若无穿越则返回 `nil`。
    private func detectMACDCross(dif: [Double?], dea: [Double?]) -> MACDCross? {
        let count = min(dif.count, dea.count)
        guard count >= 2 else { return nil }

        var i = count - 1
        while i >= 1 {
            if let curDif = dif[i], let curDea = dea[i],
               let prevDif = dif[i - 1], let prevDea = dea[i - 1] {
                let cur = curDif - curDea
                let prev = prevDif - prevDea
                if prev <= 0 && cur > 0 {
                    return .golden
                } else if prev >= 0 && cur < 0 {
                    return .death
                }
            }
            i -= 1
        }
        return nil
    }

    /// 根据已产生的信号偏向，生成一条「多空倾向摘要」信号。
    ///
    /// 统计偏多与偏空信号数量：多数偏多 → 偏多摘要；多数偏空 → 偏空摘要；
    /// 相当或均无 → 中性。当没有任何原始信号时返回 `nil`（不加摘要）。
    private func biasSummarySignal(from signals: [Signal]) -> Signal? {
        guard !signals.isEmpty else { return nil }

        let bullish = signals.filter { $0.bias == .bullish }.count
        let bearish = signals.filter { $0.bias == .bearish }.count

        let bias: SignalBias
        let detail: String
        if bullish > bearish {
            bias = .bullish
            detail = "综合技术信号偏多（看涨 \(bullish) 项 / 看跌 \(bearish) 项）。"
        } else if bearish > bullish {
            bias = .bearish
            detail = "综合技术信号偏空（看涨 \(bullish) 项 / 看跌 \(bearish) 项）。"
        } else {
            bias = .neutral
            detail = "多空信号相当（看涨 \(bullish) 项 / 看跌 \(bearish) 项），方向不明。"
        }
        return Signal(title: "多空倾向", detail: detail, bias: bias)
    }

    // MARK: - 基本面评估（Req 5.3）

    /// 基于估值与盈利指标产出定性描述文本。
    ///
    /// 逐项检查 PE / PB / 股息率 / 财务趋势，缺失项不报错。当所有关键项均缺失时，
    /// 返回明确的「暂无数据」文本（Req 4.3 / 5.3）。
    private func fundamentalAssessment(_ f: Fundamentals) -> String {
        var parts: [String] = []

        // 估值：市盈率 PE。
        if let pe = f.peRatio {
            if pe < 0 {
                parts.append("市盈率为负（\(fmt(pe))），公司当前处于亏损状态。")
            } else if pe > 40 {
                parts.append("市盈率偏高（\(fmt(pe))），估值偏高，需警惕回调。")
            } else if pe < 15 {
                parts.append("市盈率较低（\(fmt(pe))），估值相对偏低。")
            } else {
                parts.append("市盈率适中（\(fmt(pe))），估值处于合理区间。")
            }
        }

        // 估值：市净率 PB。
        if let pb = f.pbRatio {
            if pb < 1 {
                parts.append("市净率低于 1（\(fmt(pb))），股价低于每股净资产（破净）。")
            } else if pb > 10 {
                parts.append("市净率较高（\(fmt(pb))），资产估值偏贵。")
            }
        }

        // 分红：股息率。
        if let dy = f.dividendYield {
            if dy >= 0.03 {
                parts.append(String(format: "股息率较高（%.2f%%），具备一定分红吸引力。", dy * 100))
            } else if dy > 0 {
                parts.append(String(format: "股息率较低（%.2f%%），分红回报有限。", dy * 100))
            }
        }

        // 盈利与成长：基于财务序列。
        if let financialText = financialTrendText(f.financials) {
            parts.append(financialText)
        }

        if parts.isEmpty {
            return "暂无足够基本面数据进行评估。"
        }
        return parts.joined(separator: "")
    }

    /// 从历年财务序列（按报告期升序）提炼盈利与趋势描述。
    ///
    /// 关注最新一期净利润正负、营收与净利润的同比变化方向、以及毛利率水平。
    /// 数据不足（无有效财务期）时返回 `nil`。
    private func financialTrendText(_ financials: [FinancialPeriod]) -> String? {
        guard !financials.isEmpty else { return nil }

        var fragments: [String] = []
        let latest = financials.last!

        // 最新一期盈利状况。
        if let ni = latest.netIncome {
            if ni < 0 {
                fragments.append("最近一期净利润为负，盈利能力承压。")
            } else {
                fragments.append("最近一期实现盈利。")
            }
        }

        // 营收与净利润同比方向（需至少两期）。
        if financials.count >= 2 {
            let prev = financials[financials.count - 2]
            if let curRev = latest.revenue, let prevRev = prev.revenue, prevRev != 0 {
                if curRev > prevRev {
                    fragments.append("营收较上期增长，成长性向好。")
                } else if curRev < prevRev {
                    fragments.append("营收较上期下滑，成长性走弱。")
                }
            }
            if let curNI = latest.netIncome, let prevNI = prev.netIncome {
                if curNI > prevNI {
                    fragments.append("净利润较上期改善。")
                } else if curNI < prevNI {
                    fragments.append("净利润较上期下滑。")
                }
            }
        }

        // 毛利率水平。
        if let gm = latest.grossMargin {
            if gm >= 0.4 {
                fragments.append(String(format: "毛利率健康（%.1f%%），盈利质量较好。", gm * 100))
            } else if gm < 0.1 {
                fragments.append(String(format: "毛利率偏低（%.1f%%），盈利空间有限。", gm * 100))
            }
        }

        return fragments.isEmpty ? nil : fragments.joined()
    }

    // MARK: - 风险提示（Req 5.1 / 5.4）

    /// 汇总风险提示：波动、超买超卖、数据缺失、数据不足等。
    private func riskNotes(candles: [Candle], fundamentals: Fundamentals, signals: [Signal]) -> [String] {
        var notes: [String] = []

        // K 线数据不足以支撑完整技术分析。
        if candles.isEmpty {
            notes.append("缺少 K 线数据，无法进行技术面分析。")
        } else if candles.count < bollPeriod {
            notes.append("K 线样本较少，技术指标可能不稳定，结论仅供参考。")
        }

        // 近期波动率偏高。
        if let vol = recentVolatility(candles), vol > 0.03 {
            notes.append(String(format: "近期价格波动较大（日波动约 %.1f%%），注意仓位与风险控制。", vol * 100))
        }

        // 超买 / 超卖提示（复用已生成信号）。
        if signals.contains(where: { $0.title == "RSI 超买" }) {
            notes.append("RSI 处于超买区，短线追高需谨慎。")
        }
        if signals.contains(where: { $0.title == "RSI 超卖" }) {
            notes.append("RSI 处于超卖区，注意下跌趋势中的假反弹。")
        }

        // 基本面数据缺失。
        if fundamentals.peRatio == nil && fundamentals.pbRatio == nil && fundamentals.financials.isEmpty {
            notes.append("缺少基本面数据，评估仅基于技术面，判断可能片面。")
        }

        // 亏损风险。
        if let pe = fundamentals.peRatio, pe < 0 {
            notes.append("公司当前处于亏损状态，基本面存在不确定性。")
        }
        if let latest = fundamentals.financials.last, let ni = latest.netIncome, ni < 0 {
            notes.append("最近一期净利润为负，需关注持续经营与盈利拐点。")
        }

        // 数据时效性通用提示。
        notes.append("行情与财务数据可能存在延迟，请以官方披露为准。")

        return notes
    }

    // MARK: - 私有辅助

    /// 取序列中最后一个非 nil 的值。
    private func lastValid(_ series: [Double?]) -> Double? {
        for v in series.reversed() {
            if let v = v { return v }
        }
        return nil
    }

    /// 估算近期日波动率：取最近至多 20 期的收盘价对数/百分比变化的样本标准差。
    ///
    /// 少于 2 个收盘价时返回 `nil`。
    private func recentVolatility(_ candles: [Candle]) -> Double? {
        guard candles.count >= 2 else { return nil }

        let closes = candles.suffix(21).map { $0.close }
        var returns: [Double] = []
        for i in 1..<closes.count {
            let prev = closes[i - 1]
            guard prev != 0 else { continue }
            returns.append((closes[i] - prev) / prev)
        }
        guard returns.count >= 2 else { return nil }

        let mean = returns.reduce(0, +) / Double(returns.count)
        let variance = returns.reduce(0.0) { acc, r in
            let d = r - mean
            return acc + d * d
        } / Double(returns.count - 1)
        return variance.squareRoot()
    }

    /// 数值格式化：保留两位小数的可读字符串。
    private func fmt(_ value: Double) -> String {
        return String(format: "%.2f", value)
    }
}
