// MARK: - ProjectionReleaseEvaluationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Dispatch
import InnoFlowCore
import Observation
import Testing
import os

// Locks that a store never evaluates a projection's key path once the
// projection is gone. A single scope is cached weakly: after its last handle
// is released nothing vouches for its key path, which can then be invalid for
// later states — an array subscript whose element the reducer removes. The
// store must not evaluate it again, wherever the release happens: between
// actions, inside a reducer, inside an observer callback during a refresh
// pass, or on another thread, before any cleanup the release leaves for the
// main actor has run. Releasing a scope notifies no one. A row deactivated
// because its element was removed no longer vouches for its collection's key
// path either, whether the store evicted it or a caller still holds it.
//
// The other direction is locked too: a refresh pass compares the state before
// and after an action only under the keys registered when the pass began. A
// projection that an observer callback creates during the pass already shows
// the new state, and its key path may not be valid for the previous one (an
// element the action appended).
//
// Two controls lock the alternatives the documentation recommends for key
// paths that must outlive an element: resolving a nested collection by
// identity, and an identity lookup above an open optional child.
//
// The key paths read the third element through a computed property that
// records an evaluation against a state without that element instead of
// trapping, so a defect fails an expectation instead of the test process.

private let invalidEvaluations = OSAllocatedUnfairLock(initialState: [String]())
private let validEvaluations = OSAllocatedUnfairLock(initialState: 0)

private struct ReleaseRow: Equatable, Sendable, Identifiable {
  let id: Int
  var value = 0
}

private struct ReleaseEditor: Equatable, Sendable {
  var instance: Int
}

private struct ReleaseSection: Equatable, Sendable, Identifiable {
  let id: Int
  var rows: [ReleaseRow] = [ReleaseRow(id: 0), ReleaseRow(id: 1)]
  var editor: ReleaseEditor?
}

private struct ReleaseState: Equatable, Sendable {
  struct Child: Equatable, Sendable {
    var number = 0
  }

  var items: [ReleaseRow] = (0..<3).map { ReleaseRow(id: $0) }
  var sections: [ReleaseSection] = (0..<3).map { ReleaseSection(id: $0) }
  var identifiedSections = IdentifiedArray(uniqueElements: (0..<3).map { ReleaseSection(id: $0) })
  var child = Child()
  var other = 0

  /// `items[2]`, recording an evaluation against a state without a third item.
  var thirdItem: ReleaseRow {
    guard items.count > 2 else {
      invalidEvaluations.withLock { $0.append("thirdItem") }
      return ReleaseRow(id: -1)
    }
    validEvaluations.withLock { $0 += 1 }
    return items[2]
  }

  /// `sections[2].rows`, recording an evaluation against a state without a
  /// third section.
  var thirdSectionRows: [ReleaseRow] {
    guard sections.count > 2 else {
      invalidEvaluations.withLock { $0.append("thirdSectionRows") }
      return []
    }
    return sections[2].rows
  }

  /// `items[3]`, recording an evaluation against a state without a fourth
  /// item.
  var fourthItem: ReleaseRow {
    guard items.count > 3 else {
      invalidEvaluations.withLock { $0.append("fourthItem") }
      return ReleaseRow(id: -1)
    }
    return items[3]
  }

  /// `sections[3].rows`, recording an evaluation against a state without a
  /// fourth section.
  var fourthSectionRows: [ReleaseRow] {
    guard sections.count > 3 else {
      invalidEvaluations.withLock { $0.append("fourthSectionRows") }
      return []
    }
    return sections[3].rows
  }

  /// The rows of the section with `id`, resolved by identity: no rows once
  /// that section is gone.
  subscript(rowsOfSection id: Int) -> [ReleaseRow] {
    sections.first { $0.id == id }?.rows ?? []
  }
}

private enum ReleaseRowAction: Sendable {
  case bump
}

private enum ReleaseChildAction: Sendable {
  case bump
}

private enum ReleaseEditorAction: Sendable {
  case noop
}

