//
//  MarketCalendarTests.swift
//  iStocksTests
//
//  MarketCalendar（任务 4）的单元测试与属性测试。
//
//  单元测试覆盖交易时段边界：恰好开盘、恰好收盘、午间休市、周末、时段前后一刻，
//  以及 nextOpen 的典型场景（盘前、盘中跨时段、周五收盘后到下周一）。
//
//  属性测试对应设计文档 Correctness Property 7（交易时段单调性）：
//   nextOpen 返回时间严格晚于传入时间，且落在该市场交易时段起点。
//
//  使用工程内置的零依赖属性测试工具（Gen / forAll，见 PropertyTesting/PropertyTesting.swift）。
//
//  _Requirements: 2.3, 2.5_
//

import XCTest
@testable import Models
@testable import Domain

final class MarketCalendarTests: XCTestCase {

    private let calendar = MarketCalendar()

    // MARK: - 辅助：在指定市场时区下构造时刻

    /// 在给定 IANA 时区下，用 年/月/日 时:分 构造一个 `Date`。
    private func date(
        tz identifier: String,
        year: Int, month: Int, day: Int,
        hour: Int, minute: Int
    ) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: identifier)!
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return cal.date(from: comps)!
    }

    // 说明：2024-01-08 为周一，2024-01-12 为周五，2024-01-06 为周六，2024-01-07 为周日。

    // MARK: - isOpen 边界：美股（单时段 09:30–16:00）

    func test_isOpen_US_exactlyAtOpen_isTrue() {
        // 恰好开盘 09:30 视为开盘（半开区间起点包含）。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 9, minute: 30)
        XCTAssertTrue(calendar.isOpen(.us, at: d))
    }

    func test_isOpen_US_exactlyAtClose_isFalse() {
        // 恰好收盘 16:00 视为收盘（半开区间终点不含）。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 16, minute: 0)
        XCTAssertFalse(calendar.isOpen(.us, at: d))
    }

    func test_isOpen_US_justBeforeOpen_isFalse() {
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 9, minute: 29)
        XCTAssertFalse(calendar.isOpen(.us, at: d))
    }

    func test_isOpen_US_duringSession_isTrue() {
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 12, minute: 0)
        XCTAssertTrue(calendar.isOpen(.us, at: d))
    }

    func test_isOpen_US_weekend_isFalse() {
        // 周六即便在时段内也应休市。
        let sat = date(tz: "America/New_York", year: 2024, month: 1, day: 6, hour: 12, minute: 0)
        let sun = date(tz: "America/New_York", year: 2024, month: 1, day: 7, hour: 12, minute: 0)
        XCTAssertFalse(calendar.isOpen(.us, at: sat))
        XCTAssertFalse(calendar.isOpen(.us, at: sun))
    }

    // MARK: - isOpen 边界：A 股（两段式 09:30–11:30、13:00–15:00，含午休）

    func test_isOpen_CN_duringLunchBreak_isFalse() {
        // 午休 12:00 应休市。
        let d = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 12, minute: 0)
        XCTAssertFalse(calendar.isOpen(.cn, at: d))
    }

    func test_isOpen_CN_morningAndAfternoonSessions_isTrue() {
        let morning = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 10, minute: 0)
        let afternoon = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 14, minute: 0)
        XCTAssertTrue(calendar.isOpen(.cn, at: morning))
        XCTAssertTrue(calendar.isOpen(.cn, at: afternoon))
    }

    func test_isOpen_CN_morningCloseBoundary_isFalse() {
        // 上午收盘 11:30 视为休市。
        let d = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 11, minute: 30)
        XCTAssertFalse(calendar.isOpen(.cn, at: d))
    }

    func test_isOpen_CN_afternoonOpenBoundary_isTrue() {
        // 下午开盘 13:00 视为开盘。
        let d = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 13, minute: 0)
        XCTAssertTrue(calendar.isOpen(.cn, at: d))
    }

    // MARK: - isOpen 边界：日股（09:00–11:30、12:30–15:00）与港股（09:30–12:00、13:00–16:00）

    func test_isOpen_JP_lunchBreak_isFalse() {
        let d = date(tz: "Asia/Tokyo", year: 2024, month: 1, day: 8, hour: 12, minute: 0)
        XCTAssertFalse(calendar.isOpen(.jp, at: d))
    }

    func test_isOpen_HK_lunchBreak_isFalse() {
        let d = date(tz: "Asia/Hong_Kong", year: 2024, month: 1, day: 8, hour: 12, minute: 30)
        XCTAssertFalse(calendar.isOpen(.hk, at: d))
    }

    func test_isOpen_KR_withinSession_isTrue() {
        let d = date(tz: "Asia/Seoul", year: 2024, month: 1, day: 8, hour: 10, minute: 0)
        XCTAssertTrue(calendar.isOpen(.kr, at: d))
    }

    // MARK: - nextOpen：典型场景

    func test_nextOpen_beforeOpen_returnsSameDayOpen() {
        // 盘前（08:00）→ 当日 09:30 开盘。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 8, minute: 0)
        let expected = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 9, minute: 30)
        XCTAssertEqual(calendar.nextOpen(.us, after: d), expected)
    }

    func test_nextOpen_duringMorningSession_returnsAfternoonOpen_CN() {
        // A 股上午盘中（10:00）→ 下午 13:00 开盘。
        let d = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 10, minute: 0)
        let expected = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 13, minute: 0)
        XCTAssertEqual(calendar.nextOpen(.cn, after: d), expected)
    }

    func test_nextOpen_afterClose_returnsNextWeekdayOpen() {
        // 周一收盘后（17:00）→ 周二 09:30 开盘。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 17, minute: 0)
        let expected = date(tz: "America/New_York", year: 2024, month: 1, day: 9, hour: 9, minute: 30)
        XCTAssertEqual(calendar.nextOpen(.us, after: d), expected)
    }

    func test_nextOpen_fridayAfterClose_returnsMondayOpen() {
        // 周五收盘后（周五 2024-01-12 17:00）→ 跨周末到周一 2024-01-15 09:30。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 12, hour: 17, minute: 0)
        let expected = date(tz: "America/New_York", year: 2024, month: 1, day: 15, hour: 9, minute: 30)
        XCTAssertEqual(calendar.nextOpen(.us, after: d), expected)
    }

    func test_nextOpen_onWeekend_returnsMondayOpen() {
        // 周六 → 下周一开盘。
        let sat = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 6, hour: 12, minute: 0)
        let expected = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 9, minute: 30)
        XCTAssertEqual(calendar.nextOpen(.cn, after: sat), expected)
    }

    func test_nextOpen_exactlyAtOpen_returnsStrictlyLaterOpen() {
        // 恰好在开盘时点 09:30，nextOpen 必须严格晚于该时刻（返回下一段/次日开盘）。
        let openTime = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 9, minute: 30)
        let result = calendar.nextOpen(.cn, after: openTime)
        XCTAssertGreaterThan(result, openTime)
        // A 股 09:30 之后的下一开盘是当日 13:00。
        let expected = date(tz: "Asia/Shanghai", year: 2024, month: 1, day: 8, hour: 13, minute: 0)
        XCTAssertEqual(result, expected)
    }

    func test_nextOpen_resultIsOpenInstant() {
        // nextOpen 的返回时刻本身应满足 isOpen == true（开盘时点包含在时段内）。
        let d = date(tz: "America/New_York", year: 2024, month: 1, day: 8, hour: 8, minute: 0)
        let result = calendar.nextOpen(.us, after: d)
        XCTAssertTrue(calendar.isOpen(.us, at: result))
    }

    // MARK: - Property 7：交易时段单调性
    //
    // 对任意时刻 d 与任意市场 m：
    //   1) nextOpen(m, after: d) > d（严格晚于传入时间）；
    //   2) 返回时刻恰好落在该市场某个交易时段的开盘时点（时:分与某 session 起点一致、秒为 0）；
    //   3) 返回时刻处于交易时段内（isOpen == true）。
    //
    // **Validates: Requirements 2.3, 2.5**

    /// 属性测试输入：任意市场 + 任意时刻。
    private struct CalendarInput: CustomStringConvertible {
        let market: Market
        let date: Date

        var description: String {
            "CalendarInput(market: \(market.rawValue), date: \(date) [\(date.timeIntervalSince1970)])"
        }
    }

    /// 生成器：市场从 allCases 中随机取；时刻在 1970–2033 年间广泛采样（覆盖工作日与周末）。
    private static let inputGen = Gen<CalendarInput> { rng in
        let markets = Market.allCases
        let market = markets[Int.random(in: 0..<markets.count, using: &rng)]
        // 0 ... ~2033 年，跨越大量日期以覆盖周末、跨时段、跨日、跨周末等情形。
        let t = Double.random(in: 0.0...2_000_000_000.0, using: &rng)
        return CalendarInput(market: market, date: Date(timeIntervalSince1970: t))
    }

    func testProperty7_NextOpenMonotonicAndOnSessionStart() {
        let cal = MarketCalendar()
        forAll(iterations: 500, Self.inputGen) { input in
            let result = cal.nextOpen(input.market, after: input.date)

            // 1) 严格晚于传入时刻。
            guard result > input.date else { return false }

            // 3) 返回时刻处于交易时段内。
            guard cal.isOpen(input.market, at: result) else { return false }

            // 2) 返回时刻恰好落在某交易时段开盘时点：在该市场时区下分解时:分并比对。
            let config = MarketCalendar.defaultConfigs[input.market]!
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = config.timeZone
            let comps = gregorian.dateComponents([.hour, .minute, .second], from: result)
            let matchesSessionStart = config.sessions.contains { session in
                session.startHour == comps.hour
                    && session.startMinute == comps.minute
                    && (comps.second ?? 0) == 0
            }
            guard matchesSessionStart else { return false }

            // 返回时刻应为工作日。
            let weekday = gregorian.component(.weekday, from: result)
            return weekday != 1 && weekday != 7
        }
    }
}
