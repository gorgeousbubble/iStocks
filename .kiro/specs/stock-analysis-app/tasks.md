# Implementation Plan

## Overview

本清单按「先地基、后功能、可独立验证」的顺序组织。每个任务只关注编码，且引用对应需求。数据模型与纯逻辑（指标引擎、日历）优先，便于用属性测试尽早验证正确性；数据层抽象先于具体 Provider，UI 依赖已就绪的领域服务。

## Task Dependency Graph

```mermaid
graph TD
    T1[1 工程骨架] --> T2[2 数据模型]
    T2 --> T3[3 指标引擎]
    T2 --> T4[4 交易日历]
    T2 --> T5[5 数据层抽象+缓存]
    T5 --> T6[6 具体 Provider]
    T2 --> T7[7 本地持久化]
    T3 --> T8[8 领域服务]
    T4 --> T8
    T5 --> T8
    T7 --> T8
    T7 --> T9[9 搜索/自选界面]
    T8 --> T9
    T8 --> T10[10 详情界面]
    T3 --> T10
    T8 --> T11[11 提醒界面]
    T7 --> T12[12 设置界面]
    T9 --> T13[13 导航与状态整合]
    T10 --> T13
    T11 --> T13
    T12 --> T13
    T13 --> T14[14 端到端校验]
    T6 --> T14
```

执行波次（同一波次内的任务可并行）：

```json
{
  "waves": [
    { "wave": 1, "tasks": ["1"] },
    { "wave": 2, "tasks": ["2"] },
    { "wave": 3, "tasks": ["3", "4", "5", "7"] },
    { "wave": 4, "tasks": ["6", "8"] },
    { "wave": 5, "tasks": ["9", "10", "11", "12"] },
    { "wave": 6, "tasks": ["13"] },
    { "wave": 7, "tasks": ["14"] }
  ]
}
```

## Tasks

- [x] 1. 初始化 Xcode 工程与项目骨架
  - 创建 SwiftUI App 工程（iOS 16+），配置目录结构：`App/`、`Models/`、`Data/`、`Domain/`、`Features/`、`Common/`
  - 添加单元测试与 UI 测试 target；引入属性测试库（SwiftCheck 或 swift-testing 自定义生成器）
  - 配置 `.gitignore`（Xcode 模板）与基础 App 入口
  - _Requirements: 全部（基础设施）_

- [x] 2. 定义核心数据模型
  - 实现 `Market` 枚举（us/jp/kr/hk/cn）及市场展示名、标识
  - 实现 `Stock`、`Quote`、`Candle`、`CandlePeriod`、`Fundamentals`、`FinancialPeriod` 结构体，均 Codable
  - 编写模型的编解码单元测试
  - _Requirements: 1.1, 2.1, 3.1, 4.1_

- [x] 3. 实现技术指标引擎（纯函数）
- [x] 3.1 实现 MA / EMA 计算
  - 实现 `IndicatorEngine.ma` 与 `.ema`，处理不足窗口返回 nil
  - _Requirements: 3.2_
- [x] 3.2 实现 MACD / RSI / BOLL 计算
  - 实现 `.macd`（DIF/DEA/柱）、`.rsi`、`.boll`（上/中/下轨）
  - _Requirements: 3.2_
- [x] 3.3 为指标引擎编写属性测试
  - 验证 Property 1（长度一致性）、Property 2（RSI∈[0,100]）、Property 3（BOLL 带序）、Property 4（MA 均值正确性）
  - _Requirements: 3.2_

- [x] 4. 实现多市场交易日历
  - 实现 `MarketCalendar.isOpen` 与 `.nextOpen`，内置各市场时区与常规交易时段
  - 编写单元测试与属性测试验证 Property 7（nextOpen 单调且落在开盘时点）
  - _Requirements: 2.3, 2.5_

- [x] 5. 搭建数据层抽象与缓存
- [x] 5.1 定义数据源协议与路由
  - 定义 `MarketDataProvider` 协议与 `MarketDataRepositoryProtocol`
  - 实现 `ProviderRouter`（`[Market: MarketDataProvider]` 分发）
  - _Requirements: 1.1, 2.1, 3.1, 4.1_
- [x] 5.2 实现缓存存储
  - 实现 `CacheStore`（内存 + 磁盘），支持行情/K线/基本面快照读写与过期
  - _Requirements: 2.4, 7.3_
- [x] 5.3 实现 MarketDataRepository（含失败回退）
  - 协调 Router + Cache：成功写缓存，失败回退缓存并标记 `isDelayed=true`
  - 编写基于 Mock Provider 的测试，验证 Property 6（缓存回退）
  - _Requirements: 2.4, 7.3_