private enum ReleaseSectionAction: Sendable {
  case openEditor
  case editor(ReleaseEditorAction)
}

private enum ReleaseAction: Sendable {
  case item(ReleaseRowAction)
  case child(ReleaseChildAction)
  case row(id: Int, action: ReleaseRowAction)
  case section(ReleaseSectionAction)
  case removeIdentifiedSection(Int)
  case bumpThirdItem
  case bumpChild
  case bumpChildAndThirdItem
  case removeLastItem
  case clearThirdSection
  case removeLastSection
  case touchOther
  /// Appends a fourth item and changes `other`, which a key-path selection
  /// observes.
  case appendItemAndTouch
  case bumpFourthItem
  /// Appends a fourth section and changes `other`.
  case appendSectionAndTouch
  case bumpFourthSectionFirstRow
  case removeFourthSectionFirstRow
}

private typealias ReleaseFeature = Reduce<ReleaseState, ReleaseAction, Never>
private typealias RowScope = ScopedStore<ReleaseFeature, ReleaseRow, ReleaseRowAction>

/// Runs `body` at the start of every reduction, while the reducer holds
/// exclusive access to the store's state.
@MainActor
private final class ReductionHook {
  var body: (@MainActor (ReleaseAction) -> Void)?
}

@MainActor
private final class ScopeHolder {
  var scope: RowScope?
  var rows: [RowScope] = []
}

/// A value that changes every time it is read, for a selection without
/// dependencies: the store refreshes such a selection first in every pass.
private let passCounter = OSAllocatedUnfairLock(initialState: 0)

private func releaseFeature(_ hook: ReductionHook? = nil) -> ReleaseFeature {
  Reduce { state, action in
    if let hook {
      MainActor.assumeIsolated { hook.body?(action) }
    }
    switch action {
    case .item, .child, .row, .section:
      break
    case .removeIdentifiedSection(let id):
      _ = state.identifiedSections.remove(id: id)
    case .bumpThirdItem:
      state.items[2].value += 1
    case .bumpChild:
      state.child.number += 1
    case .bumpChildAndThirdItem:
      state.child.number += 1
      state.items[2].value += 1
    case .removeLastItem:
      state.items.removeLast()
    case .clearThirdSection:
      state.sections[2].rows.removeAll()
    case .removeLastSection:
      state.sections.removeLast()
    case .touchOther:
      state.other += 1
    case .appendItemAndTouch:
      state.items.append(ReleaseRow(id: state.items.count))
      state.other += 1
    case .bumpFourthItem:
      state.items[3].value += 1
    case .appendSectionAndTouch:
      state.sections.append(ReleaseSection(id: state.sections.count))
      state.other += 1
    case .bumpFourthSectionFirstRow:
      state.sections[3].rows[0].value += 1
    case .removeFourthSectionFirstRow:
      state.sections[3].rows.removeFirst()
    }
    return .none
  }
}

private let itemPath = CasePath<ReleaseAction, ReleaseRowAction>(
  embed: { .item($0) },
  extract: {
    guard case .item(let action) = $0 else { return nil }
    return action
  }
)

private let childPath = CasePath<ReleaseAction, ReleaseChildAction>(
  embed: { .child($0) },
  extract: {
    guard case .child(let action) = $0 else { return nil }
    return action
  }
)

private let rowPath = CollectionActionPath<ReleaseAction, Int, ReleaseRowAction>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private let sectionPath = CasePath<ReleaseAction, ReleaseSectionAction>(
  embed: { .section($0) },
  extract: {
    guard case .section(let action) = $0 else { return nil }
    return action
  }
)

private let editorPath = CasePath<ReleaseSectionAction, ReleaseEditorAction>(
  embed: { .editor($0) },
  extract: {
    guard case .editor(let action) = $0 else { return nil }
    return action
  }
)

