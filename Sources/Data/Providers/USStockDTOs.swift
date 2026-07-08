//
//  USStockDTOs.swift
//  iStocks — Data 层
//
//  Finnhub JSON 响应的 Codable DTO 定义（与 Models 层解耦）。
//  DTO 只负责「贴合远端 JSON 形状 + 容错解码」，映射为 Models 类型在 Provider 中完成。
//

import Foundation
import Models

// MARK: - 搜索 /search

/// `/search?q=` 响应：`{ count, result: [...] }`。
struct SearchResponseDTO: Decodable {
    let count: Int?
    let result: [SearchItemDTO]

    private enum CodingKeys: String, CodingKey {
        case count, result
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        // result 缺失时容错为空数组。
        result = try c.decodeIfPresent([SearchItemDTO].self, forKey: .result) ?? []
    }
}

/// 搜索结果单项：`{ symbol, description, displaySymbol, type }`。
struct SearchItemDTO: Decodable {
    let symbol: String
    let description: String?
    let displaySymbol: String?
    let type: String?
}

// MARK: - 行情 /quote

/// `/quote?symbol=` 响应：`{ c, d, dp, o, h, l, pc, t }`。
///
/// - c: 当前价, d: 涨跌额, dp: 涨跌幅(%), o: 开, h: 高, l: 低, pc: 昨收, t: 时间戳(秒)。
/// - d / dp 在盘前等场景可能为 null，故为可选。
struct QuoteDTO: Decodable {
    let c: Double
    let d: Double?
    let dp: Double?
    let o: Double
    let h: Double
    let l: Double
    let pc: Double
    let t: Int?
}

// MARK: - K 线 /stock/candle

/// `/stock/candle` 响应：并列数组形态 `{ s, t, o, h, l, c, v }`。
struct CandleResponseDTO: Decodable {
    let s: String
    let t: [Int]?
    let o: [Double]?
    let h: [Double]?
    let l: [Double]?
    let c: [Double]?
    let v: [Double]?

    /// 把并列数组按索引组装为 `[Candle]`；以各数组最短长度为准，避免越界。
    func toCandles() -> [Candle] {
        guard let t, let o, let h, let l, let c else { return [] }
        let count = [t.count, o.count, h.count, l.count, c.count].min() ?? 0
        guard count > 0 else { return [] }

        var candles: [Candle] = []
        candles.reserveCapacity(count)
        for i in 0..<count {
            let volume = (v != nil && v!.count > i) ? v![i] : 0
            candles.append(
                Candle(
                    date: Date(timeIntervalSince1970: TimeInterval(t[i])),
                    open: o[i],
                    high: h[i],
                    low: l[i],
                    close: c[i],
                    volume: volume
                )
            )
        }
        return candles
    }
}

// MARK: - 公司资料 /stock/profile2

/// `/stock/profile2?symbol=` 响应（取用子集）。
struct ProfileDTO: Decodable {
    let name: String?
    let finnhubIndustry: String?
    let marketCapitalization: Double?
}

// MARK: - 估值指标 /stock/metric

/// `/stock/metric?metric=all` 响应：`{ metric: { ... }, ... }`。
struct MetricResponseDTO: Decodable {
    let metric: MetricDTO?
}

/// 估值/盈利指标子集。字段命名贴合 Finnhub metric 键名，全部可选（缺失即无数据）。
struct MetricDTO: Decodable {
    let peTTM: Double?
    let peBasicExclExtraTTM: Double?
    let pbAnnual: Double?
    let pbQuarterly: Double?
    let dividendYieldIndicatedAnnual: Double?
}
