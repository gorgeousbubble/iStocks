//
//  CNStockProvider.swift
//  iStocks — Data 层
//
//  A 股数据源 Provider（Tushare Pro 适配）。
//
//  职责：实现 `MarketDataProvider`（search / quote / candles / fundamentals），
//  把 Tushare Pro 的列式 JSON 响应映射为 Models 层类型（Stock / Quote / Candle / Fundamentals）。
//
//  关键工程点（对应需求 1.1 / 2.1 / 3.1 / 4.1）：
//  - 依赖注入：`HTTPClient`（可 Mock 单测，无需真实网络）、`APIKeyProviding`
//    （Tushare token 注入，生产可用 `KeychainAPIKeyStore` 从 Keychain 读取，绝不硬编码）。
//  - 请求节流：`RateLimiter` 保证相邻请求最小间隔，降低触发 Tushare 限流概率。
//  - 指数退避重试：仅对瞬时错误（网络 / 限流）按 `RetryPolicy` 重试，次数封顶。
//  - 错误映射：HTTP 429 → .rateLimited；HTTP 401/403 → .invalidAPIKey；其它非 2xx → .network；
//    JSON 解码失败 → .decoding；Tushare `code != 0` 且信息含 token/权限/积分 → .invalidAPIKey，
//    含频率/次数/limit → .rateLimited，其余 → .network。缺失/空 token → .invalidAPIKey。
//
//  Tushare Pro 适配假设（离线环境无法真连，以下为适配依据，可按实际调整）：
//  - 单一端点 POST http://api.tushare.pro，请求体
//    `{ "api_name": "...", "token": "<key>", "params": {...}, "fields": "..." }`。
//  - 响应体 `{ "code": 0, "msg": null, "data": { "fields": [...], "items": [[...], ...] } }`（列式）。
//  - 使用的 api_name：
//    - `stock_basic`：股票列表（搜索/名称行业），客户端按名称/代码包含关系过滤。
//    - `daily` / `weekly` / `monthly`：日/周/月 K 线。免费版无真正分时，`intraday` 回退为日线。
//    - `daily_basic`：估值（pe / pb / dv_ratio / total_mv）。
//  - 行情（Quote）：Tushare 免费版无真正实时，取「最新一根日线」派生（选 trade_date 最大的行）。
//    Provider 层保持 `isDelayed = false`（是否延迟由 Repository 在失败回退时统一标注）。
//  - 单位：`total_mv`（总市值）单位为「万元」，映射为「元」需乘 10000。
//

import Foundation
import Models

/// A 股数据源 Provider（Tushare Pro 适配）。
public struct CNStockProvider: MarketDataProvider {

    /// 本 Provider 负责 A 股。
    public let supportedMarket: Market = .cn

    // MARK: - 依赖与配置

    private let baseURL: URL
    private let client: HTTPClient
    private let keyProvider: APIKeyProviding
    private let rateLimiter: RateLimiter
    private let retryPolicy: RetryPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// 创建 A 股 Provider。
    ///
    /// - Parameters:
    ///   - client: HTTP 客户端。默认 `URLSession.shared`；测试注入 Mock。
    ///   - keyProvider: Tushare token 提供者。生产建议注入 `KeychainAPIKeyStore`。
    ///   - baseURL: Tushare Pro 端点，默认 `http://api.tushare.pro`。
    ///   - rateLimiter: 请求节流器，默认相邻请求最小间隔 1s。
    ///   - retryPolicy: 指数退避重试策略。
    ///   - sleep: 退避休眠函数（可注入），测试可注入无操作以避免真实等待。
    public init(
        client: HTTPClient = URLSession.shared,
        keyProvider: APIKeyProviding,
        baseURL: URL = URL(string: "http://api.tushare.pro")!,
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

    /// 按关键字搜索 A 股：拉取 `stock_basic` 列表并按名称/代码做客户端过滤。
    ///
    /// 空查询直接返回空数组，避免无谓请求。列式响应量较大，但 A 股全量约数千条，
    /// 客户端过滤足以满足搜索需求（免费版无服务端模糊搜索）。
    public func search(query: String) async throws -> [Stock] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let data = try await callAPI(
            apiName: "stock_basic",
            params: ["list_status": "L"],
            fields: "ts_code,symbol,name,area,industry,market"
        )

        let needle = trimmed.lowercased()
        return data.rows().compactMap { row -> Stock? in
            guard let tsCode = row.string("ts_code")?.trimmingCharacters(in: .whitespaces),
                  !tsCode.isEmpty else { return nil }
            let symbol = row.string("symbol") ?? tsCode
            let name = row.string("name") ?? tsCode

            let matches = tsCode.lowercased().contains(needle)
                || symbol.lowercased().contains(needle)
                || name.lowercased().contains(needle)
            guard matches else { return nil }

            // 以 ts_code（如 "600519.SH"）作为 symbol，后续 daily/daily_basic 均以此为键。
            return Stock(symbol: tsCode, name: name, market: .cn)
        }
    }

