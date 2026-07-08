//
//  AlertServiceTests.swift
//  iStocksTests
//
//  验证 AlertService（价格提醒领域服务）的核心行为：
//  - CRUD：保存 / 编辑 / 删除提醒并可列出（需求 6.1、6.3）。
//  - 通知授权透传（需求 6.2）。
//  - 触发逻辑：三种条件在「至 / 超过」阈值时触发、未达阈值不触发；
//    已禁用提醒不触发；其他 symbol / market 不受影响（需求 6.2）。
//  - 投递语义：命中触发投递恰好一条通知；去重防止重复投递（需求 6.2）。
//
//  被测路径使用纯 Swift 的 `InMemoryPersistenceStore` 与一个记录调用的
//  `MockNotificationScheduler`，因此无需真实通知系统即可在任意工具链上运行。
//

import XCTest
@testable import Models
@testable import Data
@testable import Domain

final class AlertServiceTests: XCTestCase {

    // MARK: - 测试替身：记录投递与授权调用的通知调度器

    /// 记录每次投递与授权请求，供断言使用（线程安全）。
    final class MockNotificationScheduler: NotificationScheduling, @unchecked Sendable {
        struct Delivery: Equatable {
            let title: String
            let body: String
            let id: String
        }

        private let lock = NSLock()
        private var _deliveries: [Delivery] = []
        private var _authRequestCount = 0
        /// `requestAuthorization()` 的返回值（可配置）。
        var authorizationResult: Bool

        init(authorizationResult: Bool = true) {
            self.authorizationResult = authorizationResult
        }

        var deliveries: [Delivery] {
            lock.lock(); defer { lock.unlock() }; return _deliveries
        }

        var authRequestCount: Int {
            lock.lock(); defer { lock.unlock() }; return _authRequestCount
        }

        func requestAuthorization() async -> Bool {
            lock.lock(); _authRequestCount += 1; lock.unlock()
            return authorizationResult
        }

        func deliver(title: String, body: String, id: String) async {
            lock.lock()
            _deliveries.append(Delivery(title: title, body: body, id: id))
            lock.unlock()
        }
    }

    // MARK: - 辅助构造

    private func makeQuote(
        symbol: String = "AAPL",
        market: Market = .us,
        price: Double = 100,
        changePercent: Double = 0
    ) -> Quote {
        Quote(symbol: symbol, market: market, price: price, change: 0,
              changePercent: changePercent, open: price, high: price, low: price,
              volume: 1000, timestamp: Date(timeIntervalSince1970: 0), isDelayed: false)
    }

    private func makeService(
        store: InMemoryPersistenceStore = InMemoryPersistenceStore(),
        scheduler: MockNotificationScheduler = MockNotificationScheduler()
    ) -> AlertService {
        AlertService(store: store, scheduler: scheduler)
    }

    // MARK: - CRUD（需求 6.1、6.3）

    func testSaveEditDeleteAndList() {
        let store = InMemoryPersistenceStore()
        let service = makeService(store: store)

        // 保存两条提醒。
        let a = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150)
        let b = PriceAlert(symbol: "TSLA", market: .us, condition: .priceBelow, threshold: 200)
        service.saveAlert(a)
        service.saveAlert(b)

        XCTAssertEqual(service.alerts.count, 2)
        XCTAssertTrue(service.alerts.contains(where: { $0.id == a.id && $0.threshold == 150 }))

        // 编辑：相同 id upsert 覆盖阈值。
        var edited = a
        edited.threshold = 175
        service.saveAlert(edited)
        XCTAssertEqual(service.alerts.count, 2, "编辑不应新增条目")
        XCTAssertEqual(service.alerts.first(where: { $0.id == a.id })?.threshold, 175)

        // 删除。
        service.deleteAlert(id: b.id)
        XCTAssertEqual(service.alerts.count, 1)
        XCTAssertFalse(service.alerts.contains(where: { $0.id == b.id }))

