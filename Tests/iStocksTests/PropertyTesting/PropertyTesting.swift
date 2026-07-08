//
//  PropertyTesting.swift
//  iStocksTests — 轻量属性测试工具
//
//  这是一个零外部依赖的属性测试（PBT）辅助工具，用于在 XCTest 中表达
//  「对任意输入，某性质恒成立」的断言。它支撑设计文档中的 Property 1–7。
//
//  设计目标：
//    - 无需网络即可使用（不依赖 SwiftCheck 等外部包）；
//    - 随机生成大量样本，失败时打印可复现的种子与反例（counterexample）。
//
//  若后续希望改用 SwiftCheck，可在 Package.swift 启用其依赖后逐步迁移，
//  本工具的 `forAll` 语义与 SwiftCheck 类似，迁移成本低。
//

import XCTest

/// 简单的可复现伪随机数生成器（线性同余），用于生成可控、可复现的测试样本。
public struct SeededGenerator: RandomNumberGenerator {
    public private(set) var state: UInt64

    public init(seed: UInt64) {
        // 避免全 0 状态
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    public mutating func next() -> UInt64 {
        // SplitMix64
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// 值生成器：给定一个随机数发生器，产出一个类型为 `Value` 的样本。
public struct Gen<Value> {
    public let generate: (inout SeededGenerator) -> Value

    public init(_ generate: @escaping (inout SeededGenerator) -> Value) {
        self.generate = generate
    }

    /// 映射生成的值。
    public func map<T>(_ transform: @escaping (Value) -> T) -> Gen<T> {
        Gen<T> { rng in transform(self.generate(&rng)) }
    }
}

public extension Gen {
    /// 生成 [min, max] 范围内的 Int。
    static func int(in range: ClosedRange<Int>) -> Gen<Int> {
        Gen<Int> { rng in Int.random(in: range, using: &rng) }
    }

    /// 生成 [min, max] 范围内的 Double。
    static func double(in range: ClosedRange<Double>) -> Gen<Double> {
        Gen<Double> { rng in Double.random(in: range, using: &rng) }
    }

    /// 生成长度在 count 范围内、元素由 element 生成器产出的数组。
    static func array(of element: Gen<Value>, count: ClosedRange<Int>) -> Gen<[Value]> {
        Gen<[Value]> { rng in
            let n = Int.random(in: count, using: &rng)
            var result: [Value] = []
            result.reserveCapacity(n)
            for _ in 0..<n { result.append(element.generate(&rng)) }
            return result
        }
    }
}

/// 对生成器产出的大量随机样本，断言性质 `property` 恒为真。
///
/// - Parameters:
///   - iterations: 生成并检查的样本数量（默认 200）。
///   - seed: 随机种子，便于失败复现（默认基于当前时间）。
///   - gen: 输入样本生成器。
///   - property: 待验证性质，返回 false 表示反例。
/// - Note: 失败时会打印触发失败的种子、迭代序号与反例，便于复现调试。
public func forAll<Value>(
    iterations: Int = 200,
    seed: UInt64? = nil,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ gen: Gen<Value>,
    _ property: (Value) throws -> Bool
) {
    let usedSeed = seed ?? UInt64(bitPattern: Int64(Date().timeIntervalSince1970 * 1000))
    var rng = SeededGenerator(seed: usedSeed)

    for i in 0..<iterations {
        let sample = gen.generate(&rng)
        do {
            let holds = try property(sample)
            if !holds {
                XCTFail(
                    "属性测试失败（seed=\(usedSeed), iteration=\(i)）\n反例: \(sample)",
                    file: file,
                    line: line
                )
                return
            }
        } catch {
            XCTFail(
                "属性测试抛出异常（seed=\(usedSeed), iteration=\(i)）\n反例: \(sample)\n错误: \(error)",
                file: file,
                line: line
            )
            return
        }
    }
}
