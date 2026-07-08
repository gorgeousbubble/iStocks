//
//  AlertsViewModelTests.swift
//  iStocksTests
//
//  验证 AlertsViewModel（价格提醒表现层，MVVM）的核心行为（任务 11）：
//  - 新建提醒加入列表并持久化（需求 6.1）。
//  - 编辑既有提醒更新其字段（沿用同一 id，不新增条目）（需求 6.3）。
//  - 删除（按 id / 按行偏移）移除提醒（需求 6.3）。
//  - 切换启用状态翻转 isEnabled 并持久化（需求 6.3）。
//  - 校验拒绝非法阈值（非正数 / 不可解析 / 空代码），不写入（需求 6.1）。
//  - 通知授权透传（需求 6.2）。
//
//  被测路径使用纯 Swift 的 `InMemoryPersistenceStore` 与一个记录调用的
//  `MockNotificationScheduler`（NotificationScheduling），因此无需真实通知系统。
//  仅在导入 Combine 的工具链上参与编译（AlertsViewModel 以 Combine 守护）。
//

#if canImport(Combine)

import XCTest
@testable import Models
@testable import Data
@testable import Domain
@testable import Features

@MainActor
final class AlertsViewModelTests: XCTestCase {

    // MARK: - 测试替身：记录授权请求的通知调度器

    final class MockNotificationScheduler: NotificationScheduling, @unchecked Sendable {
        private let lock = NSLock()
        private var _authRequestCount = 0
        var authorizationResult: Bool

        init(authorizationResult: Bool = true) {
            self.authorizationResult = authorizationResult
        }

        var authRequestCount: Int {
            lock.lock(); defer { lock.unlock() }; return _authRequestCount
        }

        func requestAuthorization() async -> Bool {
            lock.lock(); _authRequestCount += 1; lock.unlock()
            return authorizationResult
        }

        func deliver(title: String, body: String, id: String) async {}
    }

    // MARK: - 辅助构造

    private func makeViewModel(
        store: InMemoryPersistenceStore = InMemoryPersistenceStore(),
        scheduler: MockNotificationScheduler = MockNotificationScheduler()
    ) -> AlertsViewModel {
        let service = AlertService(store: store, scheduler: scheduler)
        return AlertsViewModel(alertService: service)
    }

    // MARK: - 新建（需求 6.1）

    func testSaveNewAlertAddsToListAndPersists() {
        let store = InMemoryPersistenceStore()
        let vm = makeViewModel(store: store)

        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftCondition = .priceAbove
        vm.draftThreshold = "150"

        XCTAssertTrue(vm.save())
        XCTAssertEqual(vm.alerts.count, 1)
        XCTAssertEqual(vm.alerts.first?.symbol, "AAPL")
        XCTAssertEqual(vm.alerts.first?.threshold, 150)
        XCTAssertNil(vm.errorMessage)

        // 持久化：直接从存储回读应有该条。
        XCTAssertEqual((try? store.alerts())?.count, 1)
    }

    // MARK: - 编辑（需求 6.3）

    func testEditingExistingAlertUpdatesIt() {
        let vm = makeViewModel()

        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "150"
        XCTAssertTrue(vm.save())
        let original = vm.alerts.first!

        // 编辑：改阈值与条件。
        vm.beginEditing(original)
        vm.draftThreshold = "175"
        vm.draftCondition = .priceBelow
        XCTAssertTrue(vm.save())

        XCTAssertEqual(vm.alerts.count, 1, "编辑不应新增条目")
        XCTAssertEqual(vm.alerts.first?.id, original.id, "编辑应沿用同一 id")
        XCTAssertEqual(vm.alerts.first?.threshold, 175)
        XCTAssertEqual(vm.alerts.first?.condition, .priceBelow)
    }

    // MARK: - 删除（需求 6.3）

    func testDeleteByIDRemovesAlert() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "150"
        XCTAssertTrue(vm.save())
        let id = vm.alerts.first!.id

        vm.delete(id: id)
        XCTAssertTrue(vm.alerts.isEmpty)
    }

    func testDeleteAtOffsetsRemovesAlert() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "150"
        XCTAssertTrue(vm.save())
        vm.startNewDraft(symbol: "TSLA", market: .us)
        vm.draftThreshold = "200"
        XCTAssertTrue(vm.save())
        XCTAssertEqual(vm.alerts.count, 2)

        vm.delete(at: IndexSet(integer: 0))
        XCTAssertEqual(vm.alerts.count, 1)
    }

    // MARK: - 切换启用（需求 6.3）

    func testToggleEnabledFlipsAndPersists() {
        let store = InMemoryPersistenceStore()
        let vm = makeViewModel(store: store)
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "150"
        vm.draftIsEnabled = true
        XCTAssertTrue(vm.save())
        let alert = vm.alerts.first!
        XCTAssertTrue(alert.isEnabled)

        vm.toggleEnabled(alert)
        XCTAssertEqual(vm.alerts.first?.isEnabled, false)
        XCTAssertEqual((try? store.alerts())?.first?.isEnabled, false, "切换应持久化")

        // 再次切回。
        vm.toggleEnabled(vm.alerts.first!)
        XCTAssertEqual(vm.alerts.first?.isEnabled, true)
    }

    // MARK: - 校验拒绝非法阈值 / 空代码（需求 6.1）

    func testSaveRejectsNonPositiveThreshold() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "0"

        XCTAssertFalse(vm.save(), "阈值为 0 应被拒绝")
        XCTAssertTrue(vm.alerts.isEmpty)
        XCTAssertNotNil(vm.errorMessage)
    }

    func testSaveRejectsNegativeThreshold() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "-5"

        XCTAssertFalse(vm.save())
        XCTAssertTrue(vm.alerts.isEmpty)
    }

    func testSaveRejectsUnparseableThreshold() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "AAPL", market: .us)
        vm.draftThreshold = "abc"

        XCTAssertFalse(vm.save())
        XCTAssertTrue(vm.alerts.isEmpty)
        XCTAssertNotNil(vm.errorMessage)
    }

    func testSaveRejectsEmptySymbol() {
        let vm = makeViewModel()
        vm.startNewDraft(symbol: "   ", market: .us)
        vm.draftThreshold = "150"

        XCTAssertFalse(vm.save())
        XCTAssertTrue(vm.alerts.isEmpty)
        XCTAssertNotNil(vm.errorMessage)
    }

    func testValidatedThresholdPureLogic() {
        XCTAssertEqual(AlertsViewModel.validatedThreshold("150"), 150)
        XCTAssertEqual(AlertsViewModel.validatedThreshold(" 3.5 "), 3.5)
        XCTAssertNil(AlertsViewModel.validatedThreshold("0"))
        XCTAssertNil(AlertsViewModel.validatedThreshold("-1"))
        XCTAssertNil(AlertsViewModel.validatedThreshold(""))
        XCTAssertNil(AlertsViewModel.validatedThreshold("abc"))
    }

    // MARK: - 通知授权透传（需求 6.2）

    func testRequestAuthorizationPassthrough() async {
        let granted = MockNotificationScheduler(authorizationResult: true)
        let vmGranted = makeViewModel(scheduler: granted)
        let ok = await vmGranted.requestAuthorization()
        XCTAssertTrue(ok)
        XCTAssertEqual(granted.authRequestCount, 1)

        let denied = MockNotificationScheduler(authorizationResult: false)
        let vmDenied = makeViewModel(scheduler: denied)
        let no = await vmDenied.requestAuthorization()
        XCTAssertFalse(no)
        XCTAssertEqual(denied.authRequestCount, 1)
    }
}

#endif
