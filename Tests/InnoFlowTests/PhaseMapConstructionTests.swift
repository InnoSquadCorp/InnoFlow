// MARK: - PhaseMapConstructionTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlow
import Synchronization
import Testing

// `@InnoFlow(phaseManaged: true)` applies `Self.phaseMap` on every action.
// Building a map walks every rule, so the guides declare it `static let`: a
// stored map is built once, a computed `static var` once per action. Each
// `PhaseMap(...)` evaluates its `diagnostics:` argument once, which counts
// constructions here.

private enum PhaseMapConstructions {
  static let stored = Atomic<Int>(0)
  static let computed = Atomic<Int>(0)
}

private func countedDiagnostics<Action: Sendable, Phase: Hashable & Sendable>(
  _ counter: borrowing Atomic<Int>
) -> PhaseMapDiagnostics<Action, Phase> {
  counter.wrappingAdd(1, ordering: .relaxed)
  return .disabled
}

@InnoFlow(phaseManaged: true)
struct PhaseMapConstructionStoredFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case running
    }

    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable {
    case toggle
  }

  // Compiles in the Swift 6 language mode because `PhaseMap` is `Sendable`.
  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(
    \.phase, diagnostics: countedDiagnostics(PhaseMapConstructions.stored)
  ) {
    From(.idle) { On(.toggle, to: .running) }
    From(.running) { On(.toggle, to: .idle) }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

@InnoFlow(phaseManaged: true)
struct PhaseMapConstructionComputedFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case running
    }

    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable {
    case toggle
  }

  static var phaseMap: PhaseMap<State, Action, State.Phase> {
    PhaseMap(\.phase, diagnostics: countedDiagnostics(PhaseMapConstructions.computed)) {
      From(.idle) { On(.toggle, to: .running) }
      From(.running) { On(.toggle, to: .idle) }
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

@Suite("PhaseMap construction", .timeLimit(.minutes(1)))
@MainActor
struct PhaseMapConstructionTests {
  @Test("A stored phase map is built once however many actions the feature reduces")
  func storedMapIsBuiltOnce() {
    let store = Store(reducer: PhaseMapConstructionStoredFeature())
    for _ in 0..<20 {
      store.send(.toggle)
    }

    #expect(store.state.phase == .idle)
    #expect(PhaseMapConstructions.stored.load(ordering: .relaxed) == 1)
  }

  @Test("A computed phase map is built again for the actions (control)")
  func computedMapIsBuiltPerAction() {
    let store = Store(reducer: PhaseMapConstructionComputedFeature())
    for _ in 0..<20 {
      store.send(.toggle)
    }

    #expect(store.state.phase == .idle)
    #expect(PhaseMapConstructions.computed.load(ordering: .relaxed) > 1)
  }
}
