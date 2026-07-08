//
//  AppTheme.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  统一的「涨跌配色」共享助手（任务 13：将设置项接入配色）。
//
//  背景与需求（需求 8.1 / 8.2）：设置页允许用户在「红涨绿跌」与「绿涨红跌」之间
//  选择涨跌配色；该选择必须**一致地**作用于所有展示涨跌的界面（自选行、详情行情
//  概览等），而不是每个视图各自硬编码「涨红跌绿」。
//
//  设计要点：
//  - **纯逻辑与 SwiftUI 解耦**：
//    · `ChangeDirection` / `ChangeColorToken` / `ChangeColorMapping` 为纯逻辑，
//      不依赖 SwiftUI，因此可在任意工具链上编译并被单元测试覆盖（映射正确性）。
//    · `AppTheme` 是一个 `ObservableObject`，把「配色偏好 + 涨跌值」映射为具体的
//      SwiftUI `Color`，仅在支持 SwiftUI 的平台参与编译（`#if canImport(SwiftUI)`）。
//  - **单一数据源**：`AppTheme.colorScheme` 由组合根（App 层的 `AppEnvironment`）
//    从设置（`SettingsViewModel.colorScheme`）派生并保持同步；视图通过
//    `@EnvironmentObject` 读取同一个 `AppTheme`，从而全局一致。
//
//  _Requirements: 8.1, 8.2_
//

import Foundation
import Models
import Data

// MARK: - 纯逻辑（跨平台可编译、可测试）

/// 涨跌方向：由数值符号派生。零值视为「平」。
public enum ChangeDirection: Sendable, Equatable {
    case up
    case down
    case flat

    /// 依据数值符号求方向：`> 0` 为涨、`< 0` 为跌、`== 0` 为平。
    public static func from(_ value: Double) -> ChangeDirection {
        if value > 0 { return .up }
        if value < 0 { return .down }
        return .flat
    }
}

/// 语义配色标记：表示某个涨跌值在当前配色方案下应使用的「颜色角色」。
///
/// 与具体的 UI 颜色解耦（`.red` / `.green` / `.neutral` 只是角色名），
/// 由 `AppTheme` 在 SwiftUI 层映射为实际 `Color`，便于纯逻辑测试其正确性。
public enum ChangeColorToken: Sendable, Equatable {
    /// 使用红色。
    case red
    /// 使用绿色。
    case green
    /// 使用中性色（平/无数据）。
    case neutral
}

/// 「涨跌值 + 配色方案 → 语义配色标记」的纯映射（可测试）。
public enum ChangeColorMapping {

    /// 依据配色方案与涨跌值，返回应使用的语义配色标记。
    ///
    /// - `.redUpGreenDown`（红涨绿跌）：涨→红、跌→绿、平→中性。
    /// - `.greenUpRedDown`（绿涨红跌）：涨→绿、跌→红、平→中性。
    public static func token(
        forChange value: Double,
        scheme: ColorSchemePreference
    ) -> ChangeColorToken {
        switch ChangeDirection.from(value) {
        case .flat:
            return .neutral
        case .up:
            return scheme == .redUpGreenDown ? .red : .green
        case .down:
            return scheme == .redUpGreenDown ? .green : .red
        }
    }
}

// MARK: - SwiftUI 主题对象

#if canImport(SwiftUI)

import SwiftUI
import Combine

/// 全局涨跌配色主题。视图通过 `@EnvironmentObject` 读取，保证配色一致。
///
/// `colorScheme` 由组合根从设置派生并同步（用户在设置页切换配色后即时生效）。
public final class AppTheme: ObservableObject {

    /// 当前涨跌配色方案（红涨绿跌 / 绿涨红跌）。
    @Published public var colorScheme: ColorSchemePreference

    /// - Parameter colorScheme: 初始配色方案，默认红涨绿跌。
    public init(colorScheme: ColorSchemePreference = .redUpGreenDown) {
        self.colorScheme = colorScheme
    }

    /// 将某个涨跌值映射为当前配色方案下的 SwiftUI 颜色。
    ///
    /// 涨/跌按方案取红或绿；平（或零）取主色（`.primary`）。
    public func color(forChange value: Double) -> Color {
        switch ChangeColorMapping.token(forChange: value, scheme: colorScheme) {
        case .red: return .red
        case .green: return .green
        case .neutral: return .primary
        }
    }

    /// 便捷：将可选涨跌值映射为颜色；`nil`（未加载）返回次要色。
    public func color(forOptionalChange value: Double?) -> Color {
        guard let value else { return .secondary }
        return color(forChange: value)
    }
}

#endif
