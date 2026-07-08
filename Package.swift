// swift-tools-version: 5.9
import PackageDescription

// iStocks — 多市场股票深度分析 iOS 应用
//
// 注意：iStocks 的最终交付形态是一个使用 Xcode 构建的 SwiftUI iOS App（iOS 16+）。
// 本 Package.swift 用于在无 Xcode 环境下组织与（在具备 Swift 工具链时）构建
// 平台无关的纯逻辑层（Models / Domain / Data / Common），并承载单元测试与属性测试。
//
// 目录结构对应设计文档的分层：
//   Sources/App      —— SwiftUI App 入口（@main）与根视图（仅 Apple 平台可编译）
//   Sources/Models   —— 核心数据模型（Market / Stock / Quote / Candle / Fundamentals ...）
//   Sources/Domain   —— 领域服务（指标引擎、日历、报告生成、自选/行情/提醒服务）
//   Sources/Data     —— 数据层（Provider 协议、Router、Repository、缓存、持久化）
//   Sources/Features —— SwiftUI 视图与 ViewModel（MVVM，仅 Apple 平台可编译）
//   Sources/Common   —— 通用工具与扩展
//
// 属性测试（PBT）：本工程内置了一个轻量、零外部依赖的属性测试工具
// （见 Tests/iStocksTests/PropertyTesting），因此在离线环境下也可组织属性测试。
// 若偏好使用 SwiftCheck，可将下方注释的依赖启用，并在测试 target 中加入依赖。

let package = Package(
    name: "iStocks",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "iStocksModels", targets: ["Models"]),
        .library(name: "iStocksCommon", targets: ["Common"]),
        .library(name: "iStocksDomain", targets: ["Domain"]),
        .library(name: "iStocksData", targets: ["Data"]),
        .library(name: "iStocksFeatures", targets: ["Features"]),
        .library(name: "iStocksApp", targets: ["App"])
    ],
    dependencies: [
        // 可选：如需使用 SwiftCheck 进行属性测试，取消下行注释（需要网络与 Apple 工具链）
        // .package(url: "https://github.com/typelift/SwiftCheck.git", from: "0.12.0")
    ],
    targets: [
        // MARK: - 逻辑层（平台无关，可在任意 Swift 工具链上编译）
        .target(
            name: "Models",
            path: "Sources/Models"
        ),
        .target(
            name: "Common",
            dependencies: ["Models"],
            path: "Sources/Common"
        ),
        .target(
            name: "Domain",
            // Domain 依赖 Data 以复用持久化抽象（WatchlistStore / PersistenceStore、
            // WatchlistEntry）——对应设计的「领域层 → Repository/DB」分层。
            // 无环校验：Data 仅依赖 ["Models","Common"]，故 Domain→Data→Models 无循环。
            dependencies: ["Models", "Common", "Data"],
            path: "Sources/Domain"
        ),
        .target(
            name: "Data",
            dependencies: ["Models", "Common"],
            path: "Sources/Data"
        ),

        // MARK: - 表现层（依赖 SwiftUI，仅 Apple 平台可编译；用 #if canImport(SwiftUI) 守护）
        .target(
            name: "Features",
            dependencies: ["Models", "Common", "Domain", "Data"],
            path: "Sources/Features"
        ),
        .target(
            name: "App",
            dependencies: ["Features", "Domain", "Data", "Models", "Common"],
            path: "Sources/App"
        ),

        // MARK: - 测试
        .testTarget(
            name: "iStocksTests",
            dependencies: [
                "Models", "Common", "Domain", "Data", "Features"
                // , .product(name: "SwiftCheck", package: "SwiftCheck")
            ],
            path: "Tests/iStocksTests"
        )
    ]
)
