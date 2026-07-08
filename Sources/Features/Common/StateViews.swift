//
//  StateViews.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  统一的「加载 / 错误 / 空态」可复用视图组件（任务 13：统一加载/错误/空态视图与重试）。
//
//  这三个组件把各功能页面重复出现的三态渲染收敛为一套一致的样式与交互，
//  尤其是错误态提供统一的「重试」按钮（对应需求 2.4：数据获取失败时的一致处理，
//  以及设计文档 Error Handling「无缓存且失败 → 空状态视图 + 重试按钮」）。
//
//  视图依赖 SwiftUI，整文件以 `#if canImport(SwiftUI)` 守护，以便 Features 目标
//  在非 Apple 工具链上仍能编译其纯逻辑部分。
//
//  _Requirements: 2.4_
//

#if canImport(SwiftUI)

import SwiftUI

/// 通用加载态：转圈 + 文案，水平居中。
public struct LoadingStateView: View {

    private let message: String

    /// - Parameter message: 加载文案，默认「加载中…」。
    public init(message: String = "加载中…") {
        self.message = message
    }

    public var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(message)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// 通用错误态：告警图标 + 错误文案 + 可选「重试」按钮。
///
/// 当 `retry` 非空时展示「重试」按钮，点击回调触发上层重新取数
/// （需求 2.4：失败时可重试）。
public struct ErrorStateView: View {

    private let message: String
    private let retry: (() -> Void)?

    /// - Parameters:
    ///   - message: 面向用户的错误说明。
    ///   - retry: 可选重试回调；非空时展示「重试」按钮。
    public init(message: String, retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)
            Text(message)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding()
        .accessibilityElement(children: .combine)
    }
}

/// 通用空态：占位图标 + 文案，水平居中。
public struct EmptyStateView: View {

    private let message: String
    private let systemImage: String

    /// - Parameters:
    ///   - message: 空态文案。
    ///   - systemImage: SF Symbol 名称，默认 `tray`。
    public init(message: String, systemImage: String = "tray") {
        self.message = message
        self.systemImage = systemImage
    }

    public var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(message)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
    }
}

#endif
