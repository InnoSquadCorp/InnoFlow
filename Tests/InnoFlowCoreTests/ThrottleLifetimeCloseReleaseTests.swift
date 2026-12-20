// MARK: - ThrottleLifetimeCloseReleaseTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// Closing an optional child lifetime cancels the IDs of the lifetimes nested
// in it before its own. A throttle window inside the closing lifetime keeps
// the trailing requests it superseded until the lifetime's own ID
// cancellation removes them, which releases their dispatches at once: the
// ID cancellation of a nested lifetime does not visit a window that carries
// none of its IDs, so it never drops those requests silently first.

private let windowID = EffectID<String>("throttle-lifetime-close-window")
private let probeID = EffectID<String>("throttle-lifetime-close-probe")

/// A store clock whose time stands still and whose timers wake only when
/// they are cancelled.
private final class StillClock: Sendable {
  private struct State {
    var reads = 0
    var sleepers: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    var nextSleeper: UInt64 = 0
  }

  private let state = Mutex(State())
  private let origin = ContinuousClock.now

  var storeClock: StoreClock {
    StoreClock(
      now: { [self] in
        state.withLock { $0.reads += 1 }
        return origin
      },
      sleep: { [self] _ in try await park() }
    )
  }

  /// Clock reads so far.
  var reads: Int { state.withLock(\.reads) }

  private func park() async throws {
    let id = state.withLock { state -> UInt64 in
      state.nextSleeper += 1
      return state.nextSleeper
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        state.withLock { $0.sleepers[id] = continuation }
        if Task.isCancelled { cancelSleep(id) }
      }
    } onCancel: {
      cancelSleep(id)
    }
  }

  private func cancelSleep(_ id: UInt64) {
    let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
    sleeper?.resume(throwing: CancellationError())
  }
}

private struct ChildState: Equatable, Sendable {
  var instance = 1
}

private enum ChildAction: Equatable, Sendable {
  case open
}

private struct MiddleState: Equatable, Sendable {
  var instance = 1
  var child: ChildState? = .init()
  var log: [String] = []
}

private enum MiddleAction: Equatable, Sendable {
  case child(ChildAction)
  /// `.send(.fired(tag))`, throttled under `windowID` inside the lifetime.
  case request(String)
  case fired(String)
}

private struct OuterState: Equatable, Sendable {
  var middle: MiddleState? = .init()
}

private enum OuterAction: Equatable, Sendable {
  case middle(MiddleAction)
  case closeMiddle
  /// A leading-only request under `probeID`, outside every lifetime.
  case probe
  case probed
}

private let middlePath = CasePath<OuterAction, MiddleAction>(
  embed: { .middle($0) }, extract: { if case .middle(let action) = $0 { action } else { nil } }
)
private let childPath = CasePath<MiddleAction, ChildAction>(
  embed: { .child($0) }, extract: { if case .child(let action) = $0 { action } else { nil } }
)

private func lifetimeReducer() -> some Reducer<OuterState, OuterAction, Never> {
  let child = Reduce<ChildState, ChildAction, Never> { _, _ in .none }
  let middle = Reduce<MiddleState, MiddleAction, Never> { state, action in
    switch action {
    case .child:
      return .none
    case .request(let tag):
      return EffectTask<MiddleAction>.send(.fired(tag))
        .throttle(windowID, for: .seconds(1), leading: true, trailing: true)
    case .fired(let tag):
      state.log.append("fired-\(tag)")
      return .none
    }
  }
  .optionalChild(state: \.child, action: childPath, instanceID: { $0.instance }, reducer: child)
  return Reduce<OuterState, OuterAction, Never> { state, action in
    switch action {
    case .closeMiddle:
      state.middle = nil
      return .none
    case .probe:
      return EffectTask<OuterAction>.send(.probed).throttle(probeID, for: .seconds(1))
    case .middle, .probed:
      return .none
    }
  }
  .optionalChild(state: \.middle, action: middlePath, instanceID: { $0.instance }, reducer: middle)
}

@MainActor
@Suite("Throttle windows of a closing lifetime", .timeLimit(.minutes(1)))
struct ThrottleLifetimeCloseReleaseTests {
  @Test("Closing a lifetime releases at once the requests its window superseded")
  func closingLifetimeReleasesSupersededRequestsAtOnce() async {
    let clock = StillClock()
    let store = Store(reducer: lifetimeReducer(), initialState: .init(), clock: clock.storeClock)
    store.send(.middle(.child(.open)))
    store.send(.middle(.request("A")))
    let superseded = store.send(.middle(.request("B")))
    store.send(.middle(.request("C")))
    // A store walks its root effects one at a time: once the probe has read
    // the clock and been decided, the window took A, B and C before it.
    store.send(.probe)
    let isDecided = await waitUntil {
      clock.reads == 4
        && store.effectBridge.throttleState.latestAdmissionSequence(for: AnyEffectID(probeID))
          == nil
    }
    #expect(isDecided, "the requests were not decided")
    #expect(store.state.middle?.log == ["fired-A"])
    #expect(store.effectBridge.childLifetimeRegistry.activeOwnerCount == 2)
    // C superseded B, which the window still holds.
    #expect(superseded.isFinished == false)

    // The child lifetime's ID cancellation comes first and leaves the window
    // as it is; the middle lifetime's own ID cancellation then removes B
    // from the window and releases its dispatch in the same turn.
    store.send(.closeMiddle)
    #expect(store.effectBridge.childLifetimeRegistry.activeOwnerCount == 0)
    #expect(superseded.isFinished)

    await store.cancelAllEffects()
  }
}
