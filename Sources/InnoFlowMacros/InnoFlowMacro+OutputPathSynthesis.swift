// MARK: - InnoFlowMacro+OutputPathSynthesis.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

extension InnoFlowMacro {
  private indirect enum OutputBooleanExpression {
    /// One opaque condition: a flag or a predicate call such as `os(macOS)`.
    ///
    /// `key` identifies the condition for every comparison: its tokens with
    /// logical identifier names and without trivia, so spacing, comments and
    /// optional backticks never make one condition look like two. `source`
    /// is what a generated condition prints: the same tokens on one line,
    /// without comments.
    struct Atom {
      let key: String
      let source: String
    }

    private struct Literal: Hashable {
      let atom: String
      let isPositive: Bool
    }

    case alwaysFalse
    case alwaysTrue
    case atom(Atom)
    case not(Self)
    case and([Self])
    case or([Self])

    /// Builds the expression from the condition's syntax tree. Comments and
    /// other trivia are never part of an atom, so they can neither change the
    /// analysis nor reach a generated condition.
    init(_ condition: ExprSyntax) {
      if let tuple = condition.as(TupleExprSyntax.self),
        tuple.elements.count == 1,
        let element = tuple.elements.first,
        element.label == nil
      {
        self.init(element.expression)
      } else if let literal = condition.as(BooleanLiteralExprSyntax.self) {
        self = literal.literal.tokenKind == .keyword(.true) ? .alwaysTrue : .alwaysFalse
      } else if let prefix = condition.as(PrefixOperatorExprSyntax.self),
        prefix.operator.text == "!"
      {
        self = .not(Self(prefix.expression))
      } else if let infix = condition.as(InfixOperatorExprSyntax.self),
        let operation = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
        operation == "||" || operation == "&&"
      {
        let operands = [Self(infix.leftOperand), Self(infix.rightOperand)]
        self = operation == "||" ? .or(operands) : .and(operands)
      } else if let sequence = condition.as(SequenceExprSyntax.self),
        let expression = Self(sequence: Array(sequence.elements))
      {
        self = expression
      } else {
        self = .atom(Self.atom(condition))
      }
    }

    /// An unfolded `a || b && c` sequence: operands alternate with binary
    /// operators. `||` binds more loosely than `&&`; any other operator leaves
    /// the sequence an opaque atom.
    private init?(sequence elements: [ExprSyntax]) {
      func operands(splitAt operation: String) -> [[ExprSyntax]]? {
        var groups: [[ExprSyntax]] = [[]]
        for element in elements {
          if element.as(BinaryOperatorExprSyntax.self)?.operator.text == operation {
            groups.append([])
          } else {
            groups[groups.count - 1].append(element)
          }
        }
        guard groups.count > 1, groups.allSatisfy({ !$0.isEmpty }) else { return nil }
        return groups
      }

      func expression(_ group: [ExprSyntax]) -> Self {
        if group.count == 1, let only = group.first {
          return Self(only)
        }
        return Self(sequence: group)
          ?? .atom(Self.atom(ExprSyntax(SequenceExprSyntax(elements: ExprListSyntax(group)))))
      }

      if let groups = operands(splitAt: "||") {
        self = .or(groups.map(expression))
      } else if let groups = operands(splitAt: "&&") {
        self = .and(groups.map(expression))
      } else {
        return nil
      }
    }

    private static func atom(_ condition: ExprSyntax) -> Atom {
      // Separate two tokens only where both are word-like, so the key does
      // not depend on spacing but tokens never merge into another spelling.
      var key = ""
      for token in condition.tokens(viewMode: .sourceAccurate) {
        let text: String
        switch token.tokenKind {
        case .identifier, .dollarIdentifier:
          text = InnoFlowMacro.logicalIdentifier(token)
        default:
          text = token.text
        }
        if let last = key.last, let first = text.first, isWordCharacter(last),
          isWordCharacter(first)
        {
          key.append(" ")
        }
        key.append(text)
      }
      if let canonical = canonicalPredicateSpellings[key] {
        return Atom(key: canonical, source: canonical)
      }
      return Atom(key: key, source: InnoFlowMacro.outputSingleLineSource(of: condition))
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
      character == "_" || character == "`" || character.isLetter || character.isNumber
    }

    /// Spellings the compiler activates together, keyed by the alias. `OSX`
    /// and `macOS` name one platform, the compiler sets both `xrOS` and
    /// `visionOS` for visionOS, and `macabi` is the former name of the
    /// `macCatalyst` environment. One atom per platform keeps the rule that a
    /// positive `os(...)` or `targetEnvironment(...)` names a single active
    /// value from treating one platform as two mutually exclusive ones.
    private static let canonicalPredicateSpellings = [
      "os(OSX)": "os(macOS)",
      "os(xrOS)": "os(visionOS)",
      "targetEnvironment(macabi)": "targetEnvironment(macCatalyst)",
    ]

    static func && (lhs: Self, rhs: Self) -> Self {
      switch (lhs, rhs) {
      case (.alwaysFalse, _), (_, .alwaysFalse): .alwaysFalse
      case (.alwaysTrue, let expression), (let expression, .alwaysTrue): expression
      case (.and(let left), .and(let right)): .and(left + right)
      case (.and(let expressions), let expression), (let expression, .and(let expressions)):
        .and(expressions + [expression])
      default: .and([lhs, rhs])
      }
    }

    var negated: Self {
      switch self {
      case .alwaysFalse: .alwaysTrue
      case .alwaysTrue: .alwaysFalse
      case .not(let expression): expression
      default: .not(self)
      }
    }

    var conditionSource: String {
      switch self {
      case .alwaysFalse: "false"
      case .alwaysTrue: "true"
      case .atom(let atom): atom.source
      case .not(let expression): "!(\(expression.conditionSource))"
      case .and(let expressions):
        expressions.map { "(\($0.conditionSource))" }.joined(separator: " && ")
      case .or(let expressions):
        expressions.map { "(\($0.conditionSource))" }.joined(separator: " || ")
      }
    }

    var isSatisfiable: Bool {
      dnf(negated: false, limit: 256)?.contains(where: Self.isSatisfiable) ?? true
    }

    private static func isSatisfiable(_ literals: [Literal]) -> Bool {
      let literalSet = Set(literals)
      guard
        !literalSet.contains(where: {
          literalSet.contains(Literal(atom: $0.atom, isPositive: !$0.isPositive))
        })
      else { return false }

      let positivePlatforms = Set(
        literalSet.compactMap { literal -> String? in
          guard literal.isPositive,
            literal.atom.hasPrefix("os("),
            literal.atom.hasSuffix(")")
          else { return nil }
          return literal.atom
        }
      )
      guard positivePlatforms.count <= 1 else { return false }

      let positiveArchitectures = Set(
        literalSet.compactMap { literal -> String? in
          guard literal.isPositive,
            literal.atom.hasPrefix("arch("),
            literal.atom.hasSuffix(")")
          else { return nil }
          return literal.atom
        }
      )
      guard positiveArchitectures.count <= 1 else { return false }

      let positiveTargetEnvironments = Set(
        literalSet.compactMap { literal -> String? in
          guard literal.isPositive,
            literal.atom.hasPrefix("targetEnvironment("),
            literal.atom.hasSuffix(")")
          else { return nil }
          return literal.atom
        }
      )
      guard positiveTargetEnvironments.count <= 1 else { return false }

      return versionPredicatesAreSatisfiable(literalSet, domain: "swift")
        && versionPredicatesAreSatisfiable(literalSet, domain: "compiler")
    }

    private struct Version: Comparable {
      let components: [Int]

      static func < (lhs: Self, rhs: Self) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
          let left = index < lhs.components.count ? lhs.components[index] : 0
          let right = index < rhs.components.count ? rhs.components[index] : 0
          if left != right { return left < right }
        }
        return false
      }
    }

    private struct VersionPredicate {
      let operation: String
      let version: Version
    }

    private static func versionPredicatesAreSatisfiable(
      _ literals: Set<Literal>,
      domain: String
    ) -> Bool {
      var lower: (version: Version, inclusive: Bool)?
      var upper: (version: Version, inclusive: Bool)?

      for literal in literals {
        guard var predicate = versionPredicate(literal.atom, domain: domain) else { continue }
        if !literal.isPositive {
          predicate = VersionPredicate(
            operation: [">=": "<", ">": "<=", "<": ">=", "<=": ">"][
              predicate.operation
            ] ?? predicate.operation,
            version: predicate.version
          )
        }
        switch predicate.operation {
        case ">=", ">":
          let candidate = (predicate.version, predicate.operation == ">=")
          if lower == nil || lower!.version < candidate.0
            || (lower!.version == candidate.0 && lower!.inclusive && !candidate.1)
          {
            lower = candidate
          }
        case "<", "<=":
          let candidate = (predicate.version, predicate.operation == "<=")
          if upper == nil || candidate.0 < upper!.version
            || (upper!.version == candidate.0 && upper!.inclusive && !candidate.1)
          {
            upper = candidate
          }
        default:
          continue
        }
      }

      guard let lower, let upper else { return true }
      if lower.version < upper.version { return true }
      if upper.version < lower.version { return false }
      return lower.inclusive && upper.inclusive
    }

    private static func versionPredicate(_ atom: String, domain: String) -> VersionPredicate? {
      let compact = atom.filter { !$0.isWhitespace }
      let prefix = "\(domain)("
      guard compact.hasPrefix(prefix), compact.hasSuffix(")") else { return nil }
      let contents = String(compact.dropFirst(prefix.count).dropLast())
      let operation = [">=", "<=", ">", "<"].first { contents.hasPrefix($0) }
      guard let operation else { return nil }
      let versionSource = contents.dropFirst(operation.count)
      let components = versionSource.split(separator: ".").compactMap { Int($0) }
      guard !components.isEmpty,
        components.count == versionSource.split(separator: ".").count
      else { return nil }
      return VersionPredicate(operation: operation, version: Version(components: components))
    }

    /// Converts the expression into a bounded disjunctive normal form. The
    /// fallback on an unexpectedly large expression is conservative: callers
    /// assume satisfiable so a potentially colliding declaration is never
    /// silently generated.
    private func dnf(negated: Bool, limit: Int) -> [[Literal]]? {
      switch self {
      case .alwaysFalse:
        return negated ? [[]] : []
      case .alwaysTrue:
        return negated ? [] : [[]]
      case .atom(let atom):
        return [[Literal(atom: atom.key, isPositive: !negated)]]
      case .not(let expression):
        return expression.dnf(negated: !negated, limit: limit)
      case .and(let expressions):
        return negated
          ? Self.union(expressions, negated: true, limit: limit)
          : Self.product(expressions, negated: false, limit: limit)
      case .or(let expressions):
        return negated
          ? Self.product(expressions, negated: true, limit: limit)
          : Self.union(expressions, negated: false, limit: limit)
      }
    }

    private static func union(
      _ expressions: [Self],
      negated: Bool,
      limit: Int
    ) -> [[Literal]]? {
      var result: [[Literal]] = []
      for expression in expressions {
        guard let clauses = expression.dnf(negated: negated, limit: limit) else { return nil }
        result.append(contentsOf: clauses)
        guard result.count <= limit else { return nil }
      }
      return result
    }

    private static func product(
      _ expressions: [Self],
      negated: Bool,
      limit: Int
    ) -> [[Literal]]? {
      var result: [[Literal]] = [[]]
      for expression in expressions {
        guard let clauses = expression.dnf(negated: negated, limit: limit) else { return nil }
        var next: [[Literal]] = []
        for left in result {
          for right in clauses {
            let combined = left + right
            if isSatisfiable(combined) {
              next.append(combined)
            }
            guard next.count <= limit else { return nil }
          }
        }
        result = next
        if result.isEmpty { break }
      }
      return result
    }
  }

  struct OutputConditionalContext {
    private var expression: OutputBooleanExpression = .alwaysTrue

    /// The context of `clause`: its own condition, after every condition of
    /// the clauses before it in the same `#if` failed.
    func entering(clause: IfConfigClauseSyntax, priorConditions: [ExprSyntax]) -> Self {
      var copy = self
      for condition in priorConditions {
        copy.expression = copy.expression && OutputBooleanExpression(condition).negated
      }
      if let condition = clause.condition {
        copy.expression = copy.expression && OutputBooleanExpression(condition)
      }
      return copy
    }

    func overlaps(_ other: Self) -> Bool {
      (expression && other.expression).isSatisfiable
    }

    func isCovered(by other: Self) -> Bool {
      !(expression && other.expression.negated).isSatisfiable
    }

    func excluding(_ contexts: [Self]) -> Self {
      guard !contexts.isEmpty else { return self }
      var copy = self
      let excludedExpression = OutputBooleanExpression.or(contexts.map(\.expression))
      copy.expression = copy.expression && excludedExpression.negated
      return copy
    }

    var isSatisfiable: Bool {
      expression.isSatisfiable
    }

    var conditionSource: String {
      expression.conditionSource
    }
  }

  /// The part of an enum case declaration the compiler compares to decide
  /// whether two cases redeclare each other: the base name and, for a case
  /// with a payload, its argument labels.
  struct CaseDeclarationName {
    private let baseName: String
    /// `nil` for a case without a payload; inside, `nil` for a payload
    /// without an argument label.
    private let argumentLabels: [String?]?

    init(_ element: EnumCaseElementSyntax) {
      baseName = InnoFlowMacro.logicalIdentifier(element.name)
      if let parameters = element.parameterClause?.parameters, !parameters.isEmpty {
        argumentLabels = parameters.map { parameter in
          guard let label = parameter.firstName, !InnoFlowMacro.isWildcard(label) else {
            return nil
          }
          return InnoFlowMacro.logicalIdentifier(label)
        }
      } else {
        argumentLabels = nil
      }
    }

    /// Whether the compiler rejects an enum in which both cases are active.
    /// A payload-free case redeclares every same-named case; two cases with
    /// payloads redeclare each other when their argument labels match.
    func redeclares(_ other: Self) -> Bool {
      guard baseName == other.baseName else { return false }
      guard let argumentLabels, let otherLabels = other.argumentLabels else { return true }
      return argumentLabels == otherLabels
    }
  }

  struct OutputNameTable {
    private struct Entry {
      let context: OutputConditionalContext
      /// The case a generated helper was synthesized from; `nil` for members
      /// the author declared and for generated identity markers.
      let sourceCase: CaseDeclarationName?
      /// Whether the name is declared inside an `#if` clause rather than
      /// directly in the enum body.
      let isConditional: Bool
    }

    private var entriesByName: [String: [Entry]] = [:]

    mutating func insert(
      _ name: String,
      context: OutputConditionalContext,
      sourceCase: CaseDeclarationName? = nil,
      isConditional: Bool = false
    ) {
      entriesByName[name, default: []].append(
        .init(context: context, sourceCase: sourceCase, isConditional: isConditional))
    }

    /// The names declared directly in the enum body, without those declared
    /// inside `#if` clauses.
    var declaredOutsideConditionalCompilation: Self {
      var copy = Self()
      copy.entriesByName = entriesByName.compactMapValues { entries in
        let unconditional = entries.filter { !$0.isConditional }
        return unconditional.isEmpty ? nil : unconditional
      }
      return copy
    }

    func contains(_ name: String, overlapping context: OutputConditionalContext) -> Bool {
      entriesByName[name]?.contains { $0.context.overlaps(context) } == true
    }

    /// Whether `name` is taken, under conditions that overlap `context`, by
    /// anything that can exist next to the helper of `sourceCase`. The helper
    /// of a case that redeclares `sourceCase` does not count: the compiler
    /// never accepts both cases in one configuration, so their helpers never
    /// meet either.
    func contains(
      _ name: String,
      overlapping context: OutputConditionalContext,
      coexistingWith sourceCase: CaseDeclarationName
    ) -> Bool {
      entriesByName[name]?.contains { entry in
        guard entry.context.overlaps(context) else { return false }
        guard let other = entry.sourceCase else { return true }
        return !other.redeclares(sourceCase)
      } == true
    }

    func contexts(_ name: String, overlapping context: OutputConditionalContext)
      -> [OutputConditionalContext]
    {
      entriesByName[name]?.map(\.context).filter { $0.overlaps(context) } ?? []
    }
  }

  static func synthesizedOutputPathDeclarations(
    in outputEnum: EnumDeclSyntax,
    context: some MacroExpansionContext
  ) -> [DeclSyntax] {
    let accessPrefix = synthesizedMemberAccessPrefix(
      from: outputEnum.modifiers,
      declaration: outputEnum,
      in: context
    )
    let requiresComputedProperty = outputPathRequiresComputedProperty(
      outputEnum: outputEnum,
      context: context
    )
    let existingNames = outputExistingMemberNames(in: outputEnum)
    let manualPathNames = outputManualPathNames(in: outputEnum)
    var seenGeneratedNames = OutputNameTable()
    // Every case's path name is known before any path is emitted, so a
    // generic feature's identity marker never takes one, whichever of the
    // two is declared first.
    var casePathNames = OutputNameTable()
    forEachCasePathElementSite(in: outputEnum.memberBlock.members) { site in
      casePathNames.insert(
        "\(generatedPathBaseName(from: site.element.name))CasePath",
        context: site.conditionalContext
      )
    }
    return synthesizedConditionalCasePathSources(
      in: outputEnum.memberBlock.members,
      conditionalContext: .init()
    ) { site in
      synthesizedOutputElementSources(
        at: site,
        accessPrefix: accessPrefix,
        requiresComputedProperty: requiresComputedProperty,
        existingNames: existingNames,
        manualPathNames: manualPathNames,
        casePathNames: casePathNames,
        seenGeneratedNames: &seenGeneratedNames,
        context: context
      )
    }.map(DeclSyntax.init(stringLiteral:))
  }

  /// One enum case element together with everything its declaration site
  /// contributes to path synthesis: the compiler conditions that enclose it,
  /// the availability to mirror, and the conditions under which the case is
  /// unavailable or explicitly ignored.
  struct CasePathElementSite {
    let element: EnumCaseElementSyntax
    let conditionalContext: OutputConditionalContext
    /// Whether the case is declared inside an `#if` clause rather than
    /// directly in the enum body. Any clause counts, also one that is always
    /// true or inactive in every configuration.
    let isInConditionalCompilationBlock: Bool
    let availabilityPrefix: String
    let unavailableContexts: [OutputConditionalContext]
    let ignoredContexts: [OutputConditionalContext]
    /// Whether the case carries availability whose effect depends on settings
    /// a syntax macro cannot see: a language-mode domain (`swift`,
    /// `_PackageDescription`) with `introduced:`, a version or `unavailable`,
    /// or `obsoleted:` in any domain. The copied attribute does not let a
    /// helper reference a case that such availability removes.
    let hasAvailabilityTheMacroCannotEvaluate: Bool

    /// Whether a helper for this case might fail to compile for a reason
    /// other than its name: the case's availability may remove it from the
    /// helper (see `hasAvailabilityTheMacroCannotEvaluate`), or a payload is
    /// `@autoclosure`, which a `CasePath` type argument cannot spell.
    var helperMayFailToCompile: Bool {
      hasAvailabilityTheMacroCannotEvaluate
        || (element.parameterClause?.parameters ?? []).contains {
          InnoFlowMacro.isAutoclosureType($0.type)
        }
    }
  }

  /// The compiler conditions in which a path member is generated, after
  /// removing the conditions where the case is unavailable, ignored, or
  /// already covered by a manual path.
  struct CasePathGenerationScope {
    let generationContext: OutputConditionalContext
    let exclusionContexts: [OutputConditionalContext]

    /// Wraps generated declarations so they exist only outside the excluded
    /// conditions.
    func wrapping(_ source: [String]) -> [String] {
      guard !exclusionContexts.isEmpty else { return source }
      let exclusionCondition =
        exclusionContexts
        .map(\.conditionSource)
        .map { "(\($0))" }
        .joined(separator: " || ")
      return ["#if !(\(exclusionCondition))\n\(source.joined(separator: "\n"))\n#endif"]
    }
  }

  /// Returns `nil` when no compiler condition remains in which the member
  /// should exist.
  static func casePathGenerationScope(
    at site: CasePathElementSite,
    manualContexts: [OutputConditionalContext]
  ) -> CasePathGenerationScope? {
    let conditionalContext = site.conditionalContext
    let exclusionContexts =
      manualContexts
      + (site.unavailableContexts + site.ignoredContexts).filter {
        $0.overlaps(conditionalContext)
      }
    if exclusionContexts.contains(where: { conditionalContext.isCovered(by: $0) }) {
      return nil
    }
    let generationContext = conditionalContext.excluding(exclusionContexts)
    guard generationContext.isSatisfiable else { return nil }
    return .init(generationContext: generationContext, exclusionContexts: exclusionContexts)
  }

  /// Reserves `memberName` for the helper of `element` in `generationContext`.
  ///
  /// Returns `false`, reserving nothing, when the name is already taken in a
  /// compiler configuration where this helper would also exist: by a member
  /// the author declared that is not a manual path, or by the helper of a
  /// case that can be active together with `element`. Two cases the compiler
  /// treats as redeclarations of each other are never active together, so
  /// each keeps its helper inside its own mirrored clause.
  static func reserveGeneratedCasePathName(
    _ memberName: String,
    for element: EnumCaseElementSyntax,
    in generationContext: OutputConditionalContext,
    existingNames: OutputNameTable,
    manualPathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable
  ) -> Bool {
    let sourceCase = CaseDeclarationName(element)
    // `generationContext` already excludes the conditions of a manual path,
    // so a static variable of this name never meets the helper. Other kinds
    // of members (a case, a static function, a nested type) do. A caller
    // that checks only the members declared directly in the enum body passes
    // a table without those declared inside `#if`.
    let collidesWithDeclaredMember =
      existingNames.contains(memberName, overlapping: generationContext)
      && !manualPathNames.contains(memberName, overlapping: generationContext)
    guard
      !collidesWithDeclaredMember,
      !seenGeneratedNames.contains(
        memberName,
        overlapping: generationContext,
        coexistingWith: sourceCase
      )
    else { return false }
    seenGeneratedNames.insert(memberName, context: generationContext, sourceCase: sourceCase)
    return true
  }

  /// Visits the site of every case element exactly as path synthesis sees it,
  /// without generating anything; used to learn about every case before the
  /// first helper is emitted.
  static func forEachCasePathElementSite(
    in members: MemberBlockItemListSyntax,
    _ visit: (CasePathElementSite) -> Void
  ) {
    _ = synthesizedConditionalCasePathSources(in: members, conditionalContext: .init()) { site in
      visit(site)
      return []
    }
  }

  /// Walks enum members and asks `synthesizeElement` for the declarations of
  /// every case element, recreating the enclosing `#if` / `#elseif` / `#else`
  /// structure around whatever it returns.
  ///
  /// `Action` and `Output` path synthesis share this traversal so conditional
  /// compilation, availability and `@InnoFlowCasePathIgnored` behave the same
  /// for both.
  static func synthesizedConditionalCasePathSources(
    in members: MemberBlockItemListSyntax,
    conditionalContext: OutputConditionalContext,
    isInConditionalCompilationBlock: Bool = false,
    synthesizeElement: (CasePathElementSite) -> [String]
  ) -> [String] {
    var declarations: [String] = []
    for member in members {
      if let enumCaseDecl = member.decl.as(EnumCaseDeclSyntax.self) {
        let availabilityPrefix = outputAvailabilityPrefix(enumCaseDecl)
        let unavailableContexts = outputUnavailableContexts(
          in: enumCaseDecl.attributes,
          conditionalContext: conditionalContext
        )
        let ignoredContexts = outputAttributeContexts(
          named: "InnoFlowCasePathIgnored",
          in: enumCaseDecl.attributes,
          conditionalContext: conditionalContext
        )
        let hasAvailabilityTheMacroCannotEvaluate =
          availabilityDependsOnUnseenSettings(in: enumCaseDecl.attributes)
        for element in enumCaseDecl.elements {
          declarations.append(
            contentsOf: synthesizeElement(
              .init(
                element: element,
                conditionalContext: conditionalContext,
                isInConditionalCompilationBlock: isInConditionalCompilationBlock,
                availabilityPrefix: availabilityPrefix,
                unavailableContexts: unavailableContexts,
                ignoredContexts: ignoredContexts,
                hasAvailabilityTheMacroCannotEvaluate: hasAvailabilityTheMacroCannotEvaluate
              )
            )
          )
        }
        continue
      }

      guard let ifConfig = member.decl.as(IfConfigDeclSyntax.self) else { continue }
      var generatedClauses: [String] = []
      var hasGeneratedMember = false
      var priorConditions: [ExprSyntax] = []
      for clause in ifConfig.clauses {
        let clauseContext = conditionalContext.entering(
          clause: clause,
          priorConditions: priorConditions
        )
        let clauseMembers = clause.elements?.as(MemberBlockItemListSyntax.self)
        let clauseDeclarations =
          clauseMembers.map {
            synthesizedConditionalCasePathSources(
              in: $0,
              conditionalContext: clauseContext,
              isInConditionalCompilationBlock: true,
              synthesizeElement: synthesizeElement
            )
          } ?? []
        hasGeneratedMember = hasGeneratedMember || !clauseDeclarations.isEmpty
        generatedClauses.append(
          ([outputDirectiveSource(of: clause)] + clauseDeclarations).joined(separator: "\n")
        )
        if let condition = clause.condition {
          priorConditions.append(condition)
        }
      }
      if hasGeneratedMember {
        declarations.append(
          (generatedClauses + ["#endif"]).joined(separator: "\n")
        )
      }
    }
    return declarations
  }

  private static func synthesizedOutputElementSources(
    at site: CasePathElementSite,
    accessPrefix: String,
    requiresComputedProperty: Bool,
    existingNames: OutputNameTable,
    manualPathNames: OutputNameTable,
    casePathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable,
    context: some MacroExpansionContext
  ) -> [String] {
    let element = site.element
    let memberName = "\(generatedPathBaseName(from: element.name))CasePath"
    guard
      let scope = casePathGenerationScope(
        at: site,
        manualContexts: manualPathNames.contexts(
          memberName,
          overlapping: site.conditionalContext
        )
      )
    else { return [] }

    guard
      reserveGeneratedCasePathName(
        memberName,
        for: element,
        in: scope.generationContext,
        existingNames: existingNames,
        manualPathNames: manualPathNames,
        seenGeneratedNames: &seenGeneratedNames
      )
    else {
      context.diagnose(
        Diagnostic(
          node: Syntax(element.name),
          message: InnoFlowOutputPathsMessage.collision(memberName: memberName))
      )
      return []
    }

    guard
      let source = synthesizedOutputPathSource(
        for: element,
        memberName: memberName,
        availabilityPrefix: site.availabilityPrefix,
        conditionalContext: scope.generationContext,
        accessPrefix: accessPrefix,
        requiresComputedProperty: requiresComputedProperty,
        helperMayFailToCompile: site.helperMayFailToCompile,
        existingNames: existingNames,
        casePathNames: casePathNames,
        seenGeneratedNames: &seenGeneratedNames,
        context: context
      )
    else { return [] }
    return scope.wrapping(source)
  }

  private static func synthesizedOutputPathSource(
    for element: EnumCaseElementSyntax,
    memberName: String,
    availabilityPrefix: String,
    conditionalContext: OutputConditionalContext,
    accessPrefix: String,
    requiresComputedProperty: Bool,
    helperMayFailToCompile: Bool,
    existingNames: OutputNameTable,
    casePathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable,
    context: some MacroExpansionContext
  ) -> [String]? {
    let caseName = logicalIdentifier(element.name)
    let caseSource = identifierSource(element.name)
    let parameters = Array(element.parameterClause?.parameters ?? [])

    // `_ name: Payload` only documents the payload: the case is constructed
    // and matched without an argument label, exactly like `Payload` alone.
    // Any other pair of names is not a declaration the compiler accepts.
    if parameters.contains(where: { $0.secondName != nil && !isWildcard($0.firstName) }) {
      context.diagnose(
        Diagnostic(
          node: Syntax(element.name),
          message: InnoFlowOutputPathsMessage.unsupportedLocalBinding(caseName: caseName)
        )
      )
      return nil
    }

    let labels = parameters.compactMap { parameter -> String? in
      guard let label = parameter.firstName, !isWildcard(label) else { return nil }
      return logicalIdentifier(label)
    }
    if Set(labels).count != labels.count {
      context.diagnose(
        Diagnostic(
          node: Syntax(element.name),
          message: InnoFlowOutputPathsMessage.duplicateLabels(caseName: caseName)
        )
      )
      return nil
    }

    // 6.0.x synthesized no path for a case with a local payload name: it
    // reserved the name, warned, and stopped. Such a case now synthesizes,
    // but never where the helper could add a compile error the declaration
    // did not have; it is then skipped silently, keeping its reserved name.
    let isNewlySynthesized = parameters.contains { $0.secondName != nil }
    if isNewlySynthesized, helperMayFailToCompile {
      return nil
    }

    let valueType: String
    let embedBody: String
    let extractBody: String

    switch parameters.count {
    case 0:
      // `()` is no name, so no type named `Void` in scope can capture it.
      valueType = "()"
      embedBody = ".\(caseSource)"
      extractBody =
        "guard case .\(caseSource) = output else { return nil }\nreturn .some(())"

    case 1:
      let parameter = parameters[0]
      valueType = parameter.type.trimmedDescription
      let label = outputParameterLabel(parameter, asArgumentLabel: true)
      embedBody = label.map { ".\(caseSource)(\($0): value)" } ?? ".\(caseSource)(value)"
      extractBody =
        "guard case .\(caseSource)(let value) = output else { return nil }\nreturn .some(value)"

    default:
      valueType =
        "("
        + parameters.enumerated().map { index, parameter in
          let type = parameter.type.trimmedDescription
          return outputParameterLabel(parameter).map { "\($0): \(type)" } ?? type
        }.joined(separator: ", ") + ")"
      // An element is read by position: after a period, a label such as
      // `self` or `init` names something other than the element.
      let arguments = parameters.enumerated().map { index, parameter in
        outputParameterLabel(parameter, asArgumentLabel: true).map { "\($0): value.\(index)" }
          ?? "value.\(index)"
      }.joined(separator: ", ")
      embedBody = ".\(caseSource)(\(arguments))"
      let bindings = parameters.indices.map { "value\($0)" }.joined(separator: ", ")
      let tupleValues = parameters.enumerated().map { index, parameter in
        outputParameterLabel(parameter, asArgumentLabel: true).map { "\($0): value\(index)" }
          ?? "value\(index)"
      }.joined(separator: ", ")
      extractBody =
        "guard case let .\(caseSource)(\(bindings)) = output else { return nil }\nreturn .some((\(tupleValues)))"
    }

    let pathType = "\(runtimeTypeSource("CasePath"))<Self, \(valueType)>"
    let declaration: String
    if requiresComputedProperty {
      let markerName = outputIdentityMarkerName(
        for: memberName,
        conditionalContext: conditionalContext,
        existingNames: existingNames,
        casePathNames: casePathNames,
        seenGeneratedNames: &seenGeneratedNames
      )
      declaration =
        """
        \(accessPrefix)static var \(generatedIdentifierSource(memberName)): \(pathType) {
          \(pathType)._innoFlowGenerated(
            marker: \(generatedIdentifierSource(markerName)).self,
            embed: { value in
              \(embedBody)
            },
            extract: { output in
              \(extractBody)
            }
          )
        }
        """
      return [
        "private enum \(generatedIdentifierSource(markerName)) {}",
        availabilityPrefix + declaration,
      ]
    }

    declaration =
      """
      \(accessPrefix)static let \(generatedIdentifierSource(memberName)) = \(pathType)(
        embed: { value in
          \(embedBody)
        },
        extract: { output in
          \(extractBody)
        }
      )
      """
    return [availabilityPrefix + declaration]
  }

  private static func outputParameterLabel(
    _ parameter: EnumCaseParameterSyntax,
    asArgumentLabel: Bool = false
  ) -> String? {
    guard let name = parameter.firstName, !isWildcard(name) else { return nil }
    if asArgumentLabel {
      return identifierSource(name, asArgumentLabel: true)
    }
    // Outside an argument list the label is written in the value type, which
    // generated code places where an expression expects a type,
    // `CasePath<Self, (...)>(...)`; a label that is a keyword, such as `init`
    // or `class`, parses there only when it is escaped.
    let logicalName = logicalIdentifier(name)
    return logicalName.isValidSwiftIdentifier(for: .variableName)
      ? identifierSource(name) : "`\(logicalName)`"
  }

  static func outputExistingMemberNames(in outputEnum: EnumDeclSyntax) -> OutputNameTable {
    var names = OutputNameTable()
    collectOutputNames(
      in: outputEnum.memberBlock.members,
      conditionalContext: .init(),
      includeOnlyStaticVariables: false,
      names: &names
    )
    return names
  }

  static func outputManualPathNames(in outputEnum: EnumDeclSyntax) -> OutputNameTable {
    var names = OutputNameTable()
    collectOutputNames(
      in: outputEnum.memberBlock.members,
      conditionalContext: .init(),
      includeOnlyStaticVariables: true,
      names: &names
    )
    return names
  }

  private static func collectOutputNames(
    in members: MemberBlockItemListSyntax,
    conditionalContext: OutputConditionalContext,
    isInConditionalCompilationBlock: Bool = false,
    includeOnlyStaticVariables: Bool,
    names: inout OutputNameTable
  ) {
    for member in members {
      let memberNames: [TokenSyntax] = {
        if let enumCase = member.decl.as(EnumCaseDeclSyntax.self) {
          return includeOnlyStaticVariables ? [] : enumCase.elements.map(\.name)
        }
        if let variable = member.decl.as(VariableDeclSyntax.self),
          variable.modifiers.contains(where: { $0.name.tokenKind == .keyword(.static) })
        {
          return variable.bindings.flatMap { boundNames(in: $0.pattern) }
        }
        if let function = member.decl.as(FunctionDeclSyntax.self),
          function.modifiers.contains(where: { $0.name.tokenKind == .keyword(.static) })
        {
          return includeOnlyStaticVariables ? [] : [function.name]
        }
        guard !includeOnlyStaticVariables else { return [] }
        if let declaration = member.decl.as(EnumDeclSyntax.self) { return [declaration.name] }
        if let declaration = member.decl.as(StructDeclSyntax.self) { return [declaration.name] }
        if let declaration = member.decl.as(ClassDeclSyntax.self) { return [declaration.name] }
        if let declaration = member.decl.as(ActorDeclSyntax.self) { return [declaration.name] }
        if let declaration = member.decl.as(ProtocolDeclSyntax.self) { return [declaration.name] }
        if let declaration = member.decl.as(TypeAliasDeclSyntax.self) { return [declaration.name] }
        return []
      }()
      for name in memberNames {
        names.insert(
          logicalIdentifier(name),
          context: conditionalContext,
          isConditional: isInConditionalCompilationBlock
        )
      }

      guard let ifConfig = member.decl.as(IfConfigDeclSyntax.self) else { continue }
      var priorConditions: [ExprSyntax] = []
      for clause in ifConfig.clauses {
        if let clauseMembers = clause.elements?.as(MemberBlockItemListSyntax.self) {
          collectOutputNames(
            in: clauseMembers,
            conditionalContext: conditionalContext.entering(
              clause: clause,
              priorConditions: priorConditions
            ),
            isInConditionalCompilationBlock: true,
            includeOnlyStaticVariables: includeOnlyStaticVariables,
            names: &names
          )
        }
        if let condition = clause.condition {
          priorConditions.append(condition)
        }
      }
    }
  }

  /// Every name a stored-property pattern binds: `static let a = …`, and
  /// each name of `static let (a, (b, _)) = …`.
  private static func boundNames(in pattern: PatternSyntax) -> [TokenSyntax] {
    if let identifier = pattern.as(IdentifierPatternSyntax.self) {
      return [identifier.identifier]
    }
    if let tuple = pattern.as(TuplePatternSyntax.self) {
      return tuple.elements.flatMap { boundNames(in: $0.pattern) }
    }
    return []
  }

  private static func outputAvailabilityPrefix(_ declaration: EnumCaseDeclSyntax) -> String {
    let attributes = outputAvailabilitySources(in: declaration.attributes)
    return attributes.isEmpty ? "" : attributes.joined(separator: "\n") + "\n"
  }

  private static func outputAvailabilitySources(in attributes: AttributeListSyntax) -> [String] {
    var sources: [String] = []
    for element in attributes {
      if let attribute = element.as(AttributeSyntax.self) {
        if outputAttributeName(attribute) == "available",
          let helperAttribute = outputHelperAvailability(attribute)
        {
          sources.append(outputSingleLineSource(of: helperAttribute))
        }
        continue
      }

      guard let ifConfig = element.as(IfConfigDeclSyntax.self) else { continue }
      var clauses: [String] = []
      var containsAvailability = false
      for clause in ifConfig.clauses {
        let nested =
          clause.elements?.as(AttributeListSyntax.self).map {
            outputAvailabilitySources(in: $0)
          } ?? []
        containsAvailability = containsAvailability || !nested.isEmpty
        clauses.append(([outputDirectiveSource(of: clause)] + nested).joined(separator: "\n"))
      }
      if containsAvailability {
        sources.append((clauses + ["#endif"]).joined(separator: "\n"))
      }
    }
    return sources
  }

  /// A case-level rename targets an enum constructor, not a CasePath. Keep
  /// deprecation/availability/message metadata, but do not teach the compiler
  /// to replace a path use with a value or constructor of a different type.
  ///
  /// Returns `nil` when the rename was all the attribute said: what remains
  /// names a platform without restricting it, which the compiler rejects.
  private static func outputHelperAvailability(_ attribute: AttributeSyntax) -> AttributeSyntax? {
    guard case .availability(let arguments)? = attribute.arguments else { return attribute }
    var retained = arguments.filter { argument in
      guard case .availabilityLabeledArgument(let labeled) = argument.argument else { return true }
      return logicalIdentifier(labeled.label) != "renamed"
    }
    guard retained.count != arguments.count else { return attribute }
    guard retained.count > 1 else { return nil }
    if let last = retained.indices.last {
      retained[last].trailingComma = nil
    }
    var copy = attribute
    copy.arguments = .availability(retained)
    return copy
  }

  /// Renders a copied attribute or compilation condition on one line, without
  /// comments.
  ///
  /// Trivia between the tokens is the layout of the declaration, not part of
  /// the attribute or condition. Carried into generated source it can change
  /// what the source means: once an argument is dropped, a line comment that
  /// stood before it swallows the closing parenthesis, and a condition whose
  /// parts are joined on one line ends at the first line comment. Tokens the
  /// author separated stay separated by one space; none is added before a
  /// comma or inside the parentheses. Swift counts a comment as whitespace
  /// around an operator, so the space keeps every operator's meaning.
  ///
  /// A string literal is a single value, not layout. Its source is copied
  /// exactly: the line breaks and indentation of a multi-line literal are
  /// trivia of the literal's own tokens, and the literal does not parse
  /// without them.
  private static func outputSingleLineSource(of node: some SyntaxProtocol) -> String {
    var source = ""
    var previous: TokenSyntax?

    func append(_ text: String, first: TokenSyntax, last: TokenSyntax) {
      if let previous {
        let wasSeparated = !previous.trailingTrivia.isEmpty || !first.leadingTrivia.isEmpty
        let hugsItsNeighbor =
          previous.tokenKind == .leftParen
          || first.tokenKind == .rightParen
          || first.tokenKind == .comma
        if wasSeparated && !hugsItsNeighbor {
          source += " "
        }
      }
      source += text
      previous = last
    }

    func render(_ node: Syntax) {
      if let token = node.as(TokenSyntax.self) {
        append(token.text, first: token, last: token)
        return
      }
      let isStringLiteral =
        node.is(StringLiteralExprSyntax.self) || node.is(SimpleStringLiteralExprSyntax.self)
      if isStringLiteral,
        let first = node.firstToken(viewMode: .sourceAccurate),
        let last = node.lastToken(viewMode: .sourceAccurate)
      {
        append(node.trimmedDescription, first: first, last: last)
        return
      }
      for child in node.children(viewMode: .sourceAccurate) {
        render(child)
      }
    }

    render(Syntax(node))
    return source
  }

  /// The directive line of a mirrored `#if`, `#elseif` or `#else` clause:
  /// the keyword and its condition on one line, without comments.
  private static func outputDirectiveSource(of clause: IfConfigClauseSyntax) -> String {
    clause.poundKeyword.text
      + (clause.condition.map { " \(outputSingleLineSource(of: $0))" } ?? "")
  }

  /// Availability domains that name a language mode rather than a platform.
  /// Whether a case is available in them depends on the language mode of the
  /// compilation, which a syntax macro cannot see.
  private static let languageModeAvailabilityDomains: Set<String> = [
    "swift", "_PackageDescription",
  ]

  /// Whether an availability attribute in `attributes`, conditional or not,
  /// depends on settings a syntax macro cannot see: a language-mode domain
  /// with `introduced:`, a version or `unavailable`, or `obsoleted:` in any
  /// domain. A helper carrying a copy of such an attribute may still be
  /// unable to reference its case, so its compile result cannot be known.
  private static func availabilityDependsOnUnseenSettings(
    in attributes: AttributeListSyntax
  ) -> Bool {
    attributes.contains { element in
      if let attribute = element.as(AttributeSyntax.self) {
        return availabilityDependsOnUnseenSettings(attribute)
      }
      guard let ifConfig = element.as(IfConfigDeclSyntax.self) else { return false }
      return ifConfig.clauses.contains { clause in
        clause.elements?.as(AttributeListSyntax.self).map(availabilityDependsOnUnseenSettings)
          ?? false
      }
    }
  }

  private static func availabilityDependsOnUnseenSettings(_ attribute: AttributeSyntax) -> Bool {
    guard
      outputAttributeName(attribute) == "available",
      case .availability(let arguments)? = attribute.arguments
    else { return false }

    var namesLanguageMode = false
    var restrictsAvailability = false
    for (index, argument) in arguments.enumerated() {
      switch argument.argument {
      case .availabilityLabeledArgument(let labeled):
        switch logicalIdentifier(labeled.label) {
        case "obsoleted":
          return true
        case "introduced":
          restrictsAvailability = true
        default:
          break
        }
      case .availabilityVersionRestriction(let restriction) where restriction.version != nil:
        // `@available(swift 7)`: introduced in a language mode.
        if languageModeAvailabilityDomains.contains(logicalIdentifier(restriction.platform)) {
          return true
        }
      case .token, .availabilityVersionRestriction:
        let name = availabilityArgumentName(argument.argument)
        if index == 0 {
          namesLanguageMode = name.map(languageModeAvailabilityDomains.contains) ?? false
        }
        if name == "unavailable" {
          restrictsAvailability = true
        }
      }
    }
    return namesLanguageMode && restrictsAvailability
  }

  /// Whether a payload type is `@autoclosure`, which is valid only as a
  /// parameter type and so cannot be a `CasePath` type argument.
  static func isAutoclosureType(_ type: TypeSyntax) -> Bool {
    guard let attributed = type.as(AttributedTypeSyntax.self) else { return false }
    return attributed.attributes.contains { element in
      guard let attribute = element.as(AttributeSyntax.self) else { return false }
      return outputAttributeName(attribute) == "autoclosure"
    }
  }

  private static func outputAttributeContexts(
    named expectedName: String,
    in attributes: AttributeListSyntax,
    conditionalContext: OutputConditionalContext
  ) -> [OutputConditionalContext] {
    var contexts: [OutputConditionalContext] = []
    for element in attributes {
      if let attribute = element.as(AttributeSyntax.self) {
        if outputAttributeName(attribute) == expectedName {
          contexts.append(conditionalContext)
        }
        continue
      }
      guard let ifConfig = element.as(IfConfigDeclSyntax.self) else { continue }
      var priorConditions: [ExprSyntax] = []
      for clause in ifConfig.clauses {
        let clauseContext = conditionalContext.entering(
          clause: clause,
          priorConditions: priorConditions
        )
        if let clauseAttributes = clause.elements?.as(AttributeListSyntax.self) {
          contexts.append(
            contentsOf: outputAttributeContexts(
              named: expectedName,
              in: clauseAttributes,
              conditionalContext: clauseContext
            )
          )
        }
        if let condition = clause.condition {
          priorConditions.append(condition)
        }
      }
    }
    return contexts
  }

  /// Returns the compiler conditions under which a case is unavailable. The
  /// generated path is emitted only in their complement, preserving useful API
  /// on supported platforms without referencing the case in a forbidden branch.
  private static func outputUnavailableContexts(
    in attributes: AttributeListSyntax,
    conditionalContext: OutputConditionalContext
  ) -> [OutputConditionalContext] {
    var contexts: [OutputConditionalContext] = []
    for element in attributes {
      if let attribute = element.as(AttributeSyntax.self) {
        guard let availability = outputUnavailableAvailability(attribute) else { continue }
        if availability == "*" {
          contexts.append(conditionalContext)
          continue
        }
        // Platform- and environment-specific availability is copied verbatim
        // to the generated helper. Let the compiler resolve inheritance and
        // more-specific overrides (for example iOS unavailable plus a
        // macCatalyst introduction) instead of approximating them with #if.
        // An unavailable declaration may reference its unavailable case while
        // callers still receive the native availability diagnostic.
        continue
      }

      guard let ifConfig = element.as(IfConfigDeclSyntax.self) else { continue }
      var priorConditions: [ExprSyntax] = []
      for clause in ifConfig.clauses {
        let clauseContext = conditionalContext.entering(
          clause: clause,
          priorConditions: priorConditions
        )
        if let clauseAttributes = clause.elements?.as(AttributeListSyntax.self) {
          contexts.append(
            contentsOf: outputUnavailableContexts(
              in: clauseAttributes,
              conditionalContext: clauseContext
            )
          )
        }
        if let condition = clause.condition {
          priorConditions.append(condition)
        }
      }
    }
    return contexts
  }

  private static func outputAttributeName(_ attribute: AttributeSyntax) -> String? {
    if let identifier = attribute.attributeName.as(IdentifierTypeSyntax.self) {
      return logicalIdentifier(identifier.name)
    }
    if let member = attribute.attributeName.as(MemberTypeSyntax.self) {
      return logicalIdentifier(member.name)
    }
    return nil
  }

  /// Returns the unavailable availability domain only when `unavailable` is
  /// an actual top-level argument. Message text and renamed strings must not
  /// suppress generated API.
  private static func outputUnavailableAvailability(_ attribute: AttributeSyntax) -> String? {
    guard
      outputAttributeName(attribute) == "available",
      case .availability(let arguments)? = attribute.arguments
    else { return nil }

    var domain: String?
    var isUnavailable = false
    for argument in arguments {
      switch argument.argument {
      case .availabilityLabeledArgument:
        break
      case .token, .availabilityVersionRestriction:
        let name = availabilityArgumentName(argument.argument)
        if name == "unavailable" {
          isUnavailable = true
        } else if domain == nil {
          domain = name
        }
      }
    }
    guard isUnavailable else { return nil }
    return domain
  }

  /// The logical name of an unlabeled availability argument: `*`, a domain
  /// such as `iOS`, or a kind such as `unavailable`. SwiftParser reads an
  /// escaped kind such as `` `unavailable` `` as a domain without a version;
  /// the compiler reads it as the kind, and so does this name.
  private static func availabilityArgumentName(
    _ argument: AvailabilityArgumentSyntax.Argument
  ) -> String? {
    switch argument {
    case .token(let token):
      return logicalIdentifier(token)
    case .availabilityVersionRestriction(let restriction):
      return logicalIdentifier(restriction.platform)
    case .availabilityLabeledArgument:
      return nil
    }
  }

  private static func outputPathRequiresComputedProperty(
    outputEnum: EnumDeclSyntax,
    context: some MacroExpansionContext
  ) -> Bool {
    if outputEnum.genericParameterClause != nil { return true }
    return context.lexicalContext.contains { lexicalContext in
      if lexicalContext.is(ExtensionDeclSyntax.self) { return true }
      if let declaration = lexicalContext.as(StructDeclSyntax.self) {
        return declaration.genericParameterClause != nil
      }
      if let declaration = lexicalContext.as(EnumDeclSyntax.self) {
        return declaration.genericParameterClause != nil
      }
      if let declaration = lexicalContext.as(ClassDeclSyntax.self) {
        return declaration.genericParameterClause != nil
      }
      if let declaration = lexicalContext.as(ActorDeclSyntax.self) {
        return declaration.genericParameterClause != nil
      }
      return false
    }
  }

  /// The name of the private type that gives a generic feature's path its
  /// identity. It takes no name a member, an earlier generated declaration or
  /// any case's path holds, so a path declared after it keeps its name.
  private static func outputIdentityMarkerName(
    for memberName: String,
    conditionalContext: OutputConditionalContext,
    existingNames: OutputNameTable,
    casePathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable
  ) -> String {
    var name = "__InnoFlowGeneratedOutputPathIdentity_\(memberName)"
    while existingNames.contains(name, overlapping: conditionalContext)
      || casePathNames.contains(name, overlapping: conditionalContext)
      || seenGeneratedNames.contains(name, overlapping: conditionalContext)
    {
      name.append("_")
    }
    seenGeneratedNames.insert(name, context: conditionalContext)
    return name
  }
}

