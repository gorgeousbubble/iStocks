//
//  PersistencePropertyTests.swift
//  iStocksTests
//
//  本地持久化的属性测试（任务 7），对应设计文档「Correctness Properties」：
//   - Property 5（自选顺序稳定性）：对任意自选集合与任意重排顺序，
//     执行 reorder 后重新加载，读取到的顺序必须与保存的顺序一致。
//
//  被测实现为 `InMemoryPersistenceStore`（纯 Swift，可在任意工具链运行），
//  这是本工程在无 SwiftData 环境下保证可测的主要路径。SwiftData 实现与之语义一致。
//
//  使用工程内置的零依赖属性测试工具（Gen / forAll）。这是 feature spec，属性应通过。
//
//  Validates: Requirements 1.6, 7.2
//

import XCTest
@testable import Models
@testable import Data

final class PersistencePropertyTests: XCTestCase {

    /// 属性测试样本：一批唯一自选股票，及其 id 的一个任意全排列。
    private struct ReorderCase: CustomStringConvertible {
        let stocks: [Stock]
        /// stocks 全部 id 的一个随机排列，作为期望的重排顺序。
        let permutedIDs: [String]

        var description: String {
            "ReorderCase(count: \(stocks.count), permutedIDs: \(permutedIDs))"
        }
    }

    /// 生成器：随机数量（0...30）的唯一股票，配上其 id 的随机排列。
    ///
    /// 股票以下标构造唯一代码（"S0"、"S1"...），并在 5 个市场间轮转，
    /// 确保 id 唯一。随后用 Fisher–Yates 生成 id 的随机全排列。
    private static let reorderGen = Gen<ReorderCase> { rng in
        let markets = Market.allCases
        let count = Int.random(in: 0...30, using: &rng)

        var stocks: [Stock] = []
        stocks.reserveCapacity(count)
        for i in 0..<count {
            let market = markets[i % markets.count]
            stocks.append(Stock(symbol: "S\(i)", name: "Stock \(i)", market: market))
        }

        // Fisher–Yates 洗牌得到 id 的随机排列。
        var ids = stocks.map { Stock.makeID(market: $0.market, symbol: $0.symbol) }
        if ids.count > 1 {
            for i in stride(from: ids.count - 1, to: 0, by: -1) {
                let j = Int.random(in: 0...i, using: &rng)
                ids.swapAt(i, j)
            }
        }

        return ReorderCase(stocks: stocks, permutedIDs: ids)
    }

    // MARK: - Property 5：自选顺序稳定性
    //
    // 对任意自选集合与任意重排顺序：向空 store 依次添加全部股票，按随机排列
    // 调用 reorderWatchlist，再重新 watchlist() 读取，读取到的 id 顺序必须
    // 精确等于传入的重排顺序。
    //
    // Validates: Requirements 1.6, 7.2
    func testProperty5_WatchlistOrderIsStableAfterReorderAndReload() {
        forAll(iterations: 200, Self.reorderGen) { testCase in
            let store = InMemoryPersistenceStore()

            // 建立自选。
            for stock in testCase.stocks {
                try store.addToWatchlist(stock)
            }

            // 应用随机重排。
            try store.reorderWatchlist(orderedIDs: testCase.permutedIDs)

            // 重新加载并比对顺序。
            let reloaded = try store.watchlist().map { $0.id }
            return reloaded == testCase.permutedIDs
        }
    }

    // MARK: - 补充：重排具有幂等性（同一顺序重复应用结果不变）
    //
    // 该性质加强 Property 5：多次以同一顺序重排后重新加载，顺序仍稳定一致。
    //
    // Validates: Requirements 1.6, 7.2
    func testProperty5_ReorderIsIdempotent() {
        forAll(iterations: 200, Self.reorderGen) { testCase in
            let store = InMemoryPersistenceStore()
            for stock in testCase.stocks {
                try store.addToWatchlist(stock)
            }

            try store.reorderWatchlist(orderedIDs: testCase.permutedIDs)
            let firstLoad = try store.watchlist().map { $0.id }

            // 再次以相同顺序重排。
            try store.reorderWatchlist(orderedIDs: testCase.permutedIDs)
            let secondLoad = try store.watchlist().map { $0.id }

            return firstLoad == secondLoad && secondLoad == testCase.permutedIDs
        }
    }
}
