//
//  SettingsViewModelTests.swift
//  iStocksTests
//
//  针对设置 ViewModel（任务 12）`SettingsViewModel` 的单元测试。覆盖：
//  - 初始化时反映存储中的当前设置（需求 8.1）；
//  - 修改刷新间隔 / 涨跌配色 / 默认市场后「立即持久化」——用同一存储新建 VM
//    重新加载，能读到变更（需求 8.2）；
//  - 显式 setter 同样即时持久化；
//  - `saveAPIKey` 经注入的 Key 存储保存，`apiKey(for:)` 能读回；
//  - API Key 不会写入 `AppSettings`（隐私）。
//
//  被测持久化实现为 `InMemoryPersistenceStore`（纯 Swift）；Key 存储使用内存假实现
//  `InMemoryAPIKeyStore`。VM 依赖 Combine（`ObservableObject`），故整文件以
//  `#if canImport(Combine)` 守护，仅在 Apple 工具链上编译运行。
//
//  _Requirements: 8.1, 8.2_
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Features

/// 记录写入、可读回的内存 API Key 存储（测试假实现）。
private final class InMemoryAPIKeyStore: APIKeyWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func save(_ key: String, for account: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[account] = key
    }

    func read(for account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[account]
    }
}

@MainActor
final class SettingsViewModelTests: XCTestCase {

    private func makeVM(
        store: PersistenceStore,
        keyStore: APIKeyWriting = InMemoryAPIKeyStore()
    ) -> SettingsViewModel {
        SettingsViewModel(store: store, apiKeyStore: keyStore)
    }

    // MARK: - 初始加载反映存储设置（需求 8.1）

    func testInitialLoadReflectsStoredSettings() throws {
        let store = InMemoryPersistenceStore()
        try store.saveSettings(
            AppSettings(refreshInterval: 30, colorScheme: .greenUpRedDown, defaultMarket: .hk)
        )

        let vm = makeVM(store: store)

        XCTAssertEqual(vm.refreshInterval, 30)
        XCTAssertEqual(vm.colorScheme, .greenUpRedDown)
        XCTAssertEqual(vm.defaultMarket, .hk)
    }

    func testInitialLoadUsesDefaultsWhenNothingStored() {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        XCTAssertEqual(vm.refreshInterval, AppSettings.default.refreshInterval)
        XCTAssertEqual(vm.colorScheme, AppSettings.default.colorScheme)
        XCTAssertEqual(vm.defaultMarket, AppSettings.default.defaultMarket)
    }

    // MARK: - 变更立即持久化（需求 8.2）

    func testChangingRefreshIntervalPersistsImmediately() throws {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.refreshInterval = 60

        // 直接读存储确认已写入。
        XCTAssertEqual(try store.loadSettings().refreshInterval, 60)
        // 用同一存储新建 VM 重新加载，反映变更。
        let reloaded = makeVM(store: store)
        XCTAssertEqual(reloaded.refreshInterval, 60)
    }

    func testChangingColorSchemePersistsImmediately() throws {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.colorScheme = .greenUpRedDown

        XCTAssertEqual(try store.loadSettings().colorScheme, .greenUpRedDown)
        let reloaded = makeVM(store: store)
        XCTAssertEqual(reloaded.colorScheme, .greenUpRedDown)
    }

    func testChangingDefaultMarketPersistsImmediately() throws {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.defaultMarket = .cn

        XCTAssertEqual(try store.loadSettings().defaultMarket, .cn)
        let reloaded = makeVM(store: store)
        XCTAssertEqual(reloaded.defaultMarket, .cn)
    }

    func testSettingDefaultMarketToNilPersists() throws {
        let store = InMemoryPersistenceStore()
        try store.saveSettings(AppSettings(defaultMarket: .us))
        let vm = makeVM(store: store)
        XCTAssertEqual(vm.defaultMarket, .us)

        vm.defaultMarket = nil

        XCTAssertNil(try store.loadSettings().defaultMarket)
        let reloaded = makeVM(store: store)
        XCTAssertNil(reloaded.defaultMarket)
    }

