// MARK: - OnChangePhaseMapPlacementTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Testing

@testable import InnoFlow
@testable import InnoFlowCore

@InnoFlow(phaseManaged: true)
struct OnChangePlacementChild {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case busy
    }

    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable {
    case start
    case phaseChanged
  }

  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase) {
    From(.idle) {
      On(.start, to: .busy)
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
      .onChange(of: \.phase) { _, _ in .send(.phaseChanged) }
  }
}

@InnoFlow
struct OnChangePlacementParent {
  struct State: Equatable, Sendable, DefaultInitializable {
    var child = OnChangePlacementChild.State()
  }

  enum Action: Equatable, Sendable {
    case child(OnChangePlacementChild.Action)
    case childPhaseChanged
  }

  var body: some Reducer<State, Action, Never> {
    Scope(state: \.child, action: Action.childCasePath, reducer: OnChangePlacementChild())
      .onChange(of: \.child.phase) { _, _ in .send(.childPhaseChanged) }
  }
}

@Suite("onChange placement around a phase map", .timeLimit(.minutes(1)))
struct OnChangePhaseMapPlacementTests {
  @Test("onChange inside a phase-managed body does not see the phase map's transition")
  func managedBodyMissesTransition() {
    var state = OnChangePlacementChild.State()
    let effect = OnChangePlacementChild().reduce(into: &state, action: .start)

    #expect(state.phase == .busy)
    #expect(effect.isNone)
  }

  @Test("onChange in the parent around the child's Scope sees the transition")
  func parentSeesTransition() {
    var state = OnChangePlacementParent.State()
    let effect = OnChangePlacementParent().reduce(into: &state, action: .child(.start))

    #expect(state.child.phase == .busy)
    guard case .send(let action) = effect.operation else {
      Issue.record("expected the parent's change effect, got \(effect.operation)")
      return
    }
    #expect(action == .childPhaseChanged)
  }

  @Test("onChange applied after phaseMap(_:) sees the transition, and one inside it does not")
  func manualPlacement() {
    typealias Child = OnChangePlacementChild
    let base = Reduce<Child.State, Child.Action, Never> { _, _ in .none }

    var outsideState = Child.State()
    let outside = base.phaseMap(Child.phaseMap)
      .onChange(of: \.phase) { _, _ in .send(.phaseChanged) }
      .reduce(into: &outsideState, action: .start)

    var insideState = Child.State()
    let inside = base.onChange(of: \.phase) { _, _ in .send(.phaseChanged) }
      .phaseMap(Child.phaseMap)
      .reduce(into: &insideState, action: .start)

    #expect(outsideState.phase == .busy)
    #expect(insideState.phase == .busy)
    #expect(!outside.isNone)
    #expect(inside.isNone)
  }
}
