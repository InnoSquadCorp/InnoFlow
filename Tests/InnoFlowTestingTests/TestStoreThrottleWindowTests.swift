// MARK: - TestStoreThrottleWindowTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import InnoFlowTesting
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// A test store ends a throttle window as a `Store` does: when its timer fires
// the newest trailing request that can still proceed. A request that reads
// the clock after the deadline, before the timer has fired, joins the window;
// each request's hold on the window ends when it fires, and the fired
// request's dispatch owns the timer's walk of its effect, so cancelling that
// dispatch stops the walk; and the frames that await the window continue in
// the order the window took their requests.

private let windowID = EffectID<String>("test-store-throttle-window")
private let innerWindowID = EffectID<String>("test-store-throttle-window-inner")

/// Parks runs until the test releases them, ignoring cancellation.
private final class RunGate: Sendable {
  private struct State {
    var started: Set<String> = []
    var released: Set<String> = []
    var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  }

  private let state = Mutex(State())

  func hasStarted(_ tag: String) -> Bool {
    state.withLock { $0.started.contains(tag) }
  }

  func release(_ tag: String) {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.released.insert(tag)
      return state.waiters.removeValue(forKey: tag) ?? []
    }
    for waiter in waiters { waiter.resume() }
  }

  func run(_ tag: String) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let isReleased = state.withLock { state -> Bool in
        state.started.insert(tag)
        guard !state.released.contains(tag) else { return true }
        state.waiters[tag, default: []].append(continuation)
        return false
      }
      if isReleased { continuation.resume() }
    }
  }
}

private final class DoneSignal: Sendable {
  private let isDone = Mutex(false)

  func signal() { isDone.withLock { $0 = true } }

  var isSignalled: Bool { isDone.withLock { $0 } }
}

private struct WindowFeature: Reducer {
  struct State: Equatable, Sendable {
    var log: [String] = []
  }

  enum Action: Equatable, Sendable {
    /// `.send(.fired(tag))`, throttled under `windowID` for one second.
    case request(String, leading: Bool, trailing: Bool)
    /// `.concatenate(request, .send(.after(tag)))`: the request's frame
    /// awaits its window.
    case awaitedRequest(String, leading: Bool, trailing: Bool)
    /// A throttled run that parks on the gate, then sends `.ran(tag)`;
    /// followed by `.send(.after(tag))` in a concatenation when `awaited`.
    case run(String, leading: Bool, awaited: Bool)
    /// A trailing request under `windowID` whose effect is a trailing
    /// request under `innerWindowID`.
    case nested(String)
    case fired(String)
    case innerFired(String)
    case ran(String)
    case after(String)
  }

  let gate: RunGate

  private func throttled(
    _ effect: EffectTask<Action>, leading: Bool, trailing: Bool
  ) -> EffectTask<Action> {
    effect.throttle(windowID, for: .seconds(1), leading: leading, trailing: trailing)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .request(let tag, let leading, let trailing):
      return throttled(.send(.fired(tag)), leading: leading, trailing: trailing)

    case .awaitedRequest(let tag, let leading, let trailing):
      return .concatenate(
        throttled(.send(.fired(tag)), leading: leading, trailing: trailing),
        .send(.after(tag)))

    case .run(let tag, let leading, let awaited):
      let gate = gate
      let run = throttled(
        .run { send in
          await gate.run(tag)
          await send(.ran(tag))
        },
        leading: leading, trailing: true)
      return awaited ? .concatenate(run, .send(.after(tag))) : run

    case .nested(let tag):
      return throttled(
        EffectTask<Action>.send(.innerFired(tag))
          .throttle(innerWindowID, for: .seconds(1), leading: false, trailing: true),
        leading: false, trailing: true)

    case .fired(let tag):
      state.log.append("fired-\(tag)")
      return .none

    case .innerFired(let tag):
      state.log.append("innerFired-\(tag)")
      return .none

    case .ran(let tag):
      state.log.append("ran-\(tag)")
      return .none

    case .after(let tag):
      state.log.append("after-\(tag)")
      return .none
    }
  }
}

