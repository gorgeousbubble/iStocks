//
//  FundamentalsViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「基本面标签页」的 ViewModel（任务 10.3）。负责：
//  - 经 `MarketDataRepositoryProtocol` 拉取目标股票的基本面数据（`Fundamentals`），
//    并发布为可观察状态供 `FundamentalsView` 渲染（公司简介、行业、市值、PE、PB、
//    股息率 —— 需求 4.1）；
//  - 提供「展示就绪」的格式化文本辅助（`marketCapText`、`peText`、`pbText`、
//    `dividendYieldText`、`sectorText`、`descriptionText`）：当对应字段为 nil 时统一
//    返回「暂无数据」，从而让 UI 无需自行判空即可显示（需求 4.3）；
//  - 提供供图表使用的财务趋势数据（营收 / 净利润 / 毛利率随报告期变化），仅保留
//    非 nil 数据点且保持原始顺序（需求 4.2）；
//  - 维护加载 / 错误 / 空态，供视图处理。
//
//  设计要点（沿用 Search / Watchlist / QuoteOverview / CandleChart 的 MVVM + 守护约定）：
//  - 类型标注 `@MainActor`：所有状态发布都在主线程完成。真正的网络取数是
//    `await repository.fundamentals(...)`——仓库并非主 actor 绑定，`await` 会让出主
//    actor，让取数在协作线程池上执行，因此取数本身不阻塞主线程。
//  - 所有格式化 / 判空 / 趋势整理逻辑均为纯数据逻辑，仅依赖 `fundamentals`，不触及
//    SwiftUI，可脱离视图直接测试（需求 4.1/4.2/4.3）。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject`），故用
//    `#if canImport(Combine)` 守护，从而可在导入 Combine 的 Apple 工具链上被测试。
//
//  _Requirements: 4.1, 4.2, 4.3_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data

/// 财务趋势中的单个数据点（某报告期的某项指标值）。
///
/// 供 `FundamentalsView` 的趋势图使用；`Identifiable` 便于 SwiftUI/Charts 迭代。
/// 仅在对应指标非 nil 时才会生成该点（需求 4.2）。
public struct FinancialTrendPoint: Identifiable, Equatable, Sendable {
    /// 报告期标签（如 "2023"、"2023Q4"）。同时作为图表 X 轴分类值。
    public let period: String
    /// 该报告期的指标值（营收 / 净利润 / 毛利率之一）。
    public let value: Double

    public var id: String { period }

    public init(period: String, value: Double) {
        self.period = period
        self.value = value
    }
}

/// 缺失数据的统一占位文案（需求 4.3）。
public enum FundamentalsPlaceholder {
    /// 当某项基本面数据不可用时显示的文案，而非报错。
    public static let missing = "暂无数据"
}

/// 详情页基本面标签页 ViewModel。
///
/// 用法：注入目标 `Stock` 与统一数据入口 `MarketDataRepositoryProtocol`。视图出现时
/// 调用 `load()` 拉取基本面；随后通过各 `*Text` 辅助与趋势数组渲染。
@MainActor
public final class FundamentalsViewModel: ObservableObject {

    /// 当前基本面数据快照。尚未加载或加载失败时为 `nil`，视图据此展示加载 / 空 / 错误态。
    /// _Requirements: 4.1_
    @Published public private(set) var fundamentals: Fundamentals?

    /// 是否正在取数。视图据此显示加载态。
    @Published public private(set) var isLoading: Bool = false

    /// 最近一次取数失败的可读信息；成功或空态时为 `nil`。
    @Published public private(set) var errorMessage: String?

    /// 目标股票。
    public let stock: Stock

    private let repository: MarketDataRepositoryProtocol

    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - repository: 数据层统一入口（内部处理缓存回退）。
    public init(stock: Stock, repository: MarketDataRepositoryProtocol) {
        self.stock = stock
        self.repository = repository
    }

    // MARK: - 取数

