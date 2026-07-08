//
//  CacheStore.swift
//  iStocks — Data 层
//
//  两级缓存：内存字典 + 磁盘 JSON 快照。为行情（Quote）、K 线（[Candle]）与
//  基本面（Fundamentals）提供按标的读写与过期（TTL）能力。
//
//  设计要点：
//  - `actor`：线程安全，供 async 仓库代码并发访问（对应任务 5.3 的 Repository）。
//  - 两级：读优先命中内存，未命中回落磁盘并回填内存；写同时更新内存与磁盘。
//  - 过期：每条记录带写入时间戳，配合可配置 TTL 计算是否过期。
//  - 双语义：既能「仅取新鲜值」（fresh），也能「取任意值（含过期）」（stale），
//    以支持仓库在远程失败时回退到最近一次缓存并标记 `isDelayed=true`
//    （对应设计文档 Property 6、需求 2.4 / 7.3）。
//  - 可测试：磁盘目录通过 init 注入；磁盘读写失败一律按缓存未命中优雅处理，绝不崩溃。
//

import Foundation
import Models

// MARK: - 对外返回类型

/// 缓存取值结果包装。
///
/// `value` 为缓存到的值，`isExpired` 表示该值是否已超过其 TTL。
/// 仓库层可据此决定：新鲜值直接使用；过期值仅在远程失败时作为回退。
public struct CachedValue<Value: Sendable>: Sendable {
    /// 缓存值。
    public let value: Value
    /// 该值是否已过期（超过对应 TTL）。
    public let isExpired: Bool

    public init(value: Value, isExpired: Bool) {
        self.value = value
        self.isExpired = isExpired
    }
}

/// 各类缓存的存活时长（TTL）配置。
///
/// 行情变化快，默认 60s；K 线与基本面变化慢，默认给更长的 TTL。
/// 全部字段可在初始化时自定义（便于测试构造极短/极长 TTL）。
public struct CacheTTL: Sendable, Equatable {
    /// 行情（Quote）TTL，默认 60 秒。
    public var quote: TimeInterval
    /// K 线（[Candle]）TTL，默认 300 秒。
    public var candles: TimeInterval
    /// 基本面（Fundamentals）TTL，默认 3600 秒。
    public var fundamentals: TimeInterval

    public init(
        quote: TimeInterval = 60,
        candles: TimeInterval = 300,
        fundamentals: TimeInterval = 3600
    ) {
        self.quote = quote
        self.candles = candles
        self.fundamentals = fundamentals
    }
}

// MARK: - CacheStore

