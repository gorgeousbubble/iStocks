//
//  SearchView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票搜索视图（任务 9.1）。提供搜索框 + 市场筛选（美/日/韩/港/A/全部），
//  展示结果列表并支持逐项「添加」到自选。渲染加载 / 空 / 错误三态。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 SearchViewModel.swift）。
//
//  _Requirements: 1.1, 1.2_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 搜索页面：搜索框 + 市场分段筛选 + 结果列表。
public struct SearchView: View {

    @StateObject private var viewModel: SearchViewModel

    /// 输入防抖任务：每次关键字变化时取消上一个、重排一个延迟搜索。
    @State private var debounceTask: Task<Void, Never>?

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: SearchViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `SearchViewModel`。
    public init(repository: MarketDataRepositoryProtocol, watchlistService: WatchlistService) {
        _viewModel = StateObject(
            wrappedValue: SearchViewModel(repository: repository, watchlistService: watchlistService)
        )
    }

    public var body: some View {
        VStack(spacing: 12) {
            searchField
            marketPicker
            resultsSection
        }
        .padding()
        .navigationTitle("搜索")
    }

    // MARK: - 搜索框

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("输入股票代码或名称", text: $viewModel.query)
                .textInputAutocapitalization(.characters)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .onSubmit { triggerSearch() }
                .onChange(of: viewModel.query) { _ in scheduleSearch() }
            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
        }
        .padding(8)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 市场筛选（全部/美/日/韩/港/A）

    private var marketPicker: some View {
        Picker("市场", selection: $viewModel.selectedMarket) {
            Text("全部").tag(Market?.none)
            ForEach(Market.allCases, id: \.self) { market in
                Text(market.displayName).tag(Market?.some(market))
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: viewModel.selectedMarket) { _ in triggerSearch() }
    }

    // MARK: - 结果区（加载 / 错误 / 空 / 列表）

    @ViewBuilder
    private var resultsSection: some View {
        if viewModel.isLoading {
            Spacer()
            ProgressView("搜索中…")
            Spacer()
        } else if let message = viewModel.errorMessage {
            Spacer()
            stateMessage(systemImage: "exclamationmark.triangle", title: message)
            Spacer()
        } else if viewModel.results.isEmpty {
            Spacer()
            let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
            stateMessage(
                systemImage: "magnifyingglass",
                title: trimmed.isEmpty ? "输入关键字以搜索股票" : "未找到匹配的股票"
            )
            Spacer()
        } else {
            List(viewModel.results) { stock in
                resultRow(stock)
            }
            .listStyle(.plain)
        }
    }

    private func resultRow(_ stock: Stock) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(stock.name)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    Text(stock.market.displayName)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Capsule())
                    Text(stock.symbol)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Button("添加") {
                viewModel.add(stock)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityLabel("添加 \(stock.name) 到自选")
        }
        .padding(.vertical, 4)
    }

    private func stateMessage(systemImage: String, title: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(title)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - 搜索触发

    /// 立即触发一次搜索（提交或切换市场时）。
    private func triggerSearch() {
        debounceTask?.cancel()
        Task { await viewModel.search() }
    }

    /// 关键字变化时的防抖搜索：延迟约 300ms，其间若再次变化则取消重排。
    private func scheduleSearch() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            await viewModel.search()
        }
    }
}

#endif
