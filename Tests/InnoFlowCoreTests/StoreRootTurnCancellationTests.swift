// MARK: - StoreRootTurnCancellationTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

@testable import InnoFlowCoreTestSupport

// A `Store` walks the effects it interprets one at a time. A walk whose turn
// has not come — here behind a throttle suspended in its clock read — keeps
// its turn when its dispatch is cancelled, and walks nothing when the turn
// comes. Its dispatch does not wait for that turn: cancelling it releases
// the walk and finishes the dispatch, whoever cancels it. A turn that finds
// its walk released leaves the dispatch to that cancellation, so the
// dispatch does not finish before the walk's effect is dropped.

private let throttleID = EffectID<String>("root-turn-cancellation-throttle")
private let immediateID = EffectID<String>("root-turn-cancellation-immediate")

private func stepID(_ step: Int) -> EffectID<String> {
  EffectID("root-turn-cancellation-step-\(step)")
}

private final class OrderRecorder: Sendable {
  private let events = Mutex<[String]>([])

  func add(_ event: String) { events.withLock { $0.append(event) } }

  var all: [String] { events.withLock { $0 } }
}

/// Holds the thread that drops the effect of `.heldRun` until the test
/// resumes it: the effect captures a ``HeldValue``, whose deinitializer runs
/// on that thread.
private final class ReleaseHold: Sendable {
  let events: OrderRecorder
  private let resumption = DispatchSemaphore(value: 0)

  init(events: OrderRecorder) {
    self.events = events
  }

  func resume() {
    resumption.signal()
  }

  fileprivate func holdRelease() {
    events.add("release began")
    // A failure backstop: the test resumes the release as soon as it has
    // checked the dispatch.
    let seconds = scaledTestDeadline(.seconds(10)).components.seconds
    _ = resumption.wait(timeout: .now() + .seconds(Int(seconds)))
    events.add("release ended")
  }
}

private final class HeldValue: Sendable {
  private let hold: ReleaseHold

  init(hold: ReleaseHold) {
    self.hold = hold
  }

  deinit {
    hold.holdRelease()
  }
}

/// A store clock whose reads stay suspended until the test releases them, so
/// the test decides when a throttle's walk resumes.
@MainActor
private final class ClockReadGate {
  private var readers: [CheckedContinuation<Void, Never>] = []
  private let instant = ContinuousClock.now

  var suspendedReadCount: Int { readers.count }

  private func read() async -> ContinuousClock.Instant {
    await withCheckedContinuation { readers.append($0) }
    return instant
  }

  func releaseReads() {
    let suspended = readers
    readers.removeAll()
    for reader in suspended { reader.resume() }
  }

  nonisolated var clock: StoreClock {
    StoreClock(
      now: { await self.read() },
      // Only cancellation ends a throttle window in these tests.
      sleep: { duration in try await Task.sleep(for: duration) }
    )
  }
}

private struct TurnFeature: Reducer {
  struct State: Equatable, Sendable {}

  enum Action: Equatable, Sendable {
    /// A leading throttle around `.send(.lead)`: its walk suspends to read
    /// the clock before it delivers.
    case throttled
    /// `.send(.lead)` under an ID: its walk finishes in its first job.
    case immediate
    case lead
    /// `.send(.stepped(step))` under the step's ID.
    case step(Int)
    case stepped(Int)
    /// A run whose operation captures a value that holds the thread that
    /// drops it (`releaseHold`).
    case heldRun
  }

  let recorder: OrderRecorder
  var releaseHold: ReleaseHold?

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .throttled:
      return EffectTask<Action>.send(.lead).throttle(throttleID, for: .seconds(60))
    case .immediate:
      return EffectTask<Action>.send(.lead).cancellable(immediateID)
    case .lead:
      recorder.add("lead")
      return .none
    case .step(let step):
      return EffectTask<Action>.send(.stepped(step)).cancellable(stepID(step))
    case .stepped(let step):
      recorder.add("s\(step)")
      return .none
    case .heldRun:
      guard let releaseHold else { return .none }
      let value = HeldValue(hold: releaseHold)
      return .run { _ in withExtendedLifetime(value) {} }
    }
  }
}

private let unusedID = EffectID<String>("root-turn-cancellation-unused")

/// Root effects whose walk returns without leaving work of its own.
private struct DroppedHandleFeature: Reducer {
  struct State: Equatable, Sendable {}

