//
//  SettingsView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  应用设置视图（任务 12）。以 `Form` 呈现：
//  - 刷新间隔选择（预设间隔，需求 8.1）；
//  - 涨跌配色选择（红涨绿跌 / 绿涨红跌，需求 8.1）；
//  - 默认市场选择（全部 + 各市场，需求 8.1）；
//  - API Key 配置区：每个数据源一个 `SecureField` + 保存按钮，保存至 Keychain。
//  任一设置项变更即刻生效并持久化（需求 8.2）。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分（VM 见 SettingsViewModel.swift）。
//
//  _Requirements: 8.1, 8.2_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data

/// 设置页面：刷新间隔 / 涨跌配色 / 默认市场 / API Key 配置。
public struct SettingsView: View {

    @StateObject private var viewModel: SettingsViewModel

    /// 各数据源 API Key 输入草稿（account -> 输入文本）。
    @State private var apiKeyDrafts: [String: String] = [:]

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: SettingsViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `SettingsViewModel`。
    public init(store: PersistenceStore, apiKeyStore: APIKeyWriting) {
        _viewModel = StateObject(
            wrappedValue: SettingsViewModel(store: store, apiKeyStore: apiKeyStore)
        )
    }

    public var body: some View {
        Form {
            refreshIntervalSection
            colorSchemeSection
            defaultMarketSection
            apiKeySection
        }
        .navigationTitle("设置")
    }

    // MARK: - 刷新间隔（需求 8.1）

    private var refreshIntervalSection: some View {
        Section("刷新间隔") {
            Picker("刷新间隔", selection: $viewModel.refreshInterval) {
                ForEach(SettingsViewModel.refreshIntervalOptions, id: \.self) { interval in
                    Text(intervalLabel(interval)).tag(interval)
                }
            }
        }
    }

    private func intervalLabel(_ interval: TimeInterval) -> String {
        "\(Int(interval)) 秒"
    }

    // MARK: - 涨跌配色（需求 8.1）

    private var colorSchemeSection: some View {
        Section("涨跌配色") {
            Picker("涨跌配色", selection: $viewModel.colorScheme) {
                ForEach(ColorSchemePreference.allCases, id: \.self) { scheme in
                    Text(scheme.displayName).tag(scheme)
                }
            }
            .pickerStyle(.inline)
        }
    }

    // MARK: - 默认市场（需求 8.1）

    private var defaultMarketSection: some View {
        Section("默认市场") {
            Picker("默认市场", selection: $viewModel.defaultMarket) {
                Text("全部").tag(Market?.none)
                ForEach(Market.allCases, id: \.self) { market in
                    Text(market.displayName).tag(Market?.some(market))
                }
            }
        }
    }

    // MARK: - API Key 配置（隐私：Keychain）

    private var apiKeySection: some View {
        Section {
            ForEach(SettingsViewModel.apiKeyProviders) { provider in
                apiKeyRow(provider)
            }
            if let status = viewModel.apiKeyStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("API Key 配置")
        } footer: {
            Text("Key 将安全保存于系统 Keychain，不会写入普通设置。")
        }
    }

    private func apiKeyRow(_ provider: SettingsViewModel.APIKeyProvider) -> some View {
        HStack {
            SecureField(
                provider.displayName,
                text: draftBinding(for: provider.account)
            )
            .textContentType(.password)
            .disableAutocorrection(true)

            Button("保存") {
                let key = apiKeyDrafts[provider.account] ?? ""
                if viewModel.saveAPIKey(key, for: provider.account) {
                    apiKeyDrafts[provider.account] = ""
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("保存 \(provider.displayName) 的 API Key")

            if viewModel.hasAPIKey(for: provider.account) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundColor(.green)
                    .accessibilityLabel("\(provider.displayName) 已配置")
            }
        }
    }

    /// 为某个数据源的输入草稿创建绑定。
    private func draftBinding(for account: String) -> Binding<String> {
        Binding(
            get: { apiKeyDrafts[account] ?? "" },
            set: { apiKeyDrafts[account] = $0 }
        )
    }
}

#endif
