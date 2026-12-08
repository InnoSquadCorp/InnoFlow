// MARK: - LogicalNameMacroTests.swift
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

// The compiler gives an identifier the same meaning with or without optional
// backticks: `` `phaseManaged`: `` selects the same macro parameter as
// `phaseManaged:`, `` case `setStep` `` declares the case `setStep`, and
// `` `unavailable` `` and `` `DEBUG` `` are the availability kind and the
// compilation flag. Every comparison the macro makes uses that meaning.
@Suite("Macro comparisons use logical names", .timeLimit(.minutes(5)))
struct LogicalNameMacroTests {
  @Test(
    "a backticked phaseManaged label applies the phase map",
    arguments: ["phaseManaged", "`phaseManaged`"])
  func backtickedPhaseManagedAppliesThePhaseMap(label: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try feature(
        attribute: "@InnoFlow(\(label): true)",
        phases: "idle, loading",
        rules: "From(.idle) { On(.load, to: .loading) }"
      )
      #expect(feature.diagnostics.isEmpty)
      #expect(feature.members.contains("body.phaseMap(Self.phaseMap).reduce(into: &state"))
    #endif
  }

  @Test(
    "a backticked phaseManaged label checks the phase-managed contract",
    arguments: ["phaseManaged", "`phaseManaged`"])
  func backtickedPhaseManagedChecksTheContract(label: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try feature(
        attribute: "@InnoFlow(\(label): true)", phases: "idle", rules: nil)
      #expect(feature.diagnostics.count == 1)
      #expect(
        feature.diagnostics.first?.diagMessage.diagnosticID
          == MessageID(domain: "InnoFlowMacro", id: "PhaseManagedMissingStaticPhaseMap"))
      #expect(feature.members.isEmpty)
    #endif
  }

  @Test(
    "a backticked strictPhaseTotality label makes a missing phase an error",
    arguments: ["strictPhaseTotality", "`strictPhaseTotality`"])
  func backtickedStrictPhaseTotalityIsStrict(label: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try feature(
        attribute: "@InnoFlow(phaseManaged: true, \(label): true)",
        phases: "idle, loading, orphan",
        rules: "From(.idle) { On(.load, to: .loading) }"
      )
      #expect(feature.diagnostics.count == 1)
      #expect(
        feature.diagnostics.first?.diagMessage.diagnosticID
          == MessageID(domain: "InnoFlowMacro", id: "StrictPhaseUnreferencedCase"))
      #expect(feature.diagnostics.first?.diagMessage.severity == .error)
    #endif
  }

  @Test(
    "a backticked label with a non-literal value is still rejected",
    arguments: [
      ("`phaseManaged`: isManaged", "PhaseManagedArgumentMustBeLiteral"),
      ("phaseManaged: true, `strictPhaseTotality`: isStrict", "StrictPhaseTotalityMustBeLiteral"),
    ])
  func backtickedNonLiteralArgumentsAreRejected(arguments: String, diagnosticID: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try feature(
        attribute: "@InnoFlow(\(arguments))",
        phases: "idle, loading",
        rules: "From(.idle) { On(.load, to: .loading) }"
      )
      #expect(feature.diagnostics.count == 1)
      #expect(
        feature.diagnostics.first?.diagMessage.diagnosticID
          == MessageID(domain: "InnoFlowMacro", id: diagnosticID))
    #endif
  }

  @Test(
    "a backticked setter case or field satisfies @BindableField",
    arguments: [
      ("@BindableField var step = 1", "case `setStep`(Int)"),
      ("@BindableField var `step` = 1", "case setStep(Int)"),
      ("@BindableField var `step` = 1", "case `_setStep`(Int)"),
    ])
  func backtickedSetterSatisfiesBindableField(field: String, setter: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try bindableFeature(field: field, cases: setter)
      #expect(feature.diagnostics.isEmpty)
    #endif
  }

  @Test("a missing setter for a backticked field names and adds the plain setter")
  func missingSetterForBacktickedFieldIsSpelledLogically() throws {
    #if canImport(InnoFlowMacros)
      let feature = try bindableFeature(field: "@BindableField var `default` = 1", cases: "case go")
      #expect(feature.diagnostics.count == 1)
      let diagnostic = try #require(feature.diagnostics.first)
      #expect(diagnostic.message.contains("`@BindableField var default`"))
      #expect(diagnostic.message.contains("`case setDefault(Int)`"))
      let fixIt = try #require(diagnostic.fixIts.first)
      #expect(fixIt.message.message == "Add `case setDefault(Int)` to `Action`")
      let replacement = try #require(fixIt.changes.first)
      guard case .replace(_, let newNode) = replacement else {
        Issue.record("expected a node replacement")
        return
      }
      #expect(newNode.description.contains("case setDefault(Int)"))
      #expect(!Parser.parse(source: newNode.description).hasError)
    #endif
  }

  @Test("a backticked unavailable kind leaves the case without a path", arguments: [false, true])
  func backtickedUnavailableKindIsUnavailable(output: Bool) throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        """
        enum Paths {
          case plain(Int)
          @available(*, `unavailable`)
          case removed(Int)
          #if canImport(Swift)
            @available(*, `unavailable`)
            case conditionallyRemoved(_ value: Int)
          #endif
        }
        """,
        output: output
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.source.contains("static let plainCasePath"))
      #expect(!result.source.contains("emoved"))
    #endif
  }

  // `` `DEBUG` `` is the flag `DEBUG`, so these cases are exclusive. Read as
  // two different flags they could be active together and would collide.
  @Test(
    "a backticked compilation condition is the same condition",
    arguments: [("`DEBUG`", "!DEBUG"), ("os(`macOS`)", "!os(macOS)"), ("DEBUG", "!`DEBUG`")])
  func backtickedConditionIsTheSameCondition(condition: String, complement: String) throws {
    #if canImport(InnoFlowMacros)
      for output in [false, true] {
        let result = try paths(
          """
          enum Paths {
            #if \(condition)
              case value(Int)
            #endif
            #if \(complement)
              case _value(String)
            #endif
          }
          """,
          output: output
        )
        #expect(result.diagnostics.isEmpty)
        #expect(result.parses)
        #expect(result.source.components(separatedBy: "static let valueCasePath").count == 3)
      }
    #endif
  }

  @Test(
    "an explicit reduce over a backticked State still offers its repair",
    arguments: ["inout State", "inout `State`", "inout /* state */ State"])
  func explicitReduceRepairMatchesTheLogicalStateType(parameterType: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(
        """
        @InnoFlow
        struct Legacy {
          struct State {}
          enum Action { case go }
          func reduce(into state: \(parameterType), action: Action) -> EffectTask<Action> {
            return .none
          }
        }
        """)
      #expect(feature.diagnostics.count == 1)
      #expect(
        feature.diagnostics.first?.fixIts.map(\.message.message)
          == ["replace explicit reduce with body-based reducer composition"])
    #endif
  }

  // `` `_` `` is a label named `_`, not the wildcard: a call must spell it.
  @Test("an escaped underscore label is spelled where the path constructs the case")
  func escapedUnderscoreLabelIsSpelled() throws {
    #if canImport(InnoFlowMacros)
      let result = try paths(
        "enum Output { case single(`_`: Int), pair(`_`: Int, second: Int), plain(_: Int) }",
        output: true
      )
      #expect(result.diagnostics.isEmpty)
      #expect(result.parses)
      #expect(result.source.contains(".single(`_`: value)"))
      #expect(result.source.contains(".pair(`_`: value.`_`, second: value.second)"))
      #expect(result.source.contains(".plain(value)"))
    #endif
  }

  #if canImport(InnoFlowMacros)
    private struct FeatureExpansion {
      let members: String
      let diagnostics: [Diagnostic]
    }

    /// The `reduce` member and every diagnostic `@InnoFlow` produces for a
    /// phase-managed feature; `rules` is `nil` for a feature without a
    /// static `phaseMap`.
    private func feature(attribute: String, phases: String, rules: String?) throws
      -> FeatureExpansion
    {
      let phaseMap = rules.map {
        "static var phaseMap: PhaseMap<State, Action, State.Phase> { PhaseMap(\\.phase) { \($0) } }"
      }
      return try expand(
        """
        \(attribute)
        struct Feature {
          struct State {
            enum Phase { case \(phases) }
            var phase: Phase = .idle
          }
          enum Action { case load }
          \(phaseMap ?? "")
          var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }
        }
        """)
    }

    private func bindableFeature(field: String, cases: String) throws -> FeatureExpansion {
      try expand(
        """
        @InnoFlow
        struct Feature {
          struct State {
            \(field)
          }
          enum Action {
            \(cases)
          }
          var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }
        }
        """)
    }

    private func expand(_ source: String) throws -> FeatureExpansion {
      let declaration = try #require(
        Parser.parse(source: source).statements.first?.item.as(StructDeclSyntax.self))
      let attribute = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
      let context = BasicMacroExpansionContext()
      _ = try InnoFlowMacro.expansion(
        of: attribute,
        attachedTo: declaration,
        providingExtensionsOf: IdentifierTypeSyntax(name: declaration.name),
        conformingTo: [],
        in: context
      )
      let members = try InnoFlowMacro.expansion(
        of: attribute, providingMembersOf: declaration, in: context)
      return FeatureExpansion(
        members: members.map(\.description).joined(separator: "\n"),
        diagnostics: context.diagnostics
      )
    }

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
