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

@_spi(RawSyntax) @_spi(ExperimentalLanguageFeatures) import SwiftParser
@_spi(RawSyntax) @_spi(ExperimentalLanguageFeatures) import SwiftSyntax
import SwiftSyntaxBuilder
import XCTest

final class IfConfigExpressionTests: ParserTestCase {
  override var languageFeatures: Parser.LanguageFeatures {
    [.ifConfigExpressions]
  }

  private func clause(
    elseKeyword: TokenSyntax? = nil,
    condition: String?,
    value: String
  ) -> IfConfigExprClauseSyntax {
    IfConfigExprClauseSyntax(
      elseKeyword: elseKeyword,
      poundIf: condition == nil ? nil : .poundIfToken(),
      condition: condition.map { ExprSyntax(DeclReferenceExprSyntax(baseName: .identifier($0))) },
      expression: ExprSyntax(IntegerLiteralExprSyntax(literal: .integerLiteral(value)))
    )
  }

  func testBasic() {
    assertParse(
      "let x = #if A { 1 } else { 2 }",
      substructure: IfConfigExprSyntax(
        clauses: [
          clause(condition: "A", value: "1"),
          clause(elseKeyword: .keyword(.else), condition: nil, value: "2"),
        ]
      )
    )
  }

  func testElseIf() {
    assertParse(
      "let x = #if A { 1 } else #if B { 2 } else { 3 }",
      substructure: IfConfigExprSyntax(
        clauses: [
          clause(condition: "A", value: "1"),
          clause(elseKeyword: .keyword(.else), condition: "B", value: "2"),
          clause(elseKeyword: .keyword(.else), condition: nil, value: "3"),
        ]
      )
    )
  }

