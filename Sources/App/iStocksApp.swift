//
//  iStocksApp.swift
//  iStocks
//
//  SwiftUI App 入口（iOS 16+）。
//  说明：SwiftUI 相关代码用 `#if canImport(SwiftUI)` 守护，
//  以便逻辑层可在非 Apple 平台（如 Linux/Windows 的 Swift 工具链）上参与编译与测试。
//
//  任务 13：在此实例化组合根 `AppEnvironment`（以 `@StateObject` 持有其生命周期），
//  并把它与共享配色主题 `AppTheme` 注入到 `RootView` 的环境中。
//

#if canImport(SwiftUI)
import SwiftUI

@main
struct iStocksApp: App {

    /// 组合根：持有全部共享依赖，生命周期与 App 一致。
    @StateObject private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(environment)
                .environmentObject(environment.theme)
        }
    }
}
#endif
