//
//  StockDetailView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页容器（任务 13）。把详情的四个子区通过分段选择器组合到一个页面：
//  - 行情概览（`QuoteOverviewView`，需求 2.1 / 2.4 / 2.5）；
//  - K 线（`CandleChartView`，需求 3.x）；
//  - 基本面（`FundamentalsView`，需求 4.x）；
//  - 深度分析（`AnalysisView`，需求 5.x）。
//
//  设计要点：
//  - 各子视图各自管理其加载 / 错误 / 空态与取数生命周期，容器仅负责分段切换与
//    统一导航标题（= 股票名称）。
//  - 刷新间隔（`refreshInterval`）由上层（组合根）从设置注入，透传给
//    `QuoteOverviewView` → `QuoteService`，从而让「设置的刷新间隔」驱动详情页的
//    行情轮询（需求 8.1 / 8.2 接入行情刷新）。
//  - 涨跌配色由共享的 `AppTheme`（`@EnvironmentObject`）驱动，子视图无需感知具体配色。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护。
//
//  _Requirements: 2.4, 8.1, 8.2_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 详情页的分区标签。
private enum StockDetailSection: String, CaseIterable, Identifiable {
    case overview
    case chart
    case fundamentals
    case analysis

    var id: String { rawValue }

    /// 分段选择器上的标题。
    var title: String {
        switch self {
        case .overview: return "行情概览"
        case .chart: return "K线"
        case .fundamentals: return "基本面"
        case .analysis: return "深度分析"
        }
    }
}

/// 股票详情容器：分段切换「行情概览 / K线 / 基本面 / 深度分析」。
public struct StockDetailView: View {

    private let stock: Stock
    private let repository: MarketDataRepositoryProtocol
    private let refreshInterval: TimeInterval

    @State private var section: StockDetailSection = .overview

    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - repository: 数据层统一入口（供各子区取数，内部处理缓存回退）。
    ///   - refreshInterval: 行情轮询间隔（秒），由设置注入并透传给行情概览区。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        refreshInterval: TimeInterval = 15
    ) {
        self.stock = stock
        self.repository = repository
        self.refreshInterval = refreshInterval
    }

    public var body: some View {
        VStack(spacing: 0) {
            sectionPicker
            Divider()
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .navigationTitle(stock.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - 分段选择器

    private var sectionPicker: some View {
        Picker("详情分区", selection: $section) {
            ForEach(StockDetailSection.allCases) { section in
                Text(section.title).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .padding()
    }

    // MARK: - 分区内容

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .overview:
            QuoteOverviewView(
                stock: stock,
                repository: repository,
                refreshInterval: refreshInterval
            )
        case .chart:
            CandleChartView(stock: stock, repository: repository)
        case .fundamentals:
            FundamentalsView(stock: stock, repository: repository)
        case .analysis:
            AnalysisView(stock: stock, repository: repository)
        }
    }
}

#endif
