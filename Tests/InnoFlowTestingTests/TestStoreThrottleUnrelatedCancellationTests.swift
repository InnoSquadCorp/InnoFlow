// MARK: - TestStoreThrottleUnrelatedCancellationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import InnoFlowTesting
import Testing

@testable import InnoFlowCoreTestSupport

// A test store applies an ID cancellation to throttle windows as a `Store`
// does: a window that carries none of the cancelled IDs stays as it is, also
// the trailing requests it retains that can no longer proceed.

private let windowID = EffectID<String>("test-store-throttle-unrelated-cancellation-window")

private struct WindowFeature: Reducer {
  struct State: Equatable, Sendable {
    var log: [String] = []
  }

  enum Action: Equatable, Sendable {
    /// `.send(.fired(tag))`, throttled under `windowID` for one second.
    case request(String)
    /// `.concatenate(request, .send(.after(tag)))`: the request's frame
    /// awaits its window.
    case awaitedRequest(String)
    /// Cancels the effects under an ID that no window carries.
    case cancelUnrelated
    case fired(String)
    case after(String)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .request(let tag):
      return throttled(tag)
    case .awaitedRequest(let tag):
      return .concatenate(throttled(tag), .send(.after(tag)))
    case .cancelUnrelated:
      return .cancel(EffectID("test-store-throttle-unrelated-cancellation-other"))
    case .fired(let tag):
      state.log.append("fired-\(tag)")
      return .none
    case .after(let tag):
      state.log.append("after-\(tag)")
      return .none
    }
  }

  private func throttled(_ tag: String) -> EffectTask<Action> {
    EffectTask<Action>.send(.fired(tag))
      .throttle(windowID, for: .seconds(1), leading: true, trailing: true)
  }
}

@MainActor
@Suite("TestStore throttle windows an ID cancellation does not carry", .timeLimit(.minutes(1)))
struct TestStoreThrottleUnrelatedCancellationTests {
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
    "A cancellation of an ID the window does not carry leaves its retained requests as they are",
    arguments: [false, true])
  func unrelatedCancellationLeavesTheWindow(afterUnrelatedCancellation: Bool) async throws {
    let clock = ManualTestClock()
    let store = TestStore(reducer: WindowFeature(), initialState: .init(), clock: clock)
    await store.send(.request("A"))
    await store.receive(.fired("A")) { $0.log = ["fired-A"] }
    let awaited = await sendIntoWindow(.awaitedRequest("B"), on: store)
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    // B can no longer proceed, but the window still retains it.
    awaited.cancel()
    if afterUnrelatedCancellation {
      await store.send(.cancelUnrelated)
    }
    await sendIntoWindow(.request("C"), on: store)

    // C inherits B's wait in both histories.
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    // The window fires C, the newest request that can still proceed.
    try await clock.waitForSleepers(atLeast: 1)
    await clock.advance(by: .seconds(1))
    await store.receive(.fired("C")) { $0.log = ["fired-A", "fired-C"] }
    await store.finish()
  }
}
