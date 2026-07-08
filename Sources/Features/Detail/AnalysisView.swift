//
//  AnalysisView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「深度分析」标签页视图（任务 10.4）。渲染由 `AnalysisViewModel`
//  暴露的 `AnalysisReport` 三段内容与免责声明：
//  - 技术面信号：逐条列出标题 / 说明，并按多空倾向（bias）着色（需求 5.2）；
//  - 基本面评估：定性描述文本（需求 5.3）；
//  - 风险提示：风险条目列表（需求 5.1）；
//  - 免责声明：**只要报告存在就恒定展示**，样式独立、醒目（需求 5.4）。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 AnalysisViewModel.swift）。
//  视图出现时调用 `.task { await vm.load() }` 拉取数据并生成报告。
//
//  _Requirements: 5.1, 5.2, 5.3, 5.4_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 详情页深度分析标签页：技术面信号 + 基本面评估 + 风险提示 + 免责声明。
public struct AnalysisView: View {

    @StateObject private var viewModel: AnalysisViewModel

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: AnalysisViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `AnalysisViewModel`。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        generator: AnalysisReportGenerator = AnalysisReportGenerator()
    ) {
        _viewModel = StateObject(
            wrappedValue: AnalysisViewModel(
                stock: stock,
                repository: repository,
                generator: generator
            )
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let report = viewModel.report {
                    technicalSection(report.technicalSignals)
                    fundamentalSection(report.fundamentalSummary)
                    riskSection(report.riskNotes)
                    // 免责声明：只要有报告就恒定展示（需求 5.4）。
                    disclaimerFooter(report.disclaimer)
                } else if viewModel.isLoading {
                    loadingState
                } else {
                    emptyState
                }
            }
            .padding()
        }
        .task { await viewModel.load() }
    }

    // MARK: - 技术面信号（需求 5.2）

    private func technicalSection(_ signals: [Signal]) -> some View {
        section(title: "技术面信号") {
            if signals.isEmpty {
                Text("暂无足够数据生成技术面信号。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(signals.enumerated()), id: \.offset) { _, signal in
                        signalRow(signal)
                    }
                }
            }
        }
    }

    private func signalRow(_ signal: Signal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(signal.title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(Self.biasColor(signal.bias))
                biasTag(signal.bias)
            }
            Text(signal.detail)
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// 多空倾向标签（着色胶囊）。
    private func biasTag(_ bias: SignalBias) -> some View {
        Text(bias.displayName)
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(Self.biasColor(bias))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Self.biasColor(bias).opacity(0.15))
            .clipShape(Capsule())
    }

    // MARK: - 基本面评估（需求 5.3）

    private func fundamentalSection(_ summary: String) -> some View {
        section(title: "基本面评估") {
            Text(summary)
                .font(.subheadline)
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 风险提示（需求 5.1）

    private func riskSection(_ notes: [String]) -> some View {
        section(title: "风险提示") {
            if notes.isEmpty {
                Text("暂无风险提示。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundColor(.orange)
                                .font(.footnote)
                            Text(note)
                                .font(.footnote)
                                .foregroundColor(.primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: - 免责声明（需求 5.4）

    /// 免责声明页脚：样式独立、醒目，恒定展示。
    private func disclaimerFooter(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(.secondary)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("免责声明：\(text)")
    }

    // MARK: - 加载 / 空态

    private var loadingState: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("生成分析报告中…")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 24)
    }

    private var emptyState: some View {
        Text("暂无分析报告。")
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
    }

    // MARK: - 通用分节容器

    private func section<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 着色辅助

    /// 多空倾向着色：偏多红、偏空绿、中性主色（采用红涨绿跌惯例，与详情页一致）。
    private static func biasColor(_ bias: SignalBias) -> Color {
        switch bias {
        case .bullish: return .red
        case .bearish: return .green
        case .neutral: return .primary
        }
    }
}

#endif
