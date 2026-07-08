//
//  SettingsViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  应用设置的 ViewModel（任务 12）。负责：
//  - 在初始化时从注入的 `PersistenceStore` 载入当前 `AppSettings`（需求 8.1）；
//  - 暴露可编辑的已发布状态（刷新间隔 / 涨跌配色 / 默认市场），供 `SettingsView`
//    双向绑定；任一项变更「立即生效并持久化」（需求 8.2）；
//  - 通过注入的 `APIKeyWriting` 抽象安全保存 / 读取各数据源的 API Key（生产为
//    Keychain）。Key **绝不**写入 `AppSettings` / `UserDefaults`（隐私要求）。
//
//  设计要点：
//  - 类型标注 `@MainActor`：所有已发布状态在主线程更新，符合「UI 状态在主线程
//    更新」的约束。
//  - 三个可编辑属性使用 `didSet` 在每次变更后持久化。属性观察器在初始化期间的
//    赋值不会触发，因此从存储载入初值时不会产生多余的写入。
//  - 另提供显式 setter（`setRefreshInterval` / `setColorScheme` /
//    `setDefaultMarket`）与只读的 `currentSettings`，便于命令式调用与其它服务读取。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject`），故用
//    `#if canImport(Combine)` 守护，可在导入 Combine 的 Apple 工具链上被测试，
//    无需实例化任何 SwiftUI 视图。
//
//  _Requirements: 8.1, 8.2_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data

/// 应用设置 ViewModel。
///
/// 用法：注入 `PersistenceStore`（读写设置）与 `APIKeyWriting`（安全存取 Key）。
/// 视图绑定 `refreshInterval` / `colorScheme` / `defaultMarket`，任一变更即刻持久化；
/// API Key 通过 `saveAPIKey(_:for:)` 保存、`apiKey(for:)` 读取。
@MainActor
public final class SettingsViewModel: ObservableObject {

    // MARK: - 预设与描述

    /// 刷新间隔预设（秒）。供设置页以选择器呈现（需求 8.1）。
    public static let refreshIntervalOptions: [TimeInterval] = [5, 10, 15, 30, 60]

    /// 一个可配置 API Key 的数据源描述。
    public struct APIKeyProvider: Identifiable, Hashable, Sendable {
        /// Keychain account 标识（用于区分不同数据源）。
        public let account: String
        /// 面向用户的展示名。
        public let displayName: String
        public var id: String { account }

        public init(account: String, displayName: String) {
            self.account = account
            self.displayName = displayName
        }
    }

    /// 支持配置 Key 的数据源列表（美股 Finnhub / A 股 Tushare）。
    public static let apiKeyProviders: [APIKeyProvider] = [
        APIKeyProvider(account: "finnhub", displayName: "Finnhub（美股）"),
        APIKeyProvider(account: "tushare", displayName: "Tushare（A 股）")
    ]

    // MARK: - 可编辑设置（需求 8.1、8.2）

    /// 行情刷新间隔（秒）。变更后立即持久化。
    /// _Requirements: 8.1, 8.2_
    @Published public var refreshInterval: TimeInterval { didSet { persist() } }

    /// 涨跌配色方案（红涨绿跌 / 绿涨红跌）。变更后立即持久化。
    /// _Requirements: 8.1, 8.2_
    @Published public var colorScheme: ColorSchemePreference { didSet { persist() } }

    /// 默认市场（`nil` 表示「全部」）。变更后立即持久化。
    /// _Requirements: 8.1, 8.2_
    @Published public var defaultMarket: Market? { didSet { persist() } }

    // MARK: - 状态反馈

    /// 最近一次持久化失败的可读信息；成功时为 `nil`。
    @Published public private(set) var errorMessage: String?

    /// 最近一次 API Key 保存的可读状态信息（成功 / 失败原因）。
    @Published public private(set) var apiKeyStatusMessage: String?

    private let store: PersistenceStore
    private let apiKeyStore: APIKeyWriting

    /// - Parameters:
    ///   - store: 本地持久化存储，用于读写 `AppSettings`。
    ///   - apiKeyStore: API Key 安全存储抽象（生产注入 `KeychainAPIKeyWriter`）。
    public init(store: PersistenceStore, apiKeyStore: APIKeyWriting) {
        self.store = store
        self.apiKeyStore = apiKeyStore

        // 载入当前设置作为初值。init 期间的赋值不会触发 didSet，故不会产生写入。
        let settings = (try? store.loadSettings()) ?? .default
        self.refreshInterval = settings.refreshInterval
        self.colorScheme = settings.colorScheme
        self.defaultMarket = settings.defaultMarket
    }

    // MARK: - 供其它服务读取的当前设置

    /// 当前设置的值快照。供行情刷新等服务读取（如读取刷新间隔 / 配色 / 默认市场）。
    public var currentSettings: AppSettings {
        AppSettings(
            refreshInterval: refreshInterval,
            colorScheme: colorScheme,
            defaultMarket: defaultMarket
        )
    }

    // MARK: - 显式 setter（命令式调用，等价于直接赋值 + 持久化）

    /// 设置刷新间隔并立即持久化。
    /// _Requirements: 8.2_
    public func setRefreshInterval(_ value: TimeInterval) { refreshInterval = value }

    /// 设置涨跌配色并立即持久化。
    /// _Requirements: 8.2_
    public func setColorScheme(_ value: ColorSchemePreference) { colorScheme = value }

    /// 设置默认市场并立即持久化。
    /// _Requirements: 8.2_
    public func setDefaultMarket(_ value: Market?) { defaultMarket = value }

    // MARK: - API Key 配置（隐私：Keychain）

    /// 为指定数据源安全保存 API Key（生产写入 Keychain）。
    ///
    /// 行为：去除首尾空白后校验非空；空则设置状态信息并返回 `false`（不写入）。
    /// 保存成功设置成功状态并返回 `true`，失败设置失败状态并返回 `false`。
    /// Key **不会**写入 `AppSettings` / `UserDefaults`。
    /// _Requirements: 8.1_
    @discardableResult
    public func saveAPIKey(_ key: String, for account: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            apiKeyStatusMessage = "请输入有效的 API Key"
            return false
        }
        do {
            try apiKeyStore.save(trimmed, for: account)
            apiKeyStatusMessage = "已保存"
            return true
        } catch {
            let reason = (error as? MarketDataError)?.message ?? error.localizedDescription
            apiKeyStatusMessage = "保存失败：\(reason)"
            return false
        }
    }

    /// 读取指定数据源已保存的 Key；不存在返回 `nil`。
    public func apiKey(for account: String) -> String? {
        apiKeyStore.read(for: account)
    }

    /// 指定数据源是否已配置非空 Key。
    public func hasAPIKey(for account: String) -> Bool {
        !(apiKey(for: account) ?? "").isEmpty
    }

    // MARK: - 私有

    /// 将当前设置覆盖式写入存储；失败时记录可读错误信息。
    /// _Requirements: 8.2_
    private func persist() {
        do {
            try store.saveSettings(currentSettings)
            errorMessage = nil
        } catch {
            errorMessage = (error as? MarketDataError)?.message ?? error.localizedDescription
        }
    }
}

#endif
