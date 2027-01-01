// MARK: - ProjectionStateReadLivenessTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import Observation
import Testing
import os

// Locks that a state read of a projection observes the projected value but
// not the projection's liveness: deactivation notifies only liveness readers
// (`isAlive`, `optionalState`, `optionalValue`). A SwiftUI row body that shows
// its row's state would otherwise be evaluated again by the removal of its
// own element, after the list body has dropped the row, and that evaluation
// would reach the stale-read diagnostic, which traps in a debug build.

private struct LivenessRow: Equatable, Sendable, Identifiable {
  struct Detail: Equatable, Sendable {
    var title: String
  }

  let id: Int
  var detail: Detail
}

private struct LivenessFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows = IdentifiedArray(
      uniqueElements: (0..<3).map { LivenessRow(id: $0, detail: .init(title: "row \($0)")) }
    )
    var child = LivenessRow(id: 99, detail: .init(title: "child"))
  }

  enum RowAction: Sendable {
    case rename(String)
  }

  enum Action: Sendable {
    case row(id: Int, action: RowAction)
    case remove(Int)
    case child(RowAction)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .row(let id, .rename(let title)):
      state.rows[id: id]?.detail.title = title
    case .remove(let id):
      _ = state.rows.remove(id: id)
    case .child(.rename(let title)):
      state.child.detail.title = title
    }
    return .none
  }
}

private let livenessRowPath = CollectionActionPath<
  LivenessFeature.Action, Int, LivenessFeature.RowAction
>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private let livenessChildPath = CasePath<LivenessFeature.Action, LivenessFeature.RowAction>(
  embed: { .child($0) },
  extract: {
    guard case .child(let action) = $0 else { return nil }
    return action
  }
)

private typealias LivenessProjection = ScopedStore<
  LivenessFeature, LivenessRow, LivenessFeature.RowAction
>

@Suite(
  "A state read of a projection does not observe its liveness", .serialized, .timeLimit(.minutes(5))
)
@MainActor
struct ProjectionStateReadLivenessTests {
  /// Reads that return the projected value.
  enum StateRead: String, CaseIterable, Sendable {
    case state, dynamicMember, requireAlive
    case selectionDynamicMember, selectionRequireAlive
  }

  /// Reads that report liveness.
  enum LivenessRead: String, CaseIterable, Sendable {
    case isAlive, optionalState, selectionIsAlive, selectionOptionalValue
  }

  private func read(
    _ kind: StateRead,
    of projection: LivenessProjection,
    _ selection: SelectedStore<LivenessRow.Detail>
  ) {
    switch kind {
    case .state: _ = projection.state
    case .dynamicMember: _ = projection.detail.title
    case .requireAlive: _ = projection.requireAlive()
    case .selectionDynamicMember: _ = selection.title
    case .selectionRequireAlive: _ = selection.requireAlive()
    }
  }

  private func read(
    _ kind: LivenessRead,
    of projection: LivenessProjection,
    _ selection: SelectedStore<LivenessRow.Detail>
  ) {
    switch kind {
    case .isAlive: _ = projection.isAlive
    case .optionalState: _ = projection.optionalState
    case .selectionIsAlive: _ = selection.isAlive
    case .selectionOptionalValue: _ = selection.optionalValue
    }
  }

  private func track(_ read: () -> Void) -> OSAllocatedUnfairLock<Int> {
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking(read) {
      notifications.withLock { $0 += 1 }
    }
    return notifications
  }

  @Test(
    "Removing a row's element does not notify a reader of the row's state",
    arguments: StateRead.allCases)
  func removalDoesNotNotifyARowStateReader(kind: StateRead) {
    let store = Store(reducer: LivenessFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: livenessRowPath)[1]
    let selection = row.select(\.detail)
    let notifications = track { read(kind, of: row, selection) }

    store.send(.remove(1))

    #expect(row.isAlive == false)
    #expect(selection.isAlive == false)
    #expect(notifications.withLock { $0 } == 0)
  }

  @Test(
    "Control: a change of the row's value notifies the same reader", arguments: StateRead.allCases)
  func valueChangeNotifiesARowStateReader(kind: StateRead) {
    let store = Store(reducer: LivenessFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: livenessRowPath)[1]
    let selection = row.select(\.detail)
    let notifications = track { read(kind, of: row, selection) }

    store.send(.row(id: 1, action: .rename("renamed")))

    #expect(notifications.withLock { $0 } == 1)
    #expect(row.detail.title == "renamed" && selection.title == "renamed")
  }

  @Test(
    "Control: removing a row's element notifies a liveness reader", arguments: LivenessRead.allCases
  )
  func removalNotifiesARowLivenessReader(kind: LivenessRead) {
    let store = Store(reducer: LivenessFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: livenessRowPath)[1]
    let selection = row.select(\.detail)
    let notifications = track { read(kind, of: row, selection) }

    store.send(.remove(0))
    #expect(notifications.withLock { $0 } == 0)

    store.send(.remove(1))
    #expect(notifications.withLock { $0 } == 1)
    #expect(row.optionalState == nil && selection.optionalValue == nil)
  }

  @Test("A first state read inside the removal callback keeps the last row snapshot")
  func firstReadDuringRemoval() {
    let store = Store(reducer: LivenessFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: livenessRowPath)[1]
    let observed = OSAllocatedUnfairLock<String?>(initialState: nil)
    withObservationTracking {
      _ = row.isAlive
    } onChange: {
      MainActor.assumeIsolated {
        let title = row.state.detail.title
        observed.withLock { $0 = title }
      }
    }
    store.send(.remove(1))
    #expect(observed.withLock { $0 } == "row 1")
    #expect(!row.isAlive && row.optionalState == nil)
    #expect(row.state.detail.title == "row 1")
  }

  @Test("Releasing the store does not notify a reader of a single scope's or a selection's state")
  func storeReleaseDoesNotNotifyStateReaders() {
    var store: Store<LivenessFeature>? = Store(reducer: LivenessFeature(), initialState: .init())
    let child = store!.scope(state: \.child, action: livenessChildPath)
    let selection = store!.select(\.child.detail)
    let childState = track { _ = child.detail.title }
    let childRequireAlive = track { _ = child.requireAlive() }
    let selectionState = track { _ = selection.title }
    let selectionRequireAlive = track { _ = selection.requireAlive() }
    let childLiveness = track { _ = child.isAlive }
    let selectionLiveness = track { _ = selection.optionalValue }

    store = nil

    #expect(child.isAlive == false && selection.isAlive == false)
    #expect(childState.withLock { $0 } == 0)
    #expect(childRequireAlive.withLock { $0 } == 0)
    #expect(selectionState.withLock { $0 } == 0)
    #expect(selectionRequireAlive.withLock { $0 } == 0)
    // Control: the liveness readers of the same projections are notified.
    #expect(childLiveness.withLock { $0 } == 1)
    #expect(selectionLiveness.withLock { $0 } == 1)
  }
}