- [x] 6. 实现具体数据源 Provider
- [x] 6.1 实现美股 Provider（Finnhub/Alpha Vantage 适配）
  - 实现 search/quote/candles/fundamentals，含请求节流与指数退避重试
  - API Key 通过配置注入，敏感值存 Keychain
  - _Requirements: 1.1, 2.1, 3.1, 4.1, 8 (Key 配置)_
- [x] 6.2 实现 A 股 Provider（Tushare 适配）
  - 同上接口实现
  - _Requirements: 1.1, 2.1, 3.1, 4.1_
- [x] 6.3 实现港/日/韩 Provider 骨架
  - 实现协议骨架与可用接口，暂不可用数据返回明确错误以触发缓存/空态
  - _Requirements: 1.1, 2.1, 3.1, 4.1_

- [x] 7. 实现本地持久化（SwiftData）
  - 定义 `WatchlistItem`、`PriceAlert`、`AppSettings` 模型与 ModelContainer
  - 实现持久化的增删改查封装
  - 编写测试验证 Property 5（自选顺序稳定性）
  - _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_

- [x] 8. 实现领域服务
- [x] 8.1 WatchlistService
  - 增删、排序、持久化自选；对外发布可观察列表
  - _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 7.1, 7.2_
- [x] 8.2 QuoteService（含轮询刷新）
  - 按设置间隔在交易时段内轮询刷新行情，主线程外执行
  - _Requirements: 2.1, 2.2, 2.3_
- [x] 8.3 AnalysisReportGenerator
  - 基于指标与基本面套用规则生成技术信号、基本面评估、风险提示，附免责声明
  - 编写规则输出的单元测试
  - _Requirements: 5.1, 5.2, 5.3, 5.4_
- [x] 8.4 AlertService（本地通知）
  - 保存/编辑/删除提醒；行情触及阈值时发本地通知
  - 请求通知权限，编写触发逻辑单元测试
  - _Requirements: 6.1, 6.2, 6.3_

- [x] 9. 实现搜索与自选界面
- [x] 9.1 搜索视图与 ViewModel
  - 搜索框 + 市场筛选（美/日/韩/港/A/全部），展示结果并可添加
  - _Requirements: 1.1, 1.2_
- [x] 9.2 自选列表视图与 ViewModel
  - 展示名称/市场/最新价/涨跌幅；左滑删除、拖动排序
  - _Requirements: 1.3, 1.4, 1.5, 1.6_

- [x] 10. 实现股票详情界面
- [x] 10.1 行情概览区
  - 展示最新价、涨跌、开高低、成交量；收盘状态与下次开盘时间；延迟提示
  - _Requirements: 2.1, 2.4, 2.5_
- [x] 10.2 K 线图表区
  - 绘制可切换周期 K 线，支持缩放/平移与十字光标，叠加所选指标
  - _Requirements: 3.1, 3.2, 3.3, 3.4_
- [x] 10.3 基本面标签页
  - 展示公司简介/行业/市值/PE/PB/股息率与财务趋势图；缺失显示「暂无数据」
  - _Requirements: 4.1, 4.2, 4.3_
- [x] 10.4 深度分析标签页
  - 渲染 AnalysisReport 三段内容与免责声明
  - _Requirements: 5.1, 5.2, 5.3, 5.4_

- [x] 11. 实现提醒界面
  - 设置价格/涨跌幅阈值；提醒列表可编辑删除
  - _Requirements: 6.1, 6.3_

- [x] 12. 实现设置界面
  - 刷新间隔、涨跌配色、默认市场、API Key 配置；即时生效并持久化
  - _Requirements: 8.1, 8.2_

- [x] 13. 组装应用导航与状态处理
  - TabBar/导航整合各模块；统一加载/错误/空态视图与重试
  - 将设置项接入 QuoteService 刷新与配色
  - _Requirements: 2.4, 8.1, 8.2_

- [x] 14. 端到端校验与整理
  - 运行全部单元/属性测试并修复失败
  - 用 Mock 数据跑通「搜索→加自选→看详情→分析→设提醒」主流程
  - 清理临时代码，补充 README 运行与 API Key 配置说明
  - _Requirements: 全部_

## Notes

- **数据源现实性**：美股与 A 股有较成熟的免费/低价 API（Finnhub/Alpha Vantage、Tushare）；日/韩/港股免费实时源较少，任务 6.3 先搭骨架，正式数据源可能需要付费 Key，届时按 `MarketDataProvider` 协议补全即可，不影响上层。
- **属性测试**：任务 3.3、4、5.3、7 中的属性测试对应设计文档的 Property 1–7，是核心正确性保障，运行可能较慢。
- **AI 增强分析**：当前 `AnalysisReportGenerator` 为本地规则引擎；若后续需要 LLM 研报解读，可作为新 Provider/服务扩展，不改动现有接口。
- **合规**：深度分析报告必须始终包含免责声明，且全程不提供下单能力。
