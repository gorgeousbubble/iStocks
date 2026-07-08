//
//  CandleChartViewModel.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「K 线图表区」的 ViewModel（任务 10.2）。负责：
//  - 按当前周期（分时/日/周/月，需求 3.1）经 `MarketDataRepositoryProtocol` 拉取
//    K 线序列，并发布为可观察状态供 `CandleChartView` 渲染；
//  - 维护「可叠加技术指标」的选择集合（MA/EMA/MACD/RSI/BOLL，需求 3.2），并借助
//    `IndicatorEngine` 计算各指标的叠加序列（价格叠加：MA/EMA/BOLL；独立副图：MACD/RSI）；
//  - 维护「十字光标」选中的数据点索引（`crosshairIndex`），并提供 `readout(at:)`
//    返回该点的价格与所选指标数值，供视图展示十字光标读数（需求 3.3）；
//  - 维护加载 / 错误 / 空态，供视图处理。
//
//  设计要点（沿用 Search / Watchlist / QuoteOverview 的 MVVM + 守护约定）：
//  - 类型标注 `@MainActor`：所有状态发布都在主线程完成。真正的网络取数是
//    `await repository.candles(...)`——仓库并非主 actor 绑定，`await` 会让出主 actor，
//    让取数在协作线程池上执行，因此取数本身不阻塞主线程（对应非功能性需求：
//    图表滑动与缩放保持 60fps、刷新不阻塞主线程）。
//  - 指标序列计算（`maSeries` 等）与十字光标读数（`readout(at:)`）为纯数据逻辑，
//    仅依赖 `candles` 与 `IndicatorEngine`，不触及 SwiftUI，故可脱离视图直接测试。
//  - 仅 View 需要 SwiftUI；本 VM 仅依赖 Combine（`ObservableObject`），故用
//    `#if canImport(Combine)` 守护，从而可在导入 Combine 的 Apple 工具链上被测试。
//
//  _Requirements: 3.1, 3.2, 3.3, 3.4_
//

#if canImport(Combine)

import Foundation
import Combine
import Models
import Data
import Domain

/// 可叠加/选择的技术指标。
///
/// 关联值携带各指标的窗口周期（MACD 固定标准参数，无需周期）。作为 `Set` 元素，
/// 需满足 `Hashable`。区分「价格叠加型」（画在 K 线主图上：MA/EMA/BOLL）与
/// 「独立副图型」（单独一栏绘制：MACD/RSI）。
///
/// _Requirements: 3.2_
public enum ChartIndicator: Hashable, Sendable {
    /// 简单移动平均，关联窗口周期。
    case ma(Int)
    /// 指数移动平均，关联窗口周期。
    case ema(Int)
    /// MACD（DIF/DEA/柱，标准参数 12/26/9）。
    case macd
    /// 相对强弱指标，关联窗口周期。
    case rsi(Int)
    /// 布林带，关联窗口周期。
    case boll(Int)

    /// 是否为「价格叠加型」指标（画在 K 线主图上）。MA/EMA/BOLL 为 true。
    public var isPriceOverlay: Bool {
        switch self {
        case .ma, .ema, .boll: return true
        case .macd, .rsi: return false
        }
    }

    /// 是否为「独立副图型」指标（单独一栏绘制）。MACD/RSI 为 true。
    public var isSeparatePane: Bool { !isPriceOverlay }

    /// 面向用户的展示名（含周期）。
    public var displayName: String {
        switch self {
        case .ma(let p): return "MA\(p)"
        case .ema(let p): return "EMA\(p)"
        case .macd: return "MACD"
        case .rsi(let p): return "RSI\(p)"
        case .boll(let p): return "BOLL\(p)"
        }
    }

    /// 稳定排序序号：用于把无序的 `Set` 渲染/读数结果输出为确定顺序
    /// （MA → EMA → BOLL → MACD → RSI，同类按周期升序）。
    public var sortKey: (Int, Int) {
        switch self {
        case .ma(let p): return (0, p)
        case .ema(let p): return (1, p)
        case .boll(let p): return (2, p)
        case .macd: return (3, 0)
        case .rsi(let p): return (4, p)
        }
    }
}

/// 十字光标读数中的单条指标值（label 为展示名，如 "MA5"、"DIF"）。
/// _Requirements: 3.3_
public struct IndicatorReadout: Equatable, Sendable {
    public let label: String
    public let value: Double?