        // 删除不存在的 id 应静默无副作用。
        service.deleteAlert(id: UUID())
        XCTAssertEqual(service.alerts.count, 1)
    }

    func testReloadReflectsPersistedState() {
        let store = InMemoryPersistenceStore()
        let alert = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 100)
        try? store.upsertAlert(alert)

        // 服务初始化时应从存储回读。
        let service = makeService(store: store)
        XCTAssertEqual(service.alerts.count, 1)
        XCTAssertEqual(service.alerts.first?.id, alert.id)
    }

    // MARK: - 通知授权透传（需求 6.2）

    func testRequestAuthorizationPassthrough() async {
        let granted = MockNotificationScheduler(authorizationResult: true)
        let serviceGranted = makeService(scheduler: granted)
        let ok = await serviceGranted.requestAuthorization()
        XCTAssertTrue(ok)
        XCTAssertEqual(granted.authRequestCount, 1)

        let denied = MockNotificationScheduler(authorizationResult: false)
        let serviceDenied = makeService(scheduler: denied)
        let no = await serviceDenied.requestAuthorization()
        XCTAssertFalse(no)
        XCTAssertEqual(denied.authRequestCount, 1)
    }

    // MARK: - 触发逻辑：三种条件（需求 6.2）

    func testPriceAboveTriggersAtAndOverThreshold() async {
        // 至阈值触发。
        let atStore = InMemoryPersistenceStore()
        let atScheduler = MockNotificationScheduler()
        let atService = AlertService(store: atStore, scheduler: atScheduler)
        atService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))
        let atTriggered = await atService.evaluate(quote: makeQuote(price: 150))
        XCTAssertEqual(atTriggered.count, 1, "price == threshold 应触发")

        // 超过阈值触发。
        let overStore = InMemoryPersistenceStore()
        let overScheduler = MockNotificationScheduler()
        let overService = AlertService(store: overStore, scheduler: overScheduler)
        overService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))
        let overTriggered = await overService.evaluate(quote: makeQuote(price: 151))
        XCTAssertEqual(overTriggered.count, 1)

        // 低于阈值不触发。
        let underStore = InMemoryPersistenceStore()
        let underScheduler = MockNotificationScheduler()
        let underService = AlertService(store: underStore, scheduler: underScheduler)
        underService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))
        let underTriggered = await underService.evaluate(quote: makeQuote(price: 149))
        XCTAssertTrue(underTriggered.isEmpty, "price < threshold 不应触发")
        XCTAssertTrue(underScheduler.deliveries.isEmpty)
    }

    func testPriceBelowTriggersAtAndUnderThreshold() async {
        // 至阈值触发。
        let atService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        atService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceBelow, threshold: 100))
        XCTAssertEqual(await atService.evaluate(quote: makeQuote(price: 100)).count, 1, "price == threshold 应触发")

        // 低于阈值触发。
        let underService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        underService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceBelow, threshold: 100))
        XCTAssertEqual(await underService.evaluate(quote: makeQuote(price: 99)).count, 1)

        // 高于阈值不触发。
        let overService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        overService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceBelow, threshold: 100))
        XCTAssertTrue(await overService.evaluate(quote: makeQuote(price: 101)).isEmpty)
    }

    func testPercentChangeTriggersOnAbsoluteMagnitude() async {
        // 正向达到阈值触发。
        let upService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        upService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .percentChange, threshold: 5))
        XCTAssertEqual(await upService.evaluate(quote: makeQuote(changePercent: 5)).count, 1, "涨幅 == 阈值应触发")

        // 负向（绝对值）达到阈值触发。
        let downService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        downService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .percentChange, threshold: 5))
        XCTAssertEqual(await downService.evaluate(quote: makeQuote(changePercent: -6)).count, 1, "跌幅绝对值超过阈值应触发")

        // 绝对值未达阈值不触发。
        let flatService = AlertService(store: InMemoryPersistenceStore(), scheduler: MockNotificationScheduler())
        flatService.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .percentChange, threshold: 5))
        XCTAssertTrue(await flatService.evaluate(quote: makeQuote(changePercent: -4.9)).isEmpty)
    }

    // MARK: - 禁用提醒不触发（需求 6.2）

    func testDisabledAlertDoesNotFire() async {
        let scheduler = MockNotificationScheduler()
        let service = AlertService(store: InMemoryPersistenceStore(), scheduler: scheduler)
        service.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove,
                                     threshold: 150, isEnabled: false))

        let triggered = await service.evaluate(quote: makeQuote(price: 200))
        XCTAssertTrue(triggered.isEmpty)
        XCTAssertTrue(scheduler.deliveries.isEmpty)
    }

    // MARK: - 投递恰好一条 + 去重（需求 6.2）

    func testMatchedTriggerDeliversExactlyOneNotification() async {
        let scheduler = MockNotificationScheduler()
        let service = AlertService(store: InMemoryPersistenceStore(), scheduler: scheduler)
        let alert = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150)
        service.saveAlert(alert)

        let triggered = await service.evaluate(quote: makeQuote(price: 160))
        XCTAssertEqual(triggered.count, 1)
        XCTAssertEqual(scheduler.deliveries.count, 1, "命中触发应投递恰好一条通知")
        XCTAssertEqual(scheduler.deliveries.first?.id, alert.id.uuidString)
        XCTAssertEqual(scheduler.deliveries.first?.title, "AAPL")
    }

    func testDedupPreventsRepeatDelivery() async {
        let scheduler = MockNotificationScheduler()
        let service = AlertService(store: InMemoryPersistenceStore(), scheduler: scheduler)
        service.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))

        // 首次触发投递一条。
        _ = await service.evaluate(quote: makeQuote(price: 160))
        XCTAssertEqual(scheduler.deliveries.count, 1)

        // 同一提醒被标记为已触发（isEnabled=false）。
        XCTAssertEqual(service.alerts.first?.isEnabled, false)

        // 再次评估同一行情不应重复投递。
        let secondPass = await service.evaluate(quote: makeQuote(price: 170))
        XCTAssertTrue(secondPass.isEmpty, "去重应阻止重复触发")
        XCTAssertEqual(scheduler.deliveries.count, 1, "不应产生第二条通知")
    }

    // MARK: - 其他 symbol / market 不受影响（需求 6.2）

    func testOtherSymbolsAndMarketsUnaffected() async {
        let scheduler = MockNotificationScheduler()
        let service = AlertService(store: InMemoryPersistenceStore(), scheduler: scheduler)
        // 提醒针对 AAPL(us)。
        service.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))

        // 不同 symbol：TSLA。
        let otherSymbol = await service.evaluate(quote: makeQuote(symbol: "TSLA", price: 200))
        XCTAssertTrue(otherSymbol.isEmpty)

        // 相同 symbol、不同 market（假设某市场也有 AAPL 代码）。
        let otherMarket = await service.evaluate(quote: makeQuote(symbol: "AAPL", market: .hk, price: 200))
        XCTAssertTrue(otherMarket.isEmpty)

        XCTAssertTrue(scheduler.deliveries.isEmpty, "不匹配的行情不应投递通知")
    }

    func testEvaluateFiresOnlyMatchingAmongMany() async {
        let scheduler = MockNotificationScheduler()
        let service = AlertService(store: InMemoryPersistenceStore(), scheduler: scheduler)
        service.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 150))
        service.saveAlert(PriceAlert(symbol: "AAPL", market: .us, condition: .priceBelow, threshold: 90))
        service.saveAlert(PriceAlert(symbol: "TSLA", market: .us, condition: .priceAbove, threshold: 100))

        // 价格 160：仅 priceAbove@150 命中；priceBelow@90 不命中；TSLA 不匹配。
        let triggered = await service.evaluate(quote: makeQuote(symbol: "AAPL", price: 160))
        XCTAssertEqual(triggered.count, 1)
        XCTAssertEqual(triggered.first?.condition, .priceAbove)
        XCTAssertEqual(scheduler.deliveries.count, 1)
    }
}
