// MARK: - PhaseMapTypedOverAnotherEnumTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlow
import InnoFlowCore
import Testing

// Strict totality checks the enum the static `phaseMap` is typed over
// (contract 11). In both features `State.Phase` belongs to another part of
// the state and no rule mentions it: checking it would reject them.

/// The map's annotation names its phase type through a member typealias.
@InnoFlow(phaseManaged: true, strictPhaseTotality: true)
struct AliasTypedSyncFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable { case browsing, editing }
    enum Sync: Hashable, Sendable { case idle, syncing, synced }
    var phase: Phase = .browsing
    var sync: Sync = .idle
  }

  enum Action: Equatable, Sendable {
    case edit
    case start
    case finish
  }

  typealias SyncPhase = State.Sync

  static let phaseMap: PhaseMap<State, Action, SyncPhase> = PhaseMap(\.sync) {
    From(.idle) {
      On(.start, to: .syncing)
    }
    From(.syncing) {
      On(.finish, to: .synced)
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      if action == .edit {
        state.phase = .editing
      }
      return .none
    }
  }
}

/// The map has no annotation; its key path names the phase property.
@InnoFlow(phaseManaged: true, strictPhaseTotality: true)
struct KeyPathTypedSyncFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable { case browsing, editing }
    enum Sync: Hashable, Sendable { case idle, syncing, synced }
    var phase: Phase = .browsing
    var sync: Sync = .idle
  }

  enum Action: Equatable, Sendable {
    case start
    case finish
  }

  static let phaseMap = PhaseMap(\State.sync) {
    From(.idle) {
      On(Action.start, to: .syncing)
    }
    From(.syncing) {
      On(Action.finish, to: .synced)
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

@Suite(
  "A phase map typed over another enum compiles under strict totality", .timeLimit(.minutes(1)))
struct PhaseMapTypedOverAnotherEnumTests {
  @Test("a map typed through a member typealias drives its own phase")
  func aliasTypedMapDrivesItsPhase() {
    let feature = AliasTypedSyncFeature()
    var state = AliasTypedSyncFeature.State()
    _ = feature.reduce(into: &state, action: .edit)
    #expect(state == .init(phase: .editing, sync: .idle))
    _ = feature.reduce(into: &state, action: .start)
    #expect(state.sync == .syncing)
    _ = feature.reduce(into: &state, action: .finish)
    #expect(state == .init(phase: .editing, sync: .synced))
  }

  @Test("a map typed by its key path drives its own phase")
  func keyPathTypedMapDrivesItsPhase() {
    let feature = KeyPathTypedSyncFeature()
    var state = KeyPathTypedSyncFeature.State()
    _ = feature.reduce(into: &state, action: .start)
    _ = feature.reduce(into: &state, action: .finish)
    #expect(state == .init(phase: .browsing, sync: .synced))
  }
}
