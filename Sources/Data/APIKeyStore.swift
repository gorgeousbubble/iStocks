//
//  APIKeyStore.swift
//  iStocks — Data 层
//
//  API Key 的注入抽象与安全存储实现。
//
//  设计要点（对应需求 8「Key 配置」与非功能性需求「隐私 / Keychain」）：
//  - Provider 通过 `APIKeyProviding` 协议获取 Key，绝不硬编码。
//  - 生产实现 `KeychainAPIKeyStore` 借助 Security 框架把敏感 Key 存入 Keychain；
//    Key 从不以明文写入 UserDefaults / plist / 源码。
//  - 缺失或为空的 Key 由 Provider 映射为 `MarketDataError.invalidAPIKey`。
//

import Foundation

/// 为数据源提供 API Key 的抽象。
///
/// Provider 只依赖该协议，从而与「Key 从何而来」（Keychain / 配置 / 环境变量）解耦，
/// 也便于在测试中注入固定 Key。
public protocol APIKeyProviding: Sendable {
    /// 返回当前可用的 API Key。
    ///
    /// - Throws: 当 Key 不存在或无法读取时抛出错误；Provider 会将其归一化为
    ///   `MarketDataError.invalidAPIKey`。
    func apiKey() throws -> String
}

/// 直接持有明文 Key 的简单实现。
///
/// 仅用于测试或从已安全来源（如 Keychain 读出后）临时注入。
/// **不要**用它把 Key 写入任何持久化存储。
public struct StaticAPIKeyProvider: APIKeyProviding {
    private let key: String

    public init(key: String) {
        self.key = key
    }

    public func apiKey() throws -> String { key }
}

#if canImport(Security)
import Security

/// 基于 Keychain 的安全 Key 存取实现。
///
/// 通过 `Security` 框架的通用密码（`kSecClassGenericPassword`）条目存取 API Key。
/// Key 以 Keychain 加密存储，**从不**以明文落到 UserDefaults 或磁盘文件。
///
/// - Note: 该类型在支持 `Security` 框架的 Apple 平台可用；在其它平台该文件整体不编译。
public struct KeychainAPIKeyStore: APIKeyProviding {
    /// Keychain 条目的 service 标识（同一 App 通常固定）。
    private let service: String
    /// Keychain 条目的 account 标识（用于区分不同数据源的 Key，如 "finnhub"）。
    private let account: String

    /// 创建一个绑定到 (service, account) 的 Keychain Key 存储。
    ///
    /// - Parameters:
    ///   - service: service 标识，默认 `com.istocks.apikeys`。
    ///   - account: account 标识，用于区分不同数据源（如 "finnhub"、"alphaVantage"）。
    public init(service: String = "com.istocks.apikeys", account: String) {
        self.service = service
        self.account = account
    }

    /// 读取已保存的 Key；不存在时抛出 `.invalidAPIKey`。
    public func apiKey() throws -> String {
        try read()
    }

    // MARK: - 存取

    /// 将 Key 安全写入 Keychain（存在则更新，不存在则新增）。
    public func store(_ key: String) throws {
        guard let data = key.data(using: .utf8) else {
            throw MarketDataError.invalidAPIKey
        }

        // 先尝试更新已有条目；不存在再新增，避免重复写入报 duplicate。
        let query = baseQuery()
        let attributes: [String: Any] = [kSecValueData as String: data]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }

        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery()
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw MarketDataError.network("Keychain 写入失败（status \(addStatus)）")
            }
            return
        }

        throw MarketDataError.network("Keychain 更新失败（status \(updateStatus)）")
    }

    /// 从 Keychain 读取 Key；未找到或为空则抛出 `.invalidAPIKey`。
    public func read() throws -> String {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else {
            throw MarketDataError.invalidAPIKey
        }
        return key
    }

    /// 删除已保存的 Key（若不存在则视为成功）。
    public func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MarketDataError.network("Keychain 删除失败（status \(status)）")
        }
    }

    // MARK: - 私有

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
#endif

// MARK: - 可写入的 Key 存储抽象（供设置界面配置 Key）

/// 按数据源（account）安全写入 / 读取 API Key 的抽象。
///
/// 设置界面（Features 层）通过该协议保存用户输入的 Key，从而与具体存储实现
/// （生产使用 Keychain）解耦，也便于在测试中注入内存假实现。
///
/// 约定：Key 仅经由此抽象安全存储（生产为 Keychain），**绝不**写入
/// `AppSettings` / `UserDefaults` / plist / 源码。
public protocol APIKeyWriting: Sendable {
    /// 为指定数据源（account）安全保存一个 API Key。
    /// - Throws: 底层存储写入失败时抛出。
    func save(_ key: String, for account: String) throws

    /// 读取指定数据源（account）已保存的 Key；不存在时返回 `nil`。
    func read(for account: String) -> String?
}

#if canImport(Security)

/// 基于 Keychain 的 `APIKeyWriting` 实现（生产使用）。
///
/// 内部按 `account` 复用 `KeychainAPIKeyStore` 完成加密存取，Key 始终留在
/// Keychain，从不以明文落盘。
public struct KeychainAPIKeyWriter: APIKeyWriting {
    private let service: String

    /// - Parameter service: Keychain 条目的 service 标识，默认与 `KeychainAPIKeyStore` 一致。
    public init(service: String = "com.istocks.apikeys") {
        self.service = service
    }

    public func save(_ key: String, for account: String) throws {
        try KeychainAPIKeyStore(service: service, account: account).store(key)
    }

    public func read(for account: String) -> String? {
        try? KeychainAPIKeyStore(service: service, account: account).read()
    }
}

#endif