    func testExplicitSettersPersistImmediately() throws {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.setRefreshInterval(10)
        vm.setColorScheme(.greenUpRedDown)
        vm.setDefaultMarket(.jp)

        let saved = try store.loadSettings()
        XCTAssertEqual(saved.refreshInterval, 10)
        XCTAssertEqual(saved.colorScheme, .greenUpRedDown)
        XCTAssertEqual(saved.defaultMarket, .jp)
    }

    func testCurrentSettingsReflectsEdits() {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.refreshInterval = 5
        vm.colorScheme = .greenUpRedDown
        vm.defaultMarket = .kr

        XCTAssertEqual(
            vm.currentSettings,
            AppSettings(refreshInterval: 5, colorScheme: .greenUpRedDown, defaultMarket: .kr)
        )
    }

    // MARK: - 初始加载不产生多余写入

    func testInitialLoadDoesNotOverwriteStoredSettings() throws {
        let store = InMemoryPersistenceStore()
        let stored = AppSettings(refreshInterval: 42, colorScheme: .greenUpRedDown, defaultMarket: .hk)
        try store.saveSettings(stored)

        _ = makeVM(store: store)

        // 仅创建 VM 不应改变已存储的设置（init 期间的赋值不触发持久化）。
        XCTAssertEqual(try store.loadSettings(), stored)
    }

    // MARK: - API Key 保存与读取（隐私：Keychain 抽象）

    func testSaveAPIKeyStoresViaInjectedKeyStore() {
        let store = InMemoryPersistenceStore()
        let keyStore = InMemoryAPIKeyStore()
        let vm = makeVM(store: store, keyStore: keyStore)

        let ok = vm.saveAPIKey("secret-123", for: "finnhub")

        XCTAssertTrue(ok)
        XCTAssertEqual(keyStore.read(for: "finnhub"), "secret-123")
        XCTAssertEqual(vm.apiKey(for: "finnhub"), "secret-123")
        XCTAssertTrue(vm.hasAPIKey(for: "finnhub"))
    }

    func testSaveAPIKeyTrimsWhitespace() {
        let keyStore = InMemoryAPIKeyStore()
        let vm = makeVM(store: InMemoryPersistenceStore(), keyStore: keyStore)

        XCTAssertTrue(vm.saveAPIKey("  token  ", for: "tushare"))
        XCTAssertEqual(keyStore.read(for: "tushare"), "token")
    }

    func testEmptyAPIKeyIsRejected() {
        let keyStore = InMemoryAPIKeyStore()
        let vm = makeVM(store: InMemoryPersistenceStore(), keyStore: keyStore)

        XCTAssertFalse(vm.saveAPIKey("   ", for: "finnhub"))
        XCTAssertNil(keyStore.read(for: "finnhub"))
        XCTAssertFalse(vm.hasAPIKey(for: "finnhub"))
    }

    // MARK: - API Key 绝不写入 AppSettings（隐私）

    func testAPIKeyIsNotWrittenIntoAppSettings() throws {
        let store = InMemoryPersistenceStore()
        let vm = makeVM(store: store)

        vm.saveAPIKey("super-secret", for: "finnhub")

        // 设置存储中不应出现任何 Key 痕迹：设置仍为默认值。
        let settings = try store.loadSettings()
        XCTAssertEqual(settings, AppSettings.default)

        // 通过 Encodable 序列化确认 AppSettings 不包含该 Key 字符串。
        let data = try JSONEncoder().encode(settings)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("super-secret"))
    }

    func testProvidersListCoversExpectedAccounts() {
        let accounts = SettingsViewModel.apiKeyProviders.map { $0.account }
        XCTAssertTrue(accounts.contains("finnhub"))
        XCTAssertTrue(accounts.contains("tushare"))
    }
}

#endif
