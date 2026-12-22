// MARK: - OutputKeywordLabelMacroTests.swift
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

/// A generated `Output` path writes its value type where an expression
/// expects a type, `CasePath<Self, (label: T, ...)>(...)`, and reads a tuple
/// element through the value. Neither may depend on what the payload label or
/// a nested type is called. `MacroAcceptedShapeTests` compiles these shapes.
@Suite("Output paths do not depend on payload label or nested type names", .timeLimit(.minutes(5)))
struct OutputKeywordLabelMacroTests {
  @Test("a keyword payload label is escaped in the value type and read by position")
  func keywordLabelsGenerateValidPaths() throws {
    #if canImport(InnoFlowMacros)
      let result = try outputPaths(
        """
        case owner(self: Int, other: Int)
        case made(init: Int, other: Int)
        case kind(class: Int, `func`: Int)
        """)
      #expect(result.diagnostics.map(\.message).isEmpty)
      #expect(result.parses)
      #expect(
        result.source.contains(
          generatedSource("InnoFlowCore::CasePath<Self, (`self`: Int, other: Int)>(")))
      #expect(result.source.contains(".owner(self: value.0, other: value.1)"))
      #expect(result.source.contains("return .some((self: value0, other: value1))"))
      #expect(
        result.source.contains(
          generatedSource("InnoFlowCore::CasePath<Self, (`init`: Int, other: Int)>(")))
      #expect(result.source.contains(".made(init: value.0, other: value.1)"))
      #expect(
        result.source.contains(
          generatedSource("InnoFlowCore::CasePath<Self, (`class`: Int, `func`: Int)>(")))
      #expect(result.source.contains(".kind(class: value.0, func: value.1)"))
    #endif
  }

  @Test("a payload-free case's value type is the empty tuple, whatever Void names")
  func payloadFreeValueTypeIsTheEmptyTuple() throws {
    #if canImport(InnoFlowMacros)
      let result = try outputPaths(
        """
        struct Void {}
        case done
        """)
      #expect(result.diagnostics.map(\.message).isEmpty)
      #expect(
        result.source.contains(
          generatedSource("static let doneCasePath = InnoFlowCore::CasePath<Self, ()>(")))
    #endif
  }

  #if canImport(InnoFlowMacros)
    private struct PathExpansion {
      let source: String
      let diagnostics: [Diagnostic]
      /// Whether every generated member is syntactically valid.
      let parses: Bool
    }

    private func outputPaths(_ members: String) throws -> PathExpansion {
      let declaration = try #require(
        Parser.parse(source: "enum Output {\n\(members)\n}").statements.first?.item.as(
          EnumDeclSyntax.self))
      let context = BasicMacroExpansionContext()
      let attribute = AttributeSyntax(
        attributeName: IdentifierTypeSyntax(name: .identifier("_InnoFlowOutputPaths")))
      let generated = try InnoFlowOutputPathsMacro.expansion(
        of: attribute, providingMembersOf: declaration, in: context
      )
      .map(\.description).joined(separator: "\n")
      return PathExpansion(
        source: generated,
        diagnostics: context.diagnostics,
        parses: !Parser.parse(source: "enum Output {\n\(generated)\n}").hasError
      )
    }
  #endif
}
