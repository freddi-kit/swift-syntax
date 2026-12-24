//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(RawSyntax) @_spi(ExperimentalLanguageFeatures) internal import SwiftSyntax

extension Parser {
  mutating func atEndOfIfConfigClauseBody() -> Bool {
    return self.at(.poundElseif, .poundElse, .poundEndif) || self.atElifTypo()
  }

  private enum IfConfigContinuationClauseStartKeyword: TokenSpecSet {
    case poundElseif
    case poundElse
    case pound

    var spec: TokenSpec {
      switch self {
      case .poundElseif: return .poundElseif
      case .poundElse: return .poundElse
      case .pound: return TokenSpec(.pound, recoveryPrecedence: .openingPoundIf)
      }
    }

    init?(lexeme: Lexer.Lexeme, languageFeatures: Parser.LanguageFeatures) {
      switch lexeme.rawTokenKind {
      case .poundElseif: self = .poundElseif
      case .poundElse: self = .poundElse
      case .pound: self = .pound
      default: return nil
      }
    }
  }

  /// Parse a conditional compilation block.
  ///
  /// - Parameters:
  ///   - parseBody: Parse a body of single conditional compilation clause.
  mutating func parsePoundIfDirective(
    _ parseBody: (_ parser: inout Parser) -> RawIfConfigClauseSyntax.Elements?
  ) -> RawIfConfigDeclSyntax {
    if let remainingTokens = remainingTokensIfMaximumNestingLevelReached() {
      return RawIfConfigDeclSyntax(
        remainingTokens,
        clauses: RawIfConfigClauseListSyntax(elements: .init(), arena: self.arena),
        poundEndif: missingToken(.poundEndif),
        arena: self.arena
      )
    }

    var clauses = RawSyntaxNodeListBuilder<RawIfConfigClauseSyntax>()

    // Parse #if
    let (unexpectedBeforePoundIf, poundIf) = self.expect(.poundIf)
    let condition = self.parseSequenceExpression(flavor: .poundIfDirective)
    let unexpectedBetweenConditionAndElements = self.consumeRemainingTokenOnLine()

    clauses.append(
      RawIfConfigClauseSyntax(
        unexpectedBeforePoundIf,
        poundKeyword: poundIf,
        condition: condition,
        unexpectedBetweenConditionAndElements,
        elements: parseBody(&self),
        arena: self.arena
      ),
      allocator: self.nodeListAllocator
    )

    // Proceed to parse #if continuation clauses (#elseif, #else, check #elif typo, #endif)
    var loopProgress = LoopProgressCondition()
    LOOP: while let (match, handle) = self.canRecoverTo(anyIn: IfConfigContinuationClauseStartKeyword.self),
      self.hasProgressed(&loopProgress)
    {
      var unexpectedBeforePound: RawUnexpectedNodesSyntax?
      var pound: RawTokenSyntax
      let condition: RawExprSyntax?
      let unexpectedBetweenConditionAndElements: RawUnexpectedNodesSyntax?

      switch match {
      case .poundElseif:
        (unexpectedBeforePound, pound) = self.eat(handle)
        condition = self.parseSequenceExpression(flavor: .poundIfDirective)
        unexpectedBetweenConditionAndElements = self.consumeRemainingTokenOnLine()
      case .poundElse:
        (unexpectedBeforePound, pound) = self.eat(handle)
        if let ifToken = self.consume(if: .init(.if, allowAtStartOfLine: false)) {
          unexpectedBeforePound = RawUnexpectedNodesSyntax(
            combining: unexpectedBeforePound,
            pound,
            ifToken,
            arena: self.arena
          )
          pound = self.missingToken(.poundElseif)
          condition = self.parseSequenceExpression(flavor: .poundIfDirective)
        } else {
          condition = nil
        }
        unexpectedBetweenConditionAndElements = self.consumeRemainingTokenOnLine()
      case .pound:
        if self.atElifTypo() {
          (unexpectedBeforePound, pound) = self.eat(handle)
          guard let elif = self.consume(if: TokenSpec(.identifier, allowAtStartOfLine: false)) else {
            preconditionFailure("The current token should be an identifier, guaranteed by the `atElifTypo` check.")
          }
          unexpectedBeforePound = RawUnexpectedNodesSyntax(
            combining: unexpectedBeforePound,
            pound,
            elif,
            arena: self.arena
          )
          pound = self.missingToken(.poundElseif)
          condition = self.parseSequenceExpression(flavor: .poundIfDirective)
          unexpectedBetweenConditionAndElements = self.consumeRemainingTokenOnLine()
        } else {
          break LOOP
        }
      }

      clauses.append(
        RawIfConfigClauseSyntax(
          unexpectedBeforePound,
          poundKeyword: pound,
          condition: condition,
          unexpectedBetweenConditionAndElements,
          elements: parseBody(&self),
          arena: self.arena
        ),
        allocator: self.nodeListAllocator
      )
    }

    let (unexpectedBeforePoundEndIf, poundEndIf) = self.expect(.poundEndif)
    let unexpectedAfterPoundEndif = self.consumeRemainingTokenOnLine()
    return RawIfConfigDeclSyntax(
      clauses: RawIfConfigClauseListSyntax(elements: clauses.build(), arena: self.arena),
      unexpectedBeforePoundEndIf,
      poundEndif: poundEndIf,
      unexpectedAfterPoundEndif,
      arena: self.arena
    )
  }

