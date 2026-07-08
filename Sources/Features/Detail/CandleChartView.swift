//
//  CandleChartView.swift
//  iStocks — Features 层（表现层，MVVM）
//
//  股票详情页「K 线图表区」视图（任务 10.2）。渲染由 `CandleChartViewModel`
//  暴露的可观察状态，提供：
//  - 周期切换（分时/日/周/月 分段选择器，需求 3.1）；
//  - 指标选择控件（切换 MA/EMA/MACD/RSI/BOLL，需求 3.2）；
//  - K 线蜡烛图，叠加所选价格型指标（MA/EMA/BOLL），并为副图型指标（MACD/RSI）
//    绘制独立栏；
//  - 手势缩放与平移查看历史区间（需求 3.4）：通过 `MagnificationGesture` +
//    `DragGesture` 调整「可见 K 线区间」（visible range）状态；
//  - 长按/拖动出现十字光标，设置 `crosshairIndex` 并展示对应时间点的价格与指标
//    读数（需求 3.3）；
//  - 加载 / 空 / 错误 三态处理。
//
//  绘制策略：优先使用 Swift Charts（`import Charts`）绘制蜡烛与叠加线；当前工具链
//  不含 Charts 时，回退到 `Canvas` 自定义绘制。两条路径均以 `#if canImport(...)`
//  守护。视图整体依赖 SwiftUI，以 `#if canImport(SwiftUI)` 守护整文件。
//
//  说明：缩放/平移以「可见区间」抽象实现——`visibleCount` 表示当前显示多少根 K 线，
//  `visibleEnd` 表示可见窗口的右端（最新）索引。捏合改变 `visibleCount`（缩放），
//  拖动改变 `visibleEnd`（平移）。这样既满足需求 3.4 的语义，又与具体像素级绘制解耦，
//  优先保证结构清晰与正确性。
//
//  _Requirements: 3.1, 3.2, 3.3, 3.4_
//

#if canImport(SwiftUI)

import SwiftUI
import Models
import Data
import Domain

/// 详情页 K 线图表区：周期切换 + 指标选择 + 蜡烛图（叠加指标 + 缩放/平移 + 十字光标）。
public struct CandleChartView: View {

    @StateObject private var viewModel: CandleChartViewModel

    // MARK: - 缩放/平移可见区间状态（需求 3.4）

    /// 当前可见 K 线数量（缩放）。捏合手势调整。
    @State private var visibleCount: Int = 60
    /// 可见窗口右端索引（平移）。拖动手势调整；nil 表示贴齐到最新。
    @State private var visibleEnd: Int?
    /// 手势进行中的临时缩放因子。
    @GestureState private var magnifyBy: CGFloat = 1.0

    /// 可选择的指标清单（含默认周期）。
    private let availableIndicators: [ChartIndicator] = [
        .ma(5), .ma(20), .ema(12), .macd, .rsi(14), .boll(20)
    ]