    public init(label: String, value: Double?) {
        self.label = label
        self.value = value
    }
}

/// 十字光标在某数据点的完整读数：该点的开高低收/成交量与所选指标数值。
/// _Requirements: 3.3_
public struct CandleReadout: Equatable, Sendable {
    public let index: Int
    public let date: Date
    public let open: Double
    public let high: Double
    public let low: Double
    public let close: Double
    public let volume: Double
    /// 所选指标在该点的读数，按 `ChartIndicator.sortKey` 稳定排序。
    public let indicators: [IndicatorReadout]

    public init(
        index: Int,
        date: Date,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double,
        indicators: [IndicatorReadout]
    ) {
        self.index = index
        self.date = date
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
        self.indicators = indicators
    }
}

/// 详情页 K 线图表区 ViewModel。
///
/// 用法：注入目标 `Stock` 与统一数据入口 `MarketDataRepositoryProtocol`。视图出现时
/// 调用 `load()` 取当前周期 K 线；切换周期调用 `setPeriod(_:)`；勾选/取消指标修改
/// `selectedIndicators`；十字光标交互设置 `crosshairIndex` 并用 `readout(at:)` 取读数。
@MainActor
public final class CandleChartViewModel: ObservableObject {

    /// 当前 K 线周期（分时/日/周/月）。切换应经 `setPeriod(_:)` 以触发重新取数。
    /// _Requirements: 3.1_
    @Published public var period: CandlePeriod

    /// 当前周期的 K 线序列（按时间升序）。仅本 VM 内部更新。
    @Published public private(set) var candles: [Candle] = []

    /// 已选择叠加的技术指标集合（MA/EMA/MACD/RSI/BOLL）。视图据此绘制叠加层。
    /// _Requirements: 3.2_
    @Published public var selectedIndicators: Set<ChartIndicator>

    /// 是否正在取数。视图据此显示加载态。
    @Published public private(set) var isLoading: Bool = false

    /// 最近一次取数失败的可读信息；成功或空态时为 `nil`。
    @Published public private(set) var errorMessage: String?

    /// 十字光标选中的数据点索引（相对 `candles`）；未选中为 `nil`。
    /// 越界值在取数完成后会被清空。
    /// _Requirements: 3.3_
    @Published public var crosshairIndex: Int?

    /// 目标股票。
    public let stock: Stock

    private let repository: MarketDataRepositoryProtocol

    /// BOLL / MACD 等使用的默认参数（与 `IndicatorEngine` 约定一致）。
    private let bollDefaultPeriod = 20

