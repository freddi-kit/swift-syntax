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

import SwiftIfConfig
import SwiftParser
import SwiftSyntax
import XCTest
import _SwiftSyntaxTestSupport

/// Code that follows a nested `#if` is still in the outer region.
public class NestedRegionTests: XCTestCase {
  let configuration = StaticBuildConfiguration(
    customConditions: ["DEBUG"],
    languageVersion: VersionTuple(6),
    compilerVersion: VersionTuple(6, 2)
  )

  func testAfterUnparsedRegionInInactiveRegion() {
    assertStates(
      """
      #if NOPE
      1️⃣func a()
      #if compiler(>=8.0)
      2️⃣func b()
      #endif
      3️⃣func c()
      #endif
      4️⃣func d()
      """,
      states: ["1️⃣": .inactive, "2️⃣": .unparsed, "3️⃣": .inactive, "4️⃣": .active]
    )
  }

  func testAfterUnparsedRegionsInElse() {
    assertStates(
      """
      #if DEBUG
      1️⃣func a()
      #else
      2️⃣func b()
      #if compiler(>=8.0)
      3️⃣func c()
      #endif
      4️⃣func d()
      #if compiler(>=8.0)
      5️⃣func e()
      #endif
      6️⃣func f()
      #endif
      7️⃣func g()
      """,
      states: [
        "1️⃣": .active, "2️⃣": .inactive, "3️⃣": .unparsed, "4️⃣": .inactive, "5️⃣": .unparsed, "6️⃣": .inactive,
        "7️⃣": .active,
      ]
    )
  }

  func testAfterInactiveRegionsInActiveRegion() {
    assertStates(
      """
      #if DEBUG
      1️⃣func a()
      #if NOPE
      2️⃣func b()
      #endif
      3️⃣func c()
      #if NOPE
      4️⃣func d()
      #endif
      5️⃣func e()
      #endif
      6️⃣func f()
      """,
      states: ["1️⃣": .active, "2️⃣": .inactive, "3️⃣": .active, "4️⃣": .inactive, "5️⃣": .active, "6️⃣": .active]
    )
  }

  private func assertStates(
    _ markedSource: String,
    states: [String: IfConfigRegionState],
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let (markerLocations, source) = extractMarkers(markedSource)
    var parser = Parser(source)
    let tree = SourceFileSyntax.parse(from: &parser)
    let regions = tree.configuredRegions(in: configuration)
    for (marker, location) in markerLocations.sorted(by: { $0.value < $1.value }) {
      guard let token = tree.token(at: AbsolutePosition(utf8Offset: location)) else {
        XCTFail("Unable to find token at marker \(marker)", file: file, line: line)
        continue
      }
      XCTAssertEqual(regions.isActive(token), states[marker], "at marker \(marker)", file: file, line: line)
    }
  }
}
