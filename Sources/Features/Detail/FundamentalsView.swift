//
//  FundamentalsView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「基本面标签页」视图（任务 10.3）。渲染由 `FundamentalsViewModel`
//  暴露的可观察状态，提供：
//  - 公司简介区（需求 4.1）；
//  - 关键指标区：行业、市值、PE、PB、股息率，以「标签 + 值」行展示，缺失项经 VM
//    的文本辅助显示「暂无数据」（需求 4.1 / 4.3）；
//  - 财务趋势区：营收 / 净利润 / 毛利率随报告期变化的图表（需求 4.2）。优先使用
//    Swift Charts（`import Charts`，iOS16+）绘制柱状趋势；当前工具链不含 Charts 时
//    回退到简单的列表 / 条形展示。无任何趋势数据时显示「暂无数据」（需求 4.3）；
//  - 加载 / 空 / 错误 三态处理。
//
//  视图整体依赖 SwiftUI，以 `#if canImport(SwiftUI)` 守护整文件；Charts 路径另以
//  `#if canImport(Charts)` 守护。视图出现时调用 `.task { await vm.load() }` 取数。
//
//  _Requirements: 4.1, 4.2, 4.3_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data

/// 详情页基本面标签页：公司简介 + 关键指标行 + 财务趋势图。
public struct FundamentalsView: View {

    @StateObject private var viewModel: FundamentalsViewModel

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: FundamentalsViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `FundamentalsViewModel`。
    public init(stock: Stock, repository: MarketDataRepositoryProtocol) {
        _viewModel = StateObject(
            wrappedValue: FundamentalsViewModel(stock: stock, repository: repository)
        )
    }

    public var body: some View {
        content
            .task { await viewModel.load() }
    }

    // MARK: - 三态 + 内容

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.fundamentals == nil {
            loadingState
        } else if let message = viewModel.errorMessage {
            errorState(message)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    descriptionSection
                    metricsSection
                    financialTrendsSection
                }
                .padding()
            }
        }
    }

    // MARK: - 公司简介（需求 4.1）

    private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("公司简介")
            Text(viewModel.descriptionText)
                .font(.body)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 关键指标（行业 / 市值 / PE / PB / 股息率，需求 4.1 / 4.3）

    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("关键指标")
            metricRow(label: "市场", value: viewModel.marketText)
            Divider()
            metricRow(label: "行业", value: viewModel.sectorText)
            Divider()
            metricRow(label: "市值", value: viewModel.marketCapText)
            Divider()
            metricRow(label: "市盈率 PE", value: viewModel.peText)
            Divider()
            metricRow(label: "市净率 PB", value: viewModel.pbText)
            Divider()
            metricRow(label: "股息率", value: viewModel.dividendYieldText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.body)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 财务趋势（营收 / 净利润 / 毛利率，需求 4.2 / 4.3）

    @ViewBuilder
    private var financialTrendsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("财务趋势")
            if viewModel.hasFinancialTrends {
                trendBlock(title: "营收", points: viewModel.revenueTrend, style: .abbreviated)
                trendBlock(title: "净利润", points: viewModel.netIncomeTrend, style: .abbreviated)
                trendBlock(title: "毛利率", points: viewModel.grossMarginTrend, style: .percent)
            } else {
                Text(FundamentalsPlaceholder.missing)
                    .font(.body)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 单项财务趋势块：标题 + 图表（Charts 优先，否则列表回退）。
    /// 该项无数据时显示「暂无数据」（需求 4.3）。
    @ViewBuilder
    private func trendBlock(title: String, points: [FinancialTrendPoint], style: TrendValueStyle) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
            if points.isEmpty {
                Text(FundamentalsPlaceholder.missing)
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                trendChart(points: points, style: style)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 趋势图：优先使用 Swift Charts 绘制柱状图，否则回退到条形列表。
    @ViewBuilder
    private func trendChart(points: [FinancialTrendPoint], style: TrendValueStyle) -> some View {
        #if canImport(Charts)
        if #available(iOS 16.0, macOS 13.0, *) {
            ChartsFinancialTrend(points: points, style: style)
                .frame(height: 160)
        } else {
            FallbackFinancialTrend(points: points, style: style)
        }
        #else
        FallbackFinancialTrend(points: points, style: style)
        #endif
    }

    // MARK: - 三态视图

    private var loadingState: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("加载基本面中…").foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
            Text(message).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
            Button("重试") { Task { await viewModel.load() } }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .padding()
    }

    // MARK: - 通用小节标题

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
    }
}

/// 趋势值的展示风格：大数缩写（营收/净利）或百分比（毛利率）。
enum TrendValueStyle {
    case abbreviated
    case percent

    /// 将数值格式化为展示文本。
    func text(_ value: Double) -> String {
        switch self {
        case .abbreviated:
            let absValue = abs(value)
            if absValue >= 1_000_000_000_000 {
                return String(format: "%.2f万亿", value / 1_000_000_000_000)
            } else if absValue >= 100_000_000 {
                return String(format: "%.2f亿", value / 100_000_000)
            } else if absValue >= 10_000 {
                return String(format: "%.2f万", value / 10_000)
            }
            return String(format: "%.2f", value)
        case .percent:
            return String(format: "%.2f%%", value * 100)
        }
    }
}

// MARK: - 回退趋势视图（无 Swift Charts 时）

/// 使用简单水平条形 + 数值标签展示趋势的回退实现（需求 4.2）。
struct FallbackFinancialTrend: View {
    let points: [FinancialTrendPoint]
    let style: TrendValueStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(points) { point in
                HStack(spacing: 8) {
                    Text(point.period)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 64, alignment: .leading)
                    GeometryReader { geo in
                        Capsule()
                            .fill(Color.accentColor.opacity(0.5))
                            .frame(width: barWidth(for: point.value, maxWidth: geo.size.width))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 14)
                    Text(style.text(point.value))
                        .font(.caption)
                        .monospacedDigit()
                        .frame(width: 84, alignment: .trailing)
                }
            }
        }
    }

    /// 依据当前系列的最大绝对值归一化条宽。
    private func barWidth(for value: Double, maxWidth: CGFloat) -> CGFloat {
        let maxAbs = points.map { abs($0.value) }.max() ?? 0
        guard maxAbs > 0 else { return 0 }
        let ratio = CGFloat(abs(value) / maxAbs)
        return max(2, ratio * maxWidth)
    }
}

#if canImport(Charts)
import Charts

/// 使用 Swift Charts 绘制财务趋势柱状图（需求 4.2）。
@available(iOS 16.0, macOS 13.0, *)
struct ChartsFinancialTrend: View {
    let points: [FinancialTrendPoint]
    let style: TrendValueStyle

    var body: some View {
        Chart {
            ForEach(points) { point in
                BarMark(
                    x: .value("报告期", point.period),
                    y: .value("数值", point.value)
                )
                .foregroundStyle(Color.accentColor)
            }
        }
    }
}
#endif

#endif
