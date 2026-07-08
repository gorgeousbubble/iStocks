//
//  USStockProvider.swift
//  iStocks — Data 层
//
//  美股数据源 Provider（Finnhub 适配为主，形状兼容 Alpha Vantage 思路）。
//
//  职责：实现 `MarketDataProvider`（search / quote / candles / fundamentals），
//  把第三方 JSON 响应映射为 Models 层类型（Stock / Quote / Candle / Fundamentals）。
//
//  关键工程点（对应需求 1.1 / 2.1 / 3.1 / 4.1 与需求 8「Key 配置」）：
//  - 依赖注入：`HTTPClient`（可 Mock 单测，无需真实网络）、`APIKeyProviding`
//    （Key 注入，生产可用 `KeychainAPIKeyStore` 从 Keychain 读取，绝不硬编码）。
//  - 请求节流：`RateLimiter` 保证相邻请求最小间隔，降低触发限流概率。
//  - 指数退避重试：仅对瞬时错误（网络 / 限流）按 `RetryPolicy` 重试，次数封顶。
//  - 错误映射：HTTP 429 → .rateLimited；401/403 或缺失/空 Key → .invalidAPIKey；
//    其它非 2xx / 网络异常 → .network；JSON 解码失败 → .decoding。
//
//  Finnhub 端点与 JSON 形状假设（离线环境无法真连，以下为适配依据，可按实际调整）：
//  - GET /search?q=<query>                 → { count, result: [{ symbol, description, type }] }
//  - GET /quote?symbol=<symbol>            → { c, d, dp, o, h, l, pc, t }（价 / 涨跌额 / 涨跌幅 / 开高低 / 昨收 / 时间戳秒）
//  - GET /stock/candle?symbol=&resolution=&from=&to=
//                                          → { s: "ok"|"no_data", t:[Int], o:[], h:[], l:[], c:[], v:[] }
//  - GET /stock/profile2?symbol=<symbol>   → { name, finnhubIndustry, marketCapitalization }
//  - GET /stock/metric?symbol=&metric=all  → { metric: { peTTM/peBasicExclExtraTTM, pbAnnual, dividendYieldIndicatedAnnual } }
//

import Foundation
import Models

/// 美股数据源 Provider（Finnhub 适配）。
public struct USStockProvider: MarketDataProvider {

    /// 本 Provider 负责美股。
    public let supportedMarket: Market = .us

    // MARK: - 依赖与配置

    private let baseURL: URL
    private let client: HTTPClient
    private let keyProvider: APIKeyProviding
    private let rateLimiter: RateLimiter
    private let retryPolicy: RetryPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// 创建美股 Provider。
    ///
    /// - Parameters:
    ///   - client: HTTP 客户端。默认 `URLSession.shared`；测试注入 Mock。
    ///   - keyProvider: API Key 提供者。生产建议注入 `KeychainAPIKeyStore`。
    ///   - baseURL: 数据源基地址，默认 Finnhub v1。
    ///   - rateLimiter: 请求节流器，默认相邻请求最小间隔 1s。
    ///   - retryPolicy: 指数退避重试策略。
    ///   - sleep: 退避休眠函数（可注入），测试可注入无操作以避免真实等待。
    public init(
        client: HTTPClient = URLSession.shared,
        keyProvider: APIKeyProviding,
        baseURL: URL = URL(string: "https://finnhub.io/api/v1")!,
        rateLimiter: RateLimiter = RateLimiter(minInterval: 1.0),
        retryPolicy: RetryPolicy = RetryPolicy(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RateLimiter.defaultSleep
    ) {
        self.client = client
        self.keyProvider = keyProvider
        self.baseURL = baseURL
        self.rateLimiter = rateLimiter
        self.retryPolicy = retryPolicy
        self.sleep = sleep
    }

    // MARK: - MarketDataProvider

    /// 按关键字搜索美股。空查询直接返回空数组，避免无谓请求。
    public func search(query: String) async throws -> [Stock] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let data = try await performRequest(
            path: "search",
            queryItems: [URLQueryItem(name: "q", value: trimmed)]
        )
        let dto = try decode(SearchResponseDTO.self, from: data)
        return dto.result.compactMap { item in
            let symbol = item.symbol.trimmingCharacters(in: .whitespaces)
            guard !symbol.isEmpty else { return nil }
            return Stock(
                symbol: symbol,
                name: item.description ?? symbol,
                market: .us
            )
        }
    }

    /// 获取最新行情快照。
    public func fetchQuote(symbol: String) async throws -> Quote {
        let data = try await performRequest(
            path: "quote",
            queryItems: [URLQueryItem(name: "symbol", value: symbol)]
        )
        let dto = try decode(QuoteDTO.self, from: data)

        // Finnhub 对无效代码返回全 0；此处按无数据处理为 .notFound。
        if dto.c == 0, dto.o == 0, dto.h == 0, dto.l == 0, dto.pc == 0 {
            throw MarketDataError.notFound
        }

        let timestamp = dto.t.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
        return Quote(
            symbol: symbol,
            market: .us,
            price: dto.c,
            change: dto.d ?? 0,
            changePercent: dto.dp ?? 0,
            open: dto.o,
            high: dto.h,
            low: dto.l,
            volume: 0, // Finnhub /quote 不含成交量；分时/日线在 candles 中提供。
            timestamp: timestamp,
            isDelayed: false
        )
    }