    /// 拉取目标股票的基本面并发布。
    ///
    /// 行为：进入加载态 → `await` 仓库取数（在主 actor 之外执行）→ 成功发布
    /// `fundamentals`、失败清空并设置 `errorMessage`；无论成败结束加载态。
    /// _Requirements: 4.1_
    public func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await repository.fundamentals(for: stock)
            fundamentals = fetched
        } catch {
            fundamentals = nil
            errorMessage = (error as? MarketDataError)?.message ?? error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - 展示就绪的估值 / 概况文本（缺失 → 「暂无数据」，需求 4.1 / 4.3）

    /// 所属市场展示名（如「美股」）。始终可用（来自 `Stock.market`）。
    public var marketText: String { stock.market.displayName }

    /// 公司简介文本；缺失或全空白时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var descriptionText: String {
        guard let text = fundamentals?.description, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return FundamentalsPlaceholder.missing
        }
        return text
    }

    /// 所属行业文本；缺失或全空白时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var sectorText: String {
        guard let text = fundamentals?.sector, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return FundamentalsPlaceholder.missing
        }
        return text
    }

    /// 市值文本（大数以万 / 亿 / 万亿缩写）；缺失时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var marketCapText: String {
        guard let value = fundamentals?.marketCap else { return FundamentalsPlaceholder.missing }
        return Self.abbreviatedText(value)
    }

    /// 市盈率（PE）文本（两位小数）；缺失时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var peText: String {
        guard let value = fundamentals?.peRatio else { return FundamentalsPlaceholder.missing }
        return Self.decimalText(value)
    }

    /// 市净率（PB）文本（两位小数）；缺失时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var pbText: String {
        guard let value = fundamentals?.pbRatio else { return FundamentalsPlaceholder.missing }
        return Self.decimalText(value)
    }

    /// 股息率文本（比例 → 百分比，两位小数）；缺失时显示「暂无数据」。
    /// _Requirements: 4.1, 4.3_
    public var dividendYieldText: String {
        guard let value = fundamentals?.dividendYield else { return FundamentalsPlaceholder.missing }
        return Self.percentText(value)
    }

    // MARK: - 财务趋势数据（仅保留非 nil 点、保持原始顺序，需求 4.2）

    /// 是否存在任何可绘制的财务趋势数据（营收 / 净利润 / 毛利率至少有一项非 nil）。
    /// 视图据此决定是否展示趋势区，或显示「暂无数据」。
    /// _Requirements: 4.2, 4.3_
    public var hasFinancialTrends: Bool {
        !revenueTrend.isEmpty || !netIncomeTrend.isEmpty || !grossMarginTrend.isEmpty
    }

    /// 营收趋势（按报告期顺序，仅含非 nil 点）。
    /// _Requirements: 4.2_
    public var revenueTrend: [FinancialTrendPoint] {
        trend { $0.revenue }
    }

    /// 净利润趋势（按报告期顺序，仅含非 nil 点）。
    /// _Requirements: 4.2_
    public var netIncomeTrend: [FinancialTrendPoint] {
        trend { $0.netIncome }
    }

    /// 毛利率趋势（按报告期顺序，仅含非 nil 点）。
    /// _Requirements: 4.2_
    public var grossMarginTrend: [FinancialTrendPoint] {
        trend { $0.grossMargin }
    }

    /// 通用趋势构造：遍历 `financials`（保持原始顺序），对给定字段取非 nil 值。
    private func trend(_ pick: (FinancialPeriod) -> Double?) -> [FinancialTrendPoint] {
        guard let periods = fundamentals?.financials else { return [] }
        return periods.compactMap { period in
            guard let value = pick(period) else { return nil }
            return FinancialTrendPoint(period: period.period, value: value)
        }
    }

    // MARK: - 格式化辅助

    /// 通用两位小数格式化。
    private static func decimalText(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// 比例 → 百分比文本（如 0.0325 → "3.25%"）。
    private static func percentText(_ value: Double) -> String {
        String(format: "%.2f%%", value * 100)
    }

    /// 大数缩写：万亿 / 亿 / 万，其余原样（两位小数）。用于市值展示。
    private static func abbreviatedText(_ value: Double) -> String {
        let absValue = abs(value)
        if absValue >= 1_000_000_000_000 {
            return String(format: "%.2f万亿", value / 1_000_000_000_000)
        } else if absValue >= 100_000_000 {
            return String(format: "%.2f亿", value / 100_000_000)
        } else if absValue >= 10_000 {
            return String(format: "%.2f万", value / 10_000)
        }
        return String(format: "%.2f", value)
    }
}

#endif