  enum Action: Equatable, Sendable {
    /// `.send(.stepped(step))` under the step's ID.
    case step(Int)
    case stepped(Int)
    /// `.cancel` of an ID that no effect uses.
    case cancelUnused
    /// `.send(.stepped(step))` with an animation.
    case animatedStep(Int)
    /// `.output(step)` under the step's ID.
    case emit(Int)
  }

  typealias Output = Int

  let recorder: OrderRecorder

  func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Int> {
    switch action {
    case .step(let step):
      return ReducerEffect<Action, Int>.send(.stepped(step)).cancellable(stepID(step))
    case .stepped(let step):
      recorder.add("s\(step)")
      return .none
    case .cancelUnused:
      return .cancel(unusedID)
    case .animatedStep(let step):
      return ReducerEffect<Action, Int>.send(.stepped(step)).applyingAnimation(
        EffectAnimation(description: "root-turn-cancellation") { updates in updates() })
    case .emit(let step):
      return ReducerEffect<Action, Int>.output(step).cancellable(stepID(step))
    }
  }
}

/// State a test shares with the tasks it starts.
@MainActor
private final class ScopeProbe {
  var tracked = FlowTask.completed
  var isBodyWaiting = false
  var isClosed = false
}

/// Returns once every MainActor job queued before the call has run.
@MainActor
private func mainActorBarrier() async {
  await Task { @MainActor in }.value
}

/// Polls until `condition` holds. The deadline is a failure backstop scaled
/// with `INNOFLOW_TEST_WAIT_SCALE`; a test cancelled at its time limit stops
/// polling at once.
@MainActor
private func waitFor(
  sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: @MainActor () -> Bool
) async {
  let deadline = ContinuousClock.now.advanced(by: scaledTestDeadline(.seconds(10)))
  while !condition() {
    guard ContinuousClock.now < deadline, !Task.isCancelled else {
      Issue.record("The awaited condition was not reached in time", sourceLocation: sourceLocation)
      return
    }
    try? await Task.sleep(for: .milliseconds(1))
  }
}

/// How a test cancels a dispatch whose walk waits for its turn.
private enum WaitingDispatchCancellation: String, CaseIterable, Sendable {
  /// `FlowTask.cancel()`.
  case handle
  /// Cancelling the task that awaits `FlowTask.finish()`.
  case finishingTask
  /// Cancelling the task that iterates the dispatch's captured outputs.
  case outputConsumer
}

/// What a `withFlowScope` body does once it tracks a waiting dispatch.
private enum FlowScopeExit: String, CaseIterable, Sendable {
  /// The body returns.
  case normalReturn
  /// The body awaits unrelated work until its caller is cancelled.
  case callerCancellation
}

/// What the store walks before the dispatch a test cancels.
private enum EarlierWalk: String, CaseIterable, Sendable {
  case none
  /// A walk that finishes in its first job, which has not run yet.
  case finishing
  /// A walk that will suspend in its clock read.
  case suspending
}

/// How the turn of a dispatch whose handle was dropped ends.
private enum DroppedHandleTurn: String, CaseIterable, Sendable {
  /// The walk delivers `.send` under an effect ID.
  case walks
  /// An effect-ID cancellation before the turn, which cancels no dispatch,
  /// leaves the walk nothing to deliver.
  case idCancelled
  /// The walk cancels an effect ID.
  case cancelsID
  /// The walk delivers `.send` with an animation.
  case animatedSend
  /// The walk delivers `.output` under an effect ID.
  case cancellableOutput
  /// The store is released before the turn, which then walks nothing.
  case storeReleased

  /// The action whose dispatch drops its handle.
  var action: DroppedHandleFeature.Action {
    switch self {
    case .walks, .idCancelled, .storeReleased: .step(1)
    case .cancelsID: .cancelUnused
    case .animatedSend: .animatedStep(1)
    case .cancellableOutput: .emit(1)
    }
  }

  /// The steps the store reduces: the dropped dispatch's, then a later
  /// dispatch's.
  var reducedSteps: [String] {
    switch self {
    case .walks, .animatedSend: ["s1", "s2"]
    case .idCancelled, .cancelsID, .cancellableOutput: ["s2"]
    case .storeReleased: []
    }
  }
}

@MainActor
@Suite("Store root turn cancellation", .serialized, .timeLimit(.minutes(2)))
struct StoreRootTurnCancellationTests {
  private static let repetitions = 30

