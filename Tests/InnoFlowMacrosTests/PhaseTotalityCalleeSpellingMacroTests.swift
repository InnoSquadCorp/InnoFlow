// MARK: - PhaseTotalityCalleeSpellingMacroTests.swift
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

/// Phase totality reads `From` and `On` the way the child-domain rule reads
/// `Scope`: `Name(...)`, `Name<...>(...)`, `Name.init(...)` and a module
/// qualifier all name the same rule. Each rule below is the only reference to
/// `.loaded`, so a spelling the pass misses reports that case.
@Suite("Phase totality reads every spelling of From and On", .timeLimit(.minutes(5)))
struct PhaseTotalityCalleeSpellingMacroTests {
  @Test(
    "a From rule references its source phase in every spelling",
    arguments: [
      "From<State, Action, State.Phase>(.loaded) { On(.load, to: .loading) }",
      "From.init(.loaded) { On(.load, to: .loading) }",
      "From<State, Action, State.Phase>.init(.loaded) { On(.load, to: .loading) }",
      "InnoFlowCore.From(.loaded) { On(.load, to: .loading) }",
      "InnoFlowCore.From<State, Action, State.Phase>(.loaded) { On(.load, to: .loading) }",
      "InnoFlowCore.From.init(.loaded) { On(.load, to: .loading) }",
    ])
  func fromSpellingsReferenceTheirSourcePhase(rule: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(rule: rule, extraPhase: nil, strict: strict)
        #expect(diagnostics.map(\.message).isEmpty, "strict: \(strict)")
      }
    #endif
  }

  @Test(
    "an On rule references its targets in every spelling",
    arguments: [
      "From(.loading) { On<State, Action, State.Phase>(.finish, to: .loaded) }",
      "From(.loading) { On.init(.finish, to: .loaded) }",
      "From(.loading) { InnoFlowCore.On(.finish, to: .loaded) }",
      "From(.loading) { InnoFlowCore.On<State, Action, State.Phase>.init(.finish, to: .loaded) }",
      "From(.loading) { On.init(.finish, targets: [.loaded]) { _ in .loaded } }",
    ])
  func onSpellingsReferenceTheirTargets(rule: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(rule: rule, extraPhase: nil, strict: strict)
        #expect(diagnostics.map(\.message).isEmpty, "strict: \(strict)")
      }
    #endif
  }

  @Test(
    "a phase no rule references is still reported next to the newly read spellings",
    arguments: [false, true])
  func unreferencedPhaseIsStillReported(strict: Bool) throws {
    #if canImport(InnoFlowMacros)
      let diagnostics = try phaseDiagnostics(
        rule: """
          From.init(.loaded) { InnoFlowCore.On(.load, to: .loading) }
          InnoFlowCore.From<State, Action, State.Phase>(.loading) { On.init(.finish, to: .loaded) }
          """,
        extraPhase: "orphan",
        strict: strict
      )
      #expect(diagnostics.count == 1)
      #expect(
        diagnostics.first?.message.hasPrefix(
          "`Phase.orphan` is declared but never referenced from the static `phaseMap`") == true)
      #expect(diagnostics.first?.diagMessage.severity == (strict ? .error : .warning))
    #endif
  }

  #if canImport(InnoFlowMacros)
    /// Every diagnostic `@InnoFlow` reports for a phase-managed feature whose
    /// `phaseMap` holds `From(.idle) { On(.load, to: .loading) }` and `rule`.
    private func phaseDiagnostics(rule: String, extraPhase: String?, strict: Bool) throws
      -> [Diagnostic]
    {
      let attribute =
        strict
        ? "@InnoFlow(phaseManaged: true, strictPhaseTotality: true)"
        : "@InnoFlow(phaseManaged: true)"
      let phases = ["idle", "loading", "loaded"] + (extraPhase.map { [$0] } ?? [])
      let source = """
        \(attribute)
        struct Feature {
          struct State {
            enum Phase: Hashable { case \(phases.joined(separator: ", ")) }
            var phase: Phase = .idle
          }
          enum Action: Equatable { case load, finish }
          static var phaseMap: PhaseMap<State, Action, State.Phase> {
            PhaseMap(\\.phase) {
              From(.idle) { On(.load, to: .loading) }
              \(rule)
            }
          }
          var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }
        }
        """
      let declaration = try #require(
        Parser.parse(source: source).statements.first?.item.as(StructDeclSyntax.self))
      let attributeSyntax = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
      let context = BasicMacroExpansionContext()
      _ = try InnoFlowMacro.expansion(
        of: attributeSyntax,
        attachedTo: declaration,
        providingExtensionsOf: IdentifierTypeSyntax(name: declaration.name),
        conformingTo: [],
        in: context
      )
      return context.diagnostics
    }
  #endif
}