    /// - Parameters:
    ///   - stock: 目标股票。
    ///   - repository: 数据层统一入口（内部处理缓存回退）。
    ///   - period: 初始周期，默认日线（需求 3.1）。
    ///   - selectedIndicators: 初始选择的指标集合，默认空。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        period: CandlePeriod = .daily,
        selectedIndicators: Set<ChartIndicator> = []
    ) {
        self.stock = stock
        self.repository = repository
        self.period = period
        self.selectedIndicators = selectedIndicators
    }

    // MARK: - 取数

    /// 拉取当前 `period` 的 K 线并发布。
    ///
    /// 行为：进入加载态 → `await` 仓库取数（在主 actor 之外执行）→ 成功发布 `candles`、
    /// 失败清空并设置 `errorMessage`；无论成败结束加载态，并在越界时清空 `crosshairIndex`。
    /// _Requirements: 3.1_
    public func load() async {
        isLoading = true
        errorMessage = nil
        let targetPeriod = period
        do {
            let fetched = try await repository.candles(for: stock, period: targetPeriod)
            candles = fetched
            if let idx = crosshairIndex, idx < 0 || idx >= fetched.count {
                crosshairIndex = nil
            }
        } catch {
            candles = []
            crosshairIndex = nil
            errorMessage = (error as? MarketDataError)?.message ?? error.localizedDescription
        }
        isLoading = false
    }

    /// 切换周期并重新取数。周期未变则不做任何操作。
    /// 切换时清空十字光标（新周期的索引不再对应旧数据点）。
    /// _Requirements: 3.1_
    public func setPeriod(_ newPeriod: CandlePeriod) async {
        guard newPeriod != period else { return }
        period = newPeriod
        crosshairIndex = nil
        await load()
    }

    // MARK: - 指标选择

    /// 勾选/取消某个指标叠加（幂等的开关）。
    /// _Requirements: 3.2_
    public func toggleIndicator(_ indicator: ChartIndicator) {
        if selectedIndicators.contains(indicator) {
            selectedIndicators.remove(indicator)
        } else {
            selectedIndicators.insert(indicator)
        }
    }

    /// 当前已选指标按稳定顺序（`sortKey`）排列，供视图/读数确定性输出。
    public var sortedSelectedIndicators: [ChartIndicator] {
        selectedIndicators.sorted { $0.sortKey < $1.sortKey }
    }

    // MARK: - 指标叠加序列（纯数据逻辑，长度恒等于 candles.count）

    /// MA 叠加序列。
    /// _Requirements: 3.2_
    public func maSeries(period: Int) -> [Double?] {
        IndicatorEngine.ma(candles, period: period)
    }

    /// EMA 叠加序列。
    /// _Requirements: 3.2_
    public func emaSeries(period: Int) -> [Double?] {
        IndicatorEngine.ema(candles, period: period)
    }

    /// BOLL 叠加序列（上/中/下轨）。
    /// _Requirements: 3.2_
    public func bollSeries(period: Int) -> (upper: [Double?], mid: [Double?], lower: [Double?]) {
        IndicatorEngine.boll(candles, period: period)
    }

    /// MACD 副图序列（DIF/DEA/柱）。
    /// _Requirements: 3.2_
    public var macdSeries: (macd: [Double?], signal: [Double?], hist: [Double?]) {
        IndicatorEngine.macd(candles)
    }

    /// RSI 副图序列。
    /// _Requirements: 3.2_
    public func rsiSeries(period: Int) -> [Double?] {
        IndicatorEngine.rsi(candles, period: period)
    }

    // MARK: - 十字光标读数（需求 3.3）

    /// 返回给定索引处数据点的价格与所选指标读数；索引越界返回 `nil`。
    ///
    /// 指标读数按 `sortedSelectedIndicators` 顺序展开：多分量指标（MACD/BOLL）
    /// 展开为多条（如 DIF/DEA/MACD、UP/MID/LOW）。窗口不足处指标值为 `nil`。
    /// _Requirements: 3.3_
    public func readout(at index: Int) -> CandleReadout? {
        guard index >= 0, index < candles.count else { return nil }
        let candle = candles[index]

        var entries: [IndicatorReadout] = []
        for indicator in sortedSelectedIndicators {
            switch indicator {
            case .ma(let p):
                entries.append(IndicatorReadout(label: "MA\(p)", value: value(maSeries(period: p), at: index)))
            case .ema(let p):
                entries.append(IndicatorReadout(label: "EMA\(p)", value: value(emaSeries(period: p), at: index)))
            case .boll(let p):
                let bands = bollSeries(period: p)
                entries.append(IndicatorReadout(label: "UP", value: value(bands.upper, at: index)))
                entries.append(IndicatorReadout(label: "MID", value: value(bands.mid, at: index)))
                entries.append(IndicatorReadout(label: "LOW", value: value(bands.lower, at: index)))
            case .macd:
                let m = macdSeries
                entries.append(IndicatorReadout(label: "DIF", value: value(m.macd, at: index)))
                entries.append(IndicatorReadout(label: "DEA", value: value(m.signal, at: index)))
                entries.append(IndicatorReadout(label: "MACD", value: value(m.hist, at: index)))
            case .rsi(let p):
                entries.append(IndicatorReadout(label: "RSI\(p)", value: value(rsiSeries(period: p), at: index)))
            }
        }

        return CandleReadout(
            index: index,
            date: candle.date,
            open: candle.open,
            high: candle.high,
            low: candle.low,
            close: candle.close,
            volume: candle.volume,
            indicators: entries
        )
    }

    /// 便捷读数：当前 `crosshairIndex` 处的读数；未选中或越界为 `nil`。
    public var currentReadout: CandleReadout? {
        guard let index = crosshairIndex else { return nil }
        return readout(at: index)
    }

    // MARK: - 私有

    /// 安全取序列中某索引的值：越界返回 `nil`。
    private func value(_ series: [Double?], at index: Int) -> Double? {
        guard index >= 0, index < series.count else { return nil }
        return series[index]
    }
}

#endif
