// MARK: - PhaseTotalityMapTypeMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftDiagnostics
import SwiftIfConfig
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

#if canImport(InnoFlowMacros)
  import InnoFlowMacros
#endif

/// Phase totality checks the enum the static `phaseMap` is typed over (contract
/// 11): the one its declaration names and the macro finds in the feature. In
/// the features below, `State.Phase` (`idle`, `editing`) belongs to another
/// part of the state, and most maps are typed over `State.Sync` (`idle`,
/// `syncing`, `synced`), which their rules cover.
@Suite("Phase totality checks the enum the phase map is typed over", .timeLimit(.minutes(5)))
struct PhaseTotalityMapTypeMacroTests {
  @Test(
    "a map typed over another enum of the feature is not checked against Phase",
    arguments: [
      "State.Sync",
      "Self.State.Sync",
      "Feature.State.Sync",
      "SyncAlias",
      "Self.SyncAlias",
      "Feature.SyncAlias",
      "ChainedSyncAlias",
      "State.CurrentSync",
      "Self.State.CurrentSync",
    ])
  func mapOverAnotherEnumIsNotCheckedAgainstPhase(phaseType: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(
          strict: strict, phaseMap: computedMap(over: phaseType, rules: syncRules))
        #expect(diagnostics.map(\.message).isEmpty, "strict: \(strict)")
      }
    #endif
  }

  @Test(
    "every declaration form names the phase type of the map",
    arguments: [
      "static let phaseMap: PhaseMap<State, Action, State.Sync> = PhaseMap(\\.sync) { RULES }",
      "static var phaseMap: InnoFlowCore.PhaseMap<State, Action, State.Sync> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: InnoFlow.PhaseMap<State, Action, SyncAlias> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: SyncMap { PhaseMap(\\.sync) { RULES } }",
      "static let phaseMap = PhaseMap<State, Action, State.Sync>(\\.sync) { RULES }",
      "static let phaseMap = InnoFlowCore.PhaseMap<State, Action, SyncAlias>(\\.sync) { RULES }",
      "static let phaseMap = PhaseMap<State, Action, State.Sync>.init(\\.sync) { RULES }",
      "static let phaseMap = PhaseMap(\\State.sync) { RULES }",
      "static let phaseMap = PhaseMap(\\Self.State.sync) { RULES }",
      "static let phaseMap = PhaseMap.init(\\State.sync) { RULES }",
    ])
  func declarationFormsNameTheMapPhaseType(declaration: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(
          strict: strict,
          phaseMap: declaration.replacingOccurrences(of: "RULES", with: syncRules))
        #expect(diagnostics.map(\.message).isEmpty, "strict: \(strict)")
      }
    #endif
  }

  @Test(
    "a case of the map's enum that no rule references is reported, named by its enum",
    arguments: [
      "static var phaseMap: PhaseMap<State, Action, State.Sync> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: PhaseMap<State, Action, ChainedSyncAlias> { PhaseMap(\\.sync) { RULES } }",
      "static let phaseMap = PhaseMap<State, Action, State.CurrentSync>(\\.sync) { RULES }",
      "static let phaseMap = PhaseMap(\\State.sync) { RULES }",
    ])
  func unreferencedCaseOfTheMapEnumIsReported(declaration: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(
          strict: strict,
          syncCases: ["idle", "syncing", "synced", "orphan"],
          phaseMap: declaration.replacingOccurrences(of: "RULES", with: syncRules))
        #expect(
          diagnostics.map(\.message) == [unreferencedMessage("Sync", "orphan")], "strict: \(strict)"
        )
        #expect(diagnostics.map(\.diagMessage.severity) == [strict ? .error : .warning])
      }
    #endif
  }

  @Test("an enum declared on the feature itself is checked when the map is typed over it")
  func featureLevelEnumIsChecked() throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(
          strict: strict,
          featureMembers: "enum Mode: Hashable { case idle, syncing, synced, orphan }",
          stateMembers: "var mode: Mode = .idle",
          phaseMap: computedMap(over: "Mode", keyPath: "\\.mode", rules: syncRules)
        )
        #expect(diagnostics.map(\.message) == [unreferencedMessage("Mode", "orphan")])
        #expect(diagnostics.map(\.diagMessage.severity) == [strict ? .error : .warning])
      }
    #endif
  }

  @Test(
    "the nested Phase reached through any spelling is checked as before",
    arguments: [
      "State.Phase",
      "Self.State.Phase",
      "Feature.State.Phase",
      "PhaseAlias",
      "State.CurrentPhase",
    ])
  func nestedPhaseIsCheckedThroughEverySpelling(phaseType: String) throws {
    #if canImport(InnoFlowMacros)
      for strict in [false, true] {
        let diagnostics = try phaseDiagnostics(
          strict: strict,
          phaseCases: ["idle", "editing", "orphan"],
          phaseMap: computedMap(
            over: phaseType, keyPath: "\\.phase",
            rules: "From(.idle) { On(.start, to: .editing) }")
        )
        #expect(diagnostics.map(\.message) == [unreferencedMessage("Phase", "orphan")])
        #expect(diagnostics.map(\.diagMessage.severity) == [strict ? .error : .warning])
      }
    #endif
  }

  // The map is typed over a type the macro cannot find in the feature, so it
  // may well be the map's phase type: only strict mode reports, and it checks
  // the nested `Phase` as before, which leaves `editing` unreferenced.
  @Test(
    "a phase type the macro cannot resolve is checked against Phase only in strict mode",
    arguments: [
      "static var phaseMap: PhaseMap<State, Action, OutsideSync> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: PhaseMap<State, Action, Shared.Sync> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: PhaseMap<State, Action, State.Token> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: PhaseMap<State, Action, GenericSyncAlias<Int>> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: PhaseMap<State, Action, ConditionalSyncAlias> { PhaseMap(\\.sync) { RULES } }",
      "static var phaseMap: SyncMapProvider.Map { PhaseMap(\\.sync) { RULES } }",
      "static let phaseMap = PhaseMap(\\.sync) { RULES }",
      "static let phaseMap = PhaseMap(\\State.untypedSync) { RULES }",
      "static let phaseMap = makeMap { RULES }",
    ])
  func unresolvedPhaseTypeIsCheckedAgainstPhaseOnlyWhenStrict(declaration: String) throws {
    #if canImport(InnoFlowMacros)
      let phaseMap = declaration.replacingOccurrences(of: "RULES", with: syncRules)
      #expect(try phaseDiagnostics(strict: false, phaseMap: phaseMap).map(\.message).isEmpty)
      let strictDiagnostics = try phaseDiagnostics(strict: true, phaseMap: phaseMap)
      #expect(strictDiagnostics.map(\.message) == [unreferencedMessage("Phase", "editing")])
      #expect(strictDiagnostics.map(\.diagMessage.severity) == [.error])
    #endif
  }

  @Test("strict mode still requires a phase enum when the map's type cannot be resolved")
  func unresolvedPhaseTypeWithoutPhaseIsAnError() throws {
    #if canImport(InnoFlowMacros)
      let phaseMap = computedMap(over: "OutsideSync", rules: syncRules)
      #expect(
        try phaseDiagnostics(strict: false, phaseCases: nil, phaseMap: phaseMap).isEmpty)
      let diagnostics = try phaseDiagnostics(strict: true, phaseCases: nil, phaseMap: phaseMap)
      #expect(
        diagnostics.map(\.diagMessage.diagnosticID)
          == [MessageID(domain: "InnoFlowMacro", id: "StrictPhaseEnumUnavailable")])
      #expect(diagnostics.map(\.diagMessage.severity) == [.error])
    #endif
  }

  // 6.0.x checked the nested `Phase` by name. Within 6.x the check of another
  // enum replaces diagnostics that check reported and never reports on a
  // declaration it accepted.
  @Test("a declaration 6.0.x accepted gains no diagnostic from the map's enum")
  func declarationAcceptedByNameCheckStaysAccepted() throws {
    #if canImport(InnoFlowMacros)
      let syncWithOrphan = ["idle", "syncing", "synced", "orphan"]
      let map = computedMap(over: "State.Sync", rules: syncRules)
      // No nested `Phase`: the warning-grade check reported nothing.
      #expect(
        try phaseDiagnostics(
          strict: false, phaseCases: nil, syncCases: syncWithOrphan, phaseMap: map
        ).isEmpty)
      // Every `Phase` case name appears in the rules, so 6.0.x accepted it.
      #expect(
        try phaseDiagnostics(
          strict: true, phaseCases: ["idle", "syncing"], syncCases: syncWithOrphan, phaseMap: map
        ).isEmpty)
      #expect(
        try phaseDiagnostics(
          strict: false, phaseCases: ["idle", "syncing"], syncCases: syncWithOrphan, phaseMap: map
        ).isEmpty)
    #endif
  }

  @Test("strict mode without a nested Phase checks the enum the map is typed over")
  func strictWithoutPhaseChecksTheMapEnum() throws {
    #if canImport(InnoFlowMacros)
      let map = computedMap(over: "SyncAlias", rules: syncRules)
      #expect(try phaseDiagnostics(strict: true, phaseCases: nil, phaseMap: map).isEmpty)
      let diagnostics = try phaseDiagnostics(
        strict: true, phaseCases: nil, syncCases: ["idle", "syncing", "synced", "orphan"],
        phaseMap: map)
      #expect(diagnostics.map(\.message) == [unreferencedMessage("Sync", "orphan")])
      #expect(diagnostics.map(\.diagMessage.severity) == [.error])
    #endif
  }

  @Test("conditional cases of the map's enum follow the build configuration")
  func conditionalCasesOfTheMapEnumFollowTheConfiguration() throws {
    #if canImport(InnoFlowMacros)
      let syncCases = ["idle", "syncing", "synced", "#if os(iOS)\ncase orphan\n#endif"]
      let map = computedMap(over: "State.Sync", rules: syncRules)
      for strict in [false, true] {
        let iOS = try phaseDiagnostics(
          strict: strict, syncCases: syncCases, phaseMap: map, targetOS: "iOS")
        #expect(iOS.map(\.message) == [unreferencedMessage("Sync", "orphan")])
        let macOS = try phaseDiagnostics(
          strict: strict, syncCases: syncCases, phaseMap: map, targetOS: "macOS")
        #expect(macOS.map(\.message).isEmpty)
      }
    #endif
  }

  #if canImport(InnoFlowMacros)
    /// Rules that reference every `Sync` case and leave `Phase.editing` out.
    private let syncRules =
      "From(.idle) { On(.start, to: .syncing) }; From(.syncing) { On(.finish, to: .synced) }"

    private func computedMap(over phaseType: String, keyPath: String = "\\.sync", rules: String)
      -> String
    {
      "static var phaseMap: PhaseMap<State, Action, \(phaseType)> { PhaseMap(\(keyPath)) { \(rules) } }"
    }

    private func unreferencedMessage(_ enumName: String, _ caseName: String) -> String {
      "`\(enumName).\(caseName)` is declared but never referenced from the static `phaseMap` — add a `From(.\(caseName)) { ... }` rule, an `On(..., to: .\(caseName))` target, or remove the case if it is unused"
    }

    /// Every diagnostic `@InnoFlow(phaseManaged: true)` reports for the
    /// feature. Each case list may hold `#if` blocks; a `nil` `phaseCases`
    /// leaves `State.Phase` out.
    private func phaseDiagnostics(
      strict: Bool,
      phaseCases: [String]? = ["idle", "editing"],
      syncCases: [String] = ["idle", "syncing", "synced"],
      featureMembers: String = "",
      stateMembers: String = "",
      phaseMap: String,
      targetOS: String? = nil
    ) throws -> [Diagnostic] {
      let attribute =
        strict
        ? "@InnoFlow(phaseManaged: true, strictPhaseTotality: true)"
        : "@InnoFlow(phaseManaged: true)"
      let phaseEnum = phaseCases.map {
        "enum Phase: Hashable {\n\(caseLines($0))\n}\nvar phase: Phase = .idle"
      }
      let source = """
        enum Shared { enum Sync: Hashable { case idle } }
        enum SyncMapProvider { typealias Map = Int }

        \(attribute)
        struct Feature {
          struct State {
            \(phaseEnum ?? "")
            enum Sync: Hashable {
              \(caseLines(syncCases))
            }
            struct Token: Hashable {}
            typealias CurrentSync = Sync
            typealias CurrentPhase = Phase
            var sync: Sync = .idle
            var untypedSync = Sync.idle
            \(stateMembers)
          }
          enum Action: Equatable { case start, finish }
          typealias SyncAlias = State.Sync
          typealias ChainedSyncAlias = SyncAlias
          typealias PhaseAlias = State.Phase
          typealias GenericSyncAlias<T> = State.Sync
          typealias SyncMap = PhaseMap<State, Action, State.Sync>
          #if DEBUG
            typealias ConditionalSyncAlias = State.Sync
          #endif
          \(featureMembers)
          \(phaseMap)
          static func makeMap(_ rules: () -> Void) -> PhaseMap<State, Action, State.Sync> { fatalError() }
          var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }
        }
        """
      let declaration = try #require(
        Parser.parse(source: source).statements.lazy
          .compactMap { $0.item.as(StructDeclSyntax.self) }.first)
      let attributeSyntax = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
      let configuration = targetOS.map {
        StaticBuildConfiguration(
          targetOSs: [$0], languageVersion: VersionTuple(6, 3), compilerVersion: VersionTuple(6, 3))
      }
      let context = BasicMacroExpansionContext(buildConfiguration: configuration)
      _ = try InnoFlowMacro.expansion(
        of: attributeSyntax,
        attachedTo: declaration,
        providingExtensionsOf: IdentifierTypeSyntax(name: declaration.name),
        conformingTo: [],
        in: context
      )
      return context.diagnostics
    }

    private func caseLines(_ cases: [String]) -> String {
      cases.map { $0.hasPrefix("#if") ? $0 : "case \($0)" }.joined(separator: "\n")
    }
  #endif
}
