// MARK: - ThrottleWindowEndTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// A throttle window ends when its timer fires the newest trailing request
// that can still proceed. A request that reads the clock after the window's
// deadline, before the timer has fired, belongs to that window: the window's
// trailing request is never discarded for a new window. Each request's hold
// on its window ends when the window ends; the fired request's dispatch then
// owns the timer's walk of its effect. An interpreter frame that awaits the
// window waits for that work, in the order the window took the requests,
// unless its task is cancelled — also a frame inside the fired request's
// walk, whose task the fired request's cancellation cancels.

private let windowID = EffectID<String>("throttle-window-end")
private let innerWindowID = EffectID<String>("throttle-window-end-inner")

/// A store clock whose time moves only when a test sets it, and whose timers
/// wake only when the test fires them: moving the time past a deadline wakes
/// nothing, as when a timer wakes after its deadline.
private final class LateTimerClock: Sendable {
  private struct State {
    var offset: Duration = .zero
    var sleepers: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    var nextSleeper: UInt64 = 0
    var reads = 0
    var parks = 0
    var cancelledSleeps = 0
  }

  private let state = Mutex(State())
  private let origin = ContinuousClock.now

  var storeClock: StoreClock {
    StoreClock(
      now: { [self] in
        state.withLock { state in
          state.reads += 1
          return origin.advanced(by: state.offset)
        }
      },
      sleep: { [self] _ in try await park() }
    )
  }

  /// Clock reads so far.
  var reads: Int { state.withLock(\.reads) }
  /// Timers that have started sleeping so far, also the ones since woken.
  var parks: Int { state.withLock(\.parks) }
  var sleeperCount: Int { state.withLock(\.sleepers.count) }
  var cancelledSleeps: Int { state.withLock(\.cancelledSleeps) }

  func setTime(_ offset: Duration) {
    state.withLock { $0.offset = offset }
  }

