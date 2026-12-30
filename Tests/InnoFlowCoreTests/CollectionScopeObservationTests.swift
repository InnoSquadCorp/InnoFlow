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
//
// The store keeps one row family for a collection key path. A scope of the
// key path through another action path or child type replaces the family, and
// the rows of the replaced one that nobody kept are released, so they report
// nothing more. A body that read their values is then re-evaluated after the
// next action, and from the first replacement until the store retains no row
// of the key path every body that scopes it depends on the parent's state.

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

/// Another path of the same child action. A path made by hand has an identity
/// of its own, so the two paths name two row families.
private let otherScopeRowPath = CollectionActionPath<ScopeFeature.Action, Int, Void>(
  embed: { id, _ in .row(id: id) },
  extract: {
    guard case .row(let id) = $0 else { return nil }
    return (id, ())
  }
)

/// A path of another child action type.
private let scopeBumpPath = CollectionActionPath<ScopeFeature.Action, Int, Bool>(
  embed: { id, _ in .bump(id) },
  extract: {
    guard case .bump(let id) = $0 else { return nil }
    return (id, true)
  }
)

/// Stands for a SwiftUI body: evaluated again once Observation reported a
/// change of something its last evaluation read.
@MainActor
private final class TrackedBody {
  private let evaluate: @MainActor () -> Int
  private(set) var shown = -1
  private(set) var evaluations = 0
  private var needsEvaluation = true

  init(_ evaluate: @escaping @MainActor () -> Int) {
    self.evaluate = evaluate
  }

