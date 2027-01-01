// MARK: - KeyPathSelectionQuietRetentionTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Observation
import Testing
import os

@testable import InnoFlowCore

// Locks what a key-path selection read once costs when its value never
// changes again. Its owner retains it after the read until a notification,
// so without one it stayed retained, and its key path evaluated by every
// refresh pass of the owner, for the owner's whole life. Now the owner asks
// the readers of a selection that went `selectionQuietSweepLimit` sweeps
// without a read or a change once, with a notification that carries no value
// change: a live reader reads again and keeps the selection, and the next
// ask comes after twice as many sweeps; a selection that no reader reads
// again is released at the next sweep. The counts here are deterministic
// (passes, evaluations, notifications), not times.

private let quietEvaluations = OSAllocatedUnfairLock(initialState: 0)

private struct QuietFeature: Reducer {
  struct State: Equatable, Sendable {
    var count = 0
    var unrelated = 0

    /// `count`, counting how often a projection evaluates it.
    var countedCount: Int {
      quietEvaluations.withLock { $0 += 1 }
      return count
    }
  }

  enum Action: Equatable, Sendable {
    case increment
    case touchUnrelated
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .increment:
      state.count += 1
    case .touchUnrelated:
      state.unrelated += 1
    }
    return .none
  }
}

/// Reads `countedCount` through a key-path selection the way a SwiftUI body
/// does: it selects again on every render and keeps no handle, and a
/// notification makes it render again once the change is applied.
@MainActor
private final class LiveReader {
  let store: Store<QuietFeature>
  private(set) var notifications = 0
  private var needsRender = false
  private(set) var shownCount = -1
  private(set) var selectionIdentities: Set<ObjectIdentifier> = []

  init(store: Store<QuietFeature>) {
    self.store = store
  }

  func renderIfNeeded() {
    if needsRender {
      render()
    }
  }

  func render() {
    needsRender = false
    withObservationTracking {
      let selection = store.select(\QuietFeature.State.countedCount)
      selectionIdentities.insert(ObjectIdentifier(selection))
      shownCount = selection.requireAlive()
    } onChange: { [self] in
      MainActor.assumeIsolated {
        notifications += 1
        needsRender = true
      }
    }
  }
}

@Suite(
  "A quiet key-path selection is asked once and released", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct KeyPathSelectionQuietRetentionTests {
  @Test("Rearming in the value change callback survives the next quiet sweeps")
  func synchronousReadRearmsRetention() {
    @MainActor
    final class Reader {
      let store = Store(reducer: QuietFeature(), initialState: .init())
      var notifications = 0

      func track() {
        withObservationTracking {
          _ = store.select(\QuietFeature.State.count).requireAlive()
        } onChange: { [weak self] in
          MainActor.assumeIsolated {
            self?.notifications += 1
            self?.track()
          }
        }
      }
    }
    let reader = Reader()
    reader.track()
    reader.store.send(.increment)
    #expect(reader.notifications == 1)
    for _ in 1..<(2 * Int(selectionQuietSweepInterval)) {
      reader.store.send(.touchUnrelated)
    }
    let before = reader.notifications
    reader.store.send(.increment)
    #expect(reader.notifications == before + 1)
    #expect(reader.store.state.count == 2)
  }

  @Test("A selection read once whose value never changes stops being evaluated")
  func readOnceSelectionStopsBeingEvaluated() {
    let store = Store(reducer: QuietFeature(), initialState: .init())
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    weak var weakSelection: SelectedStore<Int>?
    do {
      let selection = store.select(\QuietFeature.State.countedCount)
      withObservationTracking {
        _ = selection.requireAlive()
      } onChange: {
        notifications.withLock { $0 += 1 }
      }
      weakSelection = selection
    }
    #expect(weakSelection != nil)

    // Five sweeps of quiet passes: the second asks the reader, which does
    // not read again, and the third releases the selection.
    for _ in 0..<(5 * Int(selectionQuietSweepInterval)) {
      store.send(.touchUnrelated)
    }
    let evaluationsBefore = quietEvaluations.withLock { $0 }
    for _ in 0..<Int(selectionQuietSweepInterval) {
      store.send(.touchUnrelated)
    }

    #expect(weakSelection == nil)
    #expect(notifications.withLock { $0 } == 1)
    #expect(quietEvaluations.withLock { $0 } == evaluationsBefore)
  }

  @Test("A live reader keeps one selection, is asked rarely and sees every change")
  func liveReaderKeepsSelectionAndSeesChanges() {
    let store = Store(reducer: QuietFeature(), initialState: .init())
    let reader = LiveReader(store: store)
    reader.render()

    let quietPasses = 100 * Int(selectionQuietSweepInterval)
    for _ in 0..<quietPasses {
      store.send(.touchUnrelated)
      reader.renderIfNeeded()
    }
    // Asked after 2, 5, 10, 19, 36 and 69 sweeps: each answer doubles the
    // number of quiet sweeps before the next ask.
    let asks = reader.notifications
    #expect(asks == 6, "asked \(asks) times in \(quietPasses) quiet passes")
    #expect(reader.selectionIdentities.count == 1)

    store.send(.increment)
    reader.renderIfNeeded()

    #expect(reader.notifications == asks + 1)
    #expect(reader.shownCount == 1)
    #expect(reader.selectionIdentities.count == 1)
  }

  @Test("A selection notified of a change and not read again is released at the second sweep")
  func notifiedSelectionWithoutReadIsReleased() {
    let store = Store(reducer: QuietFeature(), initialState: .init())
    weak var weakSelection: SelectedStore<Int>?
    do {
      let selection = store.select(\QuietFeature.State.countedCount)
      withObservationTracking {
        _ = selection.requireAlive()
      } onChange: {
      }
      weakSelection = selection
    }

    store.send(.increment)
    #expect(weakSelection != nil)
    for _ in 0..<(2 * Int(selectionQuietSweepInterval)) {
      store.send(.touchUnrelated)
    }

    #expect(weakSelection == nil)
  }

  @Test("Control: a selection read in every sweep is never asked and stays retained")
  func selectionReadInEverySweepIsNeverAsked() {
    let store = Store(reducer: QuietFeature(), initialState: .init())
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    let selection = store.select(\QuietFeature.State.countedCount)
    for _ in 0..<20 {
      withObservationTracking {
        _ = selection.requireAlive()
      } onChange: {
        notifications.withLock { $0 += 1 }
      }
      for _ in 0..<Int(selectionQuietSweepInterval) {
        store.send(.touchUnrelated)
      }
    }

    #expect(notifications.withLock { $0 } == 0)
    #expect(selection.isRetainedForObservation)
  }
}
