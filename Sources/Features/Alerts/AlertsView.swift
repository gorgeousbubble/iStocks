//
//  AlertsView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  价格提醒视图（任务 11）。以 `List` 展示已有提醒（代码 + 条件名 + 阈值 + 启用
//  开关），支持左滑删除与点按编辑（需求 6.3）。通过一个表单 sheet 设置新提醒或
//  编辑既有提醒：代码输入框、条件 `Picker`（价格高于 / 价格低于 / 涨跌幅达到）、
//  阈值数字输入框与保存按钮（需求 6.1）。在 onAppear 时请求本地通知授权
//  （需求 6.2），并处理空态。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 AlertsViewModel.swift）。
//
//  _Requirements: 6.1, 6.3_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 提醒页面：提醒列表（开关 + 左滑删除 + 点按编辑）+ 新建/编辑表单 sheet + 空态。
public struct AlertsView: View {

    @StateObject private var viewModel: AlertsViewModel

    /// 是否展示新建/编辑表单 sheet。
    @State private var isPresentingForm = false

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: AlertsViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `AlertsViewModel`。
    public init(alertService: AlertService) {
        _viewModel = StateObject(wrappedValue: AlertsViewModel(alertService: alertService))
    }

    public var body: some View {
        Group {
            if viewModel.alerts.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle("提醒")
        .toolbar {
            Button {
                viewModel.startNewDraft()
                isPresentingForm = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("新建提醒")
        }
        .sheet(isPresented: $isPresentingForm) {
            AlertFormView(viewModel: viewModel, isPresented: $isPresentingForm)
        }
        .task {
            await viewModel.requestAuthorization()
        }
    }

    // MARK: - 列表

    private var list: some View {
        List {
            ForEach(viewModel.alerts) { alert in
                AlertRowView(
                    alert: alert,
                    onToggle: { viewModel.toggleEnabled(alert) }
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.beginEditing(alert)
                    isPresentingForm = true
                }
            }
            .onDelete { offsets in
                viewModel.delete(at: offsets)
            }
        }
        .listStyle(.plain)
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bell.slash")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("暂无提醒")
                .foregroundColor(.secondary)
            Button("添加提醒") {
                viewModel.startNewDraft()
                isPresentingForm = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 单行视图：左侧代码 + 市场 + 条件与阈值，右侧启用开关。
private struct AlertRowView: View {

    let alert: PriceAlert
    let onToggle: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(alert.symbol)
                        .font(.body)
                        .fontWeight(.medium)
                    Text(alert.market.displayName)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Capsule())
                }
                Text(conditionText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            // 启用开关：绑定到常量 + onChange 触发切换，避免直接改动模型。
            Toggle("", isOn: Binding(get: { alert.isEnabled }, set: { _ in onToggle() }))
                .labelsHidden()
                .accessibilityLabel("启用提醒")
        }
        .padding(.vertical, 4)
    }

    /// 条件与阈值文本：涨跌幅带百分号，价格条件直接展示阈值。
    private var conditionText: String {
        switch alert.condition {
        case .priceAbove, .priceBelow:
            return "\(alert.condition.displayName) \(AlertsViewModel.thresholdText(alert.threshold))"
        case .percentChange:
            return "\(alert.condition.displayName) \(AlertsViewModel.thresholdText(alert.threshold))%"
        }
    }
}

/// 新建 / 编辑提醒表单：代码输入 + 市场 / 条件 Picker + 阈值数字输入 + 启用开关 + 保存。
private struct AlertFormView: View {

    @ObservedObject var viewModel: AlertsViewModel
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("标的") {
                    TextField("股票代码", text: $viewModel.draftSymbol)
                        .textInputAutocapitalization(.characters)
                        .disableAutocorrection(true)
                    Picker("市场", selection: $viewModel.draftMarket) {
                        ForEach(Market.allCases, id: \.self) { market in
                            Text(market.displayName).tag(market)
                        }
                    }
                }

                Section("触发条件") {
                    Picker("条件", selection: $viewModel.draftCondition) {
                        ForEach(AlertCondition.allCases, id: \.self) { condition in
                            Text(condition.displayName).tag(condition)
                        }
                    }
                    HStack {
                        Text(thresholdLabel)
                        Spacer()
                        TextField("阈值", text: $viewModel.draftThreshold)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 120)
                    }
                }

                Section {
                    Toggle("启用", isOn: $viewModel.draftIsEnabled)
                }

                if let message = viewModel.errorMessage {
                    Section {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle(viewModel.editingID == nil ? "新建提醒" : "编辑提醒")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if viewModel.save() {
                            isPresented = false
                        }
                    }
                }
            }
        }
    }

    /// 阈值标签：涨跌幅显示「阈值（%）」，价格条件显示「阈值」。
    private var thresholdLabel: String {
        viewModel.draftCondition == .percentChange ? "阈值（%）" : "阈值"
    }
}

#endif