  func testPositions() {
    assertParse("let x: [Int] = [#if A { 1 } else { 2 }, 3]")
    assertParse("let x = 1 + #if A { 1 + 2 } else { 4 } * 2")
    assertParse("f(#if A { 1 } else { 2 }, y: #if A { 1 } else { 2 })")
    assertParse(#"let x = "\(#if A { 1 } else { 2 })""#)
    assertParse("let x = #if A { #if B { 1 } else { 2 } } else { 3 }")
    assertParse("let x = #if A { if y { 1 } else { 2 } } else { 3 }")
    assertParse("let x = try await #if A { f() } else { g() }")
    assertParse("try #if A { f() } else { g() }")
    assertParse("if (#if A { true } else { check() }) { }")
    assertParse("while (#if A { true } else { check() }), check() { }")
    assertParse("guard check(#if A { true } else { check() }) else { return }")
    assertParse("func f(x: Int = #if A { 1 } else { 2 }) {}")
    assertParse("func f() -> Int { return #if A { 1 } else { 2 } }")
    assertParse("func f() throws -> Int { return try #if A { 1 } else { 2 } }")
    assertParse("let x = #if os(macOS) || (A && !B) { 1 } else { 2 }")
    assertParse(
      """
      let x =
        #if A {
          1
        } else {
          2
        }
      """
    )
  }

  func testInsideDirective() {
    assertParse(
      """
      #if A
      let x = #if B { 1 } else { 2 }
      #else
      func f() { return #if B { 1 } else { 2 } }
      #endif
      """
    )
  }

  func testStatementStartIsDirective() {
    assertParse(
      """
      #if A
      f()
      1️⃣#else
      g()
      #endif
      """,
      substructure: IfConfigClauseSyntax(
        poundKeyword: .poundElseToken(),
        elements: .statements([CodeBlockItemSyntax("g()")])
      ),
      substructureAfterMarker: "1️⃣"
    )
    assertParse(
      """
      func f() {
        return
        #if A
        g()
        #endif
      }
      """
    )
  }

  func testMissingElse() {
    assertParse(
      "let x = #if A { 1 }1️⃣",
      diagnostics: [
        DiagnosticSpec(
          message: "'#if' expression must have an 'else' branch",
          fixIts: ["insert branch of '#if' expression"]
        )
      ],
      fixedSource: "let x = #if A { 1 } else { <#expression#>\n}"
    )
  }

  func testDirectiveSpelling() {
    assertParse(
      "let x = #if A { 1 } 1️⃣#else { 2 }",
      diagnostics: [
        DiagnosticSpec(
          message: "use 'else' instead of '#else' in '#if' expression",
          fixIts: ["replace '#else' with 'else'"]
        )
      ],
      fixedSource: "let x = #if A { 1 } else { 2 }"
    )
    assertParse(
      "let x = #if A { 1 } 1️⃣#elseif B { 2 } else { 3 }",
      diagnostics: [
        DiagnosticSpec(
          message: "use 'else #if' instead of '#elseif' in '#if' expression",
          fixIts: ["replace '#elseif' with 'else' and '#if'"]
        )
      ],
      fixedSource: "let x = #if A { 1 } else #if B { 2 } else { 3 }"
    )
    assertParse(
      "let x = #if A { 1 } else { 2 } 1️⃣#endif",
      diagnostics: [
        DiagnosticSpec(message: "unexpected code '#endif' in '#if' expression")
      ]
    )
  }

  func testParenthesesInConditions() {
    let message =
      "'#if' expression in this context is confusable with the body of the statement; enclose it in parentheses"
    for (source, fixedSource) in [
      ("if 1️⃣#if A { true } else { b } { }", "if (#if A { true } else { b }) { }"),
      ("if a, 1️⃣#if A { true } else { b } { }", "if a, (#if A { true } else { b }) { }"),
      ("if let x = 1️⃣#if A { y } else { z } { }", "if let x = (#if A { y } else { z }) { }"),
      ("while 1️⃣#if A { true } else { b } { }", "while (#if A { true } else { b }) { }"),
      ("guard 1️⃣#if A { true } else { b } else { return }", "guard (#if A { true } else { b }) else { return }"),
      ("switch 1️⃣#if A { 1 } else { 2 } { default: break }", "switch (#if A { 1 } else { 2 }) { default: break }"),
      ("for x in 1️⃣#if A { a } else { b } { }", "for x in (#if A { a } else { b }) { }"),
      ("for x in xs where 1️⃣#if A { a } else { b } { }", "for x in xs where (#if A { a } else { b }) { }"),
    ] {
      assertParse(
        source,
        diagnostics: [DiagnosticSpec(message: message, fixIts: ["insert '(' and ')'"])],
        fixedSource: fixedSource
      )
    }
  }

  func testPatterns() {
    assertParse("switch x { case (#if A { 1 } else { 2 }): break }")
    assertParse("if case (#if A { 1 } else { 2 }) = x { }")
    assertParse(
      "if case 1️⃣#if A { 1 } else { 2 } = x { }",
      diagnostics: [
        DiagnosticSpec(
          message:
            "'#if' expression in this context is confusable with the body of the statement; enclose it in parentheses",
          fixIts: ["insert '(' and ')'"]
        )
      ],
      fixedSource: "if case (#if A { 1 } else { 2 }) = x { }"
    )
  }

  /// No statement body follows the pattern of a `case` in a `switch`, so parentheses aren't needed.
  func testSwitchCasePatterns() {
    assertParse("switch x { case #if A { 1 } else { 2 }: break }")
    assertParse("switch x { case 1 + #if A { 1 } else { 2 }, #if A { 5 } else { 6 }: break }")
    assertParse("switch x { case let #if A { 1 } else { 2 }: break }")
    assertParse("switch x { case 1 where #if A { true } else { false }: break }")
  }

  /// At the start of a statement, `#if` is always a directive.
  func testStatementStartOnSingleLine() {
    assertParse(
      "#if A { 1 } 1️⃣else { 2 }2️⃣",
      diagnostics: [
        DiagnosticSpec(
          locationMarker: "1️⃣",
          message: "extra tokens following conditional compilation directive"
        ),
        DiagnosticSpec(
          locationMarker: "2️⃣",
          message: "expected '#endif' in conditional compilation block",
          fixIts: ["insert '#endif'"]
        ),
      ],
      fixedSource: """
        #if A { 1 } else { 2 }
        #endif
        """
    )
    assertParse(
      "let x = 3️⃣{ #if A { 1 } 1️⃣else { 2 } }2️⃣",
      diagnostics: [
        DiagnosticSpec(
          locationMarker: "1️⃣",
          message: "extra tokens following conditional compilation directive"
        ),
        DiagnosticSpec(
          locationMarker: "2️⃣",
          message: "expected '#endif' in conditional compilation block",
          fixIts: ["insert '#endif'"]
        ),
        DiagnosticSpec(
          locationMarker: "2️⃣",
          message: "expected '}' to end closure",
          notes: [NoteSpec(locationMarker: "3️⃣", message: "to match this opening '{'")],
          fixIts: ["insert '}'"]
        ),
      ],
      fixedSource: """
        let x = { #if A { 1 } else { 2 } }
        #endif
        }
        """
    )
    assertParse("let x = { return #if A { 1 } else { 2 } }")
    assertParse("let x = { y in (#if A { y } else { 2 }) }")
  }

  /// The `{` after the condition is never a trailing closure.
  func testNoTrailingClosureInCondition() {
    assertParse(
      "let x = #if canImport(A) { $0 } else { f { $0 } }",
      substructure: FunctionCallExprSyntax(
        calledExpression: DeclReferenceExprSyntax(baseName: .identifier("canImport")),
        leftParen: .leftParenToken(),
        arguments: [LabeledExprSyntax(expression: DeclReferenceExprSyntax(baseName: .identifier("A")))],
        rightParen: .rightParenToken()
      )
    )
  }

  func testDisabled() {
    assertParse(
      "let x = 1️⃣#if A { 1 } 2️⃣else { 2 }3️⃣",
      diagnostics: [
        DiagnosticSpec(
          locationMarker: "1️⃣",
          message: "expected expression in variable",
          fixIts: ["insert expression"]
        ),
        DiagnosticSpec(
          locationMarker: "2️⃣",
          message: "extra tokens following conditional compilation directive"
        ),
        DiagnosticSpec(
          locationMarker: "3️⃣",
          message: "expected '#endif' in conditional compilation block",
          fixIts: ["insert '#endif'"]
        ),
      ],
      fixedSource: """
        let x = <#expression#>#if A { 1 } else { 2 }
        #endif
        """,
      languageFeatures: []
    )
    assertParse(
      """
      let x = y
      #if A
        .z
      #endif
      """,
      languageFeatures: []
    )
  }

  func testBranches() {
    assertParse(
      "let x = #if A { 1️⃣} else { 2 }",
      diagnostics: [
        DiagnosticSpec(
          message: "expected expression in branch of '#if' expression",
          fixIts: ["insert expression"]
        )
      ],
      fixedSource: "let x = #if A { <#expression#> } else { 2 }"
    )
    assertParse(
      "let x = #if A { 11️⃣; 2 } else { 2 }",
      diagnostics: [
        DiagnosticSpec(message: "unexpected code '; 2' in branch of '#if' expression")
      ]
    )
  }

  /// The rest of a branch is skipped up to its `}`, whatever it is.
  func testRestOfBranchIsSkipped() {
    assertParse(
      "let x = #if A { new 1️⃣#if B { 1 } else { 2 } } else { 0 }",
      diagnostics: [
        DiagnosticSpec(message: "unexpected code '#if B { 1 } else { 2 }' in branch of '#if' expression")
      ]
    )
    assertParse(
      """
      let x = #if A { new
      1️⃣#if B
      b
      #else
      c
      #endif
      } else { 0 }
      """,
      diagnostics: [
        DiagnosticSpec(message: "unexpected code in branch of '#if' expression")
      ]
    )
    assertParse(
      "let x = #if A { 1 1️⃣return 2 } else { 0 }",
      diagnostics: [
        DiagnosticSpec(message: "unexpected code 'return 2' in branch of '#if' expression")
      ]
    )
    assertParse(
      "let x = #if A { 1 1️⃣func f() { } } else { 0 }",
      diagnostics: [
        DiagnosticSpec(message: "unexpected code 'func f() { }' in branch of '#if' expression")
      ]
    )
  }

  /// The missing `else` branch is the only error.
  func testMissingElseInCondition() {
    assertParse(
      "if #if A { true } 1️⃣{ }",
      diagnostics: [
        DiagnosticSpec(
          message: "'#if' expression must have an 'else' branch",
          fixIts: ["insert branch of '#if' expression"]
        )
      ],
      fixedSource: "if #if A { true } else { <#expression#>\n} { }"
    )
  }

  /// The `#else` and `#endif` belong to the enclosing directive.
  func testMissingElseInsideDirective() {
    assertParse(
      """
      #if A
      let x = #if B { 1 }1️⃣
      #else
      let x = 2
      #endif
      """,
      diagnostics: [
        DiagnosticSpec(
          message: "'#if' expression must have an 'else' branch",
          fixIts: ["insert branch of '#if' expression"]
        )
      ],
      fixedSource: """
        #if A
        let x = #if B { 1 } else { <#expression#>
        }
        #else
        let x = 2
        #endif
        """
    )
  }
}