    /// 获取最新行情快照：取最新一根日线派生。
    ///
    /// Tushare 免费版无真正实时行情，此处以「trade_date 最大的日线」作为快照来源，
    /// 价格取收盘价，涨跌额/幅取该日 `change` / `pct_chg`。
    public func fetchQuote(symbol: String) async throws -> Quote {
        let data = try await callAPI(
            apiName: "daily",
            params: ["ts_code": symbol],
            fields: "ts_code,trade_date,open,high,low,close,vol,amount,pct_chg,change,pre_close"
        )

        let rows = data.rows()
        guard let latest = latestRow(rows), let close = latest.double("close") else {
            throw MarketDataError.notFound
        }

        let timestamp = latest.string("trade_date").flatMap(Self.parseTradeDate) ?? Date()
        return Quote(
            symbol: symbol,
            market: .cn,
            price: close,
            change: latest.double("change") ?? 0,
            changePercent: latest.double("pct_chg") ?? 0,
            open: latest.double("open") ?? close,
            high: latest.double("high") ?? close,
            low: latest.double("low") ?? close,
            volume: latest.double("vol") ?? 0,
            timestamp: timestamp,
            isDelayed: false
        )
    }

    /// 获取指定周期的 K 线序列，按时间升序返回（便于指标引擎顺序计算）。
    public func fetchCandles(symbol: String, period: CandlePeriod) async throws -> [Candle] {
        let data = try await callAPI(
            apiName: apiName(for: period),
            params: ["ts_code": symbol],
            fields: "ts_code,trade_date,open,high,low,close,vol"
        )

        let candles: [Candle] = data.rows().compactMap { row in
            guard let dateStr = row.string("trade_date"),
                  let date = Self.parseTradeDate(dateStr),
                  let open = row.double("open"),
                  let high = row.double("high"),
                  let low = row.double("low"),
                  let close = row.double("close")
            else { return nil }
            return Candle(
                date: date,
                open: open,
                high: high,
                low: low,
                close: close,
                volume: row.double("vol") ?? 0
            )
        }
        // Tushare 通常按 trade_date 降序返回，统一升序输出。
        return candles.sorted { $0.date < $1.date }
    }

    /// 获取基本面数据：合并公司列表（stock_basic：行业/名称）与估值（daily_basic：pe/pb/dv/市值）。
    public func fetchFundamentals(symbol: String) async throws -> Fundamentals {
        // 公司资料：行业、名称（用于 sector / description）。
        let basicData = try await callAPI(
            apiName: "stock_basic",
            params: ["ts_code": symbol],
            fields: "ts_code,symbol,name,area,industry,market"
        )
        let basicRow = basicData.rows().first

        // 估值：pe / pb / dv_ratio / total_mv（取最新一行）。
        let valuationData = try await callAPI(
            apiName: "daily_basic",
            params: ["ts_code": symbol],
            fields: "ts_code,trade_date,pe,pb,dv_ratio,total_mv"
        )
        let valuationRow = latestRow(valuationData.rows())

        // total_mv 单位为「万元」，换算为「元」需乘 10000。
        let marketCap = valuationRow?.double("total_mv").map { $0 * 10_000 }

        return Fundamentals(
            marketCap: marketCap,
            peRatio: valuationRow?.double("pe"),
            pbRatio: valuationRow?.double("pb"),
            dividendYield: valuationRow?.double("dv_ratio"),
            sector: basicRow?.string("industry"),
            description: basicRow?.string("name"),
            financials: [] // 历史财务需 income/fina_indicator 等接口，本适配暂留空。
        )
    }

