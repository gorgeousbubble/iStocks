//
//  Stock.swift
//  iStocks — Models 层
//
//  股票标的：唯一标识某市场下的一只股票。
//

import Foundation

/// 股票标的。
///
/// `id` 由市场标识与代码组合而成（`"<market>:<symbol>"`），
/// 在全部市场范围内唯一，便于持久化与去重。
public struct Stock: Identifiable, Codable, Hashable, Sendable {
    /// 唯一标识：`market.identifier + ":" + symbol`。
    public let id: String
    /// 股票代码（如 "AAPL"、"7203"、"00700"、"600519"）。
    public let symbol: String
    /// 股票名称。
    public let name: String
    /// 所属市场。
    public let market: Market

    /// 以显式 `id` 构造。
    public init(id: String, symbol: String, name: String, market: Market) {
        self.id = id
        self.symbol = symbol
        self.name = name
        self.market = market
    }

    /// 由市场与代码构造，自动生成稳定的 `id`。
    public init(symbol: String, name: String, market: Market) {
        self.id = Stock.makeID(market: market, symbol: symbol)
        self.symbol = symbol
        self.name = name
        self.market = market
    }

    /// 生成稳定的股票唯一标识。
    public static func makeID(market: Market, symbol: String) -> String {
        "\(market.identifier):\(symbol)"
    }
}
