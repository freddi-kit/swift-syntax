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

/// Lookahead skips over an `#if` directive up to its `#endif`.
final class DirectiveLookaheadTests: ParserTestCase {
  func testTrailingClosureWithDirectiveInCondition() {
    // The closure is a trailing closure because it is followed by a '{'.
    for clauses in [
      "",
      """
      #else
        return x > 2

      """,
      """
      #elseif B
        return x > 2
      #else
        return x > 3

      """,
    ] {
      assertParse(
        """
        for _ in numbers.filter { x in
          #if A
          return x > 1
          \(clauses)#endif
        } {
        }
        """
      )
    }
  }
}
