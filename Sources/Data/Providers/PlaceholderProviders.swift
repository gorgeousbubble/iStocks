//
//  PlaceholderProviders.swift
//  iStocks — Data 层
//
//  港股 / 日股 / 韩股数据源 Provider 骨架（任务 6.3）。
//
//  背景（见 tasks.md「数据源现实性」说明）：
//  美股与 A 股有较成熟的免费 / 低价 API（Finnhub / Alpha Vantage、Tushare），
//  但港 / 日 / 韩股的免费实时数据源较为稀缺，正式数据源可能需要付费 Key。
//  因此本文件先按 `MarketDataProvider` 协议搭建三个具名 Provider 骨架：
//  `HKStockProvider` / `JPStockProvider` / `KRStockProvider`。
//
//  设计要点：
//  - 三者共享同一套「暂不可用」行为，通过协议 `UnavailableMarketProvider` 的
//    默认实现复用，避免重复代码；同时保留三个独立的具名类型，便于
//    `ProviderRouter` 分别注册，也便于将来逐一替换为真实数据源。
//  - 在真实数据源就绪前，所有接口都抛出**明确且具体**的错误
//    （`MarketDataError.providerUnavailable(market)`），从而按设计触发上层的
//    缓存回退（`MarketDataRepository`）与空状态视图（UI），而不是崩溃或返回假数据。
//  - 未来补全数据源时，只需在对应具名类型中实现 `MarketDataProvider` 的四个方法
//    （search / quote / candles / fundamentals），**无需改动上层**
//    （Router / Repository / 领域层 / UI）。
//
//  对应需求：1.1（搜索）、2.1（行情）、3.1（K 线）、4.1（基本面）——
//  这些能力的「市场覆盖」在数据源就绪前以骨架形式占位。
//

import Foundation
import Models

/// 「市场暂不可用」Provider 的共享骨架协议。
///
/// 为尚无可用免费实时数据源的市场提供统一的占位行为：所有数据接口都抛出
/// `MarketDataError.providerUnavailable(supportedMarket)`，以便上层据此
/// 回退缓存或展示空状态。具体市场只需声明 `supportedMarket` 即可复用全部默认实现。
///
/// > 说明：选择 `.providerUnavailable` 而非 `.notFound`，是因为前者精确表达
/// > 「该市场尚无接入的数据源」，而非「数据源正常但查无此标的」。这能让
/// > `MarketDataRepository` 与 UI 明确区分「不支持的市场」与「暂时的网络失败」。
public protocol UnavailableMarketProvider: MarketDataProvider {}

public extension UnavailableMarketProvider {
    /// 骨架搜索：暂无数据源，抛出 `.providerUnavailable` 触发上层空态处理。
    ///
    /// 注意：`ProviderRouter` 在跨市场聚合搜索（`market == nil`）时会忽略
    /// 单个 Provider 的错误，因此该抛错不会影响其它市场的搜索结果；仅当用户
    /// 明确筛选到本市场搜索时，上层才会收到该错误并展示空状态。
    func search(query: String) async throws -> [Stock] {
        throw MarketDataError.providerUnavailable(supportedMarket)
    }

    /// 骨架行情：暂无数据源，抛出 `.providerUnavailable` 触发缓存回退 / 空态。
    func fetchQuote(symbol: String) async throws -> Quote {
        throw MarketDataError.providerUnavailable(supportedMarket)
    }

    /// 骨架 K 线：暂无数据源，抛出 `.providerUnavailable` 触发缓存回退 / 空态。
    func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] {
        throw MarketDataError.providerUnavailable(supportedMarket)
    }

    /// 骨架基本面：暂无数据源，抛出 `.providerUnavailable` 触发缓存回退 / 空态。
    func fetchFundamentals(symbol: String) async throws -> Fundamentals {
        throw MarketDataError.providerUnavailable(supportedMarket)
    }
}

/// 港股数据源 Provider（骨架）。
///
/// 免费实时港股数据源稀缺，正式接入前所有接口抛出
/// `MarketDataError.providerUnavailable(.hk)`。将来补全时，只需在此类型中实现
/// `MarketDataProvider` 的四个方法覆盖默认骨架实现即可，`ProviderRouter` 无需改动。
public struct HKStockProvider: UnavailableMarketProvider {
    /// 本 Provider 负责港股。
    public let supportedMarket: Market = .hk

    /// 创建港股 Provider 骨架。
    public init() {}
}

/// 日股数据源 Provider（骨架）。
///
/// 免费实时日股数据源稀缺，正式接入前所有接口抛出
/// `MarketDataError.providerUnavailable(.jp)`。将来补全时，只需在此类型中实现
/// `MarketDataProvider` 的四个方法覆盖默认骨架实现即可，`ProviderRouter` 无需改动。
public struct JPStockProvider: UnavailableMarketProvider {
    /// 本 Provider 负责日股。
    public let supportedMarket: Market = .jp

    /// 创建日股 Provider 骨架。
    public init() {}
}

/// 韩股数据源 Provider（骨架）。
///
/// 免费实时韩股数据源稀缺，正式接入前所有接口抛出
/// `MarketDataError.providerUnavailable(.kr)`。将来补全时，只需在此类型中实现
/// `MarketDataProvider` 的四个方法覆盖默认骨架实现即可，`ProviderRouter` 无需改动。
public struct KRStockProvider: UnavailableMarketProvider {
    /// 本 Provider 负责韩股。
    public let supportedMarket: Market = .kr

    /// 创建韩股 Provider 骨架。
    public init() {}
}
