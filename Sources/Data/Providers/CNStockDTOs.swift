//
//  CNStockDTOs.swift
//  iStocks — Data 层
//
//  Tushare Pro JSON 响应的 Codable DTO 定义（与 Models 层解耦）。
//
//  Tushare Pro 采用「POST + JSON RPC 风格」的单一端点（http://api.tushare.pro）：
//  - 请求体：`{ "api_name": "...", "token": "<key>", "params": {...}, "fields": "..." }`
//  - 响应体：`{ "code": 0, "msg": null, "data": { "fields": [..], "items": [[..], ..] } }`
//
//  响应是「列式」的：`fields` 给出列名，`items` 是与列名一一对应的行数组。
//  本文件提供：
//  - `TushareRequestPayload`：请求体编码模型；
//  - `TushareValue`：可解码「字符串 / 数字 / null」混合值的单元；
//  - `TushareResponseDTO` / `TushareDataDTO`：响应外壳；
//  - `TushareRow`：把 `fields + items` 组装成可按列名取值的类型化行。
//

import Foundation

// MARK: - 请求体

/// Tushare Pro 请求体：`{ api_name, token, params, fields }`。
struct TushareRequestPayload: Encodable {
    let api_name: String
    let token: String
    let params: [String: String]
    let fields: String
}

// MARK: - 混合值单元

/// Tushare `items` 中的单个值。
///
/// Tushare 的行内元素类型不固定（代码/名称为字符串，价格/估值为数字，缺失为 null），
/// 故用该枚举容错解码，并提供 `stringValue` / `doubleValue` 归一化取值。
enum TushareValue: Decodable, Equatable {
    case string(String)
    case number(Double)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let b = try? container.decode(Bool.self) {
            self = .number(b ? 1 : 0)
        } else {
            // 未知类型一律容错为 null，避免整批解码失败。
            self = .null
        }
    }

    /// 归一化为字符串（数字按其字符串表示返回，null 返回 nil）。
    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number(let d): return String(d)
        case .null: return nil
        }
    }

    /// 归一化为 Double（字符串尝试解析，null 返回 nil）。
    var doubleValue: Double? {
        switch self {
        case .number(let d): return d
        case .string(let s): return Double(s)
        case .null: return nil
        }
    }
}

// MARK: - 响应外壳

/// Tushare 响应外壳：`{ code, msg, data }`。
struct TushareResponseDTO: Decodable {
    /// 业务状态码：0 表示成功，非 0 为错误（含鉴权/限流）。
    let code: Int
    /// 错误信息（成功时通常为 null）。
    let msg: String?
    /// 列式数据负载。
    let data: TushareDataDTO?
}

/// 列式数据负载：`{ fields: [列名], items: [[行值]] }`。
struct TushareDataDTO: Decodable {
    let fields: [String]
    let items: [[TushareValue]]

    private enum CodingKeys: String, CodingKey {
        case fields, items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fields = try c.decodeIfPresent([String].self, forKey: .fields) ?? []
        items = try c.decodeIfPresent([[TushareValue]].self, forKey: .items) ?? []
    }

    /// 把 `fields + items` 组装为可按列名取值的行集合。
    func rows() -> [TushareRow] {
        items.map { item in
            var values: [String: TushareValue] = [:]
            for (index, field) in fields.enumerated() where index < item.count {
                values[field] = item[index]
            }
            return TushareRow(values: values)
        }
    }
}

/// 一行 Tushare 数据：按列名取值。
struct TushareRow {
    let values: [String: TushareValue]

    /// 取字符串列值（缺失返回 nil）。
    func string(_ key: String) -> String? { values[key]?.stringValue }

    /// 取数值列值（缺失返回 nil）。
    func double(_ key: String) -> Double? { values[key]?.doubleValue }
}
