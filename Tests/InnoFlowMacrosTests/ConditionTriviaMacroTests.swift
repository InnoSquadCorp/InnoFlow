// MARK: - ConditionTriviaMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

#if canImport(InnoFlowMacros)
  import InnoFlowMacros
#endif

// A compilation condition may span lines and carry comments. Every condition
// the macro writes into generated code — an exclusion around a path, a
// mirrored `#if` around a path, a mirrored `#if` around a copied attribute —
// is built from the condition's syntax, on one line and without comments.
// Joining the source of a condition that holds a line comment onto one line
// once produced `#if !(((DEBUG  // debug builds) || (INTERNAL_BUILD)))`,
// which parses in no configuration.
@Suite("Generated compilation conditions carry no comments", .timeLimit(.minutes(5)))
struct ConditionTriviaMacroTests {
  private static let commentedCondition = """
    (DEBUG  // debug builds
      || INTERNAL_BUILD)
    """

  @Test(
    "a manual path under a commented condition excludes the helper under that condition",
    arguments: [false, true])
  func manualPathUnderCommentedCondition(output: Bool) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        """
        enum Paths {
          case child(Int)
          #if \(Self.commentedCondition)
            static let childCasePath = makePath()
          #endif
        }
        """,
        output: output
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(
        result.source.hasPrefix("#if !(((DEBUG) || (INTERNAL_BUILD)))\nstatic let childCasePath"))
      #expect(!result.source.contains("//"))
      #expect(!result.source.contains("debug builds"))
    #endif
  }

  @Test(
    "a conditional ignore or unavailability under a commented condition excludes the helper",
    arguments: [
      "@InnoFlowCasePathIgnored", "@available(*, unavailable)",
    ])
  func conditionalAttributeUnderCommentedCondition(attribute: String) throws {
    #if canImport(InnoFlowMacros)
      for output in [false, true] {
        let result = try paths(
          """
          enum Paths {
            #if \(Self.commentedCondition)
              \(attribute)
            #endif
            case child(Int)
          }
          """,
          output: output
        )
        #expect(result.diagnostics.isEmpty)
        #expect(result.parses)
        #expect(result.source.hasPrefix("#if !(((DEBUG) || (INTERNAL_BUILD)))\n"))
        #expect(result.source.contains("static let childCasePath"))
        // A conditional availability attribute is also mirrored onto the
        // helper; that mirror is one line as well.
        if attribute.hasPrefix("@available") {
          #expect(
            result.source.contains(
              "\n#if (DEBUG || INTERNAL_BUILD)\n@available(*, unavailable)\n#endif\n"))
        }
        #expect(!result.source.contains("//"))
      }
    #endif
  }

  @Test(
    "a case and a copied attribute under a commented condition keep a one-line mirror",
    arguments: [false, true])
  func mirroredConditionsAreOneLine(output: Bool) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        """
        enum Paths {
          #if \(Self.commentedCondition)
            case child(Int)
          #endif
          #if (os(macOS)  // a line comment is not part of the condition
            || /* nor is a block comment */ os(iOS))
            @available(macOS, deprecated: 10.15)
          #endif
          case other(Int)
        }
        """,
        output: output
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(result.source.hasPrefix("#if (DEBUG || INTERNAL_BUILD)\nstatic let childCasePath"))
      #expect(
        result.source.contains(
          """
          #if (os(macOS) || os(iOS))
          @available(macOS, deprecated: 10.15)
          #endif
          static let otherCasePath
          """))
      #expect(!result.source.contains("//"))
      #expect(!result.source.contains("/*"))
    #endif
  }

  // A comment may hold the characters the condition model reads as
  // structure. Its contents are trivia and never reach the analysis.
  @Test("a comment that holds operators and parentheses does not change the analysis")
  func commentContentsDoNotChangeTheAnalysis() throws {
    #if canImport(InnoFlowMacros)
      for output in [false, true] {
        let result = try paths(
          """
          enum Paths {
            case child(Int)
            #if DEBUG /* ( || ) && ! */ || INTERNAL_BUILD  // ) (
              static let childCasePath = makePath()
            #endif
            #if DEBUG /* || RELEASE */
              case _twin(Int)
            #endif
            #if !DEBUG  // && DEBUG
              case twin(String)
            #endif
          }
          """,
          output: output
        )
        // `_twin` and `twin` are exclusive: the comment that mentions another
        // flag is not part of either condition.
        #expect(result.diagnostics.isEmpty)
        #expect(result.parses)
        #expect(
          result.source.hasPrefix("#if !(((DEBUG) || (INTERNAL_BUILD)))\nstatic let childCasePath"))
        #expect(result.source.components(separatedBy: "static let twinCasePath").count == 3)
        #expect(!result.source.contains("RELEASE"))
      }
    #endif
  }

  // `A || B && C` means `A || (B && C)`. Read as `(A || B) && C`, the first
  // case would exclude the second, which holds when `A` holds and `C` does
  // not, and the two helpers would no longer collide.
  @Test("an unparenthesized || binds more loosely than &&")
  func disjunctionBindsMoreLooselyThanConjunction() throws {
    #if canImport(InnoFlowMacros)
      let overlapping = try paths(
        """
        enum Output {
          #if A || B && C
            case value(Int)
          #endif
          #if A && !C
            case _value(Int)
          #endif
        }
        """,
        output: true
      )
      #expect(overlapping.diagnostics.count == 1)
      #expect(overlapping.diagnostics.first?.message.contains("`valueCasePath` collides") == true)

      let manual = try paths(
        """
        enum Output {
          case value(Int)
          #if A || B && C
            static let valueCasePath = makePath()
          #endif
        }
        """,
        output: true
      )
      #expect(manual.diagnostics.isEmpty)
      #expect(manual.parses)
      #expect(manual.source.hasPrefix("#if !(((A) || ((B) && (C))))\n"))
    #endif
  }

  #if canImport(InnoFlowMacros)
    private struct PathExpansion {
      let source: String
      let diagnostics: [Diagnostic]
      /// Whether every generated member is syntactically valid.
      let parses: Bool
    }

    private func paths(_ source: String, output: Bool) throws -> PathExpansion {
      let declaration = try #require(
        Parser.parse(source: source).statements.first?.item.as(EnumDeclSyntax.self))
      let context = BasicMacroExpansionContext()
      let attribute = AttributeSyntax(
        attributeName: IdentifierTypeSyntax(name: .identifier("PathMacro")))
      let members =
        try output
        ? InnoFlowOutputPathsMacro.expansion(
          of: attribute, providingMembersOf: declaration, in: context)
        : InnoFlowActionPathsMacro.expansion(
          of: attribute, providingMembersOf: declaration, in: context)
      let generated = members.map(\.description).joined(separator: "\n")
      return PathExpansion(
        source: generated,
        diagnostics: context.diagnostics,
        parses: !Parser.parse(source: "enum Paths {\n\(generated)\n}").hasError
      )
    }
  #endif
}
