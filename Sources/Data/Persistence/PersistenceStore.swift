//
//  PersistenceStore.swift
//  iStocks — Data 层 / 持久化
//
//  本地持久化的协议抽象。将「存储引擎」与上层领域服务解耦：
//  领域层只依赖这些协议，具体由 SwiftData（Apple 平台）或内存实现提供。
//
//  为什么要抽象成协议？
//  - 可测试性：SwiftData（`import SwiftData`）仅在较新的 Apple 工具链可用。
//    通过协议，我们可以提供纯 Swift 的 `InMemoryPersistenceStore`，让自选增删改查
//    与「Property 5：自选顺序稳定性」在任意工具链（含 Windows / 无 Swift 环境的
//    Apple CI）上都能被测试。
//  - 可替换性：未来接入云同步或改用 Core Data，只需新增实现，不影响上层。
//
//  错误处理：方法以 `throws` 表达失败（如底层存储 I/O 错误）。内存实现基本不抛错，
//  SwiftData 实现会在保存/取值失败时抛出 `PersistenceError`。
//
//  _Requirements: 1.2, 1.6, 6.1, 7.1, 7.2, 8.2_
//

import Foundation
import Models

// MARK: - 错误类型

/// 持久化层错误。
public enum PersistenceError: Error, Equatable, Sendable {
    /// 底层存储读写失败（携带说明）。
    case storageFailure(String)
    /// 目标记录不存在。
    case notFound(String)
}

// MARK: - 自选存储协议

/// 自选列表的持久化能力（增、删、按序读取、重排）。
///
/// 单独抽出该协议，便于仅需自选能力的场景（如 `WatchlistService`）依赖最小接口。
public protocol WatchlistStore: AnyObject {
    /// 添加一只股票到自选。若已存在（相同 `id`）则视为幂等：返回既有条目、不重复添加。
    /// 新增条目的 `sortOrder` 排在当前列表末尾。
    /// - Returns: 添加后（或既有）的自选条目。
    @discardableResult
    func addToWatchlist(_ stock: Stock) throws -> WatchlistEntry

    /// 从自选中移除指定 `id`（`"<market>:<symbol>"`）的条目。不存在时静默返回。
    func removeFromWatchlist(id: String) throws

    /// 返回按 `sortOrder` 升序（相同 `sortOrder` 以 `addedAt` 再排）的全部自选条目。
    func watchlist() throws -> [WatchlistEntry]

    /// 按给定的 `id` 顺序重排自选并持久化新的 `sortOrder`。
    ///
    /// - Parameter orderedIDs: 期望的完整显示顺序（自选条目 `id` 序列）。
    ///   未出现在列表中的 `id` 将被忽略；已存在但未出现在 `orderedIDs` 中的条目
    ///   将按其原相对顺序追加到末尾，保证不丢失数据。
    func reorderWatchlist(orderedIDs: [String]) throws
}

// MARK: - 完整持久化存储协议

/// 应用完整的本地持久化能力：自选 + 提醒 + 设置。
///
/// 继承 `WatchlistStore`，并补充价格提醒的增删改查与应用设置的读写。
public protocol PersistenceStore: WatchlistStore {

    // MARK: 价格提醒（需求 6.1）

    /// 新增或替换一条提醒（以 `id` 为主键，存在则覆盖）。
    func upsertAlert(_ alert: PriceAlert) throws

    /// 删除指定 `id` 的提醒。不存在时静默返回。
    func removeAlert(id: UUID) throws

    /// 返回全部提醒（按 `symbol`、再按 `id` 稳定排序）。
    func alerts() throws -> [PriceAlert]

    // MARK: 应用设置（需求 8.2）

    /// 读取应用设置。若从未保存过，返回 `AppSettings.default`。
    func loadSettings() throws -> AppSettings

    /// 保存应用设置（覆盖式）。
    func saveSettings(_ settings: AppSettings) throws
}
