# Design Document

## Overview

iStocks 是一款 SwiftUI 构建的多市场股票深度分析 iOS 应用，覆盖美股、日股、韩股、港股、A 股。应用采用 MVVM + 分层架构，核心设计目标是**将数据源与业务/UI 解耦**，通过协议抽象和按市场路由的方式统一多个第三方行情 Provider，从而在功能层面提供一致的行情、技术分析、基本面分析与深度分析报告能力。

- **平台**：iOS 16+
- **语言/框架**：Swift 5.9+ / SwiftUI / Combine / async-await
- **架构**：MVVM + Repository + 数据源协议抽象
- **本地存储**：SwiftData（自选、提醒、设置）+ 内存/磁盘缓存（行情快照）
- **无自建后端**：App 直连第三方 API

## Architecture

### 分层结构

```mermaid
graph TD
    subgraph Presentation[表现层 SwiftUI + ViewModel]
        WV[自选视图]
        DV[详情视图]
        AV[分析视图]
        SV[搜索视图]
        AL[提醒视图]
        SET[设置视图]
    end

    subgraph Domain[领域层]
        WM[WatchlistService]
        QM[QuoteService]
        IM[IndicatorEngine 技术指标计算]
        RM[AnalysisReportGenerator 报告生成]
        AM[AlertService]
    end

    subgraph Data[数据层]
        REPO[MarketDataRepository]
        ROUTER[ProviderRouter 按市场路由]
        P1[USStockProvider]
        P2[JPStockProvider]
        P3[KRStockProvider]
        P4[HKStockProvider]
        P5[CNStockProvider]
        CACHE[CacheStore]
        DB[(SwiftData Store)]
    end

    Presentation --> Domain
    Domain --> REPO
    Domain --> DB
    REPO --> ROUTER
    REPO --> CACHE
    ROUTER --> P1 & P2 & P3 & P4 & P5
```

### 关键设计决策

1. **数据源协议抽象**：定义 `MarketDataProvider` 协议，每个市场的 Provider 实现该协议。`ProviderRouter` 根据 `Market` 枚举把请求分发到对应 Provider。这样新增/替换数据源不影响上层。
2. **Repository 作为统一入口**：领域层只依赖 `MarketDataRepository`，由它协调「Router 取远程数据 + Cache 读写 + 失败回退到缓存」。
3. **技术指标本地计算**：`IndicatorEngine` 在本地基于 K 线数据计算 MA/EMA/MACD/RSI/BOLL，不依赖数据源提供指标，保证跨市场一致。
4. **深度分析报告本地规则引擎**：`AnalysisReportGenerator` 消费指标与基本面数据，套用规则生成结构化报告（AI 增强留作后续扩展点）。
5. **多时区交易时段**：`MarketCalendar` 按市场维护时区与交易时间，用于判断开盘/收盘与刷新策略。

## Data Models

### 核心数据模型

```swift
enum Market: String, Codable, CaseIterable {
    case us, jp, kr, hk, cn
}

struct Stock: Identifiable, Codable, Hashable {
    let id: String          // 唯一标识：market + symbol
    let symbol: String
    let name: String
    let market: Market
}

struct Quote: Codable {
    let symbol: String
    let market: Market
    let price: Double
    let change: Double
    let changePercent: Double
    let open: Double
    let high: Double
    let low: Double
    let volume: Double
    let timestamp: Date
    let isDelayed: Bool
}

enum CandlePeriod: String, CaseIterable { case intraday, daily, weekly, monthly }

struct Candle: Codable {
    let date: Date
    let open, high, low, close: Double
    let volume: Double
}

struct Fundamentals: Codable {
    let marketCap: Double?
    let peRatio: Double?
    let pbRatio: Double?
    let dividendYield: Double?
    let sector: String?
    let description: String?
    let financials: [FinancialPeriod]   // 历年营收/净利/毛利率
}
```

## Components and Interfaces

### 数据源协议

```swift
protocol MarketDataProvider {
    var supportedMarket: Market { get }
    func search(query: String) async throws -> [Stock]
    func fetchQuote(symbol: String) async throws -> Quote
    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle]
    func fetchFundamentals(symbol: String) async throws -> Fundamentals
}

protocol MarketDataRepositoryProtocol {
    func search(query: String, market: Market?) async throws -> [Stock]
    func quote(for stock: Stock) async throws -> Quote
    func candles(for stock: Stock, period: CandlePeriod) async throws -> [Candle]
    func fundamentals(for stock: Stock) async throws -> Fundamentals
}
```

`ProviderRouter` 持有 `[Market: MarketDataProvider]` 映射；`MarketDataRepository` 在调用 Router 前后处理缓存与失败回退。

### 技术指标引擎

