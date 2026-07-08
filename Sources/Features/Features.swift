//
//  Features.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  本层放置各功能模块的 SwiftUI 视图与 ViewModel：
//  搜索 / 自选 / 详情（行情、K 线、基本面、深度分析）/ 提醒 / 设置。
//  视图代码依赖 SwiftUI，需用 `#if canImport(SwiftUI)` 守护以便跨平台编译逻辑层。
//
//  具体实现见任务 9–12。该占位文件用于让 SPM 目标提前编译。
//

/// iStocks 表现层版本标识（占位）。
public enum FeaturesModule {
    public static let version = "0.1.0"
}
