//
//  WatchlistView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  自选列表视图（任务 9.2）。以 `List` 展示每条自选的名称（代码）、市场标识、
//  最新价与涨跌幅（按涨跌着色）。支持左滑删除（`.onDelete`，需求 1.5）、
//  拖动排序（`.onMove` + `EditButton`，需求 1.6）与下拉刷新（`.refreshable`
//  调用 `refreshQuotes()`）。无自选时展示空态「暂无自选」。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 WatchlistViewModel.swift）。
//
//  _Requirements: 1.3, 1.4, 1.5, 1.6_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 自选列表页面：List + 左滑删除 + 拖动排序 + 下拉刷新 + 空态。
public struct WatchlistView: View {

    @StateObject private var viewModel: WatchlistViewModel

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: WatchlistViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `WatchlistViewModel`。
    public init(watchlistService: WatchlistService, repository: MarketDataRepositoryProtocol) {
        _viewModel = StateObject(
            wrappedValue: WatchlistViewModel(watchlistService: watchlistService, repository: repository)
        )
    }

    public var body: some View {
        Group {
            if viewModel.rows.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle("自选")
        .toolbar {
            if !viewModel.rows.isEmpty {
                EditButton()
            }
        }
        .task { await viewModel.refreshQuotes() }
    }

    // MARK: - 列表

    private var list: some View {
        List {
            ForEach(viewModel.rows) { row in
                // 点击某只自选导航到详情（由外层 NavigationStack 提供 destination）。
                // 需求：核心页面（自选→详情）在 3 次点击内可达。
                NavigationLink(value: Stock(symbol: row.symbol, name: row.displayName, market: row.market)) {
                    WatchlistRowView(row: row)
                }
            }
            .onDelete { offsets in
                viewModel.remove(at: offsets)
            }
            .onMove { source, destination in
                viewModel.move(fromOffsets: source, toOffset: destination)
            }
        }
        .listStyle(.plain)
        .refreshable {
            await viewModel.refreshQuotes()
        }
    }

    // MARK: - 空态（复用统一空态组件）

    private var emptyState: some View {
        EmptyStateView(message: "暂无自选", systemImage: "star")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 单行视图：左侧名称 + 市场标识，右侧最新价 + 涨跌幅（着色）。
private struct WatchlistRowView: View {

    let row: WatchlistRow

    /// 共享配色主题（由环境注入）：统一「红涨绿跌 / 绿涨红跌」着色（需求 8.1/8.2）。
    @EnvironmentObject private var theme: AppTheme

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.displayName)
                    .font(.body)
                    .fontWeight(.medium)
                Text(row.market.displayName)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Capsule())
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(priceText)
                    .font(.body)
                    .monospacedDigit()
                Text(changeText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(changeColor)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// 最新价文本；未加载时显示占位符。
    private var priceText: String {
        guard let price = row.price else { return "--" }
        return String(format: "%.2f", price)
    }

    /// 涨跌幅文本（带正负号与百分号）；未加载时显示占位符。
    private var changeText: String {
        guard let percent = row.changePercent else { return "--" }
        let sign = percent > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.2f", percent))%"
    }

    /// 涨跌着色：由共享配色主题（设置）决定涨/跌用红或绿；平/无数据为次要色。
    private var changeColor: Color {
        theme.color(forOptionalChange: row.changePercent)
    }
}

#endif