```swift
enum Indicator { case ma(Int), ema(Int), macd, rsi(Int), boll(Int) }

struct IndicatorEngine {
    static func ma(_ candles: [Candle], period: Int) -> [Double?]
    static func ema(_ candles: [Candle], period: Int) -> [Double?]
    static func macd(_ candles: [Candle]) -> (macd: [Double?], signal: [Double?], hist: [Double?])
    static func rsi(_ candles: [Candle], period: Int) -> [Double?]
    static func boll(_ candles: [Candle], period: Int) -> (upper: [Double?], mid: [Double?], lower: [Double?])
}
```

纯函数、无副作用，便于用属性测试验证正确性。

### 深度分析报告

```swift
struct AnalysisReport {
    let technicalSignals: [Signal]   // 如「MACD 金叉」「RSI 超买」
    let fundamentalSummary: String
    let riskNotes: [String]
    let disclaimer: String           // 固定免责声明
}

struct AnalysisReportGenerator {
    func generate(candles: [Candle], fundamentals: Fundamentals) -> AnalysisReport
}
```

### 本地持久化（SwiftData）

- `WatchlistItem`：symbol、market、sortOrder、addedAt
- `PriceAlert`：symbol、market、条件类型、阈值、启用状态
- `AppSettings`：刷新间隔、涨跌配色、默认市场

### 交易日历

```swift
struct MarketCalendar {
    func isOpen(_ market: Market, at date: Date) -> Bool
    func nextOpen(_ market: Market, after date: Date) -> Date
}
```

内置各市场时区与常规交易时段（节假日为已知简化，后续可接入节假日数据）。

## 数据流示例：打开详情页

```mermaid
sequenceDiagram
    participant V as DetailView
    participant VM as DetailViewModel
    participant R as MarketDataRepository
    participant RT as ProviderRouter
    participant P as Provider
    participant C as CacheStore

    V->>VM: onAppear(stock)
    VM->>R: quote(for: stock)
    R->>RT: route(stock.market)
    RT->>P: fetchQuote(symbol)
    alt 成功
        P-->>R: Quote
        R->>C: 写入缓存
        R-->>VM: Quote
    else 失败
        R->>C: 读取缓存
        C-->>R: 缓存 Quote(isDelayed=true)
        R-->>VM: 缓存 Quote
    end
    VM-->>V: 更新 UI
```

## Error Handling

- **网络/API 失败**：Repository 回退到缓存，返回 `isDelayed=true`，UI 展示「数据可能延迟」。
- **数据缺失**：基本面某字段为 nil 时 UI 显示「暂无数据」，不报错。
- **API 限流**：Provider 层做请求节流与重试（指数退避），超限时回退缓存。
- **无缓存且失败**：展示空状态视图 + 重试按钮。
- **Key 缺失/无效**：设置页提示配置 API Key；敏感 Key 存 Keychain。

## Testing Strategy

- **单元测试**：`IndicatorEngine` 用已知数据集验证指标数值；`MarketCalendar` 验证各市场时段边界。
- **属性测试（PBT）**：针对指标引擎的不变量，例如：
  - MA 结果长度等于输入长度；有效值段的窗口均值等于对应区间算术平均。
  - RSI 值恒在 [0, 100]。
  - BOLL 恒满足 lower ≤ mid ≤ upper。
  - EMA 对常数序列收敛到该常数。
- **Repository 测试**：用 Mock Provider 验证成功路径、失败回退缓存、缓存命中。
- **ViewModel 测试**：验证加载/错误/成功状态转换。
- **快照/UI 测试**：核心页面（自选、详情、分析）渲染。

## Correctness Properties

供实现阶段用属性测试（PBT）验证：

### Property 1: 指标长度一致性
任意指标输出数组长度 = 输入 K 线数量。
**Validates: Requirements 3.2**

### Property 2: RSI 有界性
∀ 输入，RSI ∈ [0, 100] 或为 nil。
**Validates: Requirements 3.2**

### Property 3: BOLL 带序
∀ 有效点，lower ≤ mid ≤ upper。
**Validates: Requirements 3.2**

### Property 4: MA 均值正确性
∀ 完整窗口，MA[i] = 该窗口收盘价算术平均。
**Validates: Requirements 3.2**

### Property 5: 自选顺序稳定性
重排后重新加载，顺序与保存时一致。
**Validates: Requirements 1.6, 7.2**

### Property 6: 缓存回退
远程失败且缓存存在时，返回的 Quote 必然 isDelayed=true 且等于最近缓存。
**Validates: Requirements 2.4, 7.3**

### Property 7: 交易时段单调性
nextOpen 返回时间严格晚于传入时间，且落在该市场交易时段起点。
**Validates: Requirements 2.3, 2.5**
