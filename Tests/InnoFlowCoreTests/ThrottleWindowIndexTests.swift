// MARK: - ThrottleWindowIndexTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

// An ID cancellation visits only the throttle windows indexed under its ID:
// the windows that carry the ID through their owner or a retained request.
// These tests lock that the index follows what each window carries, and that
// a window carrying none of the cancelled IDs stays as it is, also the
// retained requests that can no longer proceed: the window drops those when
// a cancellation of an ID it carries visits it, takes a new request, or ends.

@MainActor
@Suite("Throttle window index", .serialized, .timeLimit(.minutes(1)))
struct ThrottleWindowIndexTests {
  private let window = AnyEffectID(StaticEffectID("throttle-index.window"))
  private let other = AnyEffectID(StaticEffectID("throttle-index.other"))
  private let x = AnyEffectID(StaticEffectID("throttle-index.x"))
  private let y = AnyEffectID(StaticEffectID("throttle-index.y"))
  private let z = AnyEffectID(StaticEffectID("throttle-index.z"))

  /// Makes `scope` the owner of its window, as a request the window admits.
  private func own(_ scope: DelayedEffectScope, in map: ThrottleStateMap<Int, Never>) {
    #expect(map.beginAdmission(scope))
    #expect(map.setScope(scope))
    map.endAdmission(for: scope.ownerID)
  }

  @Test("A window follows the IDs of its owner and retained requests through a handover")
  func windowFollowsTheIDsItCarries() {
    let map = ThrottleStateMap<Int, Never>()
    let opener = DelayedEffectScope(ownerID: window, inheritedCancellationIDs: [x], sequence: 1)
    let older = DelayedEffectScope(ownerID: window, inheritedCancellationIDs: [y], sequence: 2)
    let newer = DelayedEffectScope(ownerID: window, inheritedCancellationIDs: [z], sequence: 3)
    own(opener, in: map)
    for trailing in [older, newer] {
      own(trailing, in: map)
      map.storePending(.none, context: nil, scope: trailing, for: window)
    }

    // The opener no longer owns the window: `x` reaches nothing.
    map.clearStates(carrying: x) { _ in true }
    #expect(map.scope(for: window)?.sequence == 3)

    // `z` covers the newest request only: the window passes back to `older`.
    map.clearStates(carrying: z) { _ in true }
    #expect(map.scope(for: window)?.sequence == 2)
    #expect(map.pending(for: window)?.scope?.sequence == 2)
    #expect(map.indexedWindowCount == 1)

    // `y` covers what is left: the window resets and leaves the index.
    map.clearStates(carrying: y) { _ in true }
    #expect(map.scope(for: window) == nil)
    #expect(map.pending(for: window) == nil)
    #expect(map.indexedWindowCount == 0)
  }

  @Test("An ID cancellation leaves a window that carries none of its IDs as it is")
  func idCancellationLeavesWindowsThatDoNotCarryIt() {
    let map = ThrottleStateMap<Int, Never>()
    let boundaries = EffectCancellationBoundaries()
    let sequence = boundaries.nextSequence()
    let cancelledContext = boundaries.makeContext(sequence: sequence)
    boundaries.markCancelledAll(upTo: sequence)
    #expect(cancelledContext.shouldProceed == false)

    let request = DelayedEffectScope(ownerID: other, sequence: 1)
    own(request, in: map)
    map.storePending(.none, context: cancelledContext, scope: request, for: other)

    // The window carries neither `x` nor anything `x` covers: it keeps the
    // request that can no longer proceed, which it never fires.
    map.clearStates(carrying: x) { _ in true }
    #expect(map.pending(for: other) != nil)
    #expect(map.pendingToFire(for: other) == nil)

    // A cancellation of an ID the window carries visits it and drops that
    // request, while the owner it does not cover keeps the window.
    map.clearStates(carrying: other) { _ in false }
    #expect(map.pending(for: other) == nil)
    #expect(map.scope(for: other)?.sequence == 1)
  }

  @Test("A finished or cleared window leaves the index")
  func finishedWindowLeavesTheIndex() {
    let map = ThrottleStateMap<Int, Never>()
    let request = DelayedEffectScope(ownerID: window, inheritedCancellationIDs: [x], sequence: 1)
    own(request, in: map)
    map.storePending(.none, context: nil, scope: request, for: window)
    let generation = map.nextGeneration(for: window)
    #expect(map.indexedWindowCount == 1)

    #expect(map.finishState(for: window, generation: generation))
    #expect(map.indexedWindowCount == 0)
    map.clearStates(carrying: x) { _ in true }
    #expect(map.scope(for: window) == nil)

    own(DelayedEffectScope(ownerID: other, inheritedCancellationIDs: [y], sequence: 2), in: map)
    #expect(map.indexedWindowCount == 1)
    map.clearAll()
    #expect(map.indexedWindowCount == 0)
  }
}