@MainActor
@Suite("TestStore throttle window end", .timeLimit(.minutes(5)))
struct TestStoreThrottleWindowTests {
  private func waitUntil(
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () -> Bool
  ) async {
    let deadline = ContinuousClock.now.advanced(by: scaledTestDeadline(.seconds(10)))
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record(
          "The awaited condition was not reached in time", sourceLocation: sourceLocation)
        return
      }
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  private func makeStore(
    clock: ManualTestClock, gate: RunGate = RunGate()
  ) -> TestStore<WindowFeature> {
    TestStore(reducer: WindowFeature(gate: gate), initialState: .init(), clock: clock)
  }

  private func pendingSequence(_ store: TestStore<WindowFeature>) -> UInt64? {
    store.throttleState.pending(for: AnyEffectID(windowID))?.context?.sequence
  }

  /// Sends an awaited request, whose throttle its own composite task walks,
  /// and waits until the window holds it as its newest trailing request.
  @discardableResult
  private func sendIntoWindow(
    _ action: WindowFeature.Action, on store: TestStore<WindowFeature>
  ) async -> TestStoreDispatch {
    let previous = pendingSequence(store)
    let dispatch = await store.send(action)
    await waitUntil { pendingSequence(store) != previous }
    return dispatch
  }

  /// Moves `clock` while the main actor is held, so that no MainActor task
  /// queued before the call, such as a window's timer, starts meanwhile.
  private func advanceHoldingMainActor(_ clock: ManualTestClock, by duration: Duration) {
    let advanced = DoneSignal()
    Task.detached {
      await clock.advance(by: duration)
      advanced.signal()
    }
    let deadline = ContinuousClock.now.advanced(by: scaledTestDeadline(.seconds(10)))
    while !advanced.isSignalled, ContinuousClock.now < deadline {
      Thread.sleep(forTimeInterval: 0.000_2)
    }
  }

  @Test("A request past the deadline joins the window before its timer fires")
  func lateRequestJoinsUnfiredWindow() async throws {
    let clock = ManualTestClock()
    let store = makeStore(clock: clock)
    await store.send(.request("A", leading: false, trailing: true))
    // `send` walks A's effect in this task and returns in the job in which
    // that walk scheduled the window's timer, a MainActor task. This test
    // holds the main actor until `waitForSleepers` suspends,
    // so the timer starts sleeping half a second late and wakes at t = 1.5,
    // after the deadline at t = 1.
    advanceHoldingMainActor(clock, by: .milliseconds(500))
    try await clock.waitForSleepers(atLeast: 1)
    await store.send(.request("B", leading: false, trailing: true))
    await clock.advance(by: .milliseconds(600))
    // t = 1.1: past the deadline, while the timer still sleeps.
    try #require(await clock.sleeperCount == 1)

    let late = await store.send(.request("C", leading: false, trailing: true))
    // The window falls back to B, which a new window would have discarded.
    late.cancel()
    await clock.advance(by: .milliseconds(400))

    await store.receive(.fired("B")) { $0.log = ["fired-B"] }
    await store.finish()
  }

  @Test(
    "A request the window did not fire does not wait for the fired work",
    arguments: [false, true])
  func unfiredRequestDoesNotWaitForFiredWork(leadingOpener: Bool) async throws {
    let clock = ManualTestClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await store.send(.request("A", leading: leadingOpener, trailing: true))
    if leadingOpener {
      await store.receive(.fired("A")) { $0.log = ["fired-A"] }
    }
    try await clock.waitForSleepers(atLeast: 1)
    let fired = await sendIntoWindow(.run("B", leading: leadingOpener, awaited: true), on: store)

    await clock.advance(by: .seconds(1))
    await waitUntil { gate.hasStarted("B") }
    // The window fired B's run, which its own concatenation awaits.
    #expect(opener.isFinished)
    #expect(fired.isFinished == false)

    gate.release("B")
    let log = leadingOpener ? ["fired-A"] : []
    await store.receive(.ran("B")) { $0.log = log + ["ran-B"] }
    await store.receive(.after("B")) { $0.log = log + ["ran-B", "after-B"] }
    await fired.finish()
    await store.finish()
  }