  private mutating func atElifTypo() -> Bool {
    guard self.at(TokenSpec(.pound)), self.currentToken.trailingTriviaText.isEmpty else {
      return false
    }
    var lookahead = self.lookahead()
    lookahead.consumeAnyToken()  // consume `#`
    guard lookahead.at(TokenSpec(.identifier, allowAtStartOfLine: false)),
      lookahead.currentToken.tokenText == "elif",
      lookahead.currentToken.leadingTriviaText.isEmpty
    else {
      return false  // `#` and `elif` must not be separated by trivia
    }
    lookahead.consumeAnyToken()  // consume `elif`
    // We are only at a `elif` typo if it’s followed by an identifier for the condition.
    // `#elif` or `#elif(…)` could be macro invocations.
    return lookahead.at(TokenSpec(.identifier, allowAtStartOfLine: false))
  }
}

extension TokenConsumer {
  /// Whether the parser is at the start of an `#if` expression, i.e. an `#if` that has a `{` on the same line as its
  /// condition.
  ///
  /// This does not check whether the parser is at a position where an expression is allowed.
  mutating func atStartOfIfConfigExpression() -> Bool {
    guard self.languageFeatures.contains(.ifConfigExpressions), self.at(.poundIf) else {
      return false
    }
    var lookahead = self.lookahead()
    lookahead.eat(.poundIf)
    return lookahead.skipToIfConfigExpressionBranch()
  }
}

extension Parser.Lookahead {
  /// Skip the rest of the current line up to the `{` that starts a branch of an `#if` expression.
  ///
  /// - Returns: `true` if the lookahead is at that `{`.
  fileprivate mutating func skipToIfConfigExpressionBranch() -> Bool {
    var loopProgress = LoopProgressCondition()
    while !self.atStartOfLine, self.hasProgressed(&loopProgress) {
      switch self.currentToken.rawTokenKind {
      case .leftBrace:
        return true
      case .endOfFile, .rightBrace, .rightParen, .rightSquare, .comma, .colon, .semicolon, .equal, .poundIf, .poundElse,
        .poundElseif, .poundEndif:
        return false
      default:
        self.skipSingle()
      }
    }
    return false
  }
}

