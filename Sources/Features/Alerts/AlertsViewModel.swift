//
//  AlertsViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  价格提醒的 ViewModel（任务 11）。负责：
//  - 从 `AlertService` 订阅可观察的提醒列表（`alerts`），供 `AlertsView` 渲染
//    （需求 6.3：查看提醒）；
//  - 维护一份「草稿表单」状态（symbol / market / condition / threshold 文本 /
//    isEnabled），用于新建或编辑一条提醒；`save()` 先校验阈值合法，再委托
//    `AlertService.saveAlert(_:)` 持久化（需求 6.1：保存提醒规则）；
//  - 删除（左滑 / 按 id）、切换启用状态（需求 6.3：编辑 / 删除提醒）；
//  - 透传本地通知授权请求（需求 6.2），供视图在 onAppear 时调用。
//
//  设计要点：
//  - 类型标注 `@MainActor`：所有已发布状态在主线程更新，符合「UI 状态在主线程
//    更新」的约束。`AlertService` 本身即 `@MainActor` 且为 `ObservableObject`。
//  - 校验 / 映射逻辑保持为可测试的纯逻辑：`validatedThreshold`（静态纯函数）
//    与 `makeAlert(from:)` 便于在无 SwiftUI 视图的情况下单元测试。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject` +
//    订阅 `AlertService.$alerts`），故用 `#if canImport(Combine)` 守护，从而可在
//    导入 Combine 的 Apple 工具链上被测试，无需实例化任何 SwiftUI 视图。
//
//  _Requirements: 6.1, 6.3_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 价格提醒 ViewModel。
///
/// 用法：注入价格提醒领域服务 `AlertService`。视图订阅 `alerts` 渲染列表；
/// 通过绑定 `draftSymbol` / `draftMarket` / `draftCondition` / `draftThreshold`
/// / `draftIsEnabled` 编辑草稿，调用 `save()` 保存；`delete(at:)` / `delete(id:)`
/// 删除；`toggleEnabled(_:)` 切换启用；`requestAuthorization()` 请求通知授权。
@MainActor
public final class AlertsViewModel: ObservableObject {

    /// 当前提醒列表（来自 `AlertService`，按存储的稳定顺序）。仅由本 VM 内部更新。
    /// _Requirements: 6.3_
    @Published public private(set) var alerts: [PriceAlert] = []

    // MARK: 草稿表单字段（新建 / 编辑）

    /// 草稿：股票代码。
    @Published public var draftSymbol: String = ""
    /// 草稿：市场。
    @Published public var draftMarket: Market = .us
    /// 草稿：触发条件。
    @Published public var draftCondition: AlertCondition = .priceAbove
    /// 草稿：阈值文本（供数字输入框绑定，`save()` 时解析并校验）。
    @Published public var draftThreshold: String = ""
    /// 草稿：是否启用。
    @Published public var draftIsEnabled: Bool = true

    /// 正在编辑的提醒 id；`nil` 表示草稿为「新建」。编辑时保留原 id 以便 upsert 覆盖。
    @Published public private(set) var editingID: UUID?

    /// 最近一次保存校验失败的可读信息；校验通过或未提交时为 `nil`。
    @Published public private(set) var errorMessage: String?

    private let alertService: AlertService
    private var cancellables: Set<AnyCancellable> = []

    /// - Parameter alertService: 价格提醒领域服务，提供可观察的提醒列表与增删改能力。
    public init(alertService: AlertService) {
        self.alertService = alertService

        // 订阅提醒列表变化。sink 会立即投递当前值，因此 alerts 在 init 时即被填充。
        alertService.$alerts
            .sink { [weak self] alerts in
                self?.alerts = alerts
            }
            .store(in: &cancellables)
    }

    // MARK: - 通知授权（需求 6.2）

    /// 请求本地通知授权（透传给 `AlertService`）。视图可在 onAppear 时调用。
    /// _Requirements: 6.2_
    @discardableResult
    public func requestAuthorization() async -> Bool {
        await alertService.requestAuthorization()
    }