  /// Wakes every timer that is sleeping now.
  func fireTimers() {
    let sleepers = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
      defer { state.sleepers.removeAll() }
      return Array(state.sleepers.values)
    }
    for sleeper in sleepers { sleeper.resume() }
  }

  private func park() async throws {
    let id = state.withLock { state -> UInt64 in
      state.nextSleeper += 1
      return state.nextSleeper
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        state.withLock { state in
          state.sleepers[id] = continuation
          state.parks += 1
        }
        if Task.isCancelled { cancelSleep(id) }
      }
    } onCancel: {
      cancelSleep(id)
    }
  }

  private func cancelSleep(_ id: UInt64) {
    let sleeper = state.withLock { state -> CheckedContinuation<Void, any Error>? in
      guard let sleeper = state.sleepers.removeValue(forKey: id) else { return nil }
      state.cancelledSleeps += 1
      return sleeper
    }
    sleeper?.resume(throwing: CancellationError())
  }
}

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
    /// request under `innerWindowID`: the work the outer window fires for it
    /// awaits the inner window when the outer window walks it awaited.
    case nested(String)
    /// A gated run, trailing only, under `innerWindowID`.
    case innerRun(String)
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

    case .innerRun(let tag):
      let gate = gate
      return EffectTask<Action>.run { send in
        await gate.run(tag)
        await send(.ran(tag))
      }
      .throttle(innerWindowID, for: .seconds(1), leading: false, trailing: true)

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
@Suite("Throttle window end and the requests that wait for it", .timeLimit(.minutes(5)))
struct ThrottleWindowEndTests {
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
    clock: LateTimerClock, gate: RunGate = RunGate(),
    instrumentation: StoreInstrumentation<WindowFeature.Action> = .init()
  ) -> Store<WindowFeature> {
    Store(
      reducer: WindowFeature(gate: gate), initialState: .init(), clock: clock.storeClock,
      instrumentation: instrumentation)
  }

  private func throttleState(
    _ store: Store<WindowFeature>
  ) -> ThrottleStateMap<WindowFeature.Action, Never> {
    store.effectBridge.throttleState
  }

  /// The window timers the store holds now, under either window.
  private func windowTimers(_ store: Store<WindowFeature>) -> Set<Task<Void, Never>> {
    Set(
      [windowID, innerWindowID].compactMap {
        throttleState(store).trailingTask(for: AnyEffectID($0))
      })
  }

  /// Sends `action` and waits until its throttle request has read the clock
  /// and been decided: joined the window, opened one, or been dropped. A
  /// timer the decision scheduled starts as a task of its own and sleeps
  /// later, so the call also waits until that timer sleeps, for
  /// `fireTimers()` to wake it.
  @discardableResult
  private func sendRequest(
    _ action: WindowFeature.Action, on store: Store<WindowFeature>, clock: LateTimerClock
  ) async -> FlowTask {
    let reads = clock.reads
    let parks = clock.parks
    let timers = windowTimers(store)
    let task = store.send(action)
    await waitUntil {
      clock.reads > reads
        && throttleState(store).latestAdmissionSequence(for: AnyEffectID(windowID)) == nil
        && throttleState(store).latestAdmissionSequence(for: AnyEffectID(innerWindowID)) == nil
    }
    let scheduledTimers = windowTimers(store).subtracting(timers).count
    await waitUntil { clock.parks >= parks + scheduledTimers }
    return task
  }

  /// Fires the outer window, which fires `.nested`'s request, and waits until
  /// the timer's walk of that request's effect has opened the inner window.
  private func fireIntoInnerWindow(
    _ store: Store<WindowFeature>, clock: LateTimerClock
  ) async {
    let reads = clock.reads
    clock.fireTimers()
    await waitUntil {
      clock.reads > reads && clock.sleeperCount == 1
        && throttleState(store).trailingTask(for: AnyEffectID(innerWindowID)) != nil
        && throttleState(store).latestAdmissionSequence(for: AnyEffectID(innerWindowID)) == nil
    }
  }

  // MARK: A request past the deadline, before the window's timer fired

  @Test("Control: a request after the timer fired opens a new window")
  func requestAfterTimerOpensNewWindow() async {
    let clock = LateTimerClock()
    let store = makeStore(clock: clock)
    await sendRequest(.request("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    await sendRequest(.request("B", leading: true, trailing: true), on: store, clock: clock)

    clock.setTime(.milliseconds(1_000))
    clock.fireTimers()
    await waitUntil { store.state.log == ["fired-A", "fired-B"] }
    clock.setTime(.milliseconds(1_050))
    await sendRequest(.request("C", leading: true, trailing: true), on: store, clock: clock)

    #expect(store.state.log == ["fired-A", "fired-B", "fired-C"])
  }

  @Test("A request past the deadline joins the window whose timer has not fired")
  func lateRequestJoinsUnfiredWindow() async {
    let clock = LateTimerClock()
    let store = makeStore(clock: clock)
    await sendRequest(.request("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    await sendRequest(.request("B", leading: true, trailing: true), on: store, clock: clock)

    // The deadline has passed; the window's timer has not fired yet.
    clock.setTime(.milliseconds(1_050))
    await sendRequest(.request("C", leading: true, trailing: true), on: store, clock: clock)

    // C is the window's newest trailing request, not a new window's leading
    // one, and the window keeps its timer.
    #expect(store.state.log == ["fired-A"])
    #expect(clock.cancelledSleeps == 0)
    #expect(clock.sleeperCount == 1)

    clock.fireTimers()
    await waitUntil { store.state.log.count == 2 }
    #expect(store.state.log == ["fired-A", "fired-C"])
  }

  @Test("Cancelling a request that joined the window late fires the request it replaced")
  func cancelledLateRequestFallsBack() async {
    let clock = LateTimerClock()
    let store = makeStore(clock: clock)
    let first = await sendRequest(
      .request("A", leading: false, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let second = await sendRequest(
      .request("B", leading: false, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(1_050))
    let late = await sendRequest(
      .request("C", leading: false, trailing: true), on: store, clock: clock)

    late.cancel()
    clock.fireTimers()
    await waitUntil { first.isFinished && second.isFinished && late.isFinished }

    // B was not discarded for a new window: the window falls back to it.
    #expect(store.state.log == ["fired-B"])
  }

  @Test("A leading-only request past the deadline does not discard the window's trailing request")
  func lateLeadingOnlyRequestKeepsTrailingRequest() async {
    let clock = LateTimerClock()
    let store = makeStore(clock: clock)
    let first = await sendRequest(
      .request("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let second = await sendRequest(
      .request("B", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(1_050))
    let late = await sendRequest(
      .request("C", leading: true, trailing: false), on: store, clock: clock)

    // C belongs to the window, which drops an in-window leading-only request.
    #expect(store.state.log == ["fired-A"])
    clock.fireTimers()
    await waitUntil { first.isFinished && second.isFinished && late.isFinished }

    #expect(store.state.log == ["fired-A", "fired-B"])
  }

  @Test(
    "A window past its deadline with nothing to fire ends without a drop report",
    arguments: [false, true])
  func expiredWindowEndsWithoutDropReport(withCancelledTrailingRequest: Bool) async throws {
    let clock = LateTimerClock()
    let drops = Mutex<[String]>([])
    let store = makeStore(
      clock: clock,
      instrumentation: .init(didDropAction: { event in
        drops.withLock { $0.append("\(String(describing: event.action)):\(event.reason)") }
      }))
    let opener = await sendRequest(
      .request("A", leading: true, trailing: true), on: store, clock: clock)
    if withCancelledTrailingRequest {
      clock.setTime(.milliseconds(500))
      let trailing = await sendRequest(
        .request("B", leading: true, trailing: true), on: store, clock: clock)
      trailing.cancel()
    }
    let expiredTimer = try #require(
      throttleState(store).trailingTask(for: AnyEffectID(windowID)))

    clock.setTime(.milliseconds(1_050))
    await sendRequest(.request("C", leading: true, trailing: true), on: store, clock: clock)
    // The expired window ended when C opened a new one.
    #expect(opener.isFinished)
    await expiredTimer.value

    #expect(store.state.log == ["fired-A", "fired-C"])
    #expect(drops.withLock { $0 }.isEmpty)
  }

  // MARK: Dispatches of requests the window did not fire

  @Test("A leading opener's dispatch does not wait for another request's fired work")
  func leadingOpenerDoesNotWaitForFiredWork() async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      .request("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(
      .run("B", leading: true, awaited: true), on: store, clock: clock)

    clock.fireTimers()
    await waitUntil { gate.hasStarted("B") }
    // The window fired B's run, which its own concatenation awaits.
    #expect(opener.isFinished)
    #expect(fired.isFinished == false)

    gate.release("B")
    await fired.finish()
    #expect(store.state.log == ["fired-A", "ran-B", "after-B"])
  }

  @Test("A superseded trailing request's dispatch does not wait for the fired work")
  func supersededRequestDoesNotWaitForFiredWork() async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let superseded = await sendRequest(
      .request("A", leading: false, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(
      .run("B", leading: false, awaited: true), on: store, clock: clock)

    clock.fireTimers()
    await waitUntil { gate.hasStarted("B") }
    #expect(superseded.isFinished)
    #expect(fired.isFinished == false)

    gate.release("B")
    await fired.finish()
    #expect(store.state.log == ["ran-B", "after-B"])
  }

  @Test("The fired request's dispatch waits for the work fired on its behalf")
  func firedRequestWaitsForItsWork() async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      .request("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(
      .run("B", leading: true, awaited: false), on: store, clock: clock)

    clock.fireTimers()
    await waitUntil { gate.hasStarted("B") }
    #expect(opener.isFinished)
    #expect(fired.isFinished == false)

    gate.release("B")
    await fired.finish()
    #expect(store.state.log == ["fired-A", "ran-B"])
  }

  // MARK: Interpreter frames that await the window

  @Test("An awaiting frame of a request the window did not fire waits for the fired work")
  func awaitingFrameWaitsForFiredWork() async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      .awaitedRequest("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    await sendRequest(.run("B", leading: true, awaited: false), on: store, clock: clock)

    clock.fireTimers()
    await waitUntil { gate.hasStarted("B") }
    await drainAsyncWork()
    #expect(store.state.log == ["fired-A"])
    #expect(opener.isFinished == false)

    gate.release("B")
    await opener.finish()
    #expect(store.state.log == ["fired-A", "ran-B", "after-A"])
  }

  @Test(
    "Cancelling a dispatch whose frame awaits the window stops the wait",
    arguments: [false, true])
  func cancelledAwaitingFrameStopsWaiting(afterTheFire: Bool) async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      .awaitedRequest("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(
      .run("B", leading: true, awaited: false), on: store, clock: clock)

    if afterTheFire {
      clock.fireTimers()
      await waitUntil { gate.hasStarted("B") }
    }
    opener.cancel()
    // The cancelled dispatch started none of the work the window fires.
    await waitUntil { opener.isFinished }
    #expect(opener.isFinished)

    if !afterTheFire {
      clock.fireTimers()
      await waitUntil { gate.hasStarted("B") }
    }
    gate.release("B")
    await fired.finish()
    #expect(store.state.log == ["fired-A", "ran-B"])
  }

  @Test("Awaiting frames continue in the order the window took their requests")
  func awaitingFramesResumeInHoldOrder() async {
    let tags = ["A", "B", "C", "D"]
    // Several windows, so that an order that depends on chance shows.
    for _ in 0..<5 {
      let clock = LateTimerClock()
      let store = makeStore(clock: clock)
      var tasks: [FlowTask] = []
      for (index, tag) in tags.enumerated() {
        clock.setTime(.milliseconds(100 * index))
        tasks.append(
          await sendRequest(
            .awaitedRequest(tag, leading: false, trailing: true), on: store, clock: clock))
      }

      clock.fireTimers()
      await waitUntil { tasks.allSatisfy(\.isFinished) }

      #expect(store.state.log == ["fired-D"] + tags.map { "after-\($0)" })
    }
  }

  // MARK: The fired request's walk

  // The outer window fires B, whose effect is a request under an inner
  // window. A's awaiting frame makes the outer timer walk B's effect awaited,
  // so the timer's walk waits for the inner window, and A waits for that walk.

  @Test(
    "Cancelling the fired request stops its walk, and frames awaiting the window continue",
    arguments: [false, true])
  func cancelledFiredRequestReleasesAwaitingFrames(innerWindowHoldsAnotherRequest: Bool) async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      .awaitedRequest("A", leading: true, trailing: true), on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(.nested("B"), on: store, clock: clock)
    clock.setTime(.milliseconds(1_000))
    await fireIntoInnerWindow(store, clock: clock)
    var inner: FlowTask?
    if innerWindowHoldsAnotherRequest {
      clock.setTime(.milliseconds(1_200))
      inner = await sendRequest(.innerRun("C"), on: store, clock: clock)
    }
    // A's next step waits for the work the outer window fired for B.
    #expect(opener.isFinished == false)

    fired.cancel()
    // That work stops with B's dispatch: neither the inner window's timer nor
    // C's run, which the outer window never fired, holds A's next step.
    await waitUntil { opener.isFinished }
    #expect(opener.isFinished)
    #expect(store.state.log == ["fired-A", "after-A"])
    await waitUntil { fired.isFinished }

    clock.setTime(.milliseconds(3_000))
    clock.fireTimers()
    if let inner {
      await waitUntil { gate.hasStarted("C") }
      gate.release("C")
      await inner.finish()
    }
    let innerLog = innerWindowHoldsAnotherRequest ? ["ran-C"] : []
    #expect(store.state.log == ["fired-A", "after-A"] + innerLog)
  }

  @Test(
    "The fired request's dispatch waits for its inner window's work only when its walk is awaited",
    arguments: [false, true])
  func firedRequestWaitsForInnerWindowWhenWalkedAwaited(openerAwaits: Bool) async {
    let clock = LateTimerClock()
    let gate = RunGate()
    let store = makeStore(clock: clock, gate: gate)
    let opener = await sendRequest(
      openerAwaits
        ? .awaitedRequest("A", leading: true, trailing: true)
        : .request("A", leading: true, trailing: true),
      on: store, clock: clock)
    clock.setTime(.milliseconds(500))
    let fired = await sendRequest(.nested("B"), on: store, clock: clock)
    clock.setTime(.milliseconds(1_000))
    await fireIntoInnerWindow(store, clock: clock)
    clock.setTime(.milliseconds(1_200))
    let inner = await sendRequest(.innerRun("C"), on: store, clock: clock)

    clock.setTime(.milliseconds(3_000))
    clock.fireTimers()
    await waitUntil { gate.hasStarted("C") }
    // The inner window fired C's run. B's walk awaits it only when the outer
    // window walks B's effect awaited, because A awaits the outer window.
    #expect(fired.isFinished == !openerAwaits)
    #expect(opener.isFinished == !openerAwaits)
    #expect(inner.isFinished == false)

    gate.release("C")
    await inner.finish()
    await fired.finish()
    await opener.finish()
    #expect(store.state.log == ["fired-A", "ran-C"] + (openerAwaits ? ["after-A"] : []))
  }
}
