// MARK: - FlowTaskFinishCancellationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

// Locks what the documentation of `FlowTask.finish()` and
// `OutputFlowTask.finish()` states: cancelling the task that awaits the call
// cancels the dispatch, and a caller that is already cancelled cancels it at
// once, keeping the state change of the sent action.

/// Opens when the run starts; the run then waits until its task is cancelled.
private final class RunProbe: Sendable {
  private struct State {
    var started = false
    var ran = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  var ran: Bool { state.withLock { $0.ran } }

  func run() async {
    let waiters = state.withLock { state in
      state.started = true
      state.ran = true
      defer { state.waiters.removeAll() }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    await withTaskCancellationHandler {
      for await _ in stream {}
    } onCancel: {
      continuation.finish()
    }
  }

  func waitUntilStarted() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let resumesNow = state.withLock { state in
        if state.started { return true }
        state.waiters.append(continuation)
        return false
      }
      if resumesNow { continuation.resume() }
    }
  }
}

private struct FinishFeature: Reducer {
  struct State: Equatable, Sendable {
    var count = 0
  }

  enum Action: Sendable {
    case start
  }

  enum Output: Equatable, Sendable {
    case started
  }

  let probe: RunProbe

  func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Output> {
    switch action {
    case .start:
      state.count += 1
      let probe = probe
      return .merge(.output(.started), .run { _ in await probe.run() })
    }
  }
}

@MainActor
@Suite("FlowTask finish cancellation", .serialized, .timeLimit(.minutes(1)))
struct FlowTaskFinishCancellationTests {
  @Test("Cancelling the task awaiting OutputFlowTask.finish() cancels the dispatch")
  func cancellingTheOutputFinishCallerCancelsTheDispatch() async {
    let probe = RunProbe()
    let store = Store(reducer: FinishFeature(probe: probe), initialState: .init())
    let flow = store.send(.start, capturingOutputs: .unbounded)
    await probe.waitUntilStarted()

    let waiter = Task { await flow.finish() }
    waiter.cancel()
    await waiter.value

    #expect(flow.isCancelled)
    #expect(flow.isFinished)
  }

  @Test("A cancelled caller of FlowTask.finish() keeps the state change and drops the effect")
  func cancelledFinishCallerDropsTheEffect() async {
    let probe = RunProbe()
    let store = Store(reducer: FinishFeature(probe: probe), initialState: .init())

    let isCancelled = await Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      let flow = store.send(.start)
      await flow.finish()
      return flow.isCancelled
    }.value

    #expect(isCancelled)
    #expect(store.state.count == 1)
    #expect(probe.ran == false)
  }

  @Test("A cancelled caller of OutputFlowTask.finish() keeps the state change and drops the effect")
  func cancelledOutputFinishCallerDropsTheEffect() async {
    let probe = RunProbe()
    let store = Store(reducer: FinishFeature(probe: probe), initialState: .init())

    let isCancelled = await Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      let flow = store.send(.start, capturingOutputs: .unbounded)
      await flow.finish()
      return flow.isCancelled
    }.value

    #expect(isCancelled)
    #expect(store.state.count == 1)
    #expect(probe.ran == false)
  }
}
