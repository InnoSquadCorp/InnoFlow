// MARK: - FixItSourceFidelityMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftSyntaxMacrosTestSupport
import Testing

/// An applied Fix-It keeps what the author wrote around the declaration it
/// replaces: the line break, indentation and doc comment in front of it, and
/// the access level of the declaration.
@Suite("Fix-Its keep the replaced declaration's trivia and access", .timeLimit(.minutes(5)))
struct FixItSourceFidelityMacroTests {
  @Test("the BindableField repair keeps the line break, indentation and doc comment")
  func bindableFieldRepairKeepsLeadingTrivia() {
    #if canImport(InnoFlowMacros)
      assertSwiftTestingMacroExpansion(
        """
        @InnoFlow
        struct StepFeature {
            struct State: Sendable {
                var count = 0
                /// The step size.
                var step: BindableProperty<Int> = BindableProperty(1)
            }
            enum Action: Sendable {
                case go
            }
            var body: some Reducer<State, Action, Never> {
                Reduce { _, _ in .none }
            }
        }
        """,
        expandedSource: """
          struct StepFeature {
              struct State: Sendable {
                  var count = 0
                  /// The step size.
                  var step: BindableProperty<Int> = BindableProperty(1)
              }
              enum Action: Sendable {
                  case go
              }
              var body: some Reducer<State, Action, Never> {
                  Reduce { _, _ in .none }
              }

              func reduce(into state: inout State, action: Action) -> InnoFlowCore::EffectTask<Action> {
                body.reduce(into: &state, action: action)
              }
          }

          extension StepFeature: Reducer {
          }
          """,
        diagnostics: [
          DiagnosticSpec(
            message:
              "state field `step` declares `BindableProperty<Int>` directly; use `@BindableField var step: Int` instead — `BindableProperty` is a low-level storage type that must not be authored directly in feature State",
            line: 6,
            column: 17,
            severity: .warning,
            fixIts: [FixItSpec(message: "Replace with `@BindableField var step: Int`")]
          )
        ],
        macros: testMacros,
        applyFixIts: ["Replace with `@BindableField var step: Int`"],
        fixedSource: """
          @InnoFlow
          struct StepFeature {
              struct State: Sendable {
                  var count = 0
                  /// The step size.
                  @BindableField var step: Int = 1
              }
              enum Action: Sendable {
                  case go
              }
              var body: some Reducer<State, Action, Never> {
                  Reduce { _, _ in .none }
              }
          }
          """
      )
    #endif
  }

  @Test("the explicit-reduce repair keeps the access level and doc comment")
  func explicitReduceRepairKeepsAccessLevel() {
    #if canImport(InnoFlowMacros)
      assertSwiftTestingMacroExpansion(
        """
        @InnoFlow
        public struct Counter {
            public struct State: Sendable {
                public var count = 0
            }
            public enum Action: Sendable {
                case increment
            }

            /// Reduces the feature.
            public func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
                state.count += 1
                return .none
            }
        }
        """,
        expandedSource: """
          public struct Counter {
              public struct State: Sendable {
                  public var count = 0
              }
              public enum Action: Sendable {
                  case increment
              }

              /// Reduces the feature.
              public func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
                  state.count += 1
                  return .none
              }
          }
          """,
        diagnostics: [
          DiagnosticSpec(
            message:
              "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, Never>` instead",
            line: 1,
            column: 1,
            fixIts: [
              FixItSpec(message: "replace explicit reduce with body-based reducer composition")
            ]
          )
        ],
        macros: testMacros,
        applyFixIts: ["replace explicit reduce with body-based reducer composition"],
        fixedSource: """
          @InnoFlow
          public struct Counter {
              public struct State: Sendable {
                  public var count = 0
              }
              public enum Action: Sendable {
                  case increment
              }

              /// Reduces the feature.
              public var body: some Reducer<State, Action, Never> {
                  Reduce { state, action in
                      state.count += 1
                      return .none
                  }
              }
          }
          """
      )
    #endif
  }

  // The synthesized witness carries no attribute and no modifier but the
  // feature's access, so moving `@MainActor` or `nonisolated` onto `body` would
  // change what the reducer means; `innoflow-migrate` leaves such a declaration
  // to the author as well.
  @Test(
    "the explicit-reduce error offers no repair when the method carries more than its access",
    arguments: ["@MainActor func", "nonisolated func", "@inlinable public func"])
  func explicitReduceWithAttributesOffersNoRepair(introducer: String) {
    #if canImport(InnoFlowMacros)
      assertSwiftTestingMacroExpansion(
        """
        @InnoFlow
        public struct Counter {
            public struct State: Sendable {}
            public enum Action: Sendable {}
            \(introducer) reduce(into state: inout State, action: Action) -> EffectTask<Action> {
                return .none
            }
        }
        """,
        expandedSource: """
          public struct Counter {
              public struct State: Sendable {}
              public enum Action: Sendable {}
              \(introducer) reduce(into state: inout State, action: Action) -> EffectTask<Action> {
                  return .none
              }
          }
          """,
        diagnostics: [
          DiagnosticSpec(
            message:
              "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, Never>` instead",
            line: 1,
            column: 1
          )
        ],
        macros: testMacros
      )
    #endif
  }

  // `body` has no place for a generic parameter, a `where` clause or a default
  // argument of the method, and the statements the repair would move may
  // depend on them; `innoflow-migrate` leaves such a method to its author too.
  @Test(
    "the explicit-reduce error offers no repair when the signature carries what body cannot",
    arguments: [
      "func reduce(into state: inout State, action: Action) -> EffectTask<Action> where Element: Equatable",
      "func reduce<Other>(into state: inout State, action: Action) -> EffectTask<Action>",
      "func reduce(into state: inout State, action: Action = .start) -> EffectTask<Action>",
    ])
  func explicitReduceWithUnmovableSignatureOffersNoRepair(signature: String) {
    #if canImport(InnoFlowMacros)
      assertSwiftTestingMacroExpansion(
        """
        @InnoFlow
        struct Tally<Element: Sendable> {
            struct State: Sendable {}
            enum Action: Sendable {
                case start
            }
            \(signature) {
                return .none
            }
        }
        """,
        expandedSource: """
          struct Tally<Element: Sendable> {
              struct State: Sendable {}
              enum Action: Sendable {
                  case start
              }
              \(signature) {
                  return .none
              }
          }
          """,
        diagnostics: [
          DiagnosticSpec(
            message:
              "@InnoFlow no longer supports explicit `reduce(into:action:)` authoring; declare `var body: some Reducer<State, Action, Never>` instead",
            line: 1,
            column: 1
          )
        ],
        macros: testMacros
      )
    #endif
  }
}
