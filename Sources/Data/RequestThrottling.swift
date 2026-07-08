//
//  RequestThrottling.swift
//  iStocks — Data 层
//
//  请求节流（最小间隔）与指数退避重试策略。
//
//  设计要点（对应设计文档 Error Handling「API 限流 / 重试（指数退避）」）：
//  - `RateLimiter`：actor，串行化对「上次请求时间」的读写，保证相邻请求间至少间隔
//    `minInterval`，从而主动降低触发数据源限流的概率。
//  - `RetryPolicy`：值类型，描述最大重试次数与指数退避的基准延迟/倍率，
//    延迟公式为 `baseDelay * multiplier^attempt`。
//  - 休眠函数（sleep）可注入：生产用 `Task.sleep`，测试注入「无操作」即可让节流/退避
//    逻辑照常运行但不产生真实等待，保证测试快速。
//

import Foundation

/// 请求节流器：保证相邻请求之间至少间隔 `minInterval` 秒。
///
/// 以 `actor` 实现，`waitForSlot()` 在必要时挂起当前任务直到达到允许的时间点。
/// 时间来源（`now`）与休眠（`sleep`）均可注入，便于测试。
public actor RateLimiter {
    /// 相邻请求的最小间隔（秒）。
    private let minInterval: TimeInterval
    /// 上一次放行请求的时间。
    private var lastRequestAt: Date?
    /// 当前时间提供者（可注入）。
    private let now: @Sendable () -> Date
    /// 休眠函数（可注入）。默认使用 `Task.sleep`。
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        minInterval: TimeInterval,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RateLimiter.defaultSleep
    ) {
        self.minInterval = minInterval
        self.now = now
        self.sleep = sleep
    }

    /// 若距上次放行不足 `minInterval`，挂起补足剩余时间；随后记录本次放行时间。
    public func waitForSlot() async throws {
        if minInterval > 0, let last = lastRequestAt {
            let elapsed = now().timeIntervalSince(last)
            let remaining = minInterval - elapsed
            if remaining > 0 {
                try await sleep(remaining)
            }
        }
        lastRequestAt = now()
    }

    /// 默认休眠：基于 `Task.sleep`（纳秒）。
    public static let defaultSleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// 指数退避重试策略。
///
/// 描述「最多重试几次」以及「第 n 次重试前等待多久」。仅对**瞬时**错误
/// （网络错误、限流）重试；解码错误、无效 Key 等确定性错误不重试。
public struct RetryPolicy: Sendable, Equatable {
    /// 最大重试次数（不含首次尝试）。
    public let maxRetries: Int
    /// 退避基准延迟（秒）。
    public let baseDelay: TimeInterval
    /// 退避倍率。
    public let multiplier: Double

    public init(maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, multiplier: Double = 2.0) {
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = max(0, baseDelay)
        self.multiplier = max(1, multiplier)
    }

    /// 第 `attempt`（从 0 起）次重试前应等待的延迟：`baseDelay * multiplier^attempt`。
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt >= 0 else { return baseDelay }
        return baseDelay * pow(multiplier, Double(attempt))
    }

    /// 不做重试的策略（便于测试或确定性场景）。
    public static let none = RetryPolicy(maxRetries: 0, baseDelay: 0, multiplier: 1)
}

extension MarketDataError {
    /// 该错误是否属于「瞬时错误」，即值得按退避策略重试。
    ///
    /// - 网络错误与限流视为瞬时，可重试。
    /// - 解码失败、无效 Key、未找到、无 Provider、无缓存视为确定性，不重试。
    var isTransient: Bool {
        switch self {
        case .network, .rateLimited:
            return true
        case .decoding, .invalidAPIKey, .notFound, .providerUnavailable, .noCacheAvailable:
            return false
        }
    }
}