/// 行情 / K 线 / 基本面的两级（内存 + 磁盘）缓存。
///
/// 以 `actor` 实现，保证并发访问下的数据竞争安全。所有取值方法返回
/// `CachedValue<T>?`：为 `nil` 表示彻底未命中；非 `nil` 时通过 `isExpired`
/// 区分新鲜与过期。另提供 `freshXxx` 便捷方法仅返回未过期的值。
public actor CacheStore {

    /// 磁盘持久化的单条记录。带写入时间戳以支持过期判断。
    private struct Entry<Value: Codable & Sendable>: Codable, Sendable {
        let value: Value
        let storedAt: Date
    }

    // MARK: 内存缓存

    private var quotes: [String: Entry<Quote>] = [:]
    private var candles: [String: Entry<[Candle]>] = [:]
    private var fundamentals: [String: Entry<Fundamentals>] = [:]

    // MARK: 依赖与配置

    private let ttl: CacheTTL
    private let directory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// 提供当前时间的可注入时钟（便于在测试中控制过期）。
    private let now: @Sendable () -> Date

    // MARK: 初始化

    /// 创建缓存。
    ///
    /// - Parameters:
    ///   - directory: 磁盘持久化目录。传 `nil` 时使用系统 caches 目录下的
    ///     `iStocksCache` 子目录；无法定位 caches 目录时回退到临时目录。
    ///     测试可注入一个临时目录以隔离并验证磁盘往返。
    ///   - ttl: 各类数据的 TTL 配置。
    ///   - fileManager: 文件管理器（默认 `.default`），便于测试注入。
    ///   - now: 当前时间提供者（默认 `Date.init`），便于测试控制过期。
    public init(
        directory: URL? = nil,
        ttl: CacheTTL = CacheTTL(),
        fileManager: FileManager = .default,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.fileManager = fileManager
        self.now = now

        if let directory {
            self.directory = directory
        } else {
            let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.directory = base.appendingPathComponent("iStocksCache", isDirectory: true)
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        self.encoder = encoder
        self.decoder = decoder

        // 尽力创建目录；失败时不抛错，后续磁盘操作会各自优雅降级。
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    // MARK: - 公开：行情（Quote）

    /// 写入某只股票的行情快照（同时更新内存与磁盘）。
    public func setQuote(_ quote: Quote, for stock: Stock) {
        store(quote, in: &quotes, key: quoteKey(stock))
    }

    /// 读取某只股票的行情（含过期值）。命中返回 `CachedValue`，彻底未命中返回 `nil`。
    public func quote(for stock: Stock) -> CachedValue<Quote>? {
        load(from: &quotes, key: quoteKey(stock), ttl: ttl.quote)
    }

    /// 仅返回未过期（新鲜）的行情；过期或未命中返回 `nil`。
    public func freshQuote(for stock: Stock) -> Quote? {
        fresh(quote(for: stock))
    }

    // MARK: - 公开：K 线（[Candle]）

    /// 写入某只股票、指定周期的 K 线序列（同时更新内存与磁盘）。
    public func setCandles(_ value: [Candle], for stock: Stock, period: CandlePeriod) {
        store(value, in: &candles, key: candlesKey(stock, period))
    }

    /// 读取某只股票、指定周期的 K 线（含过期值）。
    public func candles(for stock: Stock, period: CandlePeriod) -> CachedValue<[Candle]>? {
        load(from: &candles, key: candlesKey(stock, period), ttl: ttl.candles)
    }

    /// 仅返回未过期（新鲜）的 K 线；过期或未命中返回 `nil`。
    public func freshCandles(for stock: Stock, period: CandlePeriod) -> [Candle]? {
        fresh(candles(for: stock, period: period))
    }

    // MARK: - 公开：基本面（Fundamentals）

    /// 写入某只股票的基本面快照（同时更新内存与磁盘）。
    public func setFundamentals(_ value: Fundamentals, for stock: Stock) {
        store(value, in: &fundamentals, key: fundamentalsKey(stock))
    }

    /// 读取某只股票的基本面（含过期值）。
    public func fundamentals(for stock: Stock) -> CachedValue<Fundamentals>? {
        load(from: &fundamentals, key: fundamentalsKey(stock), ttl: ttl.fundamentals)
    }

    /// 仅返回未过期（新鲜）的基本面；过期或未命中返回 `nil`。
    public func freshFundamentals(for stock: Stock) -> Fundamentals? {
        fresh(fundamentals(for: stock))
    }

    // MARK: - 公开：清理

    /// 清空全部缓存：清空内存并删除磁盘目录下的全部快照文件。
    ///
    /// 磁盘删除失败被吞掉（例如目录本就不存在），不影响内存已被清空的结果。
    public func clear() {
        quotes.removeAll()
        candles.removeAll()
        fundamentals.removeAll()

        if let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) {
            for url in contents {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    // MARK: - 私有：读写核心

    /// 写入内存并落盘。
    private func store<Value: Codable & Sendable>(
        _ value: Value,
        in cache: inout [String: Entry<Value>],
        key: String
    ) {
        let entry = Entry(value: value, storedAt: now())
        cache[key] = entry
        writeToDisk(entry, key: key)
    }

    /// 读取：先查内存，未命中回落磁盘并回填内存；命中则计算是否过期。
    private func load<Value: Codable & Sendable>(
        from cache: inout [String: Entry<Value>],
        key: String,
        ttl: TimeInterval
    ) -> CachedValue<Value>? {
        if let entry = cache[key] {
            return wrap(entry, ttl: ttl)
        }
        // 内存未命中，尝试磁盘。
        guard let entry: Entry<Value> = readFromDisk(key: key) else {
            return nil
        }
        cache[key] = entry // 回填内存
        return wrap(entry, ttl: ttl)
    }

    /// 依据 TTL 与当前时间，将磁盘/内存记录包装为对外的 `CachedValue`。
    private func wrap<Value: Sendable>(_ entry: Entry<Value>, ttl: TimeInterval) -> CachedValue<Value> {
        let age = now().timeIntervalSince(entry.storedAt)
        let expired = age >= ttl
        return CachedValue(value: entry.value, isExpired: expired)
    }

    /// 从 `CachedValue?` 中提取新鲜值：仅当命中且未过期时返回值。
    private func fresh<Value: Sendable>(_ cached: CachedValue<Value>?) -> Value? {
        guard let cached, !cached.isExpired else { return nil }
        return cached.value
    }

    // MARK: - 私有：磁盘 I/O（全部优雅降级，绝不抛出/崩溃）

    private func writeToDisk<Value: Codable & Sendable>(_ entry: Entry<Value>, key: String) {
        // 目录可能在运行期被外部删除，写前尽力重建。
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(entry) else { return }
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    private func readFromDisk<Value: Codable & Sendable>(key: String) -> Entry<Value>? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(Entry<Value>.self, from: data)
    }

    // MARK: - 私有：键与文件名

    private func quoteKey(_ stock: Stock) -> String { "q_\(stock.id)" }
    private func candlesKey(_ stock: Stock, _ period: CandlePeriod) -> String {
        "c_\(stock.id)_\(period.rawValue)"
    }
    private func fundamentalsKey(_ stock: Stock) -> String { "f_\(stock.id)" }

    /// 将逻辑键编码为文件系统安全的文件名。
    ///
    /// 逻辑键含 `:`、市场代码等字符，直接作文件名在部分文件系统上不安全，
    /// 因此以 base64url（去除 `/`、`+`、`=`）编码，保证唯一且合法。
    private func fileURL(for key: String) -> URL {
        let encoded = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return directory.appendingPathComponent(encoded + ".json", isDirectory: false)
    }
}
