//
//  AnalysisViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「深度分析」标签页的 ViewModel（任务 10.4）。负责：
//  - 借助数据层 `MarketDataRepositoryProtocol` 取日线 K 线与基本面数据（在协作线程池
//    上 `await`，不阻塞主线程）；
//  - 调用领域层 `AnalysisReportGenerator` 生成结构化 `AnalysisReport`（技术面信号、
//    基本面评估、风险提示，以及**恒定存在**的免责声明 —— 需求 5.1/5.2/5.3/5.4）；
//  - 把报告与加载 / 错误状态转发为可观察状态供 `AnalysisView` 渲染。
//
//  合规要点（需求 5.4）：报告生成器对空输入也会产出携带免责声明的报告。为保证
//  「只要进入分析页就能看到免责声明」，`load()` 对基本面 / K 线取数失败均优雅降级
//  ——用空数据兜底，仍然生成并发布一份报告（内含免责声明与「数据不足」类提示），
//  而不是让页面停留在错误态而无免责声明。
//
//  设计要点（沿用 Detail 既有 MVVM + 守护约定）：
//  - 类型标注 `@MainActor`：所有状态发布都在主线程完成；网络取数通过 `await`
//    让出主 actor 在后台执行。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject`），
//    故用 `#if canImport(Combine)` 守护，可在导入 Combine 的 Apple 工具链上被测试。
//  - 依赖（仓库 + 报告生成器）均可注入，逻辑可测试。
//
//  _Requirements: 5.1, 5.2, 5.3, 5.4_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 深度分析标签页 ViewModel。
///
/// 用法：注入目标 `Stock`、数据仓库与（可选）报告生成器；视图出现时调用
/// `load()`。加载完成后 `report` 携带三段内容与恒定免责声明。
@MainActor
public final class AnalysisViewModel: ObservableObject {

    /// 生成的深度分析报告；尚未加载完成时为 `nil`。
    /// 一旦非空即包含免责声明（需求 5.4）。
    /// _Requirements: 5.1, 5.4_
    @Published public private(set) var report: AnalysisReport?

    /// 是否正在加载（用于视图展示加载态）。
    @Published public private(set) var isLoading = false

    /// 错误信息（仅用于诊断展示；即便发生错误也会尽力产出带免责声明的报告）。
    @Published public private(set) var errorMessage: String?

    /// 目标股票。
    public let stock: Stock

    private let repository: MarketDataRepositoryProtocol
    private let generator: AnalysisReportGenerator

    /// 构造 ViewModel。
    ///
    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - repository: 数据层统一入口，用于取 K 线与基本面。
    ///   - generator: 报告生成器（默认使用业界常用参数）。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        generator: AnalysisReportGenerator = AnalysisReportGenerator()
    ) {
        self.stock = stock
        self.repository = repository
        self.generator = generator
    }

    /// 拉取数据并生成深度分析报告。
    ///
    /// 行为（需求 5.1–5.4）：
    /// 1. 并发/顺序取日线 K 线与基本面；任一失败均优雅降级（K 线失败用空数组、
    ///    基本面失败用空 `Fundamentals`），记录 `errorMessage` 供诊断。
    /// 2. 无论取数结果如何，都调用生成器产出报告并发布——保证免责声明恒定可见。
    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        var failures: [String] = []

        // 取日线 K 线（失败降级为空数组）。
        let candles: [Candle]
        do {
            candles = try await repository.candles(for: stock, period: .daily)
        } catch {
            failures.append("K 线数据获取失败")
            candles = []
        }

        // 取基本面（失败降级为空 Fundamentals）。
        let fundamentals: Fundamentals
        do {
            fundamentals = try await repository.fundamentals(for: stock)
        } catch {
            failures.append("基本面数据获取失败")
            fundamentals = Fundamentals()
        }

        // 无论如何都生成报告：生成器对空输入也会附带免责声明（需求 5.4）。
        let generated = generator.generate(candles: candles, fundamentals: fundamentals)

        report = generated
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "；")
    }
}

#endif
