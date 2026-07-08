//
//  ChangeColorMappingTests.swift
//  iStocksTests
//
//  针对统一涨跌配色助手（任务 13）纯逻辑的单元测试。覆盖：
//  - `ChangeDirection.from(_:)`：正 / 负 / 零 值的方向判定；
//  - `ChangeColorMapping.token(forChange:scheme:)`：在「红涨绿跌 / 绿涨红跌」两种
//    配色下，涨 / 跌 / 平分别映射到期望的语义配色标记（需求 8.1 / 8.2 的配色一致性）。
//
//  被测类型为纯逻辑（不依赖 SwiftUI），位于 Features 目标。测试仅需 Combine 可用的
//  Apple 工具链即可运行，故整文件以 `#if canImport(Combine)` 守护，与其它 Features
//  相关测试保持一致。
//
//  _Requirements: 8.1, 8.2_
//

#if canImport(Combine)

import XCTest
@testable import Data
@testable import Features

final class ChangeColorMappingTests: XCTestCase {

    // MARK: - 方向判定

    func testDirectionFromPositiveIsUp() {
        XCTAssertEqual(ChangeDirection.from(1.23), .up)
        XCTAssertEqual(ChangeDirection.from(0.0001), .up)
    }

    func testDirectionFromNegativeIsDown() {
        XCTAssertEqual(ChangeDirection.from(-1.23), .down)
        XCTAssertEqual(ChangeDirection.from(-0.0001), .down)
    }

    func testDirectionFromZeroIsFlat() {
        XCTAssertEqual(ChangeDirection.from(0), .flat)
    }

    // MARK: - 红涨绿跌

    func testRedUpGreenDownMapping() {
        XCTAssertEqual(ChangeColorMapping.token(forChange: 2.5, scheme: .redUpGreenDown), .red)
        XCTAssertEqual(ChangeColorMapping.token(forChange: -2.5, scheme: .redUpGreenDown), .green)
        XCTAssertEqual(ChangeColorMapping.token(forChange: 0, scheme: .redUpGreenDown), .neutral)
    }

    // MARK: - 绿涨红跌

    func testGreenUpRedDownMapping() {
        XCTAssertEqual(ChangeColorMapping.token(forChange: 2.5, scheme: .greenUpRedDown), .green)
        XCTAssertEqual(ChangeColorMapping.token(forChange: -2.5, scheme: .greenUpRedDown), .red)
        XCTAssertEqual(ChangeColorMapping.token(forChange: 0, scheme: .greenUpRedDown), .neutral)
    }

    // MARK: - 两方案在同一涨跌值上互为镜像（平值除外）

    func testSchemesAreMirroredForNonZeroChange() {
        for value in [3.0, -3.0, 0.01, -0.01, 100.0, -100.0] {
            let red = ChangeColorMapping.token(forChange: value, scheme: .redUpGreenDown)
            let green = ChangeColorMapping.token(forChange: value, scheme: .greenUpRedDown)
            XCTAssertNotEqual(red, green, "非零涨跌值在两种配色下应互为镜像：value=\(value)")
        }
    }
}

#endif
