// MARK: - TestStoreThrottleHeldFrameObligationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import InnoFlowTesting
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// A test store keeps a throttle window's awaited-completion obligations as a
// `Store` does: the interpreter frame of an awaited request that the window
// still holds waits until the work the window fires has returned, also when
// every request that inherited the frame's wait has left the window.

private let windowID = EffectID<String>("test-store-throttle-held-frame-obligation")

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
    /// `.send(.fired(tag))`, throttled under `windowID` for one second,
    /// inside `.cancellable(carrying)` when given.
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
@Suite("TestStore throttle obligations of the frames a window holds", .timeLimit(.minutes(1)))
struct TestStoreThrottleHeldFrameObligationTests {
  private func newestRequest(
    _ store: TestStore<WindowFeature>
  ) -> ThrottleStateMap<WindowFeature.Action, Never>.PendingTrailing? {
    store.throttleState.pending(for: AnyEffectID(windowID))
  }

  /// Sends `action` and waits until the window retains it as its newest
  /// trailing request.
  @discardableResult
  private func sendIntoWindow(
    _ action: WindowFeature.Action, on store: TestStore<WindowFeature>
  ) async -> TestStoreDispatch {
    let previous = newestRequest(store)?.context?.sequence
    let dispatch = await store.send(action)
    let joined = await waitUntil {
      let sequence = newestRequest(store)?.context?.sequence
      return sequence != nil && sequence != previous
    }
    #expect(joined, "the request did not join the window")
    return dispatch
  }

  @Test(
    "A frame pushed out of the retained requests waits for the work the window fires",
    arguments: [false, true])
  func heldFrameWaitsForFiredWork(afterItsCarriersLeft: Bool) async throws {
    let clock = ManualTestClock()
    let gate = RunGate()
    let store = TestStore(reducer: WindowFeature(gate: gate), initialState: .init(), clock: clock)
    await store.send(.request("O", carrying: nil))
    await store.receive(.fired("O")) { $0.log = ["fired-O"] }
    await sendIntoWindow(.awaitedRequest("R0"), on: store)
    for index in 1...7 {
      await sendIntoWindow(.request("R\(index)", carrying: "x"), on: store)
    }
    let owner = await sendIntoWindow(.request("R8", carrying: nil), on: store)
    // R1...R8 pushed R0 out of the retained requests and inherited its wait.
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    // `.cancel("x")` removes R1...R7. When R8, the window's owner, can no
    // longer proceed, the cancellation drops it too, but the window keeps
    // its owner, which `x` does not cover: no retained request carries R0's
    // wait any more.
    if afterItsCarriersLeft {
      owner.cancel()
    }
    await store.send(.cancel("x"))
    #expect((newestRequest(store) == nil) == afterItsCarriersLeft)
    #expect(store.throttleState.scope(for: AnyEffectID(windowID)) != nil)

    // R9 joins, and the window still holds R0's frame.
    await sendIntoWindow(.run("R9"), on: store)
    #expect(newestRequest(store)?.requiresAwaitedCompletion == !afterItsCarriersLeft)
    try await clock.waitForSleepers(atLeast: 1)
    await clock.advance(by: .seconds(1))
    #expect(await waitUntil { gate.hasStarted("R9") })
    await drainAsyncWork()
    await store.assertNoBufferedActions()

    gate.release("R9")
    await store.receive(.ran("R9")) { $0.log = ["fired-O", "ran-R9"] }
    await store.receive(.after("R0")) { $0.log = ["fired-O", "ran-R9", "after-R0"] }
    await store.finish()
  }
}
