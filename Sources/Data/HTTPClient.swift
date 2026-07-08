//
//  HTTPClient.swift
//  iStocks — Data 层
//
//  可注入的 HTTP 客户端抽象。Provider 依赖该协议而非直接依赖 `URLSession`，
//  从而可在单元测试中以 Mock 客户端注入预置（canned）响应，无需真实网络。
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 极简 HTTP 客户端协议。
///
/// 仅暴露「发起一次请求并异步返回 (Data, URLResponse)」的能力。
/// 生产环境由 `URLSession` 实现；测试环境由 Mock 实现，返回预置数据。
public protocol HTTPClient: Sendable {
    /// 发起请求并返回响应体与响应元数据。
    ///
    /// 该方法的失败语义与 `URLSession` 一致：网络层错误（超时、断网等）以
    /// 抛出错误的形式表达；HTTP 非 2xx 不在此抛错，而由调用方检查 `URLResponse`。
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// `URLSession` 默认满足 `HTTPClient`（其已具备同签名的 `data(for:)`）。
extension URLSession: HTTPClient {}
