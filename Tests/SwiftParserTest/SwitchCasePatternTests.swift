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

@_spi(RawSyntax) import SwiftParser
@_spi(RawSyntax) import SwiftSyntax
import XCTest

/// The pattern of a `case` in a `switch` is followed by a `:`, not by the body of a statement.
final class SwitchCasePatternTests: ParserTestCase {
  func testTrailingClosureOverMultipleLines() {
    assertParse(
      """
      switch x {
      case f {
        1
      }: break
      case let g {
        1
      }: break
      case h { 1 }
        : break
      }
      """
    )
  }
}
