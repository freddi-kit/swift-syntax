//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import SwiftDiagnostics
@_spi(ExperimentalLanguageFeatures) import SwiftSyntax

/// Describes all of the #if/#elseif/#else clauses within the given syntax node,
/// indicating their active state. This operation will recurse into all
/// clauses to indicate regions of active / inactive / unparsed code.
///
/// For example, given code like the following:
/// #if DEBUG
///   #if A
///     func f()
///   #elseif B
///     func g()
///   #elseif compiler(>= 12.0)
///   please print the number after 41
///   #endif
/// #else
/// #endif
///
/// If the configuration options `DEBUG` and `B` are provided, but `A` is not,
/// and the compiler version is less than 12.0, the results will be contain:
///   - Active region for the `#if DEBUG`.
///   - Inactive region for the `#if A`.
///   - Active region for the `#elseif B`.
///   - Unparsed region for the `#elseif compiler(>= 12.0)`.
///   - Inactive region for the final `#else`.
public struct ConfiguredRegions {
  let regions: [(ifClause: IfConfigClauseSyntax, state: IfConfigRegionState)]

  /// For each element of `regions`, the index of the innermost region that contains it.
  let regionParentIndices: [Int?]

  // A mapping from each of the #if declarations that have been evaluated to
  // the active clause. Absence from this map means that there is no active
  // clause, either because every clause failed or because the entire #if
  // itself is inactive.
  var activeClauses: [IfConfigDeclSyntax: IfConfigClauseSyntax]

  /// A branch of an `#if` expression.
  struct ExpressionRegion {
    let clause: IfConfigExprClauseSyntax

    /// The range between the braces of the branch, which is subject to the condition.
    let bodyRange: Range<AbsolutePosition>

    let state: IfConfigRegionState

    /// The index of the innermost region in `expressionRegionTree` that contains this one.
    let parentIndex: Int?
  }

  /// The branches of all `#if` expressions, in source order.
  ///
  /// These are separate from `regions` because its elements are `IfConfigClauseSyntax`.
  let expressionRegionTree: [ExpressionRegion]

  /// Like `activeClauses`, but for `#if` expressions.
  let activeExpressionClauses: [IfConfigExprSyntax: IfConfigExprClauseSyntax]

  /// The set of diagnostics produced when evaluating the configured regions.
  public let diagnostics: [Diagnostic]

  /// Determine whether the given syntax node is active within the configured
  /// regions.
  ///
  /// Any given node within the range of configured regions can either be
  /// "active" (it is part of the program), "inactive" (it is not part of the
  /// program), or "unparsed" (it is not part of the program and shouldn't
  /// produce any syntax errors).
  ///
  /// This operation takes time that is logarthmic in the number of regions
  /// in the syntax tree.
  public func isActive(_ node: some SyntaxProtocol) -> IfConfigRegionState {
    let position = node.position

    // Find the innermost region in which this node lands.
    let region = innermostRegionIndex(
      containing: position,
      count: regions.count,
      start: { regions[$0].ifClause.regionStart },
      end: { regions[$0].ifClause.endPosition },
      parent: { regionParentIndices[$0] }
    ).map { regions[$0] }

    // Likewise for the branches of `#if` expressions. The end is included like it is for the clauses of an `#if`
    // directive, because that is where a node that is missing at the end of the branch is.
    let expressionRegion = innermostRegionIndex(
      containing: position,
      count: expressionRegionTree.count,
      start: { expressionRegionTree[$0].bodyRange.lowerBound },
      end: { expressionRegionTree[$0].bodyRange.upperBound },
      parent: { expressionRegionTree[$0].parentIndex }
    ).map { expressionRegionTree[$0] }

    // If the node is in both, the innermost of the two determines the state. If
    // there is no such region, this is active.
    if let expressionRegion,
      region.map({ $0.ifClause.regionStart <= expressionRegion.bodyRange.lowerBound }) ?? true
    {
      return expressionRegion.state
    }
    return region?.state ?? .active
  }

  /// Determine which clause of an `#if` declaration was active within this
  /// set of configured regions.
  ///
  /// A particular `#if` declaration might have no active clause (e.g., this
  /// operation will return a `nil`) if either none of the clauses had
  /// conditions that succeeded, or the `#if` declaration itself is within an
  /// inactive (or unparsed) region and therefore cannot have an active clause.
  public func activeClause(for node: IfConfigDeclSyntax) -> IfConfigClauseSyntax? {
    return activeClauses[node]
  }

