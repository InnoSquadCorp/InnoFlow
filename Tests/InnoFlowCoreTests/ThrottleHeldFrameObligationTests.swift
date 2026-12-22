// MARK: - ThrottleHeldFrameObligationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// The interpreter frame of an awaited throttle request waits until its window
// has ended and the work the window fired has returned. The window keeps that
// obligation for every frame it still holds, whichever requests carry it: a
// request pushed out of the retained requests is still held, and the requests
// that inherited its wait can all be removed before the window fires one that
// inherited nothing. The window owes nothing to a frame whose task's
// cancellation stopped its wait, or to a request an ID cancellation released.

private let windowID = EffectID<String>("throttle-held-frame-obligation")

/// A store clock whose time stands still and whose timers wake only when the
/// test fires them.
private final class HeldTimerClock: Sendable {
  private struct State {
    var sleepers: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    var nextSleeper: UInt64 = 0
    var reads = 0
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

  var sleeperCount: Int { state.withLock(\.sleepers.count) }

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

/// Parks runs until the test releases them.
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
    /// `.send(.fired(tag))`, throttled under `windowID`, inside
    /// `.cancellable(carrying)` when given.
    case request(String, carrying: String?)
    /// `.concatenate(request, .send(.after(tag)))`: the request's frame
    /// awaits its window.
    case awaitedRequest(String)
    /// A throttled run that parks on the gate, then sends `.ran(tag)`.
    case run(String)
    case cancel(String)
    case fired(String)
    case ran(String)
    case after(String)
  }

  let gate: RunGate

  private func throttled(_ effect: EffectTask<Action>) -> EffectTask<Action> {
    effect.throttle(windowID, for: .seconds(1), leading: true, trailing: true)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .request(let tag, let carrying):
      let request = throttled(.send(.fired(tag)))
      return carrying.map { request.cancellable(EffectID($0)) } ?? request
    case .awaitedRequest(let tag):
      return .concatenate(throttled(.send(.fired(tag))), .send(.after(tag)))
    case .run(let tag):
      let gate = gate
      return throttled(
        .run { send in
          await gate.run(tag)
          await send(.ran(tag))
        })
    case .cancel(let id):
      return .cancel(EffectID(id))
    case .fired(let tag):
      state.log.append("fired-\(tag)")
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
@Suite("Throttle obligations of the frames a window holds", .timeLimit(.minutes(1)))
struct ThrottleHeldFrameObligationTests {
  private func throttleState(
    _ store: Store<WindowFeature>
  ) -> ThrottleStateMap<WindowFeature.Action, Never> {
    store.effectBridge.throttleState
  }

  private func newestRequest(
    _ store: Store<WindowFeature>
  ) -> ThrottleStateMap<WindowFeature.Action, Never>.PendingTrailing? {
    throttleState(store).pending(for: AnyEffectID(windowID))
  }

  /// Sends `action` and waits until its throttle request has read the clock
  /// and been decided.
  @discardableResult
  private func sendRequest(
    _ action: WindowFeature.Action, on store: Store<WindowFeature>, clock: HeldTimerClock
  ) async -> FlowTask {
    let reads = clock.reads
    let task = store.send(action)
    let isDecided = await waitUntil {
      clock.reads > reads
        && throttleState(store).latestAdmissionSequence(for: AnyEffectID(windowID)) == nil
    }
    #expect(isDecided, "the request was not decided")
    return task
  }

  @Test(
    "A frame pushed out of the retained requests waits for the work the window fires",
    arguments: [false, true])
  func heldFrameWaitsForFiredWork(afterItsCarriersLeft: Bool) async {
    let clock = HeldTimerClock()
    let gate = RunGate()
    let store = Store(
      reducer: WindowFeature(gate: gate), initialState: .init(), clock: clock.storeClock)
    let opener = await sendRequest(.request("O", carrying: nil), on: store, clock: clock)
    let held = await sendRequest(.awaitedRequest("R0"), on: store, clock: clock)
    for index in 1...7 {
      await sendRequest(.request("R\(index)", carrying: "x"), on: store, clock: clock)
    }
    let owner = await sendRequest(.request("R8", carrying: nil), on: store, clock: clock)
    // R1...R8 pushed R0 out of the retained requests and inherited its wait.
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    // `.cancel("x")` removes R1...R7. When R8, the window's owner, can no
    // longer proceed, the cancellation drops it too, but the window keeps
    // its owner, which `x` does not cover: no retained request carries R0's
    // wait any more.
    if afterItsCarriersLeft {
      owner.cancel()
      await owner.finish()
    }
    await store.send(.cancel("x")).finish()
    #expect((newestRequest(store) == nil) == afterItsCarriersLeft)
    #expect(throttleState(store).scope(for: AnyEffectID(windowID)) != nil)

    // R9 joins, and the window still holds R0's frame.
    let fired = await sendRequest(.run("R9"), on: store, clock: clock)
    #expect(newestRequest(store)?.requiresAwaitedCompletion == !afterItsCarriersLeft)
    #expect(await waitUntil { clock.sleeperCount == 1 })
    clock.fireTimers()
    #expect(await waitUntil { gate.hasStarted("R9") })
    await drainAsyncWork()
    #expect(store.state.log == ["fired-O"])
    #expect(held.isFinished == false)

    gate.release("R9")
    await held.finish()
    await fired.finish()
    await owner.finish()
    await opener.finish()
    #expect(store.state.log == ["fired-O", "ran-R9", "after-R0"])
  }

  @Test("A window reports the frames it still owes the work it fires")
  func windowReportsTheFramesItOwes() async {
    let unawaited = ThrottleWindowCompletion()
    unawaited.hold(UUID(), for: nil, awaited: false)
    #expect(unawaited.didFire(nil, walkedBy: nil, owner: nil) == false)
    unawaited.complete()

    // A frame is owed the fired work from the hold on, also before it waits.
    let announced = ThrottleWindowCompletion()
    announced.hold(UUID(), for: nil, awaited: true)
    #expect(announced.didFire(nil, walkedBy: nil, owner: nil) == true)
    announced.complete()

    // An ID cancellation released the request.
    let released = ThrottleWindowCompletion()
    let releasedRequest = UUID()
    released.hold(releasedRequest, for: nil, awaited: true)
    released.release(releasedRequest)
    #expect(released.didFire(nil, walkedBy: nil, owner: nil) == false)
    released.complete()

    // The frame's task was cancelled, which stopped its wait.
    let stopped = ThrottleWindowCompletion()
    let stoppedRequest = UUID()
    stopped.hold(stoppedRequest, for: nil, awaited: true)
    let frame = Task { @MainActor in await stopped.waitForRelease(of: stoppedRequest) }
    frame.cancel()
    await frame.value
    #expect(stopped.didFire(nil, walkedBy: nil, owner: nil) == false)
    stopped.complete()

    // A window that has completed holds no frame.
    let completed = ThrottleWindowCompletion()
    completed.complete()
    completed.hold(UUID(), for: nil, awaited: true)
    #expect(completed.didFire(nil, walkedBy: nil, owner: nil) == false)
  }
}
