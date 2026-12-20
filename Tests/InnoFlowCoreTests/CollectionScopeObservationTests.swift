// MARK: - CollectionScopeObservationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import Observation
import Testing
import os

// Locks what a body that calls `scope(collection:)` depends on. The rows it
// returns stay the same objects while the collection's ids, their order and
// their number stay the same, and each row reports its own element's value,
// so only such a structural change invalidates that body; while the
// collection is empty, any change of the parent's state does. Repeating the
// call while no structural change happened returns the same rows without
// reading the collection.

private let collectionReads = OSAllocatedUnfairLock(initialState: 0)

private struct ScopeRow: Equatable, Identifiable, Sendable {
  let id: Int
  var value = 0
}

private struct ScopeFeature: Reducer {
  struct State: Equatable, Sendable {
    var storage = (0..<4).map { ScopeRow(id: $0) }
    var other = 0

    /// The scoped collection; counts its reads.
    var rows: [ScopeRow] {
      collectionReads.withLock { $0 += 1 }
      return storage
    }
  }

  enum Action: Sendable {
    case touchOther
    case bump(Int)
    case append(Int)
    case remove(Int)
    case reverse
    case row(id: Int)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .touchOther:
      state.other += 1
    case .bump(let id), .row(let id):
      if let index = state.storage.firstIndex(where: { $0.id == id }) {
        state.storage[index].value += 1
      }
    case .append(let id):
      state.storage.append(ScopeRow(id: id))
    case .remove(let id):
      state.storage.removeAll { $0.id == id }
    case .reverse:
      state.storage.reverse()
    }
    return .none
  }
}

private let scopeRowPath = CollectionActionPath<ScopeFeature.Action, Int, Void>(
  embed: { id, _ in .row(id: id) },
  extract: {
    guard case .row(let id) = $0 else { return nil }
    return (id, ())
  }
)

@Suite(
  "A collection scope's reader depends on the collection's rows", .serialized,
  .timeLimit(.minutes(5)))
@MainActor
struct CollectionScopeObservationTests {
  enum StructuralChange: String, CaseIterable, Sendable {
    case append, remove, move
  }

  private func trackScope(of store: Store<ScopeFeature>) -> OSAllocatedUnfairLock<Int> {
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = store.scope(collection: \.rows, action: scopeRowPath)
    } onChange: {
      notifications.withLock { $0 += 1 }
    }
    return notifications
  }

  @Test(
    "A change outside the collection or of an element's value does not invalidate the scoping body")
  func nonStructuralChangesDoNotInvalidate() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let rows = store.scope(collection: \.rows, action: scopeRowPath)
    let notifications = trackScope(of: store)

    store.send(.touchOther)
    store.send(.bump(1))
    rows[2].send(())

    #expect(notifications.withLock { $0 } == 0)
    // The rows report the values themselves.
    #expect(rows.map { $0.optionalState?.value } == [0, 1, 1, 0])
  }

  @Test("A structural change invalidates the scoping body", arguments: StructuralChange.allCases)
  func structuralChangeInvalidates(change: StructuralChange) {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let notifications = trackScope(of: store)

    switch change {
    case .append: store.send(.append(9))
    case .remove: store.send(.remove(2))
    case .move: store.send(.reverse)
    }

    #expect(notifications.withLock { $0 } == 1)
    let expectedIDs: [Int] =
      switch change {
      case .append: [0, 1, 2, 3, 9]
      case .remove: [0, 1, 3]
      case .move: [3, 2, 1, 0]
      }
    #expect(store.scope(collection: \.rows, action: scopeRowPath).map(\.id) == expectedIDs)
  }

  @Test("Control: a body that scoped an empty collection is invalidated when an element is added")
  func emptyCollectionScopeIsInvalidatedByTheFirstElement() {
    var empty = ScopeFeature.State()
    empty.storage = []
    let store = Store(reducer: ScopeFeature(), initialState: empty)
    let notifications = trackScope(of: store)

    store.send(.append(5))

    #expect(notifications.withLock { $0 } == 1)
    #expect(store.scope(collection: \.rows, action: scopeRowPath).map(\.id) == [5])
  }

  @Test(
    "Repeating the scope without a structural change returns the same rows without reading the collection"
  )
  func repeatedScopeWithoutStructuralChangeIsFree() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let first = store.scope(collection: \.rows, action: scopeRowPath)
    store.send(.touchOther)
    store.send(.bump(3))

    collectionReads.withLock { $0 = 0 }
    let again = (0..<3).map { _ in store.scope(collection: \.rows, action: scopeRowPath) }

    #expect(collectionReads.withLock { $0 } == 0)
    #expect(
      again.allSatisfy { rows in rows.count == 4 && zip(rows, first).allSatisfy { $0 === $1 } })

    // Control: after a structural change the next scope reads the collection.
    store.send(.append(7))
    collectionReads.withLock { $0 = 0 }
    let changed = store.scope(collection: \.rows, action: scopeRowPath)
    #expect(collectionReads.withLock { $0 } > 0)
    #expect(changed.map(\.id) == [0, 1, 2, 3, 7])
    #expect(zip(changed, first).allSatisfy { $0 === $1 })
  }
}