    /// 获取指定周期的 K 线序列。
    public func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] {
        let now = Date()
        let from = Int(now.timeIntervalSince1970 - windowSeconds(for: period))
        let to = Int(now.timeIntervalSince1970)

        let data = try await performRequest(
            path: "stock/candle",
            queryItems: [
                URLQueryItem(name: "symbol", value: symbol),
                URLQueryItem(name: "resolution", value: resolution(for: period)),
                URLQueryItem(name: "from", value: String(from)),
                URLQueryItem(name: "to", value: String(to))
            ]
        )
        let dto = try decode(CandleResponseDTO.self, from: data)

        guard dto.s == "ok" else {
            // "no_data" 等状态视为空序列（该区间无数据），非错误。
            return []
        }
        return dto.toCandles()
    }

    /// 获取基本面数据：合并公司资料（profile2）与估值指标（metric）。
    public func fetchFundamentals(symbol: String) async throws -> Fundamentals {
        let profileData = try await performRequest(
            path: "stock/profile2",
            queryItems: [URLQueryItem(name: "symbol", value: symbol)]
        )
        let profile = try decode(ProfileDTO.self, from: profileData)

        let metricData = try await performRequest(
            path: "stock/metric",
            queryItems: [
                URLQueryItem(name: "symbol", value: symbol),
                URLQueryItem(name: "metric", value: "all")
            ]
        )
        let metricEnvelope = try decode(MetricResponseDTO.self, from: metricData)
        let metric = metricEnvelope.metric

        return Fundamentals(
            marketCap: profile.marketCapitalization,
            peRatio: metric?.peTTM ?? metric?.peBasicExclExtraTTM,
            pbRatio: metric?.pbAnnual ?? metric?.pbQuarterly,
            dividendYield: metric?.dividendYieldIndicatedAnnual,
            sector: profile.finnhubIndustry,
            description: profile.name,
            financials: [] // 历史财务需独立端点（/stock/financials-reported），本适配暂留空。
        )
    }

    // MARK: - 请求执行（节流 + 指数退避重试 + 错误映射）

    /// 执行一次带节流与重试的 GET 请求，返回响应体。
    ///
    /// 流程：解析 Key → 循环 { 等待节流位 → 构造请求 → 发起 → 校验状态 }；
    /// 遇瞬时错误（网络 / 限流）按退避策略重试直至次数用尽。
    private func performRequest(path: String, queryItems: [URLQueryItem]) async throws -> Data {
        let apiKey = try resolveKey()
        var attempt = 0

        while true {
            do {
                try await rateLimiter.waitForSlot()
                let request = try makeRequest(path: path, queryItems: queryItems, apiKey: apiKey)

                let data: Data
                let response: URLResponse
                do {
                    (data, response) = try await client.data(for: request)
                } catch {
                    throw MarketDataError.network(error.localizedDescription)
                }

                try validate(response: response)
                return data
            } catch let error as MarketDataError {
                if error.isTransient, attempt < retryPolicy.maxRetries {
                    let delay = retryPolicy.delay(forAttempt: attempt)
                    attempt += 1
                    try await sleep(delay)
                    continue
                }
                throw error
            }
        }
    }

    /// 读取并校验 Key；缺失、读取失败或为空一律映射为 `.invalidAPIKey`。
    private func resolveKey() throws -> String {
        let key: String
        do {
            key = try keyProvider.apiKey()
        } catch let error as MarketDataError {
            throw error
        } catch {
            throw MarketDataError.invalidAPIKey
        }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarketDataError.invalidAPIKey
        }
        return key
    }

    /// 构造 GET 请求，把 Key 作为 `token` 查询参数附加（Finnhub 约定）。
    private func makeRequest(path: String, queryItems: [URLQueryItem], apiKey: String) throws -> URLRequest {
        let endpoint = baseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw MarketDataError.network("无法构造请求 URL")
        }
        var items = queryItems
        items.append(URLQueryItem(name: "token", value: apiKey))
        components.queryItems = items

        guard let url = components.url else {
            throw MarketDataError.network("无法构造请求 URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return request
    }

    /// 校验 HTTP 状态码并映射为对应错误。
    private func validate(response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200...299:
            return
        case 401, 403:
            throw MarketDataError.invalidAPIKey
        case 429:
            throw MarketDataError.rateLimited
        default:
            throw MarketDataError.network("HTTP \(http.statusCode)")
        }
    }

    /// 统一解码入口：解码失败映射为 `.decoding`。
    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MarketDataError.decoding(error.localizedDescription)
        }
    }

    // MARK: - 周期映射

    /// CandlePeriod → Finnhub resolution。
    private func resolution(for period: CandlePeriod) -> String {
        switch period {
        case .intraday: return "5"   // 5 分钟分时
        case .daily: return "D"
        case .weekly: return "W"
        case .monthly: return "M"
        }
    }

    /// 各周期默认回看窗口（秒）——用于构造 from/to 请求区间。
    private func windowSeconds(for period: CandlePeriod) -> TimeInterval {
        let day: TimeInterval = 86_400
        switch period {
        case .intraday: return day * 5      // 近 5 天分时
        case .daily: return day * 365       // 近 1 年日线
        case .weekly: return day * 365 * 3  // 近 3 年周线
        case .monthly: return day * 365 * 10 // 近 10 年月线
        }
    }
}