    // MARK: - 草稿管理（需求 6.1、6.3）

    /// 重置草稿为「新建」初始态（可预置一只股票的 symbol / market）。
    public func startNewDraft(symbol: String = "", market: Market = .us) {
        editingID = nil
        draftSymbol = symbol
        draftMarket = market
        draftCondition = .priceAbove
        draftThreshold = ""
        draftIsEnabled = true
        errorMessage = nil
    }

    /// 载入一条既有提醒到草稿以便编辑（保留其 id，`save()` 将 upsert 覆盖）。
    /// _Requirements: 6.3_
    public func beginEditing(_ alert: PriceAlert) {
        editingID = alert.id
        draftSymbol = alert.symbol
        draftMarket = alert.market
        draftCondition = alert.condition
        draftThreshold = AlertsViewModel.thresholdText(alert.threshold)
        draftIsEnabled = alert.isEnabled
        errorMessage = nil
    }

    /// 依据当前草稿保存提醒（新建或编辑）。
    ///
    /// 行为：先校验 symbol 非空且阈值可解析为正数；校验失败设置 `errorMessage`
    /// 并返回 `false`（不写入）。校验通过则构造 `PriceAlert`（编辑时沿用原 id）
    /// 委托 `AlertService.saveAlert(_:)` 持久化，清空错误并返回 `true`。
    /// _Requirements: 6.1, 6.3_
    @discardableResult
    public func save() -> Bool {
        guard let alert = makeAlert() else { return false }
        alertService.saveAlert(alert)
        errorMessage = nil
        return true
    }

    /// 依据当前草稿构造一条 `PriceAlert`；校验失败时设置 `errorMessage` 并返回 `nil`。
    /// 该方法是纯粹的「校验 + 映射」逻辑，便于单元测试。
    /// _Requirements: 6.1_
    public func makeAlert() -> PriceAlert? {
        let symbol = draftSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !symbol.isEmpty else {
            errorMessage = "请输入股票代码"
            return nil
        }
        guard let threshold = AlertsViewModel.validatedThreshold(draftThreshold) else {
            errorMessage = "请输入有效的阈值（大于 0 的数字）"
            return nil
        }
        return PriceAlert(
            id: editingID ?? UUID(),
            symbol: symbol,
            market: draftMarket,
            condition: draftCondition,
            threshold: threshold,
            isEnabled: draftIsEnabled
        )
    }

    // MARK: - 删除（需求 6.3）

    /// 左滑删除：按行偏移移除对应提醒并持久化。
    /// _Requirements: 6.3_
    public func delete(at offsets: IndexSet) {
        let ids = offsets.compactMap { offset -> UUID? in
            guard alerts.indices.contains(offset) else { return nil }
            return alerts[offset].id
        }
        for id in ids {
            alertService.deleteAlert(id: id)
        }
    }

    /// 按 id 删除提醒并持久化。
    /// _Requirements: 6.3_
    public func delete(id: UUID) {
        alertService.deleteAlert(id: id)
    }

    // MARK: - 切换启用（需求 6.3）

    /// 切换某条提醒的启用状态并持久化（以相同 id upsert 覆盖）。
    /// _Requirements: 6.3_
    public func toggleEnabled(_ alert: PriceAlert) {
        var updated = alert
        updated.isEnabled.toggle()
        alertService.saveAlert(updated)
    }

    // MARK: - 纯逻辑辅助（可测试）

    /// 校验阈值文本：解析为 `Double` 且必须为有限正数（> 0）。失败返回 `nil`。
    /// _Requirements: 6.1_
    public static func validatedThreshold(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else {
            return nil
        }
        return value
    }

    /// 将阈值数值格式化为编辑框文本：整数省略小数点，否则保留原值。
    static func thresholdText(_ value: Double) -> String {
        if value == value.rounded() {
            return String(Int(value))
        }
        return String(value)
    }
}

#endif
