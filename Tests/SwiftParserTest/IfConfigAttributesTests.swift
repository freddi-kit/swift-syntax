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

/// An `#if` that contains only attributes belongs to the declaration that follows its `#endif`.
/// If no declaration follows, it is a directive of code block items.
final class IfConfigAttributesTests: ParserTestCase {
  func testFollowedByDeclaration() {
    assertParse(
      """
      #if A
      @MainActor
      #endif
      func g() {}
      """,
      substructure: FunctionDeclSyntax(
        attributes: [
          .ifConfigDecl(
            IfConfigDeclSyntax(clauses: [
              IfConfigClauseSyntax(
                poundKeyword: .poundIfToken(),
                condition: DeclReferenceExprSyntax(baseName: .identifier("A")),
                elements: .attributes([
                  .attribute(AttributeSyntax(attributeName: IdentifierTypeSyntax(name: .identifier("MainActor"))))
                ])
              )
            ])
          )
        ],
        name: .identifier("g"),
        signature: FunctionSignatureSyntax(parameterClause: FunctionParameterClauseSyntax(parameters: [])),
        body: CodeBlockSyntax(statements: [])
      )
    )
  }

  func testFollowedByStatement() {
    // The attribute is inside the clause, so its missing declaration is too.
    for (start, end) in [("func f() {", "}"), ("let c = {", "}"), ("", "")] {
      assertParse(
        """
        \(start)
          #if compiler(>=99)
          @available(macOS 99, *)1️⃣
          #endif
          return 1
        \(end)
        """,
        diagnostics: [
          DiagnosticSpec(message: "expected declaration after attribute", fixIts: ["insert declaration"])
        ],
        fixedSource: """
          \(start)
            #if compiler(>=99)
            @available(macOS 99, *) <#declaration#>
            #endif
            return 1
          \(end)
          """
      )
    }
  }

  func testFollowedByEndOfBlock() {
    assertParse(
      """
      func f() {
        #if compiler(>=99)
        @available(macOS 99, *)1️⃣
        #endif
      }
      """,
      diagnostics: [
        DiagnosticSpec(message: "expected declaration after attribute", fixIts: ["insert declaration"])
      ],
      fixedSource: """
        func f() {
          #if compiler(>=99)
          @available(macOS 99, *) <#declaration#>
          #endif
        }
        """
    )
  }

  func testNestedInsideDirective() {
    assertParse(
      """
      func f() {
        #if compiler(>=99)
        #if A
        @available(macOS 99, *)1️⃣
        #endif
        #endif
        return 1
      }
      """,
      diagnostics: [
        DiagnosticSpec(message: "expected declaration after attribute", fixIts: ["insert declaration"])
      ],
      fixedSource: """
        func f() {
          #if compiler(>=99)
          #if A
          @available(macOS 99, *) <#declaration#>
          #endif
          #endif
          return 1
        }
        """
    )
  }
}
