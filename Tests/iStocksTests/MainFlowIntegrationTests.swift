//
//  MainFlowIntegrationTests.swift
//  iStocksTests
//
//  端到端「主流程」集成测试（任务 14）。
//
//  用一个返回罐装数据（canned data）的 Mock `MarketDataProvider` 驱动**真实**的
//  领域 / 数据服务，串起主流程「搜索 → 加自选 → 看详情 → 分析 → 设提醒」，验证
//  各层协作正确。该测试**不依赖 SwiftUI**，仅依赖 Models / Data / Domain 逻辑层，
//  因此可在任意 Apple / Swift 工具链上运行（`swift test` 或 Xcode ⌘U）。
//
//  覆盖的验收标准（跨需求 1–7）：
//   - 需求 1.1 / 1.3 / 7.1：搜索返回结果、加入自选并持久化。
//   - 需求 2.1 / 3.1 / 4.1：详情页数据（行情 / K 线 / 基本面）经 Repository 取得且有效。
//   - 需求 5.1 / 5.4：深度分析报告含技术面 / 基本面 / 风险提示三段 + 免责声明。
//   - 需求 6.1 / 6.2：设置提醒、行情触及阈值时投递本地通知，且去重不重复投递。
//
//  被测路径全部为真实实现：
//    MockMarketDataProvider（罐装数据）
//      → ProviderRouter → MarketDataRepository（+ 临时目录 CacheStore）
//      → WatchlistService（+ InMemoryPersistenceStore）
//      → AnalysisReportGenerator
//      → AlertService（+ InMemoryPersistenceStore + MockNotificationScheduler）
//

import XCTest
@testable import Models
@testable import Data
@testable import Domain

// MARK: - 罐装数据 Mock Provider

/// 返回固定罐装数据的美股 Mock Provider。
///
/// 为主流程集成测试提供确定性的搜索结果、行情、K 线与基本面，不发起任何网络请求。
/// 全部存储属性均为不可变值类型，天然满足 `MarketDataProvider: Sendable`。
private struct MockMarketDataProvider: MarketDataProvider {
    let supportedMarket: Market
    let searchResults: [Stock]
    let cannedQuote: Quote
    let cannedCandles: [Candle]
    let cannedFundamentals: Fundamentals

    func search(query: String) async throws -> [Stock] {
        // 简单的大小写不敏感匹配（代码或名称包含查询串）。
        let q = query.lowercased()
        return searchResults.filter {
            $0.symbol.lowercased().contains(q) || $0.name.lowercased().contains(q)
        }
    }

    func fetchQuote(symbol: String) async throws -> Quote { cannedQuote }
    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] { cannedCandles }
    func fetchFundamentals(symbol: String) async throws -> Fundamentals { cannedFundamentals }
}

// MARK: - 记录投递的 Mock 通知调度器

/// 记录每次投递与授权请求的通知调度器（线程安全）。
private final class MockNotificationScheduler: NotificationScheduling, @unchecked Sendable {
    struct Delivery: Equatable {
        let title: String
        let body: String
        let id: String
    }

    private let lock = NSLock()
    private var _deliveries: [Delivery] = []

    var deliveries: [Delivery] {
        lock.lock(); defer { lock.unlock() }; return _deliveries
    }

    func requestAuthorization() async -> Bool { true }

    func deliver(title: String, body: String, id: String) async {
        lock.lock()
        _deliveries.append(Delivery(title: title, body: body, id: id))
        lock.unlock()
    }
}

// MARK: - Tests