  /// The branches of all `#if` expressions, in source order.
  ///
  /// These are not part of the collection of `#if` directive clauses. As there, branches in an
  /// inactive region are only included if they are unparsed.
  @_spi(ExperimentalLanguageFeatures)
  public var expressionRegions:
    some RandomAccessCollection<(clause: IfConfigExprClauseSyntax, state: IfConfigRegionState)>
  {
    return expressionRegionTree.lazy.map { (clause: $0.clause, state: $0.state) }
  }

  /// Determine which branch of an `#if` expression was active within this
  /// set of configured regions.
  ///
  /// This is `nil` if the expression itself is within an inactive (or unparsed) region.
  @_spi(ExperimentalLanguageFeatures)
  public func activeClause(for node: IfConfigExprSyntax) -> IfConfigExprClauseSyntax? {
    return activeExpressionClauses[node]
  }
}

extension ConfiguredRegions: RandomAccessCollection {
  public typealias Element = (ifClause: IfConfigClauseSyntax, state: IfConfigRegionState)
  public var startIndex: Int { regions.startIndex }
  public var endIndex: Int { regions.endIndex }

  public subscript(index: Int) -> Element {
    regions[index]
  }
}

extension ConfiguredRegions: CustomDebugStringConvertible {
  /// Provides source ranges for each of the configured regions.
  public var debugDescription: String {
    // Include the branches of `#if` expressions, in source order.
    let allRegions =
      (regions.map { (clause: Syntax($0.ifClause), state: $0.state) }
      + expressionRegionTree.map { (clause: Syntax($0.clause), state: $0.state) })
      .sorted { $0.clause.position < $1.clause.position }
    guard let firstRegion = allRegions.first else {
      return "[]"
    }

    let root = firstRegion.clause.root
    let converter = SourceLocationConverter(fileName: "", tree: root)
    let regionDescriptions = allRegions.map { (ifClause, state) in
      let startPosition = converter.location(for: ifClause.position)
      let endPosition = converter.location(for: ifClause.endPosition)
      return "[\(startPosition.line):\(startPosition.column) - \(endPosition.line):\(endPosition.column)] = \(state)"
    }

    return "[\(regionDescriptions.joined(separator: ", ")))]"
  }
}

extension ConfiguredRegions {
  /// A `ConfiguredRegions` with no `#if` regions; every node is `.active`.
  public static var empty: ConfiguredRegions {
    ConfiguredRegions(
      regions: [],
      regionParentIndices: [],
      activeClauses: [:],
      expressionRegionTree: [],
      activeExpressionClauses: [:],
      diagnostics: []
    )
  }
}

extension IfConfigClauseSyntax {
  /// The effective start of the region after which code is subject to its
  /// condition.
  fileprivate var regionStart: AbsolutePosition {
    condition?.endPosition ?? elements?._syntaxNode.position ?? poundKeyword.endPosition
  }
}

/// Find the innermost region that contains the given position, among regions that are sorted by their start.
///
/// A region is given by its index: `start` and `end` are its bounds, of which the end is included, and `parent` is
/// the innermost region that contains it.
private func innermostRegionIndex(
  containing position: AbsolutePosition,
  count: Int,
  start: (Int) -> AbsolutePosition,
  end: (Int) -> AbsolutePosition,
  parent: (Int) -> Int?
) -> Int? {
  // Find the last region that starts at or before the position.
  var low = 0
  var high = count
  while low < high {
    let middle = low + (high - low) / 2
    if start(middle) <= position {
      low = middle + 1
    } else {
      high = middle
    }
  }

  // Either this region or one of the regions around it contains the position.
  var index = low == 0 ? nil : low - 1
  while let currentIndex = index {
    if position <= end(currentIndex) {
      return currentIndex
    }
    index = parent(currentIndex)
  }
  return nil
}

extension IfConfigExprClauseSyntax {
  /// The range between the braces, which is subject to the condition.
  fileprivate var bodyRange: Range<AbsolutePosition> {
    return leftBrace.endPosition..<rightBrace.position
  }
}