  private func makeStore(
    recorder: OrderRecorder,
    gate: ClockReadGate,
    diagnostics: StoreDiagnostics? = nil,
    releaseHold: ReleaseHold? = nil
  ) -> Store<TurnFeature> {
    Store(
      reducer: TurnFeature(recorder: recorder, releaseHold: releaseHold), initialState: .init(),
      clock: gate.clock, diagnostics: diagnostics)
  }

  /// Sends `.throttled` and returns once its walk is suspended in its clock
  /// read and the interpreter tasks of everything `send` sent have run, so
  /// that their walks wait for their turn.
  private func lineUp(
    in store: Store<TurnFeature>,
    gate: ClockReadGate,
    _ send: @MainActor () -> Void
  ) async {
    store.send(.throttled)
    send()
    await mainActorBarrier()
    await waitFor { gate.suspendedReadCount == 1 }
  }

  @Test(
    "A dispatch cancelled while its walk waits for its turn finishes without waiting for that turn",
    arguments: WaitingDispatchCancellation.allCases)
  fileprivate func cancelledWaitingDispatchFinishesAtCancellation(
    cancellation: WaitingDispatchCancellation
  ) async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let store = makeStore(recorder: recorder, gate: gate)

      var waiting = FlowTask.completed
      var captured = OutputFlowTask<Never>.completed
      var last = FlowTask.completed
      await lineUp(in: store, gate: gate) {
        if cancellation == .outputConsumer {
          captured = store.send(.step(1), capturingOutputs: .unbounded)
          waiting = captured.flowTaskReference
        } else {
          waiting = store.send(.step(1))
        }
        last = store.send(.step(2))
      }
      // Control: both dispatches wait for their turn.
      #expect(!waiting.isFinished)
      #expect(!last.isFinished)

      // The task whose cancellation cancels the dispatch, if any. It is
      // awaited only once the earlier walk was released, so that a dispatch
      // that kept waiting fails the checks below instead of hanging the test.
      var canceller: Task<Void, Never>?
      switch cancellation {
      case .handle:
        waiting.cancel()
        // Nothing of the dispatch was left once `cancel()` returned.
        #expect(waiting.isFinished)
      case .finishingTask:
        canceller = Task { @MainActor [waiting] in await waiting.finish() }
        await mainActorBarrier()
        canceller?.cancel()
      case .outputConsumer:
        canceller = Task { @MainActor [captured] in
          for await _ in captured.outputs {}
        }
        await mainActorBarrier()
        canceller?.cancel()
      }
      await waitFor { waiting.isFinished }
      // The dispatch finished while the walk before its turn stayed suspended.
      #expect(gate.suspendedReadCount == 1)
      #expect(waiting.isCancelled)
      #expect(!last.isFinished)