final class MainFlowIntegrationTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainFlowIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    // MARK: - 罐装数据构造

    /// 搜索候选：Apple 与 Microsoft（美股）。
    private var searchCatalog: [Stock] {
        [
            Stock(symbol: "AAPL", name: "Apple Inc.", market: .us),
            Stock(symbol: "MSFT", name: "Microsoft Corp.", market: .us)
        ]
    }

    /// 罐装行情：价格 150。
    private func makeQuote(symbol: String = "AAPL") -> Quote {
        Quote(symbol: symbol, market: .us, price: 150, change: 2.5, changePercent: 1.69,
              open: 148, high: 151, low: 147, volume: 1_000_000,
              timestamp: Date(timeIntervalSince1970: 1_700_000_000), isDelayed: false)
    }

    /// 生成 60 根确定性日线 K 线（温和上行 + 轻微振荡），足以驱动 MA/EMA/MACD/RSI/BOLL。
    private func makeCandles(count: Int = 60) -> [Candle] {
        var candles: [Candle] = []
        var close = 100.0
        for i in 0..<count {
            // 确定性走势：整体上行，叠加正弦振荡，保证指标可计算且能产生信号。
            let drift = Double(i) * 0.4
            let wave = sin(Double(i) / 3.0) * 2.0
            let c = 100.0 + drift + wave
            let open = close
            let high = Swift.max(open, c) + 1.0
            let low = Swift.min(open, c) - 1.0
            let date = Date(timeIntervalSince1970: 1_600_000_000 + Double(i) * 86_400)
            candles.append(Candle(date: date, open: open, high: high, low: low, close: c, volume: 10_000 + Double(i)))
            close = c
        }
        return candles
    }

    /// 罐装基本面：含估值、股息与两期财务，保证报告的基本面评估非空。
    private func makeFundamentals() -> Fundamentals {
        Fundamentals(
            marketCap: 2_800_000_000_000,
            peRatio: 28,
            pbRatio: 45,
            dividendYield: 0.005,
            sector: "Technology",
            description: "Apple designs and sells consumer electronics.",
            financials: [
                FinancialPeriod(period: "2022", revenue: 394_000, netIncome: 99_800, grossMargin: 0.43),
                FinancialPeriod(period: "2023", revenue: 383_000, netIncome: 97_000, grossMargin: 0.44)
            ]
        )
    }

    private func makeRepository(provider: MockMarketDataProvider) -> MarketDataRepository {
        let router = ProviderRouter(providers: [provider])
        let cache = CacheStore(directory: tempDir)
        return MarketDataRepository(router: router, cache: cache)
    }

    // MARK: - 主流程端到端测试

    /// 搜索 → 加自选 → 看详情（行情/K线/基本面）→ 生成分析报告 → 设提醒并触发通知。
    func testEndToEndMainFlow() async throws {
        // 组装真实服务栈（Mock 仅在最外层数据源与通知系统）。
        let provider = MockMarketDataProvider(
            supportedMarket: .us,
            searchResults: searchCatalog,
            cannedQuote: makeQuote(),
            cannedCandles: makeCandles(),
            cannedFundamentals: makeFundamentals()
        )
        let repository = makeRepository(provider: provider)
        let persistence = InMemoryPersistenceStore()
        let watchlistService = WatchlistService(store: persistence)
        let scheduler = MockNotificationScheduler()
        let alertService = AlertService(store: persistence, scheduler: scheduler)

        // 1) 搜索（需求 1.1）：按关键字命中 AAPL。
        let results = try await repository.search(query: "AAPL", market: .us)
        XCTAssertFalse(results.isEmpty, "搜索应返回匹配结果")
        let apple = try XCTUnwrap(results.first { $0.symbol == "AAPL" }, "搜索结果应包含 AAPL")
        XCTAssertEqual(apple.market, .us)

        // 2) 加自选（需求 1.3 / 7.1）：加入并确认已持久化。
        watchlistService.add(apple)
        let watchlist = watchlistService.items
        XCTAssertTrue(watchlist.contains { $0.id == apple.id }, "自选列表应包含刚添加的股票")
        let persisted = try persistence.watchlist()
        XCTAssertTrue(persisted.contains { $0.id == apple.id }, "自选应被持久化")

        // 3) 看详情（需求 2.1 / 3.1 / 4.1）：经 Repository 取行情 / K 线 / 基本面。
        let quote = try await repository.quote(for: apple)
        XCTAssertEqual(quote.symbol, "AAPL")
        XCTAssertEqual(quote.price, 150, accuracy: 0.0001)
        XCTAssertFalse(quote.isDelayed, "新鲜数据不应标记为延迟")

        let candles = try await repository.candles(for: apple, period: .daily)
        XCTAssertEqual(candles.count, 60, "应取得完整 K 线序列")
        XCTAssertTrue(candles.allSatisfy { $0.high >= $0.low }, "每根 K 线 high 应不低于 low")

        let fundamentals = try await repository.fundamentals(for: apple)
        XCTAssertEqual(fundamentals.peRatio, 28)
        XCTAssertEqual(fundamentals.financials.count, 2)

        // 4) 深度分析（需求 5.1 / 5.4）：三段内容 + 免责声明齐备。
        let report = AnalysisReportGenerator().generate(candles: candles, fundamentals: fundamentals)
        XCTAssertFalse(report.technicalSignals.isEmpty, "技术面应至少产生一条信号")
        XCTAssertFalse(report.fundamentalSummary.isEmpty, "基本面评估不应为空")
        XCTAssertNotEqual(report.fundamentalSummary, "暂无足够基本面数据进行评估。",
                          "提供了估值/财务数据，应给出实质性评估")
        XCTAssertFalse(report.riskNotes.isEmpty, "风险提示不应为空")
        XCTAssertEqual(report.disclaimer, AnalysisReportGenerator.disclaimer)
        XCTAssertFalse(report.disclaimer.isEmpty, "免责声明必须存在（合规要求）")

        // 5) 设提醒（需求 6.1 / 6.2）：价格高于 140 的提醒应被 150 的行情触发。
        let alert = PriceAlert(symbol: "AAPL", market: .us, condition: .priceAbove, threshold: 140)
        alertService.saveAlert(alert)
        let savedAlerts = alertService.alerts
        XCTAssertTrue(savedAlerts.contains { $0.id == alert.id }, "提醒应被保存并持久化")

        let triggered = await alertService.evaluate(quote: quote)
        XCTAssertEqual(triggered.count, 1, "行情触及阈值应触发提醒")
        XCTAssertEqual(scheduler.deliveries.count, 1, "命中触发应投递恰好一条本地通知")
        XCTAssertEqual(scheduler.deliveries.first?.id, alert.id.uuidString)

        // 去重（需求 6.2）：再次评估同一行情不应重复投递。
        let secondPass = await alertService.evaluate(quote: quote)
        XCTAssertTrue(secondPass.isEmpty, "去重应阻止重复触发")
        XCTAssertEqual(scheduler.deliveries.count, 1, "不应产生第二条通知")
    }

    /// 补充校验缓存回退在主流程语境下成立：先成功取行情写缓存，Provider 之后不参与，
    /// 直接由 Repository 从缓存回退（此处以独立 Provider 校验 isDelayed 语义已由
    /// MarketDataRepositoryTests 全面覆盖，这里做一次轻量端到端确认）。
    func testDetailQuotePersistsToCacheForOfflineFallback() async throws {
        let provider = MockMarketDataProvider(
            supportedMarket: .us,
            searchResults: searchCatalog,
            cannedQuote: makeQuote(),
            cannedCandles: makeCandles(count: 30),
            cannedFundamentals: makeFundamentals()
        )
        let router = ProviderRouter(providers: [provider])
        let cache = CacheStore(directory: tempDir)
        let repository = MarketDataRepository(router: router, cache: cache)
        let apple = Stock(symbol: "AAPL", name: "Apple Inc.", market: .us)

        _ = try await repository.quote(for: apple)
        let cached = await cache.quote(for: apple)
        XCTAssertEqual(cached?.value.price, 150, "行情应写入缓存以支撑离线回退")
    }
}