extension Parser {
  /// Parse an `#if` expression, e.g. `#if DEBUG { 1 } else { 2 }`.
  ///
  /// The caller must have checked `atStartOfIfConfigExpression`.
  mutating func parseIfConfigExpression() -> RawIfConfigExprSyntax {
    precondition(self.languageFeatures.contains(.ifConfigExpressions))
    precondition(self.at(.poundIf))

    var clauses = RawSyntaxNodeListBuilder<RawIfConfigExprClauseSyntax>()
    var hasFinalElse = false

    var loopProgress = LoopProgressCondition()
    while !hasFinalElse, self.hasProgressed(&loopProgress) {
      let unexpectedBeforeElse: RawUnexpectedNodesSyntax?
      let elseKeyword: RawTokenSyntax?
      let poundIf: RawTokenSyntax?
      if clauses.isEmpty {
        unexpectedBeforeElse = nil
        elseKeyword = nil
        poundIf = self.consume(if: .poundIf)
      } else if let `else` = self.consume(if: .keyword(.else)) {
        unexpectedBeforeElse = nil
        elseKeyword = `else`
        poundIf = self.consume(if: .poundIf)
      } else if let directive = self.consumeMisspelledIfConfigExpressionElse() {
        // `#else {` or `#elseif B {`
        unexpectedBeforeElse = RawUnexpectedNodesSyntax([directive], arena: self.arena)
        elseKeyword = self.missingToken(.else)
        poundIf = directive.tokenKind == .poundElseif ? self.missingToken(.poundIf) : nil
      } else {
        break
      }
      hasFinalElse = poundIf == nil
      clauses.append(
        self.parseIfConfigExpressionClause(unexpectedBeforeElse, elseKeyword: elseKeyword, poundIf: poundIf),
        allocator: self.nodeListAllocator
      )
    }

    if !hasFinalElse {
      clauses.append(
        RawIfConfigExprClauseSyntax(
          elseKeyword: self.missingToken(.else),
          poundIf: nil,
          condition: nil,
          leftBrace: self.missingToken(.leftBrace),
          expression: RawExprSyntax(RawMissingExprSyntax(arena: self.arena)),
          rightBrace: self.missingToken(.rightBrace),
          arena: self.arena
        ),
        allocator: self.nodeListAllocator
      )
    }

    // A `#endif` at the start of a line belongs to an enclosing directive.
    let unexpectedEndif = self.consume(if: TokenSpec(.poundEndif, allowAtStartOfLine: false))
    return RawIfConfigExprSyntax(
      clauses: RawIfConfigExprClauseListSyntax(elements: clauses.build(), arena: self.arena),
      RawUnexpectedNodesSyntax([unexpectedEndif], arena: self.arena),
      arena: self.arena
    )
  }

  /// Consume a `#else` or `#elseif` that was used in place of `else` or `else #if` in an `#if` expression.
  ///
  /// If it is at the start of a line and has no `{`, it belongs to an enclosing `#if` directive instead.
  private mutating func consumeMisspelledIfConfigExpressionElse() -> RawTokenSyntax? {
    guard self.at(.poundElse, .poundElseif) else {
      return nil
    }
    if self.atStartOfLine {
      var lookahead = self.lookahead()
      lookahead.consumeAnyToken()
      guard lookahead.skipToIfConfigExpressionBranch() else {
        return nil
      }
    }
    return self.consumeAnyToken()
  }

