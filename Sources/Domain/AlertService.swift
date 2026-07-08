//
//  AlertService.swift
//  iStocks — Domain 层 / 领域服务
//
//  价格提醒（Price Alert）领域服务：封装提醒的保存 / 编辑 / 删除与持久化，并在
//  行情触及阈值时通过「本地通知」提醒用户。对外发布一个「可观察」的提醒列表，
//  供表现层（SwiftUI ViewModel / View）订阅（需求 6.3：查看 / 编辑 / 删除提醒）。
//
//  设计要点：
//  - 依赖注入 `PersistenceStore`（Data 层持久化抽象），因此可在测试中用
//    `InMemoryPersistenceStore`，也可在生产中用 `SwiftDataPersistenceStore`
//    （需求 6.1：保存提醒规则并持久化）。
//  - 每次变更（save/delete）都先写持久化，再从存储回读，刷新 `alerts`。
//    这保证 `alerts` 恒等于持久化状态（稳定排序），符合「需求 6.3」。
//  - **本地通知抽象**：通知能力被抽象为 `NotificationScheduling` 协议，
//    生产用 `UserNotificationScheduler`（基于 `UNUserNotificationCenter`，
//    以 `#if canImport(UserNotifications)` 守护，非 Apple 工具链不参与编译）；
//    测试用 Mock 记录权限请求与投递，从而无需真实通知系统即可验证触发逻辑
//    （需求 6.2）。
//  - 跨平台可观察：当 Combine 可用（SwiftUI 场景）时，本类型是 `ObservableObject`，
//    以 `@Published private(set) var alerts` 发布变化；当 Combine 不可用时退化为
//    普通 `final class`，仍以 `alerts` 暴露状态并提供可选的 `onChange` 回调。
//    两条分支方法体一致，核心触发逻辑集中在共享扩展中，可在任意工具链上测试。
//
//  触发逻辑约定（`evaluate(quote:)`，明确便于测试验证）：
//   1. 仅评估「已启用」且 `symbol` 与 `market` 同时匹配传入行情的提醒；
//      其他标的 / 市场的提醒不受影响。
//   2. 条件判定（阈值「触及」采用「至 / 超过」语义）：
//        - priceAbove    → quote.price >= threshold
//        - priceBelow    → quote.price <= threshold
//        - percentChange → abs(quote.changePercent) >= threshold
//   3. 每个被触发的提醒投递**恰好一条**本地通知。
//   4. **去重（de-dup）**：提醒一旦触发即被标记为「已触发」（`isEnabled=false`）
//      并持久化，因此后续行情 tick 不会对同一提醒重复投递通知，直到用户重新
//      启用它。返回本次被触发的提醒列表（其 `isEnabled` 反映触发前的原值）。
//
//  _Requirements: 6.1, 6.2, 6.3_
//

import Foundation
import Models
import Data

// MARK: - 通知调度抽象

/// 本地通知调度能力（需求 6.2）。抽象为协议以便注入，测试可用 Mock 替换真实系统。
public protocol NotificationScheduling {
    /// 请求本地通知授权。返回是否已获授权。
    func requestAuthorization() async -> Bool
    /// 投递一条本地通知。`id` 为通知标识（用于去重 / 更新）。
    func deliver(title: String, body: String, id: String) async
}

#if canImport(UserNotifications)
import UserNotifications

/// 基于 `UNUserNotificationCenter` 的真实通知调度实现（仅 Apple 平台）。
public final class UserNotificationScheduler: NotificationScheduling {

    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    public func deliver(title: String, body: String, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // trigger 为 nil 表示立即投递。
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await center.add(request)
    }
}
#endif

#if canImport(Combine)
import Combine

/// 价格提醒领域服务（Combine / SwiftUI 版本）。
///
/// 作为 `ObservableObject`，SwiftUI 视图可 `@StateObject` / `@ObservedObject` 持有它，
/// 并在 `alerts` 变化时自动刷新。
public final class AlertService: ObservableObject {

    /// 当前提醒列表（按存储的稳定顺序）。仅可由本服务内部更新。
    @Published public private(set) var alerts: [PriceAlert] = []

    let store: PersistenceStore
    let scheduler: NotificationScheduling

    /// - Parameters:
    ///   - store: 提醒持久化存储（增删改查）。
    ///   - scheduler: 本地通知调度器（生产注入 `UserNotificationScheduler`，测试注入 Mock）。
    public init(store: PersistenceStore, scheduler: NotificationScheduling) {
        self.store = store
        self.scheduler = scheduler
        reload()
    }

    /// 在主线程更新已发布的提醒列表。
    @MainActor
    func setAlerts(_ alerts: [PriceAlert]) {
        self.alerts = alerts
    }
}

#else

/// 价格提醒领域服务（无 Combine 的回退版本）。
///
/// 方法体与 Combine 版本完全一致；通过可选的 `onChange` 回调向上层通知变化。
public final class AlertService {