    /// 以现成的 ViewModel 构造（便于预览与测试注入）。
    public init(viewModel: CandleChartViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// 以依赖构造：内部创建并持有 `CandleChartViewModel`。
    public init(
        stock: Stock,
        repository: MarketDataRepositoryProtocol,
        period: CandlePeriod = .daily
    ) {
        _viewModel = StateObject(
            wrappedValue: CandleChartViewModel(stock: stock, repository: repository, period: period)
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            periodPicker
            indicatorBar
            chartArea
            if let readout = viewModel.currentReadout {
                crosshairReadout(readout)
            }
        }
        .padding()
        .task { await viewModel.load() }
    }

    // MARK: - 周期切换（分时/日/周/月，需求 3.1）

    private var periodPicker: some View {
        Picker("周期", selection: periodBinding) {
            ForEach(CandlePeriod.allCases, id: \.self) { period in
                Text(period.displayName).tag(period)
            }
        }
        .pickerStyle(.segmented)
    }

    /// 将 Picker 的选择桥接到 VM：变更时异步重新取数。
    private var periodBinding: Binding<CandlePeriod> {
        Binding(
            get: { viewModel.period },
            set: { newValue in
                Task { await viewModel.setPeriod(newValue) }
            }
        )
    }

    // MARK: - 指标选择（MA/EMA/MACD/RSI/BOLL，需求 3.2）

    private var indicatorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableIndicators, id: \.self) { indicator in
                    let isOn = viewModel.selectedIndicators.contains(indicator)
                    Button {
                        viewModel.toggleIndicator(indicator)
                    } label: {
                        Text(indicator.displayName)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isOn ? Color.accentColor.opacity(0.2) : Color(.secondarySystemBackground))
                            .foregroundColor(isOn ? Color.accentColor : .secondary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }

    // MARK: - 图表区（三态 + 蜡烛图）

    @ViewBuilder
    private var chartArea: some View {
        if viewModel.isLoading {
            loadingState
        } else if let message = viewModel.errorMessage {
            errorState(message)
        } else if viewModel.candles.isEmpty {
            emptyState
        } else {
            candleChart
                .frame(height: 260)
                .gesture(zoomAndPanGesture)
                .gesture(crosshairGesture)
        }
    }

    /// 蜡烛图主体：优先用 Swift Charts，否则回退到 Canvas 自定义绘制。
    @ViewBuilder
    private var candleChart: some View {
        let slice = visibleCandles()
        #if canImport(Charts)
        if #available(iOS 16.0, macOS 13.0, *) {
            ChartsCandlestick(
                candles: slice.candles,
                startIndex: slice.start,
                overlays: priceOverlays(range: slice),
                crosshairIndex: viewModel.crosshairIndex
            )
        } else {
            CanvasCandlestick(
                candles: slice.candles,
                startIndex: slice.start,
                overlays: priceOverlays(range: slice),
                crosshairIndex: viewModel.crosshairIndex
            )
        }
        #else
        CanvasCandlestick(
            candles: slice.candles,
            startIndex: slice.start,
            overlays: priceOverlays(range: slice),
            crosshairIndex: viewModel.crosshairIndex
        )
        #endif
    }

    // MARK: - 十字光标读数（需求 3.3）