  func renderIfNeeded() {
    while needsEvaluation {
      needsEvaluation = false
      evaluations += 1
      shown = withObservationTracking {
        evaluate()
      } onChange: {
        MainActor.assumeIsolated { self.needsEvaluation = true }
      }
    }
  }
}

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

  @Test("The evaluation that creates the rows is evaluated once more by the next action")
  func creatingEvaluationDependsOnTheStateOnce() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let body = TrackedBody { store.scope(collection: \.rows, action: scopeRowPath).count }

    // Creating a row reads the parent state.
    body.renderIfNeeded()
    store.send(.touchOther)
    body.renderIfNeeded()
    #expect(body.evaluations == 2)

    // The rows exist now: the body depends on the structure alone.
    store.send(.touchOther)
    store.send(.bump(1))
    body.renderIfNeeded()
    #expect(body.evaluations == 2)
    #expect(body.shown == 4)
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

  enum OtherScope: String, CaseIterable, Sendable {
    case anotherPath, anotherChildAction
  }

  private func valueSum(of store: Store<ScopeFeature>) -> Int {
    store.state.storage.reduce(0) { $0 + $1.value }
  }

  /// A body that shows the sum of the rows' values and keeps no row, evaluated
  /// until it depends on what a repeated scope records: the first evaluation
  /// creates the rows, which reads the parent's state.
  private func settledSumBody(of store: Store<ScopeFeature>) -> TrackedBody {
    let body = TrackedBody {
      store.scope(collection: \.rows, action: scopeRowPath).reduce(0) { $0 + $1.value }
    }
    body.renderIfNeeded()
    store.send(.touchOther)
    body.renderIfNeeded()
    return body
  }

  /// A body that scopes the same collection through `other` and keeps its rows.
  private func keepingBody(
    of store: Store<ScopeFeature>,
    through other: OtherScope
  ) -> TrackedBody {
    var kept: [AnyObject] = []
    return TrackedBody {
      switch other {
      case .anotherPath:
        kept = store.scope(collection: \.rows, action: otherScopeRowPath)
      case .anotherChildAction:
        kept = store.scope(collection: \.rows, action: scopeBumpPath)
      }
      return kept.count
    }
  }

  @Test("Control: a body that reads row values through one path follows them through its rows")
  func singlePathReaderFollowsItsRows() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let sum = settledSumBody(of: store)
    let settled = sum.evaluations

    store.send(.touchOther)
    sum.renderIfNeeded()
    #expect(sum.evaluations == settled)

    store.send(.bump(1))
    sum.renderIfNeeded()
    #expect(sum.evaluations == settled + 1)
    #expect(sum.shown == 1)
    #expect(store.collectionScopeCache.sharedKeyPathCount == 0)
  }

  @Test(
    "A body that read row values is re-evaluated after another scope replaced its rows",
    arguments: OtherScope.allCases)
  func replacedRowFamilyInvalidatesItsReader(other: OtherScope) {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let sum = settledSumBody(of: store)
    // A second screen scopes the collection through another signature: the
    // store now retains its rows instead of the ones `sum` read.
    let list = keepingBody(of: store, through: other)
    list.renderIfNeeded()
    #expect(store.collectionScopeCache.sharedKeyPathCount == 1)

    for id in [1, 0, 2, 1] {
      store.send(.bump(id))
      sum.renderIfNeeded()
      list.renderIfNeeded()
      #expect(sum.shown == valueSum(of: store))
    }
    #expect(sum.shown == 4)
  }

  @Test("Bodies that scope one collection through two paths are evaluated once per action")
  func sharedKeyPathReadersDoNotInvalidateEachOther() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let sum = settledSumBody(of: store)
    let list = keepingBody(of: store, through: .anotherPath)
    list.renderIfNeeded()
    store.send(.bump(2))
    sum.renderIfNeeded()
    list.renderIfNeeded()
    let settled = (sum: sum.evaluations, list: list.evaluations)

    // Each evaluation replaces the other body's row family. That alone
    // invalidates neither: without an action nothing is evaluated again.
    for _ in 0..<3 {
      sum.renderIfNeeded()
      list.renderIfNeeded()
    }
    #expect(sum.evaluations == settled.sum)
    #expect(list.evaluations == settled.list)

    // While the key path is shared its readers depend on the parent's state.
    store.send(.touchOther)
    sum.renderIfNeeded()
    list.renderIfNeeded()
    #expect(sum.evaluations == settled.sum + 1)
    #expect(list.evaluations == settled.list + 1)
    #expect(sum.shown == valueSum(of: store))
  }

  @Test(
    "While a key path is shared, a body that finds its rows cached depends on the parent's state")
  func sharedKeyPathCacheHitRecordsTheState() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    let sum = settledSumBody(of: store)
    // Another signature replaces the rows once. The next action evaluates
    // `sum` again, which creates its rows anew.
    _ = store.scope(collection: \.rows, action: otherScopeRowPath)
    store.send(.touchOther)
    sum.renderIfNeeded()
    // This evaluation finds those rows cached, so it creates none: only the
    // shared key path makes it depend on the state.
    store.send(.touchOther)
    sum.renderIfNeeded()

    // The rows are replaced again, and replacing the rows of a key path that
    // is already shared notifies no one.
    _ = store.scope(collection: \.rows, action: otherScopeRowPath)
    store.send(.bump(1))
    sum.renderIfNeeded()
    #expect(sum.shown == 1)
    #expect(sum.shown == valueSum(of: store))
  }

  @Test("A key path is shared only while the store retains a row of it")
  func sharedKeyPathEndsWithItsLastRow() {
    let store = Store(reducer: ScopeFeature(), initialState: .init())
    _ = store.scope(collection: \.rows, action: scopeRowPath)
    _ = store.scope(collection: \.rows, action: otherScopeRowPath)
    #expect(store.collectionScopeCache.sharedKeyPathCount == 1)

    for id in 0..<4 { store.send(.remove(id)) }
    #expect(store.collectionScopeCache.sharedKeyPathCount == 0)
    #expect(store.collectionScopeCache.entryCounts.families == 0)
    #expect(store.collectionScopeCache.entryCounts.structureSignals == 0)

    // Scoped through one path again, a reader depends on the structure only.
    store.send(.append(7))
    let rows = store.scope(collection: \.rows, action: scopeRowPath)
    let notifications = trackScope(of: store)
    store.send(.touchOther)
    store.send(.bump(7))
    #expect(notifications.withLock { $0 } == 0)
    #expect(rows.map { $0.optionalState?.value } == [1])
    #expect(store.collectionScopeCache.sharedKeyPathCount == 0)
  }
}