      // Its turn walks nothing; the dispatch behind it takes the next one.
      gate.releaseReads()
      await canceller?.value
      await waitFor { last.isFinished }
      #expect(recorder.all == ["lead", "s2"])
      await store.cancelAllEffects()
    }
  }

  @Test(
    "A dispatch cancelled in the job that sent it finishes when cancel returns",
    arguments: EarlierWalk.allCases)
  fileprivate func cancelledInSendingJobFinishesAtCancellation(earlier: EarlierWalk) async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let store = makeStore(recorder: recorder, gate: gate)

      switch earlier {
      case .none: break
      case .finishing: store.send(.immediate)
      case .suspending: store.send(.throttled)
      }
      // The interpreter task of this dispatch has not run yet.
      let cancelled = store.send(.step(1))
      cancelled.cancel()
      #expect(cancelled.isFinished)

      let last = store.send(.step(2))
      await mainActorBarrier()
      if earlier == .suspending {
        await waitFor { gate.suspendedReadCount == 1 }
        gate.releaseReads()
      }
      await waitFor { last.isFinished }
      #expect(recorder.all == (earlier == .none ? ["s2"] : ["lead", "s2"]))
      await store.cancelAllEffects()
    }
  }

  @Test(
    "Closing a flow scope does not wait for the walks before a tracked dispatch's turn",
    arguments: FlowScopeExit.allCases)
  fileprivate func closingScopeDoesNotWaitForEarlierWalks(exit: FlowScopeExit) async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let store = makeStore(recorder: recorder, gate: gate)
      await lineUp(in: store, gate: gate) {}

      let probe = ScopeProbe()
      let scopeTask = Task { @MainActor in
        await withFlowScope { scope in
          probe.tracked = await scope.track(store.send(.step(1)))
          // The dispatch's interpreter task has run: its walk waits.
          await mainActorBarrier()
          probe.isBodyWaiting = true
          if exit == .callerCancellation {
            try? await Task.sleep(for: .seconds(60))
          }
        }
        probe.isClosed = true
      }
      await waitFor { probe.isBodyWaiting }
      // Behind the tracked dispatch's turn, whether or not the scope closed.
      let last = store.send(.step(2))
      if exit == .callerCancellation { scopeTask.cancel() }

      // The scope cancelled and joined the tracked dispatch while the walk
      // before its turn stayed suspended.
      await waitFor { probe.isClosed }
      #expect(gate.suspendedReadCount == 1)
      #expect(probe.tracked.isCancelled)
      #expect(probe.tracked.isFinished)
      #expect(!last.isFinished)

      gate.releaseReads()
      await waitFor { last.isFinished }
      #expect(recorder.all == ["lead", "s2"])
      await scopeTask.value
      await store.cancelAllEffects()
    }
  }

  @Test("A released walk gives up its cancellation scope and interpreter lease at cancellation")
  func releasedWalkGivesUpItsScopeAndLease() async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let store = makeStore(recorder: recorder, gate: gate)

      var waiting = FlowTask.completed
      await lineUp(in: store, gate: gate) { waiting = store.send(.step(1)) }
      let before = store.effectBridge.cancellationScopeMetrics
      waiting.cancel()
      let after = store.effectBridge.cancellationScopeMetrics

      // The suspended throttle keeps its own scope; the released walk's scope
      // and lease are gone, not kept until its turn.
      #expect(after.liveScopes == before.liveScopes - 1)
      #expect(after.liveInterpreters == before.liveInterpreters - 1)

      gate.releaseReads()
      await store.cancelAllEffects()
    }
  }

  @Test("A released dispatch records its cancellation and termination, and nothing at its turn")
  func releasedDispatchRecordsCancellationThenTermination() async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let diagnostics = StoreDiagnostics()
      let store = makeStore(recorder: recorder, gate: gate, diagnostics: diagnostics)

      var waiting = FlowTask.completed
      var last = FlowTask.completed
      await lineUp(in: store, gate: gate) {
        waiting = store.send(.step(1))
        last = store.send(.step(2))
      }
      waiting.cancel()

      let submitted = diagnostics.snapshot().records.filter { $0.kind == .submitted }
      #expect(submitted.count == 3)
      guard submitted.count == 3 else { return }
      let waitingID = submitted[1].dispatchID
      func waitingKinds() -> [DispatchDiagnosticKind] {
        diagnostics.snapshot().records.filter { $0.dispatchID == waitingID }.map(\.kind)
      }
      #expect(waitingKinds() == [.submitted, .cancellationRequested, .terminated])
      #expect(!diagnostics.snapshot().activeDispatches.contains { $0.dispatchID == waitingID })

      gate.releaseReads()
      await waitFor { last.isFinished }
      #expect(waitingKinds() == [.submitted, .cancellationRequested, .terminated])
      await store.cancelAllEffects()
    }
  }

  @Test(
    "A dispatch whose handle was dropped ends when its turn does",
    arguments: DroppedHandleTurn.allCases)
  fileprivate func droppedHandleDispatchEndsWithItsTurn(turn: DroppedHandleTurn) async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let completions = OrderRecorder()
      let diagnostics = StoreDiagnostics()
      var store: Store<DroppedHandleFeature>? = Store(
        reducer: DroppedHandleFeature(recorder: recorder), initialState: .init(),
        diagnostics: diagnostics)

      // Only the walk holds the dispatch, as after `store.send(.x)` in a view.
      store?.send(turn.action).observeCompletion { completions.add("finished") }
      switch turn {
      case .idCancelled:
        // This relies on `cancelEffects(identifiedBy:)` not suspending on the
        // MainActor: the walk cannot start before the cancellation.
        await store?.cancelEffects(identifiedBy: stepID(1))
      case .storeReleased:
        weak let released = store
        store = nil
        #expect(released == nil)
      default:
        break
      }
      if let store {
        // Walks run in the order they were issued: the dropped dispatch's
        // turn has ended once a later dispatch finishes.
        let last = store.send(.step(2))
        await waitFor { last.isFinished }
      } else {
        // Without its store, the turn still runs in the MainActor job of the
        // interpreter task created with it, ahead of this barrier's job.
        await mainActorBarrier()
      }

      let submitted = diagnostics.snapshot().records.filter { $0.kind == .submitted }
      #expect(submitted.count == (store == nil ? 1 : 2))
      guard let droppedID = submitted.first?.dispatchID else { return }
      let kinds = diagnostics.snapshot().records.filter { $0.dispatchID == droppedID }.map(\.kind)
      #expect(kinds.first == .submitted)
      #expect(kinds.last == .terminated)
      #expect(diagnostics.snapshot().activeDispatches.isEmpty)
      #expect(completions.all == ["finished"])
      #expect(recorder.all == turn.reducedSteps)
      await store?.cancelAllEffects()
    }
  }

  @Test("A cancellation from another thread as the turn comes releases the walk or lets it run")
  func cancellationRacingTheTurnDecidesOnce() async {
    var outcomes: [[String]: Int] = [:]
    for _ in 0..<100 {
      let recorder = OrderRecorder()
      let gate = ClockReadGate()
      let store = makeStore(recorder: recorder, gate: gate)

      var raced = FlowTask.completed
      var last = FlowTask.completed
      await lineUp(in: store, gate: gate) {
        raced = store.send(.step(1))
        last = store.send(.step(2))
      }
      // The throttle's walk resumes and hands the turn on while the
      // cancellation arrives from another thread.
      let canceller = Task.detached { [raced] in raced.cancel() }
      gate.releaseReads()
      await canceller.value

      await waitFor { raced.isFinished && last.isFinished }
      outcomes[recorder.all, default: 0] += 1
      await store.cancelAllEffects()
    }
    // A released walk delivers nothing; a walk that started first delivers
    // its step, unless the cancellation reached the step before its
    // reduction.
    #expect(Set(outcomes.keys).isSubset(of: [["lead", "s2"], ["lead", "s1", "s2"]]))
  }

  @Test(
    "A turn whose walk a cancellation released leaves the dispatch to that cancellation",
    arguments: [false, true])
  func releasedTurnLeavesItsDispatchToTheCancellation(recordsDiagnostics: Bool) async {
    for _ in 0..<Self.repetitions {
      let recorder = OrderRecorder()
      let events = OrderRecorder()
      let cancelling = OrderRecorder()
      let gate = ClockReadGate()
      let hold = ReleaseHold(events: events)
      let diagnostics = recordsDiagnostics ? StoreDiagnostics() : nil
      let store = makeStore(
        recorder: recorder, gate: gate, diagnostics: diagnostics, releaseHold: hold)

      var held = OutputFlowTask<Never>.completed
      var last = FlowTask.completed
      await lineUp(in: store, gate: gate) {
        held = store.send(.heldRun, capturingOutputs: .unbounded)
        last = store.send(.step(2))
      }
      func heldKinds() -> [DispatchDiagnosticKind] {
        guard let diagnostics else { return [] }
        let submitted = diagnostics.snapshot().records.filter { $0.kind == .submitted }
        guard submitted.count == 3 else { return [] }
        let heldID = submitted[1].dispatchID
        return diagnostics.snapshot().records.filter { $0.dispatchID == heldID }.map(\.kind)
      }
      // Each way the dispatch reports its end.
      held.observeCompletion { events.add("completion") }
      let finishing = Task { @MainActor [held] in
        await held.finish()
        return events.all.contains("release ended")
      }
      let consuming = Task { @MainActor [held] in
        for await _ in held.outputs {}
        return events.all.contains("release ended")
      }
      await mainActorBarrier()

      // Another thread cancels the dispatch: it takes the walk from its turn,
      // then stays in the release of the walk's effect until the test
      // resumes it.
      DispatchQueue.global().async { [held] in
        held.cancel()
        cancelling.add("returned")
      }
      await waitFor { events.all == ["release began"] }
      // The walk's turn comes and finds the walk released; the dispatch
      // behind it takes the next turn.
      gate.releaseReads()
      await waitFor { last.isFinished }
      #expect(recorder.all == ["lead", "s2"])
      // The dispatch has not finished: the cancellation ends the walk's
      // activity once it has dropped the effect and context.
      #expect(!held.isFinished)
      #expect(events.all == ["release began"])
      if recordsDiagnostics {
        #expect(heldKinds() == [.submitted, .cancellationRequested])
      }

      hold.resume()
      await waitFor { cancelling.all == ["returned"] }
      #expect(held.isFinished)
      #expect(events.all == ["release began", "release ended", "completion"])
      #expect(await finishing.value)
      #expect(await consuming.value)
      if recordsDiagnostics {
        #expect(heldKinds() == [.submitted, .cancellationRequested, .terminated])
      }
      await store.cancelAllEffects()
    }
  }
}
