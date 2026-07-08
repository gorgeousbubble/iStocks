//
//  Models.swift
//  iStocks — Models 层
//
//  本层放置核心数据模型（均为平台无关、可 Codable）：
//    - Market            市场枚举（us/jp/kr/hk/cn）
//    - Stock             股票标的
//    - Quote             实时行情快照
//    - CandlePeriod      K 线周期
//    - Candle            K 线数据单元
//    - Fundamentals      基本面数据
//    - FinancialPeriod   单期财务数据（历年营收/净利/毛利率）
//
//  各具体模型定义分散在同目录的独立文件中（Market.swift、Stock.swift 等），
//  以保持单一职责、便于维护与测试。
//

/// iStocks 模型层版本标识（占位，随实现推进保留以标记模块版本）。
public enum ModelsModule {
    public static let version = "0.1.0"
}