extension SyntaxProtocol {
  /// Find all of the #if/#elseif/#else clauses within the given syntax node,
  /// indicating their active state. This operation will recurse into all
  /// clauses to indicate regions of active / inactive / unparsed code.
  ///
  /// For example, given code like the following:
  /// #if DEBUG
  ///   #if A
  ///     func f()
  ///   #elseif B
  ///     func g()
  ///   #elseif compiler(>= 12.0)
  ///   please print the number after 41
  ///   #endif
  /// #else
  /// #endif
  ///
  /// If the configuration options `DEBUG` and `B` are provided, but `A` is not,
  /// and the compiler version is less than 12.0, the results will be contain:
  ///   - Active region for the `#if DEBUG`.
  ///   - Inactive region for the `#if A`.
  ///   - Active region for the `#elseif B`.
  ///   - Unparsed region for the `#elseif compiler(>= 12.0)`.
  ///   - Inactive region for the final `#else`.
  public func configuredRegions(
    in configuration: some BuildConfiguration
  ) -> ConfiguredRegions {
    let visitor = ConfiguredRegionVisitor(configuration: configuration)
    visitor.walk(self)
    return ConfiguredRegions(
      regions: visitor.regions,
      regionParentIndices: visitor.regionParentIndices,
      activeClauses: visitor.activeClauses,
      expressionRegionTree: visitor.expressionRegions,
      activeExpressionClauses: visitor.activeExpressionClauses,
      diagnostics: visitor.diagnostics
    )
  }
}

/// Helper class that walks a syntax tree looking for configured regions.
private class ConfiguredRegionVisitor<Configuration: BuildConfiguration>: SyntaxVisitor {
  let configuration: Configuration

  /// The regions we've found so far.
  var regions: [(IfConfigClauseSyntax, IfConfigRegionState)] = []

  /// For each element of `regions`, the index of the innermost region that contains it.
  var regionParentIndices: [Int?] = []

  /// The index in `regions` of the innermost region we are currently in.
  var enclosingRegion: Int? = nil

  /// Whether we are currently within an active region.
  var inActiveRegion = true

  /// Whether we are currently within an #if at all.
  var inAnyIfConfig = false

  // All diagnostics encountered along the way.
  var diagnostics: [Diagnostic] = []

  // A mapping from each of the #if declarations that have been evaluated to
  // the active clause. Absence from this map means that there is no active
  // clause, either because every clause failed or because the entire #if
  // itself is inactive.
  var activeClauses: [IfConfigDeclSyntax: IfConfigClauseSyntax] = [:]

  /// The branches of `#if` expressions we've found so far.
  var expressionRegions: [ConfiguredRegions.ExpressionRegion] = []

  /// The index in `expressionRegions` of the innermost branch we are in.
  var enclosingExpressionRegion: Int? = nil

  /// Like `activeClauses`, but for `#if` expressions.
  var activeExpressionClauses: [IfConfigExprSyntax: IfConfigExprClauseSyntax] = [:]

  init(configuration: Configuration) {
    self.configuration = configuration
    super.init(viewMode: .sourceAccurate)
  }

  /// Determines the state of each clause of a single `#if`.
  private struct ClauseEvaluator {
    var foundActive = false
    var syntaxErrorsAllowed = false
  }

  /// Determine the state of the next clause of an `#if`, given its condition (`nil` for an `else`).
  private func evaluateClause(
    condition: ExprSyntax?,
    evaluator: inout ClauseEvaluator
  ) -> IfConfigRegionState {
    let isActive: Bool
    if let condition {
      if !evaluator.foundActive {
        // Fold operators so we can evaluate this #if condition.
        let (foldedCondition, foldDiagnostics) = IfConfigClauseSyntax.foldOperators(condition)
        diagnostics.append(contentsOf: foldDiagnostics)

        // In an active region, evaluate the condition to determine whether
        // this clause is active. Otherwise, this clause is inactive.
        if inActiveRegion {
          let (thisIsActive, _, evalDiagnostics) = evaluateIfConfig(
            condition: foldedCondition,
            configuration: configuration
          )
          diagnostics.append(contentsOf: evalDiagnostics)

          // Determine if there was an error that prevented us from
          // evaluating the condition. If so, we'll allow syntax errors
          // from here on out.
          let hadError =
            foldDiagnostics.contains { diag in
              diag.diagMessage.severity == .error
            }
            || evalDiagnostics.contains { diag in
              diag.diagMessage.severity == .error
            }

          if hadError {
            isActive = false
            evaluator.syntaxErrorsAllowed = true
          } else {
            isActive = thisIsActive

            // Determine whether syntax errors are allowed.
            evaluator.syntaxErrorsAllowed = foldedCondition.allowsSyntaxErrorsFolded
          }
        } else {
          isActive = false

          // Determine whether syntax errors are allowed, even though we
          // skipped evaluation of the actual condition.
          evaluator.syntaxErrorsAllowed = foldedCondition.allowsSyntaxErrorsFolded
        }
      } else {
        // We already found an active condition, so this is inactive.
        isActive = false
      }
    } else {
      // This is an #else. It's active if we haven't found an active clause
      // yet and are in an active region.
      isActive = !evaluator.foundActive && inActiveRegion
    }

    // Note when we found an active clause.
    if isActive {
      evaluator.foundActive = true
    }

    // Determine the current state.
    switch (isActive, evaluator.syntaxErrorsAllowed) {
    case (true, _): return .active
    case (false, false): return .inactive
    case (false, true): return .unparsed
    }
  }

