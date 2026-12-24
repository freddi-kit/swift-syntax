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

import SwiftDiagnostics
@_spi(ExperimentalLanguageFeatures) @_spi(Compiler) import SwiftIfConfig
@_spi(ExperimentalLanguageFeatures) import SwiftParser
@_spi(ExperimentalLanguageFeatures) import SwiftSyntax
import XCTest
import _SwiftSyntaxTestSupport

public class IfConfigExpressionTests: XCTestCase {
  let configuration = StaticBuildConfiguration(
    customConditions: ["DEBUG"],
    languageVersion: VersionTuple(6),
    compilerVersion: VersionTuple(6, 2)
  )

  private func parse(_ source: String) -> SourceFileSyntax {
    var parser = Parser(source, languageFeatures: [.ifConfigExpressions])
    return SourceFileSyntax.parse(from: &parser)
  }

  private func assertStates(
    _ source: String,
    _ states: [String: IfConfigRegionState],
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let tree = parse(source)
    let regions = tree.configuredRegions(in: configuration)
    XCTAssertTrue(regions.diagnostics.isEmpty, file: file, line: line)
    var seen: Set<String> = []
    for token in tree.tokens(viewMode: .sourceAccurate) {
      guard let expected = states[token.text] else { continue }
      seen.insert(token.text)
      XCTAssertEqual(regions.isActive(token), expected, token.text, file: file, line: line)
    }
    XCTAssertEqual(seen, Set(states.keys), file: file, line: line)
  }

  func testActiveRegions() {
    assertStates(
      "let before = #if DEBUG { a } else { b } + after",
      ["before": .active, "a": .active, "b": .inactive, "after": .active]
    )
    assertStates(
      "let x = #if NO { a } else #if compiler(>=8) { b } else { c }; let after = 1",
      ["a": .inactive, "b": .unparsed, "c": .active, "after": .active]
    )
  }

  func testNestedActiveRegions() {
    // Expression in expression.
    assertStates(
      "f(#if DEBUG { g(a, #if NO { b } else { c }, d) } else { h(e, #if DEBUG { i } else { j }, k) }, l)",
      [
        "a": .active, "b": .inactive, "c": .active, "d": .active, "e": .inactive, "i": .inactive, "j": .inactive,
        "k": .inactive, "l": .active,
      ]
    )
    // Expression in directive.
    assertStates(
      """
      #if DEBUG
      let a = #if NO { b } else { c }
      let d = 1
      #else
      let e = #if DEBUG { f } else { g }
      let h = 1
      #endif
      """,
      [
        "a": .active, "b": .inactive, "c": .active, "d": .active, "e": .inactive, "f": .inactive, "g": .inactive,
        "h": .inactive,
      ]
    )
    // Directive in expression.
    assertStates(
      """
      let x = #if DEBUG { {
        #if NO
        a
        #else
        b
        #endif
        c
      } } else { d }
      """,
      ["a": .inactive, "b": .active, "c": .active, "d": .inactive]
    )
  }

  private func assertActiveBranches(
    _ source: String,
    _ expected: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let tree = parse(source)
    for retain in [false, true] {
      assertStringsEqualWithDiff(
        tree.removingInactive(in: configuration, retainFeatureCheckIfConfigs: retain).result.description,
        expected,
        file: file,
        line: line
      )
      assertStringsEqualWithDiff(
        tree.configuredRegions(in: configuration)
          .removingInactive(from: tree, retainFeatureCheckIfConfigs: retain).description,
        expected,
        file: file,
        line: line
      )
    }
  }

  func testRemoveInactive() {
    // A branch is a single operand.
    assertActiveBranches("let x = #if DEBUG { 1 + 2 } else { 4 } * 2", "let x = (1 + 2) * 2")
    assertActiveBranches("let x = #if NO { 1 + 2 } else { 4 } * 2", "let x = (4) * 2")
    assertActiveBranches("f(#if NO { 1 } else { #if DEBUG { 2 } else { 3 } }, 4)", "f((2), 4)")
    // 'if' and 'switch' expressions are not allowed in parentheses.
    assertActiveBranches(
      "let x = #if DEBUG { if a { 1 } else { 2 } } else { 3 }\nlet y = 1",
      "let x = if a { 1 } else { 2 }\nlet y = 1"
    )
    // Compilers that don't have the feature can't parse the '#if' expression, so there is no point in retaining it.
    assertActiveBranches("let x = #if compiler(>=8) { 1 } else { 2 }", "let x = (2)")
  }

  func testDiagnostics() {
    // A condition that can't be evaluated is diagnosed, and syntax errors are allowed in its branch.
    let tree = parse("let x = #if foo(bar) { a } else { b }")
    let regions = tree.configuredRegions(in: configuration)
    XCTAssertEqual(regions.diagnostics.map(\.message), ["invalid conditional compilation expression"])
    XCTAssertEqual(regions.expressionRegions.map(\.state), [.unparsed, .active])
    XCTAssertEqual(
      regions.debugDescription,
      "[[1:9 - 1:28] = unparsed, [1:28 - 1:38] = active)]"
    )
  }

  func testMissingNodeAtEndOfBranch() {
    // A node that is missing at the end of a branch is in that branch, so that its error isn't reported if the branch
    // is unparsed.
    for source in [
      "let x = #if compiler(>=8) { 2 + } else { 0 }",
      "let x = #if compiler(>=8) { f(1, } else { 0 }",
      "let x = #if NO { 1 } else #if compiler(>=8) { 2 + } else { 0 }",
      "let x = #if compiler(>=5) { 1 } else { 2 + }",
    ] {
      let tree = parse(source)
      let regions = tree.configuredRegions(in: configuration)
      let missing = tree.tokens(viewMode: .all).filter { $0.presence == .missing }
      XCTAssertFalse(missing.isEmpty, source)
      XCTAssertEqual(missing.map { regions.isActive($0) }, missing.map { _ in .unparsed }, source)
    }
    // The node after the branch is not.
    let tree = parse("let x = #if compiler(>=8) { 1 } else { 0 } +")
    let regions = tree.configuredRegions(in: configuration)
    let missing = tree.tokens(viewMode: .all).filter { $0.presence == .missing }
    XCTAssertEqual(missing.map { regions.isActive($0) }, [.active])
  }

  func testVisitor() {
    class Visitor: ActiveSyntaxVisitor {
      var names: [String] = []
      override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        names.append(node.baseName.text)
        return .visitChildren
      }
    }
    let tree = parse("f(#if DEBUG { a } else { b }, #if NO { c } else { d })")
    let visitor = Visitor(viewMode: .sourceAccurate, configuration: configuration)
    visitor.walk(tree)
    XCTAssertEqual(visitor.names, ["f", "a", "d"])
    let regionsVisitor = Visitor(
      viewMode: .sourceAccurate,
      configuredRegions: tree.configuredRegions(in: configuration)
    )
    regionsVisitor.walk(tree)
    XCTAssertEqual(regionsVisitor.names, ["f", "a", "d"])
  }
}
