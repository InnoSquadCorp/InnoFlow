// MARK: - DropReportTimingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization
import Testing

@testable import InnoFlowCore

// Locks when a store records a drop report: while it handles the action that
// returned the report, before it emits or starts any work of the effect,
// wherever the tree declares the report. An interpreter reached a report only
// after the work declared ahead of it, after the timer of a debounce or
// throttle around it or the `.run` before it in a `concatenate`, and never in
// a dispatch cancelled before its walk.

/// The emissions and drop reports a store records, in order.
private final class EventRecorder: Sendable {
  private let storage = Mutex<[String]>([])

  var events: [String] { storage.withLock { $0 } }

  func append(_ event: String) {
    storage.withLock { $0.append(event) }
  }
}

/// A store whose reducer returns `effect` for action 0 and nothing otherwise.
@MainActor
private func makeStore(
  returning effect: EffectTask<Int>, recorder: EventRecorder
) -> Store<Reduce<Int, Int, Never>> {
  Store(
    reducer: Reduce<Int, Int, Never> { _, action in action == 0 ? effect : .none },
    initialState: 0,
    instrumentation: .init(
      didEmitAction: { recorder.append("emit \($0.action)") },
      didDropAction: { recorder.append("drop \($0.action.map(String.init) ?? "nil")") }))
}

private func dropReport(_ action: Int) -> EffectTask<Int> {
  .reportDrop(action, reason: .missingChildState)
}

@MainActor
@Suite("Drop reports are recorded when the store handles the action", .timeLimit(.minutes(1)))
struct DropReportTimingTests {
  @Test("A report is recorded before a send declared ahead of it is emitted")
  func reportPrecedesTheSendAheadOfIt() async {
    let recorder = EventRecorder()
    let store = makeStore(returning: .merge(.send(-1), dropReport(1)), recorder: recorder)

    let task = store.send(0)
    let handled = recorder.events
    await task.finish()

    #expect(handled == ["drop 1", "emit -1"])
    #expect(recorder.events == handled)
  }

  @Test("A report is recorded at once wherever the effect declares it, before its walk starts")
  func reportIsRecordedBeforeTheWalk() async {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    let recorder = EventRecorder()
    let store = makeStore(
      returning: .merge(
        .send(-1),
        .concatenate(.run { _ in for await _ in stream {} }, dropReport(2)),
        dropReport(3).debounce(EffectID("debounce"), for: .seconds(60)),
        dropReport(4).throttle(EffectID("throttle"), for: .seconds(60)),
        dropReport(5).cancellable(EffectID("work"))
      ),
      recorder: recorder)

    let task = store.send(0)
    // No interpreter has run: the effect's walk, which emits the send, has
    // yet to start.
    let handled = recorder.events
    // The dispatch is cancelled before its walk starts, so the walk never
    // starts, and the work it would have started never runs.
    task.cancel()
    continuation.finish()
    await task.finish()

    #expect(handled == ["drop 2", "drop 3", "drop 4", "drop 5"])
    #expect(recorder.events == handled)
  }
}