  /// Whether a clause with the given state changes the state of its surroundings, so that it has to be recorded.
  private func isStateChange(
    _ state: IfConfigRegionState,
    from outerState: IfConfigRegionState,
    inAnyIfConfig: Bool
  ) -> Bool {
    return !inAnyIfConfig || state != .inactive || state != outerState
  }

  /// Walk the contents of a clause with the given state.
  private func walkClauseBody(_ body: some SyntaxProtocol, state: IfConfigRegionState) {
    let priorInActiveRegion = inActiveRegion
    inActiveRegion = state == .active
    defer {
      inActiveRegion = priorInActiveRegion
    }
    walk(body)
  }

  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    // We are in an #if.
    let priorInAnyIfConfig = inAnyIfConfig
    let priorEnclosingRegion = enclosingRegion
    inAnyIfConfig = true
    defer {
      inAnyIfConfig = priorInAnyIfConfig
      enclosingRegion = priorEnclosingRegion
    }

    // Walk through the clauses to find the active one.
    var evaluator = ClauseEvaluator()
    let outerState: IfConfigRegionState = inActiveRegion ? .active : .inactive
    for clause in node.clauses {
      let currentState = evaluateClause(condition: clause.condition, evaluator: &evaluator)

      // If this is the active clause, record it as such.
      if currentState == .active {
        activeClauses[node] = clause
      }

      // If there is a state change, record it.
      enclosingRegion = priorEnclosingRegion
      if isStateChange(currentState, from: outerState, inAnyIfConfig: priorInAnyIfConfig) {
        regions.append((clause, currentState))
        regionParentIndices.append(priorEnclosingRegion)
        enclosingRegion = regions.count - 1
      }

      // If this is a parsed region, recurse into it.
      if currentState != .unparsed, let elements = clause.elements {
        walkClauseBody(elements, state: currentState)
      }
    }

    return .skipChildren
  }

  override func visit(_ node: IfConfigExprSyntax) -> SyntaxVisitorContinueKind {
    let priorInAnyIfConfig = inAnyIfConfig
    let priorEnclosingRegion = enclosingExpressionRegion
    inAnyIfConfig = true
    defer {
      inAnyIfConfig = priorInAnyIfConfig
      enclosingExpressionRegion = priorEnclosingRegion
    }

    var evaluator = ClauseEvaluator()
    let outerState: IfConfigRegionState = inActiveRegion ? .active : .inactive
    for clause in node.clauses {
      let currentState = evaluateClause(condition: clause.condition, evaluator: &evaluator)

      if currentState == .active {
        activeExpressionClauses[node] = clause
      }

      // If there is a state change, record it.
      enclosingExpressionRegion = priorEnclosingRegion
      if isStateChange(currentState, from: outerState, inAnyIfConfig: priorInAnyIfConfig) {
        expressionRegions.append(
          .init(clause: clause, bodyRange: clause.bodyRange, state: currentState, parentIndex: priorEnclosingRegion)
        )
        enclosingExpressionRegion = expressionRegions.count - 1
      }

      // If this is a parsed region, recurse into it.
      if currentState != .unparsed {
        walkClauseBody(clause.expression, state: currentState)
      }
    }

    return .skipChildren
  }
}
