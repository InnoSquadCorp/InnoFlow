// MARK: - SourceCompatibilityMacroTests.swift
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

// 6.0.x synthesized no path for an `Action` case inside `#if`, for an
// `Action` case written `(_ name: Payload)`, or for an `Output` case with a
// `_ name:` payload, and it compiled those declarations. 6.1 synthesizes
// them, but a path it adds must never turn such a declaration into one that
// fails to compile: the path is left out, without a diagnostic, wherever it
// could. The shapes 6.0.x already synthesized keep their diagnostics.
@Suite(
  "Paths 6.0.x did not synthesize never break a declaration it compiled", .timeLimit(.minutes(5)))
struct SourceCompatibilityMacroTests {
  @Test(
    "an Action case inside #if yields its name to a case declared in the enum body",
    arguments: [
      """
      enum Action {
        case child(Int)
        #if DEBUG
          case _child(String)
        #endif
      }
      """,
      """
      enum Action {
        #if DEBUG
          case _child(String)
        #endif
        case child(Int)
      }
      """,
    ])
  func conditionalCaseYieldsToBodyCase(source: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(source, output: false)
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(result.source.components(separatedBy: "static let childCasePath").count == 2)
      #expect(result.source.contains("CasePath<Self, Int>"))
      #expect(!result.source.contains("CasePath<Self, String>"))
      #expect(!result.source.contains("#if DEBUG"))
    #endif
  }

  @Test(
    "a new Action path is left out where a member already takes its name",
    arguments: [
      "#if DEBUG\n  case child(Int)\n#endif\nstatic func childCasePath() {}",
      "case child(_ value: Int)\nstatic func childCasePath() {}",
      "case child(_ value: Int)\nstruct childCasePath {}",
      "case child(_ value: Int)\ncase childCasePath",
      "case child(_ value: Int)\ncase _child(Int)",
      "case _child(Int)\ncase child(_ value: Int)",
      "#if DEBUG\n  case rows(id: Int, action: Int)\n#endif\ntypealias rowsActionPath = Int",
    ])
  func newActionPathYieldsToATakenName(members: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths("enum Action {\n\(members)\n}", output: false)
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      // A remaining path belongs to the case 6.0.x synthesized, if any.
      #expect(!result.source.contains(".child("))
      #expect(!result.source.contains(".rows("))
    #endif
  }

