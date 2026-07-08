//
//  SkeletonTests.swift
//  iStocksTests
//
//  工程骨架冒烟测试：验证各逻辑层模块可被导入、测试 target 已就绪，
//  并演示轻量属性测试工具（forAll）的用法。后续任务将在此基础上扩展真实测试。
//

import XCTest
@testable import Models
@testable import Common
@testable import Domain
@testable import Data

final class SkeletonTests: XCTestCase {

    /// 各层模块可导入且占位版本号存在，确认工程骨架编译通过。
    func testModulesAreWiredUp() {
        XCTAssertEqual(ModelsModule.version, "0.1.0")
        XCTAssertEqual(CommonModule.version, "0.1.0")
        XCTAssertEqual(DomainModule.version, "0.1.0")
        XCTAssertEqual(DataModule.version, "0.1.0")
    }

    /// 演示属性测试工具：对任意整数 n，n + 0 == n 恒成立（占位性质）。
    func testPropertyTestingHarnessWorks() {
        forAll(Gen.int(in: -1_000_000...1_000_000)) { n in
            n + 0 == n
        }
    }

    /// 演示数组生成器：任意 Double 数组反转两次等于自身。
    func testArrayGeneratorReverseInvolution() {
        let gen = Gen.array(of: Gen.double(in: -100...100), count: 0...50)
        forAll(gen) { xs in
            Array(xs.reversed().reversed()) == xs
        }
    }
}
