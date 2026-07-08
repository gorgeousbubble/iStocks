//
//  AppEnvironment.swift
//  iStocks — App 层（组合根 / 依赖容器）
//
//  应用的「组合根」（composition root）。在此**一次性**构造并持有跨模块共享的
//  单例依赖，再通过 `@EnvironmentObject` 注入给视图树：
//  - 持久化存储 `PersistenceStore`（优先 SwiftData，回退内存实现）；
//  - 缓存 `CacheStore`；
//  - 数据源路由 `ProviderRouter`（美股 + A 股为真实 Provider，港/日/韩为骨架）；
//  - 数据层统一入口 `MarketDataRepository`；
//  - 领域服务：`WatchlistService` / `AlertService`；
//  - 设置 `SettingsViewModel`（刷新间隔 / 配色 / 默认市场 / API Key）；
//  - 共享配色主题 `AppTheme`（从设置的配色偏好派生并保持同步）。
//
//  设计要点：
//  - 整文件以 `#if canImport(SwiftUI)` 守护：组合根作为 `ObservableObject` 供 App
//    以 `@StateObject` 持有，仅在 Apple 平台参与编译（与 `iStocksApp` / `RootView` 一致）。
//  - **可安全构造**：持久化在 SwiftData 不可用或建容器失败时回退内存实现；
//    API Key 在支持 Keychain 时用 Keychain，否则回退安全的空实现，
//    因此在任意平台构造都不会崩溃。
//  - **设置驱动配色**：订阅 `SettingsViewModel.$colorScheme`，用户在设置页切换
//    配色后即时同步到 `AppTheme`，使 红涨绿跌/绿涨红跌 在全局一致生效（需求 8.1/8.2）。
//
//  _Requirements: 2.4, 8.1, 8.2_
//

#if canImport(SwiftUI)

import Foundation
import Combine
import Models
import Common
import Data
import Domain
import Features

/// 应用组合根：构造并持有共享依赖，注入视图树。
@MainActor
public final class AppEnvironment: ObservableObject {

    /// 本地持久化（自选 / 提醒 / 设置）。
    public let persistenceStore: PersistenceStore
    /// 行情 / K 线 / 基本面缓存。
    public let cache: CacheStore
    /// 数据层统一入口。
    public let repository: MarketDataRepository
    /// 自选领域服务（可观察）。
    public let watchlistService: WatchlistService
    /// 价格提醒领域服务（可观察）。
    public let alertService: AlertService
    /// 设置 ViewModel（可观察，即时持久化）。
    public let settings: SettingsViewModel
    /// 共享涨跌配色主题（从设置派生并同步）。
    public let theme: AppTheme

    private var cancellables: Set<AnyCancellable> = []

    /// 构造组合根：装配全部共享依赖。可在任意平台安全构造，不会崩溃。
    public init() {
        // 1) 持久化：优先 SwiftData，回退内存实现。
        let store = AppEnvironment.makePersistenceStore()
        self.persistenceStore = store

        // 2) 缓存 + 路由 + 仓库。
        let cache = CacheStore()
        self.cache = cache
        let router = AppEnvironment.makeRouter()
        self.repository = MarketDataRepository(router: router, cache: cache)

        // 3) 领域服务。
        self.watchlistService = WatchlistService(store: store)
        self.alertService = AlertService(store: store, scheduler: AppEnvironment.makeScheduler())

        // 4) 设置与配色主题（主题初值取自当前设置）。
        let settings = SettingsViewModel(store: store, apiKeyStore: AppEnvironment.makeAPIKeyWriter())
        self.settings = settings
        let theme = AppTheme(colorScheme: settings.colorScheme)
        self.theme = theme

        // 5) 设置的配色变更 → 同步主题（全局一致生效，需求 8.2）。
        //    仅捕获值类型/引用类型局部，避免捕获 @MainActor 的 self。
        settings.$colorScheme
            .sink { scheme in theme.colorScheme = scheme }
            .store(in: &cancellables)
    }

    // MARK: - 依赖工厂

    /// 构造持久化存储：支持 SwiftData 时优先用之，否则回退内存实现。
    private static func makePersistenceStore() -> PersistenceStore {
        #if canImport(SwiftData)
        if #available(iOS 17, macOS 14, tvOS 17, watchOS 10, *) {
            if let container = try? PersistenceContainerFactory.makeContainer() {
                return SwiftDataPersistenceStore(container: container)
            }
        }
        #endif
        return InMemoryPersistenceStore()
    }

    /// 构造数据源路由：美股 + A 股为真实 Provider（Key 经 Keychain / 空实现注入），
    /// 港 / 日 / 韩为骨架（暂不可用，触发缓存回退 / 空态）。
    private static func makeRouter() -> ProviderRouter {
        let providers: [MarketDataProvider] = [
            USStockProvider(keyProvider: makeKeyProvider(account: "finnhub")),
            CNStockProvider(keyProvider: makeKeyProvider(account: "tushare")),
            HKStockProvider(),
            JPStockProvider(),
            KRStockProvider()
        ]
        return ProviderRouter(providers: providers)
    }

    /// 为某数据源构造只读 Key 提供者：支持 Keychain 时从 Keychain 读取，否则空 Key。
    private static func makeKeyProvider(account: String) -> APIKeyProviding {
        #if canImport(Security)
        return KeychainAPIKeyStore(account: account)
        #else
        return StaticAPIKeyProvider(key: "")
        #endif
    }

    /// 构造可写 Key 存储（供设置页保存 Key）：支持 Keychain 时写 Keychain，否则内存实现。
    private static func makeAPIKeyWriter() -> APIKeyWriting {
        #if canImport(Security)
        return KeychainAPIKeyWriter()
        #else
        return InMemoryAPIKeyWriter()
        #endif
    }

    /// 构造本地通知调度器：支持 UserNotifications 时用系统实现，否则用无操作实现。
    private static func makeScheduler() -> NotificationScheduling {
        #if canImport(UserNotifications)
        return UserNotificationScheduler()
        #else
        return NoopNotificationScheduler()
        #endif
    }
}

// MARK: - 平台回退实现（仅在对应系统能力缺失时使用）

#if !canImport(Security)
/// 无 Keychain 平台的内存 Key 存储回退（不落盘，仅保证可运行）。
private final class InMemoryAPIKeyWriter: APIKeyWriting, @unchecked Sendable {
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
#endif

#if !canImport(UserNotifications)
/// 无 UserNotifications 平台的通知调度回退（无操作）。
private struct NoopNotificationScheduler: NotificationScheduling {
    func requestAuthorization() async -> Bool { false }
    func deliver(title: String, body: String, id: String) async {}
}
#endif

#endif