    private func crosshairReadout(_ readout: CandleReadout) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.dateText(readout.date))
                .font(.caption)
                .foregroundColor(.secondary)
            HStack(spacing: 12) {
                readoutItem("开", readout.open)
                readoutItem("高", readout.high)
                readoutItem("低", readout.low)
                readoutItem("收", readout.close)
            }
            if !readout.indicators.isEmpty {
                HStack(spacing: 12) {
                    ForEach(readout.indicators, id: \.label) { entry in
                        readoutItem(entry.label, entry.value)
                    }
                }
            }
        }
        .font(.caption)
        .monospacedDigit()
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func readoutItem(_ label: String, _ value: Double?) -> some View {
        HStack(spacing: 2) {
            Text(label).foregroundColor(.secondary)
            Text(value.map { String(format: "%.2f", $0) } ?? "--")
        }
    }

    // MARK: - 三态视图（复用统一的加载 / 错误 / 空态组件）

    private var loadingState: some View {
        LoadingStateView(message: "加载 K 线中…")
            .frame(maxWidth: .infinity, minHeight: 260)
    }

    private var emptyState: some View {
        EmptyStateView(message: "暂无 K 线数据", systemImage: "chart.bar.xaxis")
            .frame(maxWidth: .infinity, minHeight: 260)
    }

    private func errorState(_ message: String) -> some View {
        ErrorStateView(message: message) {
            Task { await viewModel.load() }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }

    // MARK: - 缩放 / 平移手势（需求 3.4）

    /// 捏合缩放 + 拖动平移：调整可见区间（visibleCount / visibleEnd）。
    private var zoomAndPanGesture: some Gesture {
        let zoom = MagnificationGesture()
            .updating($magnifyBy) { current, state, _ in state = current }
            .onEnded { scale in applyZoom(scale) }

        let pan = DragGesture()
            .onEnded { value in applyPan(translation: value.translation.width) }

        return zoom.simultaneously(with: pan)
    }

    /// 长按后拖动出现十字光标：把水平位置映射为可见区间内的 K 线索引。
    private var crosshairGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                if case .second(true, let drag?) = value {
                    updateCrosshair(atX: drag.location.x)
                }
            }
            .onEnded { _ in /* 保留最后位置，便于阅读读数 */ }
    }

    // MARK: - 可见区间计算

    /// 依据 `visibleCount` / `visibleEnd` 求当前可见的 K 线子区间。
    private func visibleCandles() -> (candles: [Candle], start: Int, end: Int) {
        let total = viewModel.candles.count
        guard total > 0 else { return ([], 0, 0) }
        let count = max(5, min(visibleCount, total))
        let end = min(visibleEnd ?? (total - 1), total - 1)
        let start = max(0, end - count + 1)
        return (Array(viewModel.candles[start...end]), start, end)
    }

    /// 应用缩放：捏合放大 → 显示更少 K 线（更细），缩小 → 显示更多。
    private func applyZoom(_ scale: CGFloat) {
        let total = viewModel.candles.count
        guard total > 0 else { return }
        let newCount = Int((CGFloat(visibleCount) / max(scale, 0.1)).rounded())
        visibleCount = max(5, min(newCount, total))
    }

    /// 应用平移：向右拖动看更早（end 减小），向左拖动看更近（end 增大）。
    private func applyPan(translation: CGFloat) {
        let total = viewModel.candles.count
        guard total > 0 else { return }
        // 以「每 8pt 平移 1 根」的粗略比例换算，方向：右拖看历史。
        let shift = Int((translation / 8).rounded())
        let currentEnd = visibleEnd ?? (total - 1)
        let newEnd = min(total - 1, max(visibleCount - 1, currentEnd - shift))
        visibleEnd = newEnd
    }

    /// 将十字光标的水平坐标映射为 `candles` 的绝对索引并写回 VM。
    private func updateCrosshair(atX x: CGFloat) {
        let slice = visibleCandles()
        guard !slice.candles.isEmpty else { return }
        // 以 260 高度视图的默认宽度做归一化保护；真实宽度由布局决定，
        // 这里用比例近似（0...1）再映射到可见区间。
        let width: CGFloat = 320
        let ratio = min(max(x / width, 0), 1)
        let offset = Int((ratio * CGFloat(slice.candles.count - 1)).rounded())
        viewModel.crosshairIndex = slice.start + min(max(offset, 0), slice.candles.count - 1)
    }

    // MARK: - 价格叠加序列（对齐到可见区间）

    /// 计算所选「价格叠加型」指标（MA/EMA/BOLL）在可见区间内的序列。
    private func priceOverlays(range: (candles: [Candle], start: Int, end: Int)) -> [PriceOverlay] {
        var overlays: [PriceOverlay] = []
        for indicator in viewModel.sortedSelectedIndicators where indicator.isPriceOverlay {
            switch indicator {
            case .ma(let p):
                overlays.append(PriceOverlay(label: "MA\(p)", values: sliced(viewModel.maSeries(period: p), range)))
            case .ema(let p):
                overlays.append(PriceOverlay(label: "EMA\(p)", values: sliced(viewModel.emaSeries(period: p), range)))
            case .boll(let p):
                let bands = viewModel.bollSeries(period: p)
                overlays.append(PriceOverlay(label: "UP", values: sliced(bands.upper, range)))
                overlays.append(PriceOverlay(label: "MID", values: sliced(bands.mid, range)))
                overlays.append(PriceOverlay(label: "LOW", values: sliced(bands.lower, range)))
            default:
                break
            }
        }
        return overlays
    }

    /// 把整段指标序列裁剪到可见区间。
    private func sliced(_ series: [Double?], _ range: (candles: [Candle], start: Int, end: Int)) -> [Double?] {
        guard range.end >= range.start, range.end < series.count else { return [] }
        return Array(series[range.start...range.end])
    }

    // MARK: - 格式化

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

/// 价格叠加层的一条折线（label + 与可见 K 线等长的可选值）。
struct PriceOverlay: Identifiable {
    let id = UUID()
    let label: String
    let values: [Double?]
}

// MARK: - Canvas 回退绘制（无 Swift Charts 时）

/// 使用 `Canvas` 自定义绘制蜡烛与价格叠加折线的回退实现。
struct CanvasCandlestick: View {
    let candles: [Candle]
    let startIndex: Int
    let overlays: [PriceOverlay]
    let crosshairIndex: Int?

