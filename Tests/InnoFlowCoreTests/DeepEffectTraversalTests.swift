// MARK: - DeepEffectTraversalTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

/// How deep the folds below nest: deep enough that a pass recursing once per
/// level exhausts a debug build's main-thread stack.
private let traversedDepth = 5_000

/// Returns `traversedDepth` sends folded one at a time around a `.cancel`,
/// so a store runs the reduction-turn acceptance pass over the whole fold.
private struct DeepCancellationFeature: Reducer {
  struct State: Equatable, Sendable {
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(DeepEffectFold)
    case leaf
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let fold):
      return fold.fold(
        [.cancel(EffectID("deep-turn"))] + (0..<traversedDepth).map { _ in .send(.leaf) })
    case .leaf:
      state.received += 1
      return .none
    }
  }
}

/// A child whose `.start` returns a deep fold, run under an optional-child
/// lifetime, so a store prepares that lifetime over the whole fold.
private struct DeepLifetimeChild: Reducer {
  struct State: Equatable, Sendable {
    var id = 1
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(DeepEffectFold)
    case leaf
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let fold):
      return fold.fold((0..<traversedDepth).map { _ in .send(.leaf) })
    case .leaf:
      state.received += 1
      return .none
    }
  }
}

private struct DeepLifetimeParent: Reducer {
  struct State: Equatable, Sendable {
    var child: DeepLifetimeChild.State? = DeepLifetimeChild.State()
  }

  enum Action: Equatable, Sendable {
    case child(DeepLifetimeChild.Action)
  }

  static let childPath = CasePath<Action, DeepLifetimeChild.Action>(
    embed: { .child($0) },
    extract: { action in
      guard case .child(let childAction) = action else { return nil }
      return childAction
    }
  )

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    Reduce<State, Action, Never> { _, _ in .none }
      .optionalChild(
        state: \State.child, action: Self.childPath, instanceID: { $0.id },
        reducer: DeepLifetimeChild()
      )
      .reduce(into: &state, action: action)
  }
}

@MainActor
@Suite("Deep effect traversal", .serialized, .timeLimit(.minutes(5)))
struct DeepEffectTraversalTests {
  @Test(
    "A store accepts the cancellation in a deep fold and reduces every action",
    arguments: [DeepEffectFold.leftMerge, .rightConcatenate]
  )
  func storeAcceptsCancellationInDeepFold(fold: DeepEffectFold) async {
    let store = Store(reducer: DeepCancellationFeature(), initialState: .init())

    await store.send(.start(fold)).finish()

    #expect(store.state.received == traversedDepth)
  }

  @Test(
    "A store prepares the child lifetime of a deep fold and reduces every action",
    arguments: [DeepEffectFold.leftMerge, .rightConcatenate]
  )
  func storePreparesChildLifetimeOfDeepFold(fold: DeepEffectFold) async {
    let store = Store(reducer: DeepLifetimeParent(), initialState: .init())

    await store.send(.child(.start(fold))).finish()

    #expect(store.state.child?.received == traversedDepth)
  }
}