  private mutating func parseIfConfigExpressionClause(
    _ unexpectedBeforeElse: RawUnexpectedNodesSyntax?,
    elseKeyword: RawTokenSyntax?,
    poundIf: RawTokenSyntax?
  ) -> RawIfConfigExprClauseSyntax {
    let condition: RawExprSyntax?
    if poundIf == nil {
      condition = nil
    } else if self.at(.leftBrace) {
      // Don't parse the branch as a closure.
      condition = RawExprSyntax(RawMissingExprSyntax(arena: self.arena))
    } else {
      condition = self.parseSequenceExpression(flavor: .poundIfExpression)
    }

    let (unexpectedBeforeLeftBrace, leftBrace) = self.expect(.leftBrace)
    let expression: RawExprSyntax
    if leftBrace.isMissing || self.at(.rightBrace) {
      expression = RawExprSyntax(RawMissingExprSyntax(arena: self.arena))
    } else {
      expression = self.parseExpression(flavor: .basic, pattern: .none)
    }

    // The branch is a single expression. Everything else up to the matching brace is unexpected.
    let unexpectedBeforeRightBrace: RawUnexpectedNodesSyntax?
    let rightBrace: RawTokenSyntax
    if leftBrace.isMissing {
      unexpectedBeforeRightBrace = nil
      rightBrace = self.missingToken(.rightBrace)
    } else {
      // Skip to the matching brace like the C++ parser does. The recovery of `expect` doesn't skip over a nested `#if`,
      // which would leave the rest of the branch behind.
      var skippedTokens: [RawTokenSyntax] = []
      if !self.at(.rightBrace) {
        let tokensToSkip = self.withLookahead { lookahead in
          lookahead.skipUntil(.rightBrace, .rightBrace)
          return lookahead.tokensConsumed
        }
        for _ in 0..<tokensToSkip {
          skippedTokens.append(self.consumeAnyToken())
        }
      }
      let (unexpected, brace) = self.expect(.rightBrace)
      unexpectedBeforeRightBrace = RawUnexpectedNodesSyntax(combining: skippedTokens, unexpected, arena: self.arena)
      rightBrace = brace
    }

    return RawIfConfigExprClauseSyntax(
      unexpectedBeforeElse,
      elseKeyword: elseKeyword,
      poundIf: poundIf,
      condition: condition,
      unexpectedBeforeLeftBrace,
      leftBrace: leftBrace,
      expression: expression,
      unexpectedBeforeRightBrace,
      rightBrace: rightBrace,
      arena: self.arena
    )
  }
}

extension Parser {
  /// Parse a line control directive.
  mutating func parsePoundSourceLocationDirective() -> RawPoundSourceLocationSyntax {
    let line = self.consumeAnyToken()
    let (unexpectedBeforeLParen, lparen) = self.expect(TokenSpec(.leftParen, allowAtStartOfLine: false))
    let arguments: RawPoundSourceLocationArgumentsSyntax?
    if !self.at(.rightParen) {
      let (unexpectedBeforeFile, file) = self.expect(.keyword(.file))
      let (unexpectedBeforeFileColon, fileColon) = self.expect(.colon)
      let fileName = self.parseSimpleString()
      let (unexpectedBeforeComma, comma) = self.expect(.comma)

      let (unexpectedBeforeLine, line) = self.expect(.keyword(.line))
      let (unexpectedBeforeLineColon, lineColon) = self.expect(.colon)
      let lineNumber = self.expectWithoutRecovery(.integerLiteral)

      arguments = RawPoundSourceLocationArgumentsSyntax(
        unexpectedBeforeFile,
        fileLabel: file,
        unexpectedBeforeFileColon,
        fileColon: fileColon,
        fileName: fileName,
        unexpectedBeforeComma,
        comma: comma,
        unexpectedBeforeLine,
        lineLabel: line,
        unexpectedBeforeLineColon,
        lineColon: lineColon,
        lineNumber: lineNumber,
        arena: self.arena
      )
    } else {
      arguments = nil
    }
    let (unexpectedBeforeRParen, rparen) = self.expect(.rightParen)
    let unexpectedAfterRightParen = self.consumeRemainingTokenOnLine()

    return RawPoundSourceLocationSyntax(
      poundSourceLocation: line,
      unexpectedBeforeLParen,
      leftParen: lparen,
      arguments: arguments,
      unexpectedBeforeRParen,
      rightParen: rparen,
      unexpectedAfterRightParen,
      arena: self.arena
    )
  }
}