  @Test("two new Action paths with one name: the first is kept, the second left out")
  func secondNewActionPathWithTheSameNameIsLeftOut() throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        """
        enum Action {
          #if FLAG_A
            case child(Int)
          #endif
          #if FLAG_B
            case _child(String)
          #endif
        }
        """,
        output: false
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(result.source.components(separatedBy: "static let childCasePath").count == 2)
      #expect(result.source.contains("#if FLAG_A\nstatic let childCasePath"))
      #expect(!result.source.contains("FLAG_B"))
    #endif
  }

  // Availability in a language-mode domain, and `obsoleted:` in any domain,
  // depends on settings the macro cannot see. A path carrying the copied
  // attribute still cannot reference a case such availability removes.
  @Test(
    "a new path is left out when its case's availability cannot be evaluated",
    arguments: [
      "@available(swift, introduced: 7.0)",
      "@available(swift, obsoleted: 5.0)",
      "@available(swift 7)",
      "@available(`swift`, introduced: 7.0)",
      "@available(swift, unavailable)",
      "@available(_PackageDescription, introduced: 5.9)",
      "@available(macOS, obsoleted: 14.0)",
      "#if DEBUG\n  @available(swift, introduced: 7.0)\n#endif",
    ])
  func newPathWithUnevaluableAvailabilityIsLeftOut(availability: String) throws {
    #if canImport(InnoFlowMacros)
      let actionShapes = [
        "\(availability)\ncase future(_ value: Int)",
        "#if canImport(Swift)\n\(availability)\ncase future(Int)\n#endif",
        "#if canImport(Swift)\n\(availability)\ncase future(id: Int, action: Int)\n#endif",
      ]
      for shape in actionShapes {
        let result = try paths("enum Action {\ncase plain(Int)\n\(shape)\n}", output: false)
        #expect(result.diagnostics.isEmpty, "\(shape)")
        #expect(result.parses)
        #expect(result.source.contains("static let plainCasePath"))
        #expect(!result.source.contains("future"), "\(shape)")
      }
      let outputShapes = [
        "\(availability)\ncase future(_ value: Int)",
        "\(availability)\ncase future(_ value: Int, label: String)",
      ]
      for shape in outputShapes {
        let result = try paths("enum Output {\ncase plain(Int)\n\(shape)\n}", output: true)
        #expect(result.diagnostics.isEmpty, "\(shape)")
        #expect(result.parses)
        #expect(result.source.contains("static let plainCasePath"))
        #expect(!result.source.contains("future"), "\(shape)")
      }
    #endif
  }

  @Test("a new path is left out when a payload is @autoclosure")
  func newPathWithAutoclosurePayloadIsLeftOut() throws {
    #if canImport(InnoFlowMacros)
      let action = try paths(
        """
        enum Action {
          case lazy(_ value: @autoclosure @Sendable () -> Int)
          #if canImport(Swift)
            case deferred(@autoclosure @Sendable () -> Int)
          #endif
        }
        """,
        output: false
      )
      #expect(action.diagnostics.isEmpty)
      #expect(action.source.isEmpty)
      let output = try paths(
        "enum Output { case lazy(_ value: @autoclosure @Sendable () -> Int, label: Int) }",
        output: true
      )
      #expect(output.diagnostics.isEmpty)
      #expect(output.source.isEmpty)
    #endif
  }

  // Availability the macro can carry over keeps a new path, exactly as
  // before this rule: only the settings it cannot see leave a path out.
  @Test("a new path still carries availability the macro can copy")
  func newPathKeepsCopyableAvailability() throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        """
        enum Action {
          #if canImport(Swift)
            @available(swift, deprecated: 5.0)
            @available(macOS, deprecated: 10.15, message: "Use plain")
            case old(Int)
          #endif
          @available(iOS, unavailable)
          case named(_ value: Int)
        }
        """,
        output: false
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(
        result.source.contains(
          """
          @available(swift, deprecated: 5.0)
          @available(macOS, deprecated: 10.15, message: "Use plain")
          static let oldCasePath
          """))
      #expect(result.source.contains("@available(iOS, unavailable)\nstatic let namedCasePath"))
    #endif
  }

  // Controls: a shape 6.0.x synthesized keeps today's behavior, including
  // the diagnostics 6.0.x reported for it.
  @Test(
    "a path 6.0.x synthesized still diagnoses a collision",
    arguments: [
      "case child(Int)\ncase _child(Int)",
      "case child(Int)\nstatic func childCasePath() {}",
      "case rows(id: Int, action: Int)\nstruct rowsActionPath {}",
    ])
  func legacyActionPathStillDiagnosesACollision(members: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths("enum Action {\n\(members)\n}", output: false)
      #expect(result.diagnostics.count == 1)
      #expect(result.diagnostics.first?.diagMessage.severity == .error)
      #expect(result.diagnostics.first?.message.contains("collides") == true)
    #endif
  }

  // 6.0.x checked the path of a shape it synthesized only against members
  // declared directly in the enum body. Swift accepts many members of the
  // same base name next to a `static let` (a function with parameters, a
  // case with a payload), and where a member inside `#if` really conflicts
  // the compiler reports it in that configuration, as it did for 6.0.x.
  @Test(
    "a path 6.0.x synthesized is not blocked by a member declared inside #if",
    arguments: [
      "case child(Int)\n#if DEBUG\n  static func childCasePath(x: Int) -> Int { x }\n#endif",
      "case child(Int)\n#if DEBUG\n  case childCasePath(String)\n#endif",
      "case child(Int)\n#if DEBUG\n  static func childCasePath() {}\n#endif",
      "case child(Int)\n#if os(iOS)\n  struct childCasePath {}\n#endif",
      "case rows(id: Int, action: Int)\n#if DEBUG\n  case rowsActionPath(Int)\n#endif",
    ])
  func legacyActionPathIgnoresConditionalMembers(members: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths("enum Action {\n\(members)\n}", output: false)
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      // Emitted unconditionally, as 6.0.x emitted it.
      #expect(
        result.source.hasPrefix("static let childCasePath = InnoFlowCore.CasePath<Self, Int>(")
          || result.source.hasPrefix(
            "static let rowsActionPath = InnoFlowCore.CollectionActionPath<Self, Int, Int>(")
      )
    #endif
  }

  // 6.0.x analyzed members inside `#if` for `Output` and reported collisions
  // there, so `Output` keeps that diagnostic.
  @Test("an Output path still diagnoses a member declared inside an overlapping #if")
  func outputPathStillDiagnosesConditionalMembers() throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        "enum Output {\ncase child(Int)\n#if DEBUG\n  static func childCasePath() {}\n#endif\n}",
        output: true
      )
      #expect(result.diagnostics.count == 1)
      #expect(result.diagnostics.first?.message.contains("`childCasePath` collides") == true)
    #endif
  }

  // A static stored property is the manual-path signal by name, whatever
  // pattern binds the name.
  @Test(
    "a static property bound in a tuple pattern takes the path's name",
    arguments: [
      "static let (childCasePath, other) = (makePath(), 2)",
      "static let ((other, childCasePath), _) = ((1, makePath()), 3)",
    ])
  func tuplePatternPropertyTakesThePathName(property: String) throws {
    #if canImport(InnoFlowMacros)
      let shapes = [
        (false, "case child(Int)"),
        (false, "case child(_ value: Int)"),
        (false, "#if DEBUG\n  case child(Int)\n#endif"),
        (true, "case child(Int)"),
        (true, "case child(_ value: Int)"),
      ]
      for (output, shape) in shapes {
        let result = try paths("enum Paths {\n\(shape)\n\(property)\n}", output: output)
        #expect(result.diagnostics.isEmpty, "\(shape)")
        #expect(result.source.isEmpty, "\(shape)")
      }
    #endif
  }

  // A type named `CasePath` visible from the enum, nested in the feature or
  // exported by another library, cannot capture a qualified name.
  @Test("generated code names runtime types through their module")
  func generatedCodeQualifiesRuntimeTypes() throws {
    #if canImport(InnoFlowMacros)
      let action = try paths(
        """
        enum Action {
          case child(Int)
          case named(_ value: Int)
          case rows(id: Int, action: Int)
        }
        """,
        output: false
      )
      let output = try paths("enum Output { case done, value(Int) }", output: true)
      for source in [action.source, output.source] {
        #expect(!source.isEmpty)
        let unqualified = source.replacingOccurrences(of: "InnoFlowCore.CasePath<", with: "")
          .replacingOccurrences(of: "InnoFlowCore.CollectionActionPath<", with: "")
        #expect(!unqualified.contains("CasePath<"))
        #expect(!unqualified.contains("CollectionActionPath<"))
      }
      #expect(action.source.contains("InnoFlowCore.CollectionActionPath<Self, Int, Int>("))
    #endif
  }

  @Test("a path 6.0.x synthesized keeps a copy of availability the macro cannot evaluate")
  func legacyPathKeepsUnevaluableAvailability() throws {
    #if canImport(InnoFlowMacros)
      for output in [false, true] {
        let result = try paths(
          """
          enum Paths {
            @available(swift, introduced: 7.0)
            case child(Int)
          }
          """,
          output: output
        )
        #expect(result.diagnostics.isEmpty)
        #expect(
          result.source.contains("@available(swift, introduced: 7.0)\nstatic let childCasePath"))
      }
    #endif
  }

  // 6.0.x already reserved the name of an `Output` case with a `_ name:`
  // payload and reported a collision, so that diagnostic stays.
  @Test(
    "an Output case with a local payload name still diagnoses a collision",
    arguments: [
      "case child(_ value: Int)\ncase _child(Int)",
      "case child(_ value: Int)\nstatic func childCasePath() {}",
    ])
  func outputLocalNameStillDiagnosesACollision(members: String) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths("enum Output {\n\(members)\n}", output: true)
      #expect(result.diagnostics.count == 1)
      #expect(result.diagnostics.first?.diagMessage.severity == .error)
      #expect(result.diagnostics.first?.message.contains("`childCasePath` collides") == true)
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
