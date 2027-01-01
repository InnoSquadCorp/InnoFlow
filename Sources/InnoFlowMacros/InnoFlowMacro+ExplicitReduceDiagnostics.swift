// MARK: - InnoFlowMacro+ExplicitReduceDiagnostics.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

extension InnoFlowMacro {
  static func diagnoseExplicitReduceIfNeeded(
    in declaration: StructDeclSyntax,
    anchoredAt anchor: some SyntaxProtocol,
    context: some MacroExpansionContext
  ) -> Bool {
    guard let reduceFunction = findReduceFunction(in: declaration) else {
      return false
    }

    let diagnostic = explicitReduceDiagnostic(
      anchoredAt: anchor,
      reduceFunction: reduceFunction,
      in: declaration,
      hasBodyProperty: findBodyProperty(in: declaration) != nil,
      hasOutput: hasNestedType(named: "Output", in: declaration)
    )
    context.diagnose(diagnostic)
    return true
  }

  private static func explicitReduceDiagnostic(
    anchoredAt anchor: some SyntaxProtocol,
    reduceFunction: FunctionDeclSyntax,
    in declaration: StructDeclSyntax,
    hasBodyProperty: Bool,
    hasOutput: Bool
  ) -> Diagnostic {
    let message = InnoFlowMacroMessage.explicitReduceUnsupported(
      outputName: hasOutput ? "Output" : "Never")

    guard !hasBodyProperty,
      isCanonicalReduceFunction(reduceFunction, in: declaration),
      let effectOutput = canonicalReduceOutput(
        reduceFunction.signature.returnClause?.type, hasOutput: hasOutput, in: declaration),
      let replacement = bodyReplacement(
        for: reduceFunction, hasOutput: hasOutput, effectOutput: effectOutput)?
        .with(\.leadingTrivia, reduceFunction.leadingTrivia)
        .with(\.trailingTrivia, reduceFunction.trailingTrivia)
    else {
      return Diagnostic(node: anchor, message: message)
    }

    return Diagnostic(
      node: anchor,
      message: message,
      fixIt: .replace(
        message: InnoFlowMacroFixIt.replaceExplicitReduce,
        oldNode: reduceFunction,
        newNode: replacement
      )
    )
  }

  /// The modifiers the repair carries onto `body`: the access level.
  private static let repairableModifiers: [TokenKind] = [
    .keyword(.public), .keyword(.package), .keyword(.internal), .keyword(.fileprivate),
    .keyword(.private),
  ]

  private static func isCanonicalReduceFunction(
    _ function: FunctionDeclSyntax,
    in declaration: StructDeclSyntax
  ) -> Bool {
    // Like `innoflow-migrate`, the repair keeps the access level and nothing
    // else. An attribute or another modifier (`@MainActor`, `nonisolated`,
    // `@inlinable`) describes the witness, which the macro synthesizes
    // without it, so moving it onto `body` would change the feature; such a
    // method is left to its author. So is one with generic parameters or a
    // `where` clause of its own, or with a parameter that has a default value
    // or an attribute: `body` has no place for them, and the statements the
    // repair moves may depend on them.
    guard logicalIdentifier(function.name) == "reduce",
      function.attributes.isEmpty,
      function.modifiers.allSatisfy({ repairableModifiers.contains($0.name.tokenKind) }),
      function.genericParameterClause == nil,
      function.genericWhereClause == nil,
      function.signature.effectSpecifiers == nil,
      let body = function.body,
      !body.statements.isEmpty
    else {
      return false
    }

    let parameters = Array(function.signature.parameterClause.parameters)
    guard parameters.count == 2,
      parameters.allSatisfy({ $0.defaultValue == nil && $0.attributes.isEmpty })
    else { return false }
    guard isCanonicalIntoParameter(parameters[0], in: declaration),
      isCanonicalActionParameter(parameters[1], in: declaration)
    else {
      return false
    }

    return true
  }

  // The types may be spelled as `findReduceFunction` reads them: `State`,
  // `Self.State`, `Feature.State` or a typealias the feature declares. The
  // repaired `Reduce` closure takes the same types.
  private static func isCanonicalIntoParameter(
    _ parameter: FunctionParameterSyntax,
    in declaration: StructDeclSyntax
  ) -> Bool {
    guard logicalIdentifier(parameter.firstName) == "into",
      parameter.secondName.map(logicalIdentifier) == "state",
      let state = parameterType(parameter.type, isInout: true),
      // `inout` and nothing else: no other specifier or attribute.
      tokenCount(parameter.type) == tokenCount(state) + 1
    else {
      return false
    }

    return namesFeatureMember("State", state, of: declaration)
  }

  private static func isCanonicalActionParameter(
    _ parameter: FunctionParameterSyntax,
    in declaration: StructDeclSyntax
  ) -> Bool {
    guard logicalIdentifier(parameter.firstName) == "action",
      parameter.secondName == nil
    else {
      return false
    }

    return namesFeatureMember("Action", parameter.type, of: declaration)
  }

  private static func tokenCount(_ node: some SyntaxProtocol) -> Int {
    node.tokens(viewMode: .sourceAccurate).reduce(0) { count, _ in count + 1 }
  }

