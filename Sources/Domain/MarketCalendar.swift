//
//  MarketCalendar.swift
//  iStocks — Domain 层
//
//  多市场交易日历：按市场维护时区与常规交易时段，用于判断某一时刻是否处于
//  开盘状态（`isOpen`），以及给出下一次开盘时间（`nextOpen`）。
//
//  设计要点（对应设计文档「交易日历」小节与 Correctness Property 7）：
//   - 每个市场用「时区 + 一组交易时段（session）」描述。以时段列表建模，
//     可正确处理午间休市（如日 / 港 / A 股的两段式交易）。
//   - 交易时段为「半开区间」[start, end)：恰好在开盘时点视为开盘（true），
//     恰好在收盘时点视为收盘（false）。这样 `nextOpen` 返回的开盘时点本身
//     必然满足 `isOpen == true`（Property 7）。
//   - 仅按周一至周五判断，周末（周六 / 周日）休市。
//   - 节假日为已知简化：暂不接入节假日日历，后续可扩展（见设计文档）。
//   - 所有日期运算均使用「该市场时区」下的公历（Gregorian）日历，避免跨时区误差。
//
//  _Requirements: 2.3, 2.5_
//

import Foundation
import Models

/// 多市场交易日历。
///
/// 通过 `configs` 为每个 `Market` 配置时区与交易时段。默认使用
/// `MarketCalendar.defaultConfigs`（内置美 / 日 / 韩 / 港 / A 股的常规时段），
/// 也允许注入自定义配置以便测试或未来扩展（如接入节假日、盘前盘后时段）。
public struct MarketCalendar {

    /// 单个交易时段，用「本地时钟时间」的时:分表示起止。
    ///
    /// 语义为半开区间 `[start, end)`：`start` 时点算作开盘，`end` 时点算作收盘。
    public struct Session: Equatable, Sendable {
        public let startHour: Int
        public let startMinute: Int
        public let endHour: Int
        public let endMinute: Int

        public init(startHour: Int, startMinute: Int, endHour: Int, endMinute: Int) {
            self.startHour = startHour
            self.startMinute = startMinute
            self.endHour = endHour
            self.endMinute = endMinute
        }

        /// 用于排序 / 比较的开盘「分钟数」（自当日 00:00 起）。
        var startMinutesOfDay: Int { startHour * 60 + startMinute }
    }

    /// 单个市场的日历配置：时区 + 按开盘先后排列的交易时段。
    public struct MarketConfig: Sendable {
        public let timeZone: TimeZone
        public let sessions: [Session]

        public init(timeZone: TimeZone, sessions: [Session]) {
            self.timeZone = timeZone
            // 统一按开盘时间升序，保证 nextOpen 的「最早开盘」判断稳定。
            self.sessions = sessions.sorted { $0.startMinutesOfDay < $1.startMinutesOfDay }
        }
    }

    /// 各市场配置映射。
    private let configs: [Market: MarketConfig]

    /// 使用给定配置创建日历。默认采用内置的各市场常规交易时段。
    public init(configs: [Market: MarketConfig] = MarketCalendar.defaultConfigs) {
        self.configs = configs
    }

    // MARK: - 公开接口

    /// 判断指定市场在给定时刻是否处于交易时段。
    ///
    /// 仅在「工作日（周一至周五）」且落在该市场任一交易时段的半开区间 `[start, end)`
    /// 内时返回 `true`。周末、休市间隙（如午休）、收盘时点均返回 `false`。
    /// 未配置的市场返回 `false`。
    ///
    /// - Parameters:
    ///   - market: 目标市场。
    ///   - date: 待判断的时刻。
    /// - Returns: 处于交易时段返回 `true`，否则 `false`。
    public func isOpen(_ market: Market, at date: Date) -> Bool {
        guard let config = configs[market] else { return false }
        let calendar = Self.calendar(for: config.timeZone)

        guard Self.isWeekday(date, calendar: calendar) else { return false }

        for session in config.sessions {
            guard
                let start = Self.time(on: date, hour: session.startHour, minute: session.startMinute, calendar: calendar),
                let end = Self.time(on: date, hour: session.endHour, minute: session.endMinute, calendar: calendar)
            else { continue }

            if date >= start && date < end {
                return true
            }
        }
        return false
    }

