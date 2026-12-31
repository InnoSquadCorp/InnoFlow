// MARK: - MacroAcceptedShapeTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlow
import InnoFlowCore
import Testing

// Declarations the macro accepts must compile: each feature below failed to
// build before its expansion or diagnostic was fixed, so this file is the
// compile-level contract and the tests check that the result also works.

/// Strict totality reads `From` and `On` in every spelling the composition
/// rules read: each phase here is referenced only through one of them.
@InnoFlow(phaseManaged: true, strictPhaseTotality: true)
struct SpelledPhaseRuleFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable { case idle, loading, loaded, failed }
    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable {
    case load
    case finish
    case fail
  }

  static var phaseMap: PhaseMap<State, Action, State.Phase> {
    PhaseMap(\.phase) {
      From<State, Action, State.Phase>(.idle) {
        On.init(.load, to: .loading)
      }
      From.init(.loading) {
        InnoFlowCore.On(.finish, to: .loaded)
        On<State, Action, State.Phase>(.fail, to: .failed)
      }
      InnoFlowCore.From(.failed) {
        On(.load, to: .loading)
      }
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

/// A static helper that happens to be named `reduce(into:action:)` is not an
/// explicit reducer; the synthesized witness sits next to it.
@InnoFlow
struct ReduceHelperFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    var total = 0
  }

  enum Action: Equatable, Sendable {
    case add(Int)
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .add(let amount):
        Self.reduce(into: &state.total, action: amount)
        return .none
      }
    }
  }

  private static func reduce(into total: inout Int, action amount: Int) {
    total += amount
  }
}

/// The model the feature below shares: its `State` is a typealias of it.
struct SharedTallyModel: Equatable, Sendable, DefaultInitializable {
  var entries: [Int] = []
}

/// A generic method named `reduce(into:action:)` is a helper even when its
/// parameter is called like the type behind the feature's `State` typealias:
/// the parameter hides that type, and the synthesized witness sits next to
/// the method.
@InnoFlow
struct GenericReduceHelperFeature {
  typealias Model = SharedTallyModel
  typealias State = Model

  enum Action: Equatable, Sendable {
    case add(Int)
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      reduce(into: &state.entries, action: action)
      return .none
    }
  }

  private func reduce<Model: RangeReplaceableCollection<Int>>(
    into collection: inout Model, action: Action
  ) {
    switch action {
    case .add(let amount):
      collection.append(amount)
    }
  }
}

/// Output paths compile whatever a payload label or a nested type is called.
@InnoFlow
struct KeywordLabelOutputFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case go
  }

  enum Output: Equatable, Sendable {
    struct Void: Equatable, Sendable {}
    case done
    case owner(self: Int, other: Int)
    case made(init: Int, other: Int)
    case kind(class: Int, func: Int)
    case moved(`inout`: Int, other: Int)
    case kept(first: Int, `inout`: Int)
    case lent(`inout`: Int)
    case wrapped(Void)
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

@Suite("Declarations the macro accepts compile and work", .timeLimit(.minutes(1)))
struct MacroAcceptedShapeTests {
  @Test("phase rules in every spelling drive the phase")
  func spelledPhaseRulesDriveThePhase() {
    let feature = SpelledPhaseRuleFeature()
    var state = SpelledPhaseRuleFeature.State()
    _ = feature.reduce(into: &state, action: .load)
    #expect(state.phase == .loading)
    _ = feature.reduce(into: &state, action: .fail)
    #expect(state.phase == .failed)
    _ = feature.reduce(into: &state, action: .load)
    _ = feature.reduce(into: &state, action: .finish)
    #expect(state.phase == .loaded)
  }

  @Test("a static reduce helper is called from the synthesized reducer")
  func staticReduceHelperRuns() {
    var state = ReduceHelperFeature.State()
    _ = ReduceHelperFeature().reduce(into: &state, action: .add(3))
    _ = ReduceHelperFeature().reduce(into: &state, action: .add(4))
    #expect(state.total == 7)
  }

  @Test("a generic reduce helper is called from the synthesized reducer")
  func genericReduceHelperRuns() {
    var state = GenericReduceHelperFeature.State()
    _ = GenericReduceHelperFeature().reduce(into: &state, action: .add(3))
    _ = GenericReduceHelperFeature().reduce(into: &state, action: .add(4))
    #expect(state.entries == [3, 4])
  }

  @Test("keyword payload labels and a nested Void round-trip through their paths")
  func keywordLabelPathsRoundTrip() {
    typealias Output = KeywordLabelOutputFeature.Output
    #expect(Output.ownerCasePath.embed((self: 1, other: 2)) == .owner(self: 1, other: 2))
    let owner = Output.ownerCasePath.extract(.owner(self: 1, other: 2))
    #expect(owner?.0 == 1)
    #expect(owner?.other == 2)
    #expect(Output.madeCasePath.embed((init: 3, other: 4)) == .made(init: 3, other: 4))
    #expect(Output.madeCasePath.extract(.made(init: 3, other: 4))?.other == 4)
    #expect(Output.kindCasePath.embed((class: 5, func: 6)) == .kind(class: 5, func: 6))
    #expect(Output.kindCasePath.extract(.owner(self: 1, other: 2)) == nil)
    // `inout` is the one keyword a label must keep its backticks for.
    #expect(Output.movedCasePath.embed((`inout`: 7, other: 8)) == .moved(`inout`: 7, other: 8))
    #expect(Output.movedCasePath.extract(.moved(`inout`: 7, other: 8))?.0 == 7)
    #expect(Output.keptCasePath.embed((first: 9, `inout`: 10)) == .kept(first: 9, `inout`: 10))
    #expect(Output.keptCasePath.extract(.kept(first: 9, `inout`: 10))?.1 == 10)
    #expect(Output.lentCasePath.embed(11) == .lent(`inout`: 11))
    #expect(Output.lentCasePath.extract(.lent(`inout`: 11)) == 11)
    #expect(Output.doneCasePath.embed(()) == .done)
    #expect(Output.doneCasePath.extract(.done) != nil)
    #expect(Output.wrappedCasePath.embed(.init()) == .wrapped(.init()))
  }
}
