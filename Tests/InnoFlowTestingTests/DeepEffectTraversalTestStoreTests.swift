// MARK: - DeepEffectTraversalTestStoreTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import InnoFlowTesting
import Testing

@testable import InnoFlowCoreTestSupport

/// How deep the folds whose every action a test store reduces nest: deep
/// enough that the passes take their explicit-stack walks. A test store
/// delivers the actions of one deep fold in time linear in their number
/// (`TestStoreDeliveryScalingTests`), so this only bounds the test's time.
private let deliveredDepth = 500

/// How deep the fold that goes beyond native recursion nests. Before the
/// passes walked deep trees with an explicit stack, a test store overflowed a
/// debug build's main thread at 2,000 levels and passed at 1,500; twice that
/// leaves a margin. Its levels cancel an identifier no work carries, so the
/// test store delivers one action rather than one per level.
private let traversedDepth = 4_000

/// An effect folded in one level at a time.
enum DeepTestStoreFold: String, CaseIterable, Sendable, CustomTestStringConvertible {
  case leftMerge
  case rightConcatenate

  var testDescription: String { rawValue }

  func fold<Action: Sendable>(_ leaves: [EffectTask<Action>]) -> EffectTask<Action> {
    switch self {
    case .leftMerge:
      return leaves.reduce(.none) { .merge($0, $1) }
    case .rightConcatenate:
      return leaves.reversed().reduce(.none) { .concatenate($1, $0) }
    }
  }
}

/// A child whose `.start` returns sends folded one at a time around a
/// `.cancel`, run under an optional-child lifetime: a test store prepares
/// that lifetime over the whole fold, then runs the reduction-turn acceptance
/// pass over it.
private struct DeepLifetimeChild: Reducer {
  struct State: Equatable, Sendable {
    var id = 1
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(DeepTestStoreFold)
    /// A concatenation `traversedDepth` levels deep that cancels the turn's
    /// identifier first and sends one action last.
    case startBeyondNativeRecursion
    case leaf
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let fold):
      return fold.fold(
        [.cancel(EffectID("deep-turn"))] + (0..<deliveredDepth).map { _ in .send(.leaf) })
    case .startBeyondNativeRecursion:
      let levels = (0..<traversedDepth).map { _ in EffectTask<Action>.cancel(EffectID("unused")) }
      return DeepTestStoreFold.rightConcatenate.fold(
        [.cancel(EffectID("deep-turn"))] + levels + [.send(.leaf)])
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
@Suite("Deep effect traversal in a test store", .serialized, .timeLimit(.minutes(5)))
struct DeepEffectTraversalTestStoreTests {
  @Test(
    "A test store prepares and accepts the cancellation of a deep fold and reduces every action",
    arguments: DeepTestStoreFold.allCases
  )
  func preparesAndAcceptsCancellationOfDeepFold(fold: DeepTestStoreFold) async {
    // The timeout is a failure backstop for a slow sanitizer build, not pacing.
    let store = TestStore(
      reducer: DeepLifetimeParent(), initialState: .init(),
      effectTimeout: scaledTestDeadline(.seconds(120)))
    store.exhaustivity = .off

    await store.send(.child(.start(fold)))
    await store.finish()

    #expect(store.state.child?.received == deliveredDepth)
  }

  @Test("A test store prepares and accepts the cancellation of a fold deeper than native recursion")
  func preparesAndAcceptsCancellationBeyondNativeRecursion() async {
    let store = TestStore(
      reducer: DeepLifetimeParent(), initialState: .init(),
      effectTimeout: scaledTestDeadline(.seconds(120)))
    store.exhaustivity = .off

    await store.send(.child(.startBeyondNativeRecursion))
    await store.finish()

    #expect(store.state.child?.received == 1)
  }
}