    /// 返回指定市场在给定时刻之后的下一次开盘时间。
    ///
    /// 返回值严格晚于 `date`（`> date`），且恰好落在某个交易时段的开盘时点
    /// （Property 7）。若当前正处于交易时段，返回的是「之后」的下一个开盘时点
    /// （当日剩余时段的开盘或次日 / 之后工作日的首个开盘）。
    ///
    /// 由于跳过周末，最多需向后查找若干天；这里以 14 天为上限足以覆盖。
    /// 未配置的市场（无时段）无法给出开盘时间，返回原始 `date`（退化情形）。
    ///
    /// - Parameters:
    ///   - market: 目标市场。
    ///   - date: 参考时刻。
    /// - Returns: 严格晚于 `date` 的下一次开盘时刻。
    public func nextOpen(_ market: Market, after date: Date) -> Date {
        guard let config = configs[market], !config.sessions.isEmpty else { return date }
        let calendar = Self.calendar(for: config.timeZone)

        // 向后逐日查找（含当天）。最多 14 天，足以跨越周末与连续查找。
        for dayOffset in 0...14 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: date) else { continue }
            guard Self.isWeekday(day, calendar: calendar) else { continue }

            var earliest: Date?
            for session in config.sessions {
                guard let start = Self.time(on: day, hour: session.startHour, minute: session.startMinute, calendar: calendar) else { continue }
                // 只接受严格晚于参考时刻的开盘时点。
                guard start > date else { continue }
                if earliest == nil || start < earliest! {
                    earliest = start
                }
            }
            if let earliest { return earliest }
        }

        // 理论上不会到达（14 天内必有工作日开盘）；退化返回原时刻以保证有返回值。
        return date
    }

    // MARK: - 私有辅助

    /// 构造以指定时区为准的公历日历。
    private static func calendar(for timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// 判断某时刻在给定日历（时区）下是否为工作日（周一至周五）。
    ///
    /// Gregorian 日历中 `weekday`：1 = 周日，7 = 周六。
    private static func isWeekday(_ date: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        return weekday != 1 && weekday != 7
    }

    /// 取 `date` 所在「当天」（该时区下）的指定时:分对应的时刻。
    private static func time(on date: Date, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = hour
        components.minute = minute
        components.second = 0
        return calendar.date(from: components)
    }
}

// MARK: - 默认各市场配置

public extension MarketCalendar {

    /// 内置的各市场常规交易时段（不含节假日、盘前盘后）。
    ///
    /// - 美股 US（America/New_York）：09:30–16:00
    /// - 日股 JP（Asia/Tokyo）：09:00–11:30、12:30–15:00（午休）
    /// - 韩股 KR（Asia/Seoul）：09:00–15:30
    /// - 港股 HK（Asia/Hong_Kong）：09:30–12:00、13:00–16:00（午休）
    /// - A 股 CN（Asia/Shanghai）：09:30–11:30、13:00–15:00（午休）
    static let defaultConfigs: [Market: MarketConfig] = [
        .us: MarketConfig(
            timeZone: TimeZone(identifier: "America/New_York")!,
            sessions: [
                Session(startHour: 9, startMinute: 30, endHour: 16, endMinute: 0)
            ]
        ),
        .jp: MarketConfig(
            timeZone: TimeZone(identifier: "Asia/Tokyo")!,
            sessions: [
                Session(startHour: 9, startMinute: 0, endHour: 11, endMinute: 30),
                Session(startHour: 12, startMinute: 30, endHour: 15, endMinute: 0)
            ]
        ),
        .kr: MarketConfig(
            timeZone: TimeZone(identifier: "Asia/Seoul")!,
            sessions: [
                Session(startHour: 9, startMinute: 0, endHour: 15, endMinute: 30)
            ]
        ),
        .hk: MarketConfig(
            timeZone: TimeZone(identifier: "Asia/Hong_Kong")!,
            sessions: [
                Session(startHour: 9, startMinute: 30, endHour: 12, endMinute: 0),
                Session(startHour: 13, startMinute: 0, endHour: 16, endMinute: 0)
            ]
        ),
        .cn: MarketConfig(
            timeZone: TimeZone(identifier: "Asia/Shanghai")!,
            sessions: [
                Session(startHour: 9, startMinute: 30, endHour: 11, endMinute: 30),
                Session(startHour: 13, startMinute: 0, endHour: 15, endMinute: 0)
            ]
        )
    ]
}
