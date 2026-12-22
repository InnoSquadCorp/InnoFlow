// MARK: - ThrottleUnrelatedCancellationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

@testable import InnoFlowCoreTestSupport

// A cancellation changes only the work it covers. A throttle window that
// carries none of the cancelled IDs stays as it is, also the trailing
// requests it retains that can no longer proceed: a request that joins the
// window later still inherits from them that the window's fired work is
// awaited, whether or not an unrelated ID was cancelled in between.

private let windowID = EffectID<String>("throttle-unrelated-cancellation-window")

private struct WindowFeature: Reducer {
  struct State: Equatable, Sendable {
    var log: [String] = []
  }

  enum Action: Equatable, Sendable {
    /// `.send(.fired(tag))`, throttled under `windowID` for a day.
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
      return .cancel(EffectID("throttle-unrelated-cancellation-other"))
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
      .throttle(windowID, for: .seconds(86_400), leading: true, trailing: true)
  }
}

@MainActor
@Suite("Throttle windows an ID cancellation does not carry", .timeLimit(.minutes(1)))
struct ThrottleUnrelatedCancellationTests {
  private func newestRequest(
    _ store: Store<WindowFeature>
  ) -> ThrottleStateMap<WindowFeature.Action, Never>.PendingTrailing? {
    store.effectBridge.throttleState.pending(for: AnyEffectID(windowID))
  }

  /// Sends `action` and waits until the window retains it as its newest
  /// trailing request.
  private func sendIntoWindow(
    _ action: WindowFeature.Action, on store: Store<WindowFeature>
  ) async -> FlowTask {
    let previous = newestRequest(store)?.context?.sequence
    let dispatch = store.send(action)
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
  func unrelatedCancellationLeavesTheWindow(afterUnrelatedCancellation: Bool) async {
    let store = Store(reducer: WindowFeature(), initialState: .init())
    let opener = store.send(.request("A"))
    #expect(await waitUntil { store.state.log == ["fired-A"] })
    let awaited = await sendIntoWindow(.awaitedRequest("B"), on: store)
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    // B can no longer proceed, but the window still retains it.
    awaited.cancel()
    await awaited.finish()
    if afterUnrelatedCancellation {
      await store.send(.cancelUnrelated).finish()
    }
    let late = await sendIntoWindow(.request("C"), on: store)

    // C inherits B's wait in both histories.
    #expect(newestRequest(store)?.requiresAwaitedCompletion == true)

    await store.cancelAllEffects()
    await opener.finish()
    await late.finish()
    #expect(store.state.log == ["fired-A"])
  }
}