/// A section whose editor is an optional child with its own lifetime.
private func sectionFeature() -> some Reducer<ReleaseSection, ReleaseSectionAction, Never> {
  Reduce<ReleaseSection, ReleaseSectionAction, Never> { state, action in
    if case .openEditor = action {
      state.editor = ReleaseEditor(instance: state.id)
    }
    return .none
  }
  .optionalChild(
    state: \ReleaseSection.editor,
    action: editorPath,
    instanceID: { $0.instance },
    reducer: Reduce<ReleaseEditor, ReleaseEditorAction, Never> { _, _ in .none }
  )
}

@MainActor
@Suite("A released projection's key path is not evaluated", .serialized, .timeLimit(.minutes(5)))
struct ProjectionReleaseEvaluationTests {
  private func resetEvaluations() {
    invalidEvaluations.withLock { $0.removeAll() }
    validEvaluations.withLock { $0 = 0 }
  }

  @Test("A released single scope's key path is not evaluated for later states")
  func releasedSingleScopeIsNotEvaluated() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    weak var weakScope: RowScope?
    do {
      let scope = store.scope(state: \.thirdItem, action: itemPath)
      weakScope = scope
      #expect(scope.optionalState?.id == 2)
    }
    #expect(weakScope == nil)

    store.send(.removeLastItem)
    store.send(.touchOther)

    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(store.projectionObserverStats.registeredObservers == 0)
  }

  @Test("Control: a held single scope keeps following its key path")
  func heldSingleScopeIsEvaluated() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    let scope = store.scope(state: \.thirdItem, action: itemPath)
    let evaluationsBefore = validEvaluations.withLock { $0 }

    store.send(.bumpThirdItem)

    #expect(validEvaluations.withLock { $0 } > evaluationsBefore)
    #expect(scope.optionalState?.value == 1)
    #expect(invalidEvaluations.withLock { $0 } == [])
  }

  @Test("A scope released inside a reducer is not evaluated for the state that reduction produces")
  func scopeReleasedInsideAReducerIsNotEvaluated() {
    resetEvaluations()
    let hook = ReductionHook()
    let holder = ScopeHolder()
    let store = Store(reducer: releaseFeature(hook), initialState: .init())
    holder.scope = store.scope(state: \.thirdItem, action: itemPath)
    weak let weakScope = holder.scope
    hook.body = { action in
      if case .removeLastItem = action {
        holder.scope = nil
      }
    }

    // The reducer releases the last handle while it reduces, then removes the
    // element the scope's key path reads.
    store.send(.removeLastItem)
    hook.body = nil

    #expect(weakScope == nil)
    #expect(store.state.items.count == 2)
    store.send(.touchOther)
    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(store.projectionObserverStats.registeredObservers == 0)
  }

  @Test(
    "A scope released by an observer callback during a refresh pass is not evaluated again",
    arguments: [false, true]
  )
  func scopeReleasedInsideAnObserverCallbackIsNotEvaluated(passRefreshesReleasedScope: Bool) {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    let child = store.scope(state: \.child, action: childPath)
    let number = child.select(\ReleaseState.Child.number)
    let holder = ScopeHolder()
    holder.scope = store.scope(state: \.thirdItem, action: itemPath)
    weak let weakScope = holder.scope
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = number.optionalValue
    } onChange: {
      notifications.withLock { $0 += 1 }
      // Runs inside the child scope's refresh of its selection, which runs
      // inside the store's refresh pass.
      MainActor.assumeIsolated { holder.scope = nil }
    }

    // When the action also changes the released scope's value, the pass
    // refreshes that scope too and holds it until its callbacks have run;
    // otherwise the scope goes away in the middle of the pass.
    store.send(passRefreshesReleasedScope ? .bumpChildAndThirdItem : .bumpChild)

    #expect(notifications.withLock { $0 } == 1)
    #expect(weakScope == nil)
    #expect(number.optionalValue == 1)

    store.send(.removeLastItem)
    store.send(.touchOther)
    #expect(invalidEvaluations.withLock { $0 } == [])
    // Only `child` is left in the store's registry.
    #expect(store.projectionObserverStats.registeredObservers == 1)
    #expect(child.optionalState?.number == 1)
  }

  enum ReleasedProjection: CaseIterable, Sendable {
    case scope
    /// A key-path selection that was never read, so its owner does not
    /// retain it. Its deinitializer, which unregisters it, runs on the main
    /// actor.
    case selection
  }

  @Test(
    "A projection released on another thread is not evaluated, also before main-actor cleanup ran",
    arguments: ReleasedProjection.allCases
  )
  func projectionReleasedOffTheMainActorIsNotEvaluated(projection: ReleasedProjection) {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    let held = OSAllocatedUnfairLock<(any AnyObject & Sendable)?>(
      initialState: projection == .scope
        ? store.scope(state: \.thirdItem, action: itemPath)
        : store.select(\.thirdItem)
    )
    weak let weakProjection = held.withLock { $0 }
    let released = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      // A local's lifetime can last until the end of its scope, so the last
      // reference goes away at the end of this block, outside the lock and
      // before the signal.
      do {
        let taken = held.withLock { value in
          defer { value = nil }
          return value
        }
        withExtendedLifetime(taken) {}
      }
      released.signal()
    }
    released.wait()

    // This test still occupies the main actor, so nothing that a release
    // leaves for the main actor can have run yet.
    #expect(weakProjection == nil)
    store.send(.removeLastItem)
    store.send(.touchOther)

    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(store.state.items.count == 2)
  }

  @Test("Releasing a scope notifies no reader of the scope or of its selections")
  func releasingAScopeNotifiesNoOne() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    var scope: RowScope? = store.scope(state: \.thirdItem, action: itemPath)
    let selection = scope!.select(\ReleaseRow.value)
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = scope?.optionalState
      _ = selection.optionalValue
      _ = selection.isAlive
    } onChange: {
      notifications.withLock { $0 += 1 }
    }
    weak let weakScope = scope

    scope = nil

    #expect(weakScope == nil)
    #expect(notifications.withLock { $0 } == 0)
    store.send(.bumpThirdItem)
    store.send(.removeLastItem)
    #expect(notifications.withLock { $0 } == 0)
    #expect(selection.isAlive == false)
    #expect(selection.optionalValue == nil)
    #expect(invalidEvaluations.withLock { $0 } == [])
  }

  @Test("Rows evicted with their removed elements are not evaluated again")
  func evictedCollectionRowsAreNotEvaluated() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    weak var weakRow: RowScope?
    do {
      let rows = store.scope(collection: \.thirdSectionRows, action: rowPath)
      #expect(rows.map(\.id) == [0, 1])
      weakRow = rows.first
    }

    // Removing every element deactivates and evicts every row of the family.
    store.send(.clearThirdSection)
    #expect(weakRow == nil)

    store.send(.removeLastSection)
    store.send(.touchOther)
    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(store.projectionObserverStats.registeredObservers == 0)
  }

  @Test("Removed rows that a caller still holds do not keep their collection's key path evaluated")
  func deactivatedHeldRowsAreNotEvaluated() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    // As a view still showing them.
    let rows = store.scope(collection: \.thirdSectionRows, action: rowPath)

    store.send(.clearThirdSection)
    #expect(rows.map(\.isAlive) == [false, false])

    // A deactivated row never refreshes again, so nothing vouches for the
    // key path any more.
    store.send(.removeLastSection)
    store.send(.touchOther)
    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(store.projectionObserverStats.registeredObservers == 0)
    withExtendedLifetime(rows) {}
  }

  /// Where an observer callback runs during a refresh pass.
  enum PassPhase: CaseIterable, Sendable {
    /// A selection without dependencies, which every pass refreshes first.
    case alwaysRefresh
    /// A key-path selection, refreshed when its dependency changed.
    case dependency
  }

  /// A selection whose callback runs in `phase` of the next pass that
  /// `.appendSectionAndTouch` or `.appendItemAndTouch` starts.
  private func selection(
    notifiedIn phase: PassPhase,
    of store: Store<ReleaseFeature>
  ) -> SelectedStore<Int> {
    switch phase {
    case .alwaysRefresh:
      store.select { () -> Int in
        passCounter.withLock { count in
          count += 1
          return count
        }
      }
    case .dependency:
      store.select(\ReleaseState.other)
    }
  }

  @Test(
    "A row family first scoped by a callback of a pass is not compared with the state before it",
    arguments: PassPhase.allCases
  )
  func familyFirstScopedDuringAPassIsNotComparedWithThePreviousState(phase: PassPhase) {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    let trigger = selection(notifiedIn: phase, of: store)
    let holder = ScopeHolder()
    withObservationTracking {
      _ = trigger.optionalValue
    } onChange: {
      MainActor.assumeIsolated {
        // The store already holds the reduced state, with a fourth section.
        holder.rows = store.scope(collection: \.fourthSectionRows, action: rowPath)
      }
    }

    store.send(.appendSectionAndTouch)

    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(holder.rows.map(\.id) == [0, 1])
    #expect(holder.rows.map(\.isAlive) == [true, true])

    // Later passes compare the family: a value change reaches its row, and a
    // structural change deactivates exactly the removed row while the other
    // keeps resolving its own element.
    store.send(.bumpFourthSectionFirstRow)
    #expect(holder.rows[0].optionalState?.value == 1)
    store.send(.removeFourthSectionFirstRow)
    #expect(holder.rows.map(\.isAlive) == [false, true])
    #expect(holder.rows[1].optionalState?.id == 1)
    #expect(invalidEvaluations.withLock { $0 } == [])
    withExtendedLifetime(trigger) {}
  }

  @Test(
    "A scope created by a callback before the pass compares dependencies is not compared with the previous state"
  )
  func scopeCreatedDuringAPassIsNotComparedWithThePreviousState() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    let trigger = selection(notifiedIn: .alwaysRefresh, of: store)
    let holder = ScopeHolder()
    withObservationTracking {
      _ = trigger.optionalValue
    } onChange: {
      MainActor.assumeIsolated {
        holder.scope = store.scope(state: \.fourthItem, action: itemPath)
      }
    }

    store.send(.appendItemAndTouch)

    #expect(invalidEvaluations.withLock { $0 } == [])
    #expect(holder.scope?.optionalState?.id == 3)
    store.send(.bumpFourthItem)
    #expect(holder.scope?.optionalState?.value == 1)
    #expect(invalidEvaluations.withLock { $0 } == [])
    withExtendedLifetime(trigger) {}
  }

  @Test("Control: rows scoped through an identity lookup outlive their section's removal")
  func identityResolvedNestedRowsOutliveTheirSectionsRemoval() {
    resetEvaluations()
    let store = Store(reducer: releaseFeature(), initialState: .init())
    // As a section view holds them while the section is removed.
    let rows = store.scope(collection: \.[rowsOfSection: 2], action: rowPath)
    #expect(rows.map(\.id) == [0, 1])

    store.send(.removeLastSection)
    store.send(.touchOther)

    #expect(rows.map(\.isAlive) == [false, false])
    #expect(store.state.sections.count == 2)
  }

  @Test("Control: an open optional child below an identity lookup closes when its element goes")
  func openChildBelowAnIdentityLookupClosesOnRemoval() {
    let store = Store(
      reducer: CombineReducers {
        releaseFeature()
        IfLet(
          state: \ReleaseState.identifiedSections[id: 2],
          action: sectionPath,
          reducer: sectionFeature()
        )
      },
      initialState: .init()
    )
    store.send(.section(.openEditor))
    #expect(store.effectBridge.childLifetimeRegistry.activeOwnerCount == 1)

    // Reconciliation reads the slot through the lookup, which yields `nil`.
    store.send(.removeIdentifiedSection(2))

    #expect(store.effectBridge.childLifetimeRegistry.activeOwnerCount == 0)
    #expect(store.state.identifiedSections.count == 2)
  }
}
