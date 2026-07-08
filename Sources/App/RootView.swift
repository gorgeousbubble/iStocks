//
//  RootView.swift
//  iStocks
//
//  应用根视图（任务 13：组装导航与状态处理）。用 `TabView` 整合各模块，并为需要
//  下钻到详情的标签页包裹 `NavigationStack`：
//  - 自选：`WatchlistView`，点击某只自选可导航到 `StockDetailView`（≤3 次点击可达）。
//  - 搜索：`SearchView`，搜索并添加自选。
//  - 提醒：`AlertsView`，价格提醒的增删改。
//  - 设置：`SettingsView`，刷新间隔 / 配色 / 默认市场 / API Key。
//
//  依赖由组合根 `AppEnvironment` 通过 `@EnvironmentObject` 注入；共享配色主题
//  `AppTheme` 同样经环境注入，供各视图一致地渲染涨跌配色（需求 8.1 / 8.2）。
//  详情页的行情轮询间隔取自设置（`settings.refreshInterval`），实现「设置接入刷新」。
//

#if canImport(SwiftUI)
import SwiftUI
import Models
import Data
import Domain
import Features

struct RootView: View {

    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        TabView {
            watchlistTab
            searchTab
            alertsTab
            settingsTab
        }
    }

    // MARK: - 自选（含详情导航）

    private var watchlistTab: some View {
        NavigationStack {
            WatchlistView(
                watchlistService: environment.watchlistService,
                repository: environment.repository
            )
            .navigationDestination(for: Stock.self) { stock in
                StockDetailView(
                    stock: stock,
                    repository: environment.repository,
                    refreshInterval: environment.settings.refreshInterval
                )
            }
        }
        .tabItem { Label("自选", systemImage: "star") }
    }

    // MARK: - 搜索

    private var searchTab: some View {
        NavigationStack {
            SearchView(
                repository: environment.repository,
                watchlistService: environment.watchlistService
            )
        }
        .tabItem { Label("搜索", systemImage: "magnifyingglass") }
    }

    // MARK: - 提醒

    private var alertsTab: some View {
        NavigationStack {
            AlertsView(alertService: environment.alertService)
        }
        .tabItem { Label("提醒", systemImage: "bell") }
    }

    // MARK: - 设置

    private var settingsTab: some View {
        NavigationStack {
            // 复用组合根持有的同一个 SettingsViewModel，使配色变更能同步到 AppTheme。
            SettingsView(viewModel: environment.settings)
        }
        .tabItem { Label("设置", systemImage: "gearshape") }
    }
}

#Preview {
    let environment = AppEnvironment()
    return RootView()
        .environmentObject(environment)
        .environmentObject(environment.theme)
}
#endif