  private static func canonicalReduceOutput(
    _ type: TypeSyntax?,
    hasOutput: Bool,
    in declaration: StructDeclSyntax
  ) -> String? {
    guard let identifier = type?.as(IdentifierTypeSyntax.self),
      let genericArguments = identifier.genericArgumentClause
    else { return nil }
    let arguments = Array(genericArguments.arguments)
    guard let first = arguments.first?.argument.as(TypeSyntax.self),
      namesFeatureMember("Action", first, of: declaration)
    else { return nil }
    if logicalIdentifier(identifier.name) == "EffectTask", arguments.count == 1 {
      return "Never"
    }
    guard logicalIdentifier(identifier.name) == "ReducerEffect", arguments.count == 2,
      let output = arguments[1].argument.as(TypeSyntax.self)
    else { return nil }
    if let never = output.as(IdentifierTypeSyntax.self), never.genericArgumentClause == nil,
      logicalIdentifier(never.name) == "Never"
    {
      return "Never"
    }
    return hasOutput && namesFeatureMember("Output", output, of: declaration) ? "Output" : nil
  }

  private static func bodyReplacement(
    for function: FunctionDeclSyntax,
    hasOutput: Bool,
    effectOutput: String
  ) -> VariableDeclSyntax? {
    guard let body = function.body else { return nil }
    guard !containsMultilineStringLiteral(body.statements) else {
      return nil
    }

    let declarationIndent = trailingIndent(in: function.leadingTrivia.description)
    let reducerIndent = declarationIndent + "    "
    let statementIndent = reducerIndent + "    "
    let renderedStatements = indentReduceBody(body, prefix: statementIndent)
    let outputName = hasOutput ? "Output" : "Never"
    let accessPrefix = function.modifiers.map { "\($0.name.text) " }.joined()
    // A legacy EffectTask explicitly cannot emit Output. Keep that closure's
    // inferred type intact and lift it instead of rewriting its return values.
    let promotesOutput = hasOutput && effectOutput == "Never"
    let reducerName = promotesOutput ? "Reduce<State, Action, Never>" : "Reduce"
    let promotion = promotesOutput ? "\n\(reducerIndent).promoteOutput(to: Output.self)" : ""
    return try? VariableDeclSyntax(
      """
      \(raw: accessPrefix)var body: some Reducer<State, Action, \(raw: outputName)> {
      \(raw: reducerIndent)\(raw: reducerName) { state, action in
      \(raw: renderedStatements)
      \(raw: reducerIndent)}\(raw: promotion)
      \(raw: declarationIndent)}
      """
    )
  }

  private static func containsMultilineStringLiteral(_ items: CodeBlockItemListSyntax) -> Bool {
    items.description.contains("\"\"\"")
  }

  /// The statements of `body`, indented by `prefix` instead of the
  /// indentation they share, with the comments of the body.
  ///
  /// A statement carries the comments in front of it. A comment behind the
  /// opening brace or in front of the closing one belongs to no statement, so
  /// it moves over too: the first as a line of its own in front of the
  /// statements, the second behind them.
  private static func indentReduceBody(_ body: CodeBlockSyntax, prefix: String) -> String {
    func lines(_ source: String) -> [String] {
      guard !source.allSatisfy(\.isWhitespace) else { return [] }
      return
        source
        .trimmingCharacters(in: .newlines)
        .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .map(String.init)
    }
    func indentation(of line: String) -> Int {
      line.prefix { $0.isWhitespace }.count
    }

    let statementLines = body.statements.flatMap { lines($0.description) }
    let commonIndent =
      statementLines
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      .map(indentation(of:))
      .min() ?? 0
    func indented(_ line: String) -> String {
      guard !line.trimmingCharacters(in: .whitespaces).isEmpty else {
        return prefix
      }
      return prefix + line.dropFirst(min(commonIndent, indentation(of: line)))
    }

    let openingComment = lines(body.leftBrace.trailingTrivia.description).map {
      prefix + $0.drop(while: \.isWhitespace)
    }
    // The indentation of the closing brace follows the comment in front of it.
    var closingTrivia = body.rightBrace.leadingTrivia.description
    while closingTrivia.last?.isWhitespace == true {
      closingTrivia.removeLast()
    }
    let closingComment = lines(closingTrivia).map(indented)

    return (openingComment + statementLines.map(indented) + closingComment)
      .joined(separator: "\n")
  }

  private static func trailingIndent(in trivia: String) -> String {
    // A block comment can end on the declaration's line. Only copy the
    // leading whitespace of that line, including after a CRLF.
    let line =
      trivia.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
    return String(line.prefix { $0 == " " || $0 == "\t" })
      .replacingOccurrences(of: "\t", with: "    ")
  }
}

enum InnoFlowMacroMessage: DiagnosticMessage {
  case explicitReduceUnsupported(outputName: String)

  var message: String {
    switch self {
    case .explicitReduceUnsupported(let outputName):
      return
        "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, \(outputName)>` instead"
    }
  }

  var diagnosticID: MessageID {
    switch self {
    case .explicitReduceUnsupported:
      return .init(domain: "InnoFlowMacro", id: "ExplicitReduceUnsupported")
    }
  }

  var severity: DiagnosticSeverity {
    .error
  }
}

enum InnoFlowMacroFixIt: FixItMessage {
  case replaceExplicitReduce

  var message: String {
    switch self {
    case .replaceExplicitReduce:
      return "replace explicit reduce with body-based reducer composition"
    }
  }

  var fixItID: MessageID {
    switch self {
    case .replaceExplicitReduce:
      return .init(domain: "InnoFlowMacro", id: "ReplaceExplicitReduce")
    }
  }
}
