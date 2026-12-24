//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(Compiler) import SwiftIDEUtils
@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax
import XCTest

final class IfConfigExpressionTests: XCTestCase {
  private func parse(_ source: String) -> SourceFileSyntax {
    var parser = Parser(source, languageFeatures: [.ifConfigExpressions])
    return SourceFileSyntax.parse(from: &parser)
  }

  func testClassification() {
    let source = "let x = #if os(macOS) { 1 } else { 2 }"
    let classifications = parse(source).classifications.filter { $0.kind != .none }.map {
      let utf8 = source.utf8
      let start = utf8.index(utf8.startIndex, offsetBy: $0.range.lowerBound.utf8Offset)
      let end = utf8.index(utf8.startIndex, offsetBy: $0.range.upperBound.utf8Offset)
      return "\(source[start..<end]): \($0.kind)"
    }
    XCTAssertEqual(
      classifications,
      [
        "let: keyword",
        "x: identifier",
        "#if: ifConfigDirective",
        "os: ifConfigDirective",
        "macOS: ifConfigDirective",
        "1: integerLiteral",
        "else: keyword",
        "2: integerLiteral",
      ]
    )
  }

  /// As in `#if` directives, we don't know which branch is active.
  func testNameMatcher() {
    let source = "let x = #if A { foo } else { bar } + baz"
    let positions = ["foo", "bar", "baz"].map {
      AbsolutePosition(utf8Offset: source.utf8.distance(from: source.startIndex, to: source.range(of: $0)!.lowerBound))
    }
    let locations = NameMatcher.resolve(baseNamePositions: Set(positions), in: parse(source))
    XCTAssertEqual(locations.map(\.isActive), [false, false, true])
  }
}
