// MARK: - ReduceThroughTypealiasMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import Testing

#if canImport(InnoFlowMacros)
  import InnoFlowMacros
#endif

/// A `reduce(into:action:)` with generic parameters of its own, and whether
/// the feature around it declares `State` and `Action` as typealiases.
struct GenericReduce: Sendable, CustomTestStringConvertible {
  var member: String
  var aliased = true

  var testDescription: String { member }
}

/// A typealias the feature declares names the same type as its `State` or
/// `Action`, so an instance `reduce(into:action:)` written through one is the
/// feature's own reducer (contract 2): it is rejected with the explicit-reduce
/// error and its repair, as in 6.0.x. The macro reads only the feature's own
/// members, so a typealias declared elsewhere stays invisible to it; such a
/// method still meets the synthesized witness, which the compiler reports as
/// a redeclaration.
@Suite(
  "An explicit reduce spelled through the feature's typealiases is rejected",
  .timeLimit(.minutes(5)))
struct ReduceThroughTypealiasMacroTests {
  @Test(
    "a reduce over the feature's State and Action through its typealiases is rejected and repaired",
    arguments: [
      "inout S, action: A) -> EffectTask<A>",
      "inout Self.S, action: Self.A) -> EffectTask<Action>",
      "inout Feature.S, action: Feature.A) -> EffectTask<Action>",
      "inout ChainedS, action: ChainedA) -> EffectTask<ChainedA>",
      "inout QualifiedS, action: QualifiedA) -> EffectTask<Action>",
      "inout S, action: Action) -> EffectTask<Action>",
      "inout State, action: A) -> EffectTask<Action>",
      // Parentheses around a type do not change it.
      "inout (State), action: (Action)) -> EffectTask<Action>",
      "inout ((S)), action: (Self.A)) -> EffectTask<(A)>",
    ])
  func aliasSpelledReduceIsRejected(signature: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(
        member: "func reduce(into state: \(signature) { .none }",
        withBody: false
      )
      #expect(feature.diagnostics.map(\.message) == [explicitReduceMessage])
      #expect(
        feature.diagnostics.first?.diagMessage.diagnosticID
          == MessageID(domain: "InnoFlowMacro", id: "ExplicitReduceUnsupported"))
      #expect(feature.diagnostics.first?.fixIts.map(\.message.message) == [repairMessage])
      #expect(feature.members.isEmpty)
    #endif
  }

  @Test("the repair of a reduce written through typealiases moves its body into Reduce")
  func aliasSpelledReduceRepair() {
    #if canImport(InnoFlowMacros)
      assertSwiftTestingMacroExpansion(
        """
        @InnoFlow
        struct Counter {
            struct State: Sendable {
                var count = 0
            }
            enum Action: Sendable {
                case increment
            }
            typealias S = State
            typealias A = Action

            func reduce(into state: inout S, action: A) -> EffectTask<A> {
                switch action {
                case .increment:
                    state.count += 1
                    return .none
                }
            }
        }
        """,
        expandedSource: """
          struct Counter {
              struct State: Sendable {
                  var count = 0
              }
              enum Action: Sendable {
                  case increment
              }
              typealias S = State
              typealias A = Action

              func reduce(into state: inout S, action: A) -> EffectTask<A> {
                  switch action {
                  case .increment:
                      state.count += 1
                      return .none
                  }
              }
          }
          """,
        diagnostics: [
          DiagnosticSpec(
            message: explicitReduceMessage,
            line: 1,
            column: 1,
            fixIts: [FixItSpec(message: repairMessage)]
          )
        ],
        macros: testMacros,
        applyFixIts: [repairMessage],
        fixedSource: """
          @InnoFlow
          struct Counter {
              struct State: Sendable {
                  var count = 0
              }
              enum Action: Sendable {
                  case increment
              }
              typealias S = State
              typealias A = Action

              var body: some Reducer<State, Action, Never> {
                  Reduce { state, action in
                      switch action {
                      case .increment:
                          state.count += 1
                          return .none
                      }
                  }
              }
          }
          """
      )
    #endif
  }

  // A feature may declare `State` or `Action` itself as a typealias, as a
  // feature migrated from 5.x over shared types does. The type the typealias
  // stands for then names the same type, however the method spells it.
  @Test(
    "a reduce over the types the feature's State and Action typealiases stand for is rejected and repaired",
    arguments: [
      "inout Model, action: ExternalAction) -> EffectTask<ExternalAction>",
      "inout Self.Model, action: Action) -> EffectTask<Action>",
      "inout Feature.Model, action: ExternalAction) -> EffectTask<Action>",
      "inout M, action: ExternalAction) -> EffectTask<ExternalAction>",
      "inout (Model), action: (ExternalAction)) -> EffectTask<Action>",
      "inout State, action: Action) -> EffectTask<Action>",
    ])
  func aliasTargetSpelledReduceIsRejected(signature: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(
        member: "func reduce(into state: \(signature) { .none }",
        withBody: false,
        aliasedDomain: true
      )
      #expect(feature.diagnostics.map(\.message) == [explicitReduceMessage])
      #expect(feature.diagnostics.first?.fixIts.map(\.message.message) == [repairMessage])
      #expect(feature.members.isEmpty)
    #endif
  }

  @Test(
    "a reduce over another type than the feature's typealiased State is left alone",
    arguments: [
      "func reduce(into state: inout Other, action: ExternalAction) {}",
      "func reduce(into state: inout (Model, Model), action: ExternalAction) {}",
    ])
  func aliasTargetHelperKeepsTodaysBehaviour(member: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(member: member, withBody: true, aliasedDomain: true)
      // A typealiased `State` or `Action` has notes of its own; the helper
      // adds no diagnostic.
      #expect(feature.diagnostics.allSatisfy { $0.diagMessage.severity == .note })
      #expect(
        feature.members.contains(
          generatedSource(
            "func reduce(into state: inout State, action: Action) -> InnoFlowCore::EffectTask<Action>"
          )
        ))
    #endif
  }

  // A generic parameter hides a member of the feature with the same name
  // inside the method, so the state or action is any type the caller picks:
  // a helper next to the synthesized witness, whatever the parameter is
  // called.
  @Test(
    "a reduce over a generic parameter of its own is left alone",
    arguments: [
      GenericReduce(member: "func reduce<T>(into state: inout T, action: ExternalAction) {}"),
      // Named like the type the feature's `State` typealias stands for.
      GenericReduce(
        member: "func reduce<Model>(into state: inout Model, action: ExternalAction) {}"),
      GenericReduce(member: "func reduce<M>(into state: inout (M), action: ExternalAction) {}"),
      // Named like the feature's own `State`, `Action` or typealias.
      GenericReduce(
        member: "func reduce<State>(into state: inout State, action: Action) {}", aliased: false),
      GenericReduce(
        member: "func reduce<Action>(into state: inout State, action: Action) {}", aliased: false),
      GenericReduce(member: "func reduce<S>(into state: inout S, action: A) {}", aliased: false),
    ])
  func genericParameterReduceIsLeftAlone(reduce: GenericReduce) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(member: reduce.member, withBody: true, aliasedDomain: reduce.aliased)
      // A typealiased `State` or `Action` has notes of its own; the helper
      // adds no diagnostic.
      #expect(feature.diagnostics.allSatisfy { $0.diagMessage.severity == .note })
      #expect(
        feature.members.contains(
          generatedSource(
            "func reduce(into state: inout State, action: Action) -> InnoFlowCore::EffectTask<Action>"
          )
        ))
    #endif
  }

  @Test("a reduce that qualifies the member its generic parameter hides is still rejected")
  func qualifiedMemberBehindGenericParameterIsRejected() throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(
        member:
          "func reduce<State>(into state: inout Self.State, action: Action) -> EffectTask<Action> { .none }",
        withBody: false
      )
      #expect(feature.diagnostics.map(\.message) == [explicitReduceMessage])
      #expect(feature.members.isEmpty)
    #endif
  }

  // Each declaration keeps the behaviour it had before typealiases were
  // followed: the macro cannot see the alias, or the method is a helper.
  @Test(
    "a reduce whose types the feature's typealiases do not lead to State and Action is left alone",
    arguments: [
      // Declared outside the feature, where the attached macro cannot look.
      "func reduce(into state: inout OutsideState, action: OutsideAction) -> EffectTask<Action> { .none }",
      // Declared inside `#if`, which the macro does not evaluate for this.
      "func reduce(into state: inout ConditionalS, action: Action) -> EffectTask<Action> { .none }",
      // Generic, so the alias is not followed.
      "func reduce(into state: inout GenericS<Int>, action: Action) -> EffectTask<Action> { .none }",
      // Another type behind the alias: a helper.
      "func reduce(into state: inout ChildState, action: Child.Action) {}",
      // A variadic parameter takes an array inside the method.
      "func reduce(into state: inout State, action: Action...) -> EffectTask<Action> { .none }",
      "func reduce(into state: inout S, action: A...) -> EffectTask<A> { .none }",
      // A static method is a helper whatever its types.
      "static func reduce(into state: inout S, action: A) -> EffectTask<A> { .none }",
    ])
  func unresolvedAliasKeepsTodaysBehaviour(member: String) throws {
    #if canImport(InnoFlowMacros)
      let feature = try expand(member: member, withBody: true)
      #expect(feature.diagnostics.map(\.message).isEmpty)
      #expect(
        feature.members.contains(
          generatedSource(
            "func reduce(into state: inout State, action: Action) -> InnoFlowCore::EffectTask<Action>"
          )
        ))
    #endif
  }

  #if canImport(InnoFlowMacros)
    private let explicitReduceMessage =
      "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, Never>` instead"
    private let repairMessage = "replace explicit reduce with body-based reducer composition"

    private struct FeatureExpansion {
      let members: String
      let diagnostics: [Diagnostic]
    }

    /// The members and diagnostics `@InnoFlow` produces for a feature that
    /// declares typealiases of its `State` and `Action` and the given member.
    private func expand(
      member: String,
      withBody: Bool,
      aliasedDomain: Bool = false
    ) throws -> FeatureExpansion {
      let body =
        withBody ? "var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }" : ""
      // A feature whose `State` and `Action` are themselves typealiases.
      let aliased = """
        enum ExternalAction { case add(Int) }

        @InnoFlow
        struct Feature {
          typealias State = Model
          struct Model { var total = 0 }
          struct Other {}
          typealias Action = ExternalAction
          typealias M = Model
          \(body)
          \(member)
        }
        """
      let plain = """
        typealias OutsideState = Feature.State
        typealias OutsideAction = Feature.Action

        @InnoFlow
        struct Feature {
          struct State { var total = 0 }
          enum Action { case add(Int) }
          enum Child {
            struct State {}
            enum Action {}
          }
          typealias S = State
          typealias A = Action
          typealias ChainedS = S
          typealias ChainedA = Self.A
          typealias QualifiedS = Self.State
          typealias QualifiedA = Feature.Action
          typealias ChildState = Child.State
          typealias GenericS<T> = State
          #if DEBUG
            typealias ConditionalS = State
          #endif
          \(body)
          \(member)
        }
        """
      let source = aliasedDomain ? aliased : plain
      let declaration = try #require(
        Parser.parse(source: source).statements.lazy
          .compactMap { $0.item.as(StructDeclSyntax.self) }.first)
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