    // MARK: - 请求执行（节流 + 指数退避重试 + 错误映射）

    /// 执行一次 Tushare 调用：节流 → 构造 POST → 发起 → 校验 HTTP → 解码外壳 → 校验业务码。
    ///
    /// 对瞬时错误（网络 / 限流）按退避策略重试直至次数用尽；返回列式数据负载 `TushareDataDTO`。
    private func callAPI(apiName: String, params: [String: String], fields: String) async throws -> TushareDataDTO {
        let token = try resolveKey()
        var attempt = 0

        while true {
            do {
                try await rateLimiter.waitForSlot()
                let request = try makeRequest(apiName: apiName, params: params, fields: fields, token: token)

                let data: Data
                let response: URLResponse
                do {
                    (data, response) = try await client.data(for: request)
                } catch {
                    throw MarketDataError.network(error.localizedDescription)
                }

                try validate(response: response)
                let envelope = try decode(TushareResponseDTO.self, from: data)
                try validateBusinessCode(envelope)
                return envelope.data ?? TushareDataDTO.empty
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

    /// 读取并校验 token；缺失、读取失败或为空一律映射为 `.invalidAPIKey`。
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

    /// 构造 Tushare POST 请求（JSON 请求体）。
    private func makeRequest(apiName: String, params: [String: String], fields: String, token: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = TushareRequestPayload(api_name: apiName, token: token, params: params, fields: fields)
        do {
            request.httpBody = try JSONEncoder().encode(payload)
        } catch {
            throw MarketDataError.network("无法编码请求体")
        }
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

    /// 校验 Tushare 业务码：`code != 0` 时按错误信息映射为对应错误类型。
    private func validateBusinessCode(_ envelope: TushareResponseDTO) throws {
        guard envelope.code != 0 else { return }
        let message = (envelope.msg ?? "").lowercased()

        // 鉴权/权限/积分不足 → 无效 Key（需重新配置，不重试）。
        if message.contains("token")
            || message.contains("权限")
            || message.contains("积分")
            || message.contains("认证")
            || message.contains("auth") {
            throw MarketDataError.invalidAPIKey
        }
        // 访问频率/次数限制 → 限流（瞬时，可重试）。
        if message.contains("频率")
            || message.contains("次数")
            || message.contains("每分钟")
            || message.contains("limit")
            || message.contains("频繁") {
            throw MarketDataError.rateLimited
        }
        throw MarketDataError.network("Tushare code \(envelope.code)：\(envelope.msg ?? "")")
    }

    /// 统一解码入口：解码失败映射为 `.decoding`。
    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MarketDataError.decoding(error.localizedDescription)
        }
    }

    // MARK: - 辅助

    /// 选出 `trade_date` 最大（最新）的行；trade_date 为 "yyyyMMdd"，字典序即时间序。
    private func latestRow(_ rows: [TushareRow]) -> TushareRow? {
        rows.max { (a, b) in
            (a.string("trade_date") ?? "") < (b.string("trade_date") ?? "")
        }
    }

    /// CandlePeriod → Tushare api_name。免费版无真正分时，`intraday` 回退为日线。
    private func apiName(for period: CandlePeriod) -> String {
        switch period {
        case .intraday, .daily: return "daily"
        case .weekly: return "weekly"
        case .monthly: return "monthly"
        }
    }

    /// 解析 Tushare 交易日期字符串（"yyyyMMdd"）为 `Date`（UTC）。
    static func parseTradeDate(_ raw: String) -> Date? {
        tradeDateFormatter.date(from: raw)
    }

    /// 交易日期解析器：固定格式 "yyyyMMdd"，POSIX locale + UTC，保证跨环境稳定。
    private static let tradeDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()
}

private extension TushareDataDTO {
    /// 空负载（业务成功但无 data 时的占位）。
    static let empty: TushareDataDTO = {
        // 通过解码一个最小 JSON 构造空实例，避免暴露额外构造器。
        let json = Data(#"{"fields":[],"items":[]}"#.utf8)
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(TushareDataDTO.self, from: json)
    }()
}
