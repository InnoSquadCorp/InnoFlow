// MARK: - OptionalPayloadShapeMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

#if canImport(InnoFlowMacros)
  import InnoFlowMacros
#endif

/// The optional-payload warning is about the payload itself being optional,
/// which the payload type's syntax decides. Within 6.x it keeps the spellings
/// 6.0.x warned for (`T?`, `T!`, `Optional<T>` and `Swift.Optional<T>` as
/// written): a declaration 6.0.x accepted without the warning, such as
/// `(Int?)`, stays silent.
@Suite("The optional-payload warning follows the payload's syntax", .timeLimit(.minutes(5)))
struct OptionalPayloadShapeMacroTests {
  @Test(
    "a payload that only returns or contains an optional is not optional",
    arguments: [
      "@Sendable () -> Int?",
      "@Sendable (Int) -> String?",
      "[String: Box.Optional<Int>]",
      "[String: Swift.Optional<Int>]",
      "Box.Optional<Int>",
    ])
  func payloadContainingAnOptionalDoesNotWarn(payload: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try actionPaths("case value(\(payload))")
      #expect(result.diagnostics.map(\.message).isEmpty)
      #expect(result.source.contains("static let valueCasePath"))
    #endif
  }

  @Test(
    "an optional payload keeps its warning",
    arguments: ["Int?", "Int!", "Optional<Int>", "Swift.Optional<Int>", "[Int]?", "(() -> Void)?"])
  func optionalPayloadWarns(payload: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try actionPaths("case value(\(payload))")
      #expect(result.diagnostics.count == 1)
      #expect(
        result.diagnostics.first?.message.hasPrefix("case `value` has an optional payload") == true)
      #expect(result.diagnostics.first?.diagMessage.severity == .warning)
    #endif
  }

  // 6.0.x accepted these without the warning; warning now would break builds
  // that treat warnings as errors, so they wait for a major version.
  @Test(
    "an optional spelling 6.0.x did not warn for stays silent",
    arguments: ["(Int?)", "`Optional`<Int>", "Optional /* wrapped */ <Int>"])
  func unwarnedSpellingStaysSilent(payload: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try actionPaths("case value(\(payload))")
      #expect(result.diagnostics.map(\.message).isEmpty)
    #endif
  }

  #if canImport(InnoFlowMacros)
    private struct PathExpansion {
      let source: String
      let diagnostics: [Diagnostic]
    }

    private func actionPaths(_ cases: String) throws -> PathExpansion {
      let declaration = try #require(
        Parser.parse(source: "enum Action { \(cases) }").statements.first?.item.as(
          EnumDeclSyntax.self))
      let context = BasicMacroExpansionContext()
      let attribute = AttributeSyntax(
        attributeName: IdentifierTypeSyntax(name: .identifier("_InnoFlowActionPaths")))
      let members = try InnoFlowActionPathsMacro.expansion(
        of: attribute, providingMembersOf: declaration, in: context)
      return PathExpansion(
        source: members.map(\.description).joined(separator: "\n"),
        diagnostics: context.diagnostics
      )
    }
  #endif
}
