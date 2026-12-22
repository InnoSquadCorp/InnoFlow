// MARK: - ReduceHelperMacroTests.swift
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

/// Only the feature's own instance method with the requirement's parameters,
/// `inout State` and `Action`, is an explicit reducer (contract 2). Any other
/// function named `reduce(into:action:)` is a helper, and the synthesized
/// witness coexists with it.
@Suite("A helper named reduce(into:action:) is not an explicit reducer", .timeLimit(.minutes(5)))
struct ReduceHelperMacroTests {
  @Test(
    "a helper named reduce(into:action:) leaves the feature valid",
    arguments: [
      "private static func reduce(into total: inout Int, action amount: Int) { total += amount }",
      "static func reduce(into state: inout State, action: Action) -> EffectTask<Action> { .none }",
      "private func reduce(into total: inout Int, action amount: Int) { total += amount }",
      "func reduce(into state: inout Child.State, action: Child.Action) {}",
      "func reduce(into state: State, action: Action) -> Int { 0 }",
      "func reduce(into state: inout State, action: inout Action) {}",
    ])
  func helperIsNotAnExplicitReducer(helper: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(helper: helper)
      #expect(feature.diagnostics.map(\.message).isEmpty)
      #expect(
        feature.members.contains(
          generatedSource(
            "func reduce(into state: inout State, action: Action) -> InnoFlowCore::EffectTask<Action>"
          )
        ))
    #endif
  }

  @Test(
    "an instance reduce over the feature's State and Action is still rejected",
    arguments: [
      "func reduce(into state: inout State, action: Action) -> EffectTask<Action> { .none }",
      "private func reduce(into state: inout State, action: Action) -> EffectTask<Action> { .none }",
      "func reduce(into state: inout Self.State, action: Self.Action) -> EffectTask<Action> { .none }",
      "func reduce(into state: inout Feature.State, action: Feature.Action) -> EffectTask<Action> { .none }",
      "func reduce(into state: inout `State`, action: borrowing Action) -> EffectTask<Action> { .none }",
      "mutating func reduce(into state: inout State, action: Action) -> EffectTask<Action> { .none }",
    ])
  func explicitReducerIsStillRejected(declaration: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(helper: declaration)
      #expect(
        feature.diagnostics.map(\.message) == [
          "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, Never>` instead"
        ])
      #expect(feature.members.isEmpty)
    #endif
  }

  #if canImport(InnoFlowMacros)
    private struct FeatureExpansion {
      let members: String
      let diagnostics: [Diagnostic]
    }

    /// The members and diagnostics `@InnoFlow` produces for a feature with a
    /// valid `body` and the given extra member.
    private func expand(helper: String) throws -> FeatureExpansion {
      let source = """
        @InnoFlow
        struct Feature {
          struct State { var total = 0 }
          enum Action { case add(Int) }
          enum Child {
            struct State {}
            enum Action {}
          }
          var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }
          \(helper)
        }
        """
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
  #endif
}
