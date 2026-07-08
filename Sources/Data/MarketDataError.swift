//
//  MarketDataError.swift
//  iStocks — Data 层
//
//  数据层共享错误类型。跨 Router / Repository / Provider 使用，
//  以便上层（领域/表现层）以统一的方式处理失败、回退缓存与提示用户。
//

import Foundation
import Models

/// 数据层统一错误类型。
///
/// 该类型在整个数据层复用：
/// - `ProviderRouter` 在找不到市场对应 Provider 时抛出 `.providerUnavailable`。
/// - `MarketDataRepository` 在远程失败且无缓存可回退时抛出 `.noCacheAvailable`。
/// - 具体 Provider 在网络、解码、限流与鉴权失败时抛出相应用例。
public enum MarketDataError: Error, Equatable, Sendable {
    /// 指定市场没有注册可用的数据源 Provider。
    case providerUnavailable(Market)
    /// 未找到目标资源（如按代码搜索无结果、股票不存在）。
    case notFound
    /// 远程请求失败且没有可回退的缓存数据。
    case noCacheAvailable
    /// 响应数据解码失败。`detail` 为可选的诊断信息。
    case decoding(String?)
    /// 网络层失败（连接超时、无网络、非 2xx 状态等）。`detail` 为可选诊断信息。
    case network(String?)
    /// 触发数据源限流（如超出免费额度 / QPS 限制）。
    case rateLimited
    /// API Key 缺失或无效，需在设置页配置有效的 Key。
    case invalidAPIKey

    /// 面向用户/日志的可读描述（中文）。
    public var message: String {
        switch self {
        case .providerUnavailable(let market):
            return "暂不支持「\(market.displayName)」市场的数据源。"
        case .notFound:
            return "未找到相关数据。"
        case .noCacheAvailable:
            return "数据获取失败，且无可用的缓存数据。"
        case .decoding(let detail):
            return "数据解析失败。" + (detail.map { "（\($0)）" } ?? "")
        case .network(let detail):
            return "网络请求失败。" + (detail.map { "（\($0)）" } ?? "")
        case .rateLimited:
            return "请求过于频繁，已触发数据源限流，请稍后再试。"
        case .invalidAPIKey:
            return "API Key 缺失或无效，请在设置中配置有效的 Key。"
        }
    }
}

extension MarketDataError: LocalizedError {
    public var errorDescription: String? { message }
}
