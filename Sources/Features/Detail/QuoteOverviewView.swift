//
//  QuoteOverviewView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「行情概览区」视图（任务 10.1）。渲染由 `QuoteOverviewViewModel`
//  暴露的可观察状态：
//  - 最新价、涨跌额与涨跌幅（按涨跌着色）、开 / 高 / 低、成交量（需求 2.1）；
//  - 收盘状态标识与下次开盘时间（需求 2.5）；
//  - 「数据可能延迟」提示（需求 2.4）；
//  - 尚无行情时展示加载 / 空态。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 QuoteOverviewViewModel.swift）。
//  视图出现时调用 `start()` 开始轮询、消失时调用 `stop()` 停止。
//
//  _Requirements: 2.1, 2.4, 2.5_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 详情页行情概览区：价格头部 + 开高低/成交量网格 + 市场状态与延迟提示。
public struct QuoteOverviewView: View {

    @StateObject private var viewModel: QuoteOverviewViewModel

    /// 共享配色主题（由环境注入）：统一「红涨绿跌 / 绿涨红跌」着色（需求 8.1/8.2）。
    @EnvironmentObject private var theme: AppTheme

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: QuoteOverviewViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `QuoteOverviewViewModel`。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        calendar: MarketCalendar = MarketCalendar(),
        refreshInterval: TimeInterval = 15
    ) {
        _viewModel = StateObject(
            wrappedValue: QuoteOverviewViewModel(
                stock: stock,
                repository: repository,
                calendar: calendar,
                refreshInterval: refreshInterval
            )
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let quote = viewModel.quote {
                priceHeader(quote)
                statsGrid(quote)
            } else {
                loadingState
            }
            marketStatusBar
            if viewModel.isDelayed {
                delayedBanner
            }
        }
        .padding()
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
    }

    // MARK: - 价格头部（最新价 + 涨跌额 / 幅）

    private func priceHeader(_ quote: Quote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(viewModel.stock.name)
                    .font(.title3)
                    .fontWeight(.semibold)
                Text(viewModel.stock.symbol)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Text(Self.priceText(quote.price))
                .font(.system(size: 40, weight: .bold))
                .monospacedDigit()
                .foregroundColor(theme.color(forChange: quote.change))
            HStack(spacing: 8) {
                Text(Self.signedText(quote.change))
                Text(Self.signedPercentText(quote.changePercent))
            }
            .font(.headline)
            .monospacedDigit()
            .foregroundColor(theme.color(forChange: quote.change))
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - 开 / 高 / 低 / 成交量 网格（需求 2.1）

    private func statsGrid(_ quote: Quote) -> some View {
        let columns = [GridItem(.flexible()), GridItem(.flexible())]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            statItem(label: "开盘", value: Self.priceText(quote.open))
            statItem(label: "最高", value: Self.priceText(quote.high))
            statItem(label: "最低", value: Self.priceText(quote.low))
            statItem(label: "成交量", value: Self.volumeText(quote.volume))
        }
    }

    private func statItem(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.body)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 市场状态（交易中 / 已收盘 + 下次开盘时间，需求 2.5）

    private var marketStatusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(viewModel.isMarketOpen ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text(viewModel.marketStatusText)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
        .clipShape(Capsule())
        .accessibilityElement(children: .combine)
    }

    // MARK: - 延迟提示（需求 2.4）

    private var delayedBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text("数据可能延迟")
        }
        .font(.caption)
        .foregroundColor(.orange)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 加载 / 空态

    private var loadingState: some View {
        LoadingStateView(message: "加载行情中…")
            .padding(.vertical, 24)
    }

    // MARK: - 格式化辅助

    /// 价格文本（两位小数）。
    private static func priceText(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// 带正负号的涨跌额文本。
    private static func signedText(_ value: Double) -> String {
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.2f", value))"
    }

    /// 带正负号与百分号的涨跌幅文本。
    private static func signedPercentText(_ value: Double) -> String {
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.2f", value))%"
    }

    /// 成交量文本：大数量以万 / 亿为单位缩写，便于阅读。
    private static func volumeText(_ value: Double) -> String {
        if value >= 100_000_000 {
            return String(format: "%.2f亿", value / 100_000_000)
        } else if value >= 10_000 {
            return String(format: "%.2f万", value / 10_000)
        }
        return String(format: "%.0f", value)
    }
}

#endif
