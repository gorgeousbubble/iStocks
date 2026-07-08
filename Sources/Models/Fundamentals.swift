//
//  Fundamentals.swift
//  iStocks — Models 层
//
//  基本面数据：公司财务与估值相关信息。
//

import Foundation

/// 单期财务数据。
///
/// 表示某一报告期的营收、净利润与毛利率，用于展示历年财务趋势。
/// 各数值字段可为 `nil`，表示该项数据暂不可用（UI 显示「暂无数据」）。
public struct FinancialPeriod: Codable, Hashable, Sendable {
    /// 报告期标签（如 "2023"、"2023Q4"）。
    public let period: String
    /// 报告期截止日期（可选）。
    public let date: Date?
    /// 营业收入。
    public let revenue: Double?
    /// 净利润。
    public let netIncome: Double?
    /// 毛利率（比例，如 0.42 表示 42%）。
    public let grossMargin: Double?

    public init(
        period: String,
        date: Date? = nil,
        revenue: Double? = nil,
        netIncome: Double? = nil,
        grossMargin: Double? = nil
    ) {
        self.period = period
        self.date = date
        self.revenue = revenue
        self.netIncome = netIncome
        self.grossMargin = grossMargin
    }
}

/// 基本面数据。
///
/// 估值/财务字段均为可选，缺失时表示暂无数据；`financials` 为历年财务序列。
public struct Fundamentals: Codable, Hashable, Sendable {
    /// 市值。
    public let marketCap: Double?
    /// 市盈率（PE）。
    public let peRatio: Double?
    /// 市净率（PB）。
    public let pbRatio: Double?
    /// 股息率（比例）。
    public let dividendYield: Double?
    /// 所属行业。
    public let sector: String?
    /// 公司简介。
    public let description: String?
    /// 历年财务数据（营收/净利/毛利率）。
    public let financials: [FinancialPeriod]

    public init(
        marketCap: Double? = nil,
        peRatio: Double? = nil,
        pbRatio: Double? = nil,
        dividendYield: Double? = nil,
        sector: String? = nil,
        description: String? = nil,
        financials: [FinancialPeriod] = []
    ) {
        self.marketCap = marketCap
        self.peRatio = peRatio
        self.pbRatio = pbRatio
        self.dividendYield = dividendYield
        self.sector = sector
        self.description = description
        self.financials = financials
    }
}