    /// 当前提醒列表（按存储的稳定顺序）。仅可由本服务内部更新。
    public private(set) var alerts: [PriceAlert] = [] {
        didSet { onChange?(alerts) }
    }

    /// `alerts` 变化时的回调（可选）。
    public var onChange: (([PriceAlert]) -> Void)?

    let store: PersistenceStore
    let scheduler: NotificationScheduling

    /// - Parameters:
    ///   - store: 提醒持久化存储（增删改查）。
    ///   - scheduler: 本地通知调度器（生产注入 `UserNotificationScheduler`，测试注入 Mock）。
    public init(store: PersistenceStore, scheduler: NotificationScheduling) {
        self.store = store
        self.scheduler = scheduler
        reload()
    }

    /// 在主线程更新提醒列表。
    @MainActor
    func setAlerts(_ alerts: [PriceAlert]) {
        self.alerts = alerts
    }
}

#endif

// MARK: - 共享逻辑（两分支复用，跨平台一致）

extension AlertService {

    // MARK: 通知授权（需求 6.2）

    /// 请求本地通知授权（透传给注入的调度器）。返回是否已获授权。
    @discardableResult
    public func requestAuthorization() async -> Bool {
        await scheduler.requestAuthorization()
    }

    // MARK: CRUD（需求 6.1、6.3）

    /// 保存或编辑一条提醒（以 `id` 为主键 upsert）并持久化，随后刷新 `alerts`。
    /// 用相同 `id` 的提醒再次调用即为「编辑」。
    /// _Requirements: 6.1, 6.3_
    public func saveAlert(_ alert: PriceAlert) {
        try? store.upsertAlert(alert)
        reload()
    }

    /// 按 `id` 删除一条提醒并持久化，随后刷新 `alerts`。不存在时静默返回。
    /// _Requirements: 6.3_
    public func deleteAlert(id: UUID) {
        try? store.removeAlert(id: id)
        reload()
    }

    /// 从存储重新加载提醒到 `alerts`（按存储的稳定排序）。
    /// _Requirements: 6.3_
    public func reload() {
        alerts = (try? store.alerts()) ?? []
    }

    // MARK: 触发评估（需求 6.2）

    /// 评估传入行情，对每个匹配且被触发的提醒投递一条本地通知，并返回被触发的提醒。
    ///
    /// 触发后立即将该提醒标记为已触发（`isEnabled=false`）并持久化，实现去重：
    /// 后续对同一行情 / 同一提醒的重复评估不会再次投递通知。
    ///
    /// - Parameter quote: 最新行情快照。
    /// - Returns: 本次被触发的提醒（其字段为触发前的原值，`isEnabled` 仍为 `true`）。
    /// _Requirements: 6.2_
    @discardableResult
    public func evaluate(quote: Quote) async -> [PriceAlert] {
        let current = (try? store.alerts()) ?? []
        var triggered: [PriceAlert] = []

        for alert in current {
            guard alert.isEnabled,
                  alert.symbol == quote.symbol,
                  alert.market == quote.market,
                  AlertService.isTriggered(alert, by: quote)
            else { continue }

            // 投递恰好一条本地通知。
            await scheduler.deliver(
                title: AlertService.notificationTitle(for: alert),
                body: AlertService.notificationBody(for: alert, quote: quote),
                id: alert.id.uuidString
            )

            // 去重：标记为已触发并持久化。
            var fired = alert
            fired.isEnabled = false
            try? store.upsertAlert(fired)

            triggered.append(alert)
        }

        // 触发导致启用状态变化，刷新可观察列表。
        if !triggered.isEmpty {
            let refreshed = (try? store.alerts()) ?? []
            await setAlerts(refreshed)
        }

        return triggered
    }

    /// 纯函数：判定某条提醒是否被给定行情触发（阈值采用「至 / 超过」语义）。
    /// 调用方需先确保 `symbol` / `market` 匹配且 `isEnabled == true`。
    static func isTriggered(_ alert: PriceAlert, by quote: Quote) -> Bool {
        switch alert.condition {
        case .priceAbove:
            return quote.price >= alert.threshold
        case .priceBelow:
            return quote.price <= alert.threshold
        case .percentChange:
            return abs(quote.changePercent) >= alert.threshold
        }
    }

    /// 通知标题：股票代码。
    static func notificationTitle(for alert: PriceAlert) -> String {
        alert.symbol
    }

    /// 通知正文：描述触发的条件与当前值。
    static func notificationBody(for alert: PriceAlert, quote: Quote) -> String {
        switch alert.condition {
        case .priceAbove, .priceBelow:
            return "\(alert.condition.displayName) \(alert.threshold)（当前 \(quote.price)）"
        case .percentChange:
            return "\(alert.condition.displayName) \(alert.threshold)%（当前 \(quote.changePercent)%）"
        }
    }
}