enum InnoFlowOutputPathsMessage: DiagnosticMessage {
  case collision(memberName: String)
  case duplicateLabels(caseName: String)
  case unsupportedLocalBinding(caseName: String)

  var message: String {
    switch self {
    case .collision(let memberName):
      return
        "generated output path `\(memberName)` collides with another generated output path or existing static member; declare an explicit static path or rename the case"
    case .duplicateLabels(let caseName):
      return
        "case `\(caseName)` repeats a payload label; declare a manual `\(InnoFlowMacro.generatedPathBaseName(from: caseName))CasePath` or add `@InnoFlowCasePathIgnored`"
    case .unsupportedLocalBinding(let caseName):
      return
        "case `\(caseName)` uses separate external and local payload names; declare a manual `\(InnoFlowMacro.generatedPathBaseName(from: caseName))CasePath` or add `@InnoFlowCasePathIgnored`"
    }
  }

  var diagnosticID: MessageID {
    switch self {
    case .collision: .init(domain: "InnoFlowMacro", id: "OutputPathCollision")
    case .duplicateLabels: .init(domain: "InnoFlowMacro", id: "OutputPathDuplicateLabels")
    case .unsupportedLocalBinding:
      .init(domain: "InnoFlowMacro", id: "OutputPathUnsupportedLocalBinding")
    }
  }

  var severity: DiagnosticSeverity {
    switch self {
    case .collision: .error
    case .duplicateLabels, .unsupportedLocalBinding: .warning
    }
  }
}