  @Test(
    "Cancelling a dispatch whose frame awaits the window stops the wait",
    arguments: [false, true])
  func cancelledAwaitingFrameStopsWaiting(afterTheFire: Bool) async throws {
    let clock = ManualTestClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await store.send(.awaitedRequest("A", leading: true, trailing: true))
    await store.receive(.fired("A")) { $0.log = ["fired-A"] }
    try await clock.waitForSleepers(atLeast: 1)
    await store.send(.run("B", leading: true, awaited: false))

    if afterTheFire {
      await clock.advance(by: .seconds(1))
      await waitUntil { gate.hasStarted("B") }
    }
    opener.cancel()
    // The cancelled dispatch started none of the work the window fires.
    await waitUntil { opener.isFinished }
    #expect(opener.isFinished)

    if !afterTheFire {
      await clock.advance(by: .seconds(1))
      await waitUntil { gate.hasStarted("B") }
    }
    gate.release("B")
    await store.receive(.ran("B")) { $0.log = ["fired-A", "ran-B"] }
    await store.finish()
  }

  @Test("Awaiting frames continue in the order the window took their requests")
  func awaitingFramesResumeInHoldOrder() async throws {
    let tags = ["A", "B", "C", "D"]
    // Several windows, so that an order that depends on chance shows.
    for _ in 0..<3 {
      let clock = ManualTestClock()
      let store = makeStore(clock: clock)
      for tag in tags {
        await sendIntoWindow(.awaitedRequest(tag, leading: false, trailing: true), on: store)
      }
      try await clock.waitForSleepers(atLeast: 1)
      await clock.advance(by: .seconds(1))

      var log = ["fired-D"]
      await store.receive(.fired("D")) { $0.log = log }
      for tag in tags {
        log.append("after-\(tag)")
        await store.receive(.after(tag)) { [log] in $0.log = log }
      }
      await store.finish()
    }
  }

  @Test(
    "Cancelling the fired request stops its walk, and frames awaiting the window continue",
    arguments: [true, false])
  func cancelledFiredRequestReleasesAwaitingFrames(cancelsFiredRequest: Bool) async throws {
    let clock = ManualTestClock()
    let store = makeStore(clock: clock)
    await store.send(.awaitedRequest("A", leading: true, trailing: true))
    await store.receive(.fired("A")) { $0.log = ["fired-A"] }
    try await clock.waitForSleepers(atLeast: 1)
    await clock.advance(by: .milliseconds(500))
    let fired = await store.send(.nested("B"))
    // The window fires B. A's awaiting frame makes the timer walk B's effect
    // awaited, so the walk waits for the inner window it opens.
    let registrations = await clock.sleepRegistrationCount
    await clock.advance(by: .milliseconds(500))
    try await clock.waitForSleepRegistrations(toReach: registrations + 1)

    if cancelsFiredRequest {
      // B's walk stops with its dispatch: A's next step does not wait for
      // the inner window.
      fired.cancel()
      await store.receive(.after("A")) { $0.log = ["fired-A", "after-A"] }
      await clock.advance(by: .seconds(1))
    } else {
      await clock.advance(by: .seconds(1))
      await store.receive(.innerFired("B")) { $0.log = ["fired-A", "innerFired-B"] }
      await store.receive(.after("A")) { $0.log = ["fired-A", "innerFired-B", "after-A"] }
    }
    await store.finish()
  }
}