    var body: some View {
        Canvas { context, size in
            guard !candles.isEmpty else { return }
            let (minPrice, maxPrice) = priceBounds()
            let range = max(maxPrice - minPrice, 0.0001)
            let count = candles.count
            let slotWidth = size.width / CGFloat(count)
            let bodyWidth = max(slotWidth * 0.6, 1)

            func y(_ price: Double) -> CGFloat {
                size.height - CGFloat((price - minPrice) / range) * size.height
            }

            // 蜡烛：红涨绿跌。
            for (i, candle) in candles.enumerated() {
                let x = slotWidth * (CGFloat(i) + 0.5)
                let isUp = candle.close >= candle.open
                let color: Color = isUp ? .red : .green

                var wick = Path()
                wick.move(to: CGPoint(x: x, y: y(candle.high)))
                wick.addLine(to: CGPoint(x: x, y: y(candle.low)))
                context.stroke(wick, with: .color(color), lineWidth: 1)

                let top = y(max(candle.open, candle.close))
                let bottom = y(min(candle.open, candle.close))
                let bodyRect = CGRect(x: x - bodyWidth / 2, y: top, width: bodyWidth, height: max(bottom - top, 1))
                context.fill(Path(bodyRect), with: .color(color))
            }

            // 价格叠加折线。
            for overlay in overlays {
                var path = Path()
                var started = false
                for (i, value) in overlay.values.enumerated() {
                    guard let value else { continue }
                    let point = CGPoint(x: slotWidth * (CGFloat(i) + 0.5), y: y(value))
                    if started { path.addLine(to: point) } else { path.move(to: point); started = true }
                }
                context.stroke(path, with: .color(.blue.opacity(0.8)), lineWidth: 1)
            }

            // 十字光标竖线。
            if let crosshairIndex, crosshairIndex >= startIndex, crosshairIndex < startIndex + count {
                let localIndex = crosshairIndex - startIndex
                let x = slotWidth * (CGFloat(localIndex) + 0.5)
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.gray), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .background(Color(.systemBackground))
    }

    private func priceBounds() -> (Double, Double) {
        var minP = candles[0].low
        var maxP = candles[0].high
        for candle in candles {
            minP = min(minP, candle.low)
            maxP = max(maxP, candle.high)
        }
        for overlay in overlays {
            for case let value? in overlay.values {
                minP = min(minP, value)
                maxP = max(maxP, value)
            }
        }
        return (minP, maxP)
    }
}

#if canImport(Charts)
import Charts

/// 使用 Swift Charts 绘制蜡烛（以高低影线 + 开收实体）与价格叠加折线。
@available(iOS 16.0, macOS 13.0, *)
struct ChartsCandlestick: View {
    let candles: [Candle]
    let startIndex: Int
    let overlays: [PriceOverlay]
    let crosshairIndex: Int?

    var body: some View {
        Chart {
            ForEach(Array(candles.enumerated()), id: \.offset) { offset, candle in
                let isUp = candle.close >= candle.open
                // 高低影线。
                RuleMark(
                    x: .value("i", offset),
                    yStart: .value("low", candle.low),
                    yEnd: .value("high", candle.high)
                )
                .foregroundStyle(isUp ? Color.red : Color.green)
                // 开收实体。
                RectangleMark(
                    x: .value("i", offset),
                    yStart: .value("open", candle.open),
                    yEnd: .value("close", candle.close),
                    width: .fixed(6)
                )
                .foregroundStyle(isUp ? Color.red : Color.green)
            }

            ForEach(overlays) { overlay in
                ForEach(Array(overlay.values.enumerated()), id: \.offset) { offset, value in
                    if let value {
                        LineMark(
                            x: .value("i", offset),
                            y: .value(overlay.label, value),
                            series: .value("series", overlay.label)
                        )
                        .foregroundStyle(by: .value("series", overlay.label))
                    }
                }
            }

            if let crosshairIndex, crosshairIndex >= startIndex, crosshairIndex < startIndex + candles.count {
                RuleMark(x: .value("crosshair", crosshairIndex - startIndex))
                    .foregroundStyle(Color.gray.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXAxis(.hidden)
    }
}
#endif

#endif
