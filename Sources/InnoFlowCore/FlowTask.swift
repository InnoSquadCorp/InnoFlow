// MARK: - FlowTask.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

package protocol FlowTaskOutputCapturing: Sendable {
  func yield<Value: Sendable>(_ value: Value) -> StoreOutputYieldDisposition
  func finish()
}

package final class TypedFlowTaskOutputCapture<Output: Sendable>: FlowTaskOutputCapturing {
  package let stream: AsyncStream<Output>
  private let continuation: AsyncStream<Output>.Continuation

  package init(
    bufferingPolicy: AsyncStream<Output>.Continuation.BufferingPolicy
  ) {
    let pair = AsyncStream<Output>.makeStream(bufferingPolicy: bufferingPolicy)
    self.stream = pair.stream
    self.continuation = pair.continuation
  }

  package func yield<Value: Sendable>(_ value: Value) -> StoreOutputYieldDisposition {
    guard let output = value as? Output else {
      assertionFailure(
        "FlowTask output capture received \(String(reflecting: Value.self)); expected \(String(reflecting: Output.self))"
      )
      return .terminated
    }
    return storeOutputYieldDisposition(continuation.yield(output))
  }

  package func finish() {
    continuation.finish()
  }

  package func cancelDispatchOnConsumerTermination(_ tracker: FlowTaskTracker) {
    // The tracker owns this capture. A weak reference prevents the stream's
    // cancellation handler from keeping the entire dispatch alive in a cycle.
    continuation.onTermination = { [weak tracker] termination in
      guard case .cancelled = termination else { return }
      tracker?.cancel()
    }
  }
}

/// A handle to the complete effect tree started by one ``Store/send(_:)`` call.
///
/// `FlowTask` connects a caller's structured-concurrency lifetime to reducer
/// effects. ``finish()`` waits for descendant effects and the actions they emit,
/// while ``cancel()`` cancels only work descended from this dispatch.
///
/// After cancellation, the dispatch finishes once the work it started
/// returns. Work that has not started — an effect waiting for its turn
/// behind the walks of the store's earlier effects — is released by the
/// cancellation itself, so the dispatch does not wait for unrelated work.
public struct FlowTask: Sendable {
  private let tracker: FlowTaskTracker?

  package init(tracker: FlowTaskTracker) {
    self.tracker = tracker
  }

  private init() {
    self.tracker = nil
  }

  /// A handle that has already completed.
  public static let completed = Self()

  /// Whether cancellation has been requested through this handle.
  public var isCancelled: Bool {
    tracker?.isCancelled ?? false
  }

  /// Whether this dispatch tree has reached its terminal idle state.
  public var isFinished: Bool {
    tracker?.isFinished ?? true
  }

  /// Cancels only effects and follow-up actions descended from this dispatch.
  public func cancel() {
    tracker?.cancel()
  }

  /// Waits until the complete descendant effect tree becomes idle.
  ///
  /// Cancelling the task that awaits this call cancels the dispatch, as
  /// ``cancel()`` does, for every holder of the handle: the call then returns
  /// once the work the dispatch started has returned. A task that is already
  /// cancelled when it calls this cancels the dispatch at once, so the state
  /// change of the sent action stays while an effect that has not started
  /// never runs.
  public func finish() async {
    guard let tracker else { return }
    await withTaskCancellationHandler {
      await tracker.finish()
    } onCancel: {
      tracker.cancel()
    }
  }

  package func observeCompletion(
    _ observer: @escaping @Sendable () -> Void
  ) {
    guard let tracker else {
      observer()
      return
    }
    tracker.observeCompletion(observer)
  }
}

/// A dispatch lifetime paired with outputs emitted only by that action tree.
///
/// The stream is created before the root action is enqueued, so synchronous
/// outputs are buffered according to the policy passed to
/// ``Store/send(_:capturingOutputs:)`` and cannot race subscription setup.
/// The stream finishes when the complete descendant effect tree becomes idle.
/// It is a single-consumer sequence; create a separate captured dispatch when
/// independent consumers need their own delivery contract.
/// Cancelling a task awaiting the stream cancels this dispatch's effect tree.
/// Exiting iteration early with `break` does not cancel a retained stream;
/// explicitly call ``cancel()`` when abandoning the dispatch in that case.
public struct OutputFlowTask<Output: Sendable>: Sendable {
  /// Outputs emitted by the root action and all of its descendant effects.
  public let outputs: AsyncStream<Output>

  private let flowTask: FlowTask

  package init(flowTask: FlowTask, outputs: AsyncStream<Output>) {
    self.flowTask = flowTask
    self.outputs = outputs
  }

  /// A completed handle whose output stream is already finished.
  public static var completed: Self {
    let pair = AsyncStream<Output>.makeStream()
    pair.continuation.finish()
    return .init(flowTask: .completed, outputs: pair.stream)
  }

  /// Whether cancellation has been requested through this handle.
  public var isCancelled: Bool {
    flowTask.isCancelled
  }

  /// Whether this dispatch tree has reached its terminal idle state.
  public var isFinished: Bool {
    flowTask.isFinished
  }

  /// Cancels only effects and follow-up actions descended from this dispatch.
  public func cancel() {
    flowTask.cancel()
  }

  /// Waits until the complete descendant effect tree becomes idle.
  ///
  /// Like ``FlowTask/finish()``, cancelling the task that awaits this call
  /// cancels the dispatch for every holder of the handle, and a task that is
  /// already cancelled when it calls this cancels the dispatch at once.
  public func finish() async {
    await flowTask.finish()
  }

  package func observeCompletion(
    _ observer: @escaping @Sendable () -> Void
  ) {
    flowTask.observeCompletion(observer)
  }

  package var flowTaskReference: FlowTask {
    flowTask
  }
}

/// Runtime-owned completion for work shared by multiple dispatches.
///
/// A completion subscription retains its dispatch until the physical task returns
/// or that dispatch cancels its interest. Unlike a Task awaiting another Task,
/// removing a subscription releases all of its captures immediately.
package final class FlowTaskCompletion: Sendable {
  private struct State {
    var isComplete = false
    var observers: [UUID: @Sendable () -> Void] = [:]
  }

  private let state = Mutex(State())

  package init() {}

  package var observerCount: Int {
    state.withLock { $0.observers.count }
  }

  fileprivate func observe(_ token: UUID, _ observer: @escaping @Sendable () -> Void) {
    let callsImmediately = state.withLock { state in
      guard !state.isComplete else { return true }
      state.observers[token] = observer
      return false
    }
    if callsImmediately { observer() }
  }

  fileprivate func removeObserver(_ token: UUID) {
    _ = state.withLock { $0.observers.removeValue(forKey: token) }
  }

  package func complete() {
    let observers = state.withLock { state in
      guard !state.isComplete else { return [@Sendable () -> Void]() }
      state.isComplete = true
      let observers = Array(state.observers.values)
      state.observers.removeAll(keepingCapacity: false)
      return observers
    }
    for observer in observers { observer() }
  }
}

/// Thread-safe ownership shared by a root action, its effect interpreters, and
/// every follow-up action they enqueue.
package typealias FlowTaskActivityID = UInt64

package final class FlowTaskTracker: Sendable {
  private struct SharedCompletion {
    let source: FlowTaskCompletion
    let observer: UUID
  }
  private struct WeakCancellationScope {
    weak var value: EffectCancellationScope?
  }

  private struct State {
    var nextActivity: FlowTaskActivityID = 0
    var activities: Set<FlowTaskActivityID> = []
    var tasks: [FlowTaskActivityID: Task<Void, Never>] = [:]
    var sharedCompletions: [FlowTaskActivityID: SharedCompletion] = [:]
    /// Activities of work that has not started, with what releases that work
    /// when the dispatch is cancelled before it starts.
    var unstartedReleases: [FlowTaskActivityID: @Sendable () -> Void] = [:]
    var cancellationScopes: [UUID: WeakCancellationScope] = [:]
    /// The entry count at which the next registration drops the entries of
    /// released scopes: twice the live scopes the last prune kept, and at
    /// least ``minimumScopePruneThreshold``. A prune walks every entry, so
    /// waiting until the entries have doubled keeps registration amortised
    /// constant time however many effects of the dispatch are alive.
    var cancellationScopePruneThreshold = FlowTaskTracker.minimumScopePruneThreshold
    var waiters: [CheckedContinuation<Void, Never>] = []
    var completionObservers: [UUID: @Sendable () -> Void] = [:]
    var isCancelled = false
    var isFinished = false
    /// Set while ``cancel()`` publishes the cancellation through `onCancel`.
    /// The dispatch does not finish meanwhile: work that ends then defers the
    /// completion to ``cancel()``, which completes it after publishing. Work
    /// that begins meanwhile still joins the dispatch, which then finishes
    /// when that work ends.
    var isPublishingCancellation = false
    /// Whether work ended while the cancellation was being published and left
    /// the completion to ``cancel()``.
    var isCompletionDeferred = false
  }

  /// What finishing the dispatch releases, taken in the critical section that
  /// marks it finished.
  private struct Completion {
    let waiters: [CheckedContinuation<Void, Never>]
    let observers: [@Sendable () -> Void]
  }

  private static let minimumScopePruneThreshold = 32

  private let state = Mutex(State())
  private let outputCapture: (any FlowTaskOutputCapturing)?
  package let dispatchID: DispatchID
  private let onFinish: (@Sendable (DispatchID) -> Void)?
  private let onCancel: (@Sendable (DispatchID) -> Void)?

  /// - Parameters:
  ///   - onFinish: Called once when the dispatch finishes, outside the
  ///     tracker's lock.
  ///   - onCancel: Called once when the dispatch is cancelled, outside the
  ///     tracker's lock, on the thread that cancels it. It must not block:
  ///     the dispatch does not finish until it returns, so a blocked
  ///     `onCancel` also holds `finish()` and the closing of a `FlowScope`
  ///     that tracks the dispatch.
  package init(
    dispatchID: DispatchID = DispatchID(),
    outputCapture: (any FlowTaskOutputCapturing)? = nil,
    onFinish: (@Sendable (DispatchID) -> Void)? = nil,
    onCancel: (@Sendable (DispatchID) -> Void)? = nil
  ) {
    self.dispatchID = dispatchID
    self.outputCapture = outputCapture
    self.onFinish = onFinish
    self.onCancel = onCancel
  }

  package var isCancelled: Bool {
    state.withLock(\.isCancelled)
  }

  package var isFinished: Bool {
    state.withLock(\.isFinished)
  }

  package func beginActivity() -> FlowTaskActivityID {
    state.withLock { state in
      precondition(state.nextActivity < .max, "FlowTask activity counter exhausted")
      state.nextActivity += 1
      let token = state.nextActivity
      if !state.isFinished { state.activities.insert(token) }
      return token
    }
  }

  /// Begins an activity for work that was handed off but has not started,
  /// such as a root interpreter walk waiting for its turn.
  ///
  /// Until ``claimUnstartedActivity(_:)`` claims the work, cancelling the
  /// dispatch calls `release` and ends the activity within ``cancel()``, so
  /// the dispatch does not wait for work that will never run. `release` must
  /// drop everything the work would have used. On a dispatch that is already
  /// cancelled, this calls `release` at once and holds nothing. `release` is
  /// called at most once and outside the tracker's lock: by ``cancel()``, on
  /// the thread that cancels, or, on a dispatch that is already cancelled, by
  /// this method, on the thread that begins the activity. Like
  /// ``beginActivity()``, beginning on a finished dispatch holds nothing and
  /// leaves the work free to start.
  package func beginUnstartedActivity(
    releasingOnCancel release: @escaping @Sendable () -> Void
  ) -> FlowTaskActivityID {
    let begun = state.withLock { state -> (token: FlowTaskActivityID, releasesNow: Bool) in
      precondition(state.nextActivity < .max, "FlowTask activity counter exhausted")
      state.nextActivity += 1
      let token = state.nextActivity
      guard !state.isCancelled else { return (token, true) }
      if !state.isFinished {
        state.activities.insert(token)
        state.unstartedReleases[token] = release
      }
      return (token, false)
    }
    if begun.releasesNow { release() }
    return begun.token
  }

  /// Claims the work of an activity begun with
  /// ``beginUnstartedActivity(releasingOnCancel:)`` as it starts. From then on
  /// cancellation no longer releases the work: the work observes cancellation
  /// as running work does, and the activity ends when the work does.
  ///
  /// - Returns: `false` when cancellation already released the work, which
  ///   then must not start. The activity then belongs to that cancellation,
  ///   which ends it once `release` has returned, possibly on another thread
  ///   after this call: the caller must not end it, or the dispatch could
  ///   finish before the work is dropped.
  package func claimUnstartedActivity(_ token: FlowTaskActivityID) -> Bool {
    state.withLock { state in
      state.unstartedReleases.removeValue(forKey: token) != nil || !state.isCancelled
    }
  }

  package func attach(_ task: Task<Void, Never>, to token: FlowTaskActivityID) {
    let shouldCancel = state.withLock { state in
      guard state.activities.contains(token) else { return true }
      state.tasks[token] = task
      return state.isCancelled
    }
    if shouldCancel {
      task.cancel()
    }
  }

  /// Tracks an interest in runtime-owned shared work without owning its Task.
  /// Normal completion and cancellation both remove the subscription exactly
  /// once. The runtime completion retains this tracker even if callers discard
  /// their FlowTask; cancellation releases it without awaiting shared work.
  package func trackCompletion(of completion: FlowTaskCompletion) {
    let token = beginActivity()
    let observerID = UUID()
    completion.observe(observerID) { [self] in
      endActivity(token)
    }
    let shouldDetach = state.withLock { state in
      guard state.activities.contains(token), !state.isCancelled else { return true }
      state.sharedCompletions[token] = SharedCompletion(source: completion, observer: observerID)
      return false
    }
    if shouldDetach {
      completion.removeObserver(observerID)
      endActivity(token)
    }
  }

  /// Drops entries whose scope is gone and returns strong references to the
  /// rest. Each weak reference is loaded exactly once and the result must be
  /// carried out of the critical section by the caller.
  private static func pruneReleasedScopes(_ state: inout State) -> [EffectCancellationScope] {
    var liveScopes: [EffectCancellationScope] = []
    liveScopes.reserveCapacity(state.cancellationScopes.count)
    var releasedIDs: [UUID] = []
    for (registrationID, entry) in state.cancellationScopes {
      if let scope = entry.value {
        liveScopes.append(scope)
      } else {
        releasedIDs.append(registrationID)
      }
    }
    for registrationID in releasedIDs {
      state.cancellationScopes.removeValue(forKey: registrationID)
    }
    return liveScopes
  }

  package func registerCancellationScope(_ scope: EffectCancellationScope) {
    let registrationID = UUID()
    // Scopes loaded while pruning leave the critical section before they are
    // released: releasing the last reference runs a deinitializer that takes
    // the scope registry's lock, which must not nest inside this one.
    let registration = state.withLock {
      state -> (shouldCancel: Bool, liveScopes: [EffectCancellationScope]) in
      guard !state.activities.isEmpty else { return (true, []) }
      // Entries of released scopes may wait for a later prune: ``cancel()``
      // loads only the live ones, and finishing drops them all.
      var liveScopes: [EffectCancellationScope] = []
      if state.cancellationScopes.count >= state.cancellationScopePruneThreshold {
        liveScopes = Self.pruneReleasedScopes(&state)
        state.cancellationScopePruneThreshold = max(
          Self.minimumScopePruneThreshold,
          2 * state.cancellationScopes.count
        )
      }
      state.cancellationScopes[registrationID] = WeakCancellationScope(value: scope)
      return (state.isCancelled, liveScopes)
    }
    if registration.shouldCancel {
      scope.cancelAll()
    }
  }

  package func captureOutput<Output: Sendable>(
    _ output: Output
  ) -> StoreOutputYieldDisposition? {
    outputCapture?.yield(output)
  }

  package func endActivity(_ token: FlowTaskActivityID) {
    let ended = state.withLock {
      state -> (sharedCompletion: SharedCompletion?, completion: Completion?)? in
      guard state.activities.remove(token) != nil else { return nil }
      state.tasks.removeValue(forKey: token)
      state.unstartedReleases.removeValue(forKey: token)
      let sharedCompletion = state.sharedCompletions.removeValue(forKey: token)
      return (sharedCompletion, Self.takeCompletion(&state))
    }
    guard let ended else { return }
    if let shared = ended.sharedCompletion { shared.source.removeObserver(shared.observer) }
    if let completion = ended.completion { publish(completion) }
  }

  /// Finishes the dispatch once its last activity has ended, unless
  /// ``cancel()`` is publishing its cancellation: then the completion is
  /// deferred to ``cancel()``, so that the dispatch never reports its
  /// termination before a cancellation it had already accepted.
  private static func takeCompletion(_ state: inout State) -> Completion? {
    guard state.activities.isEmpty, !state.isFinished else { return nil }
    guard !state.isPublishingCancellation else {
      state.isCompletionDeferred = true
      return nil
    }
    state.isFinished = true
    state.cancellationScopes.removeAll(keepingCapacity: false)
    let completion = Completion(
      waiters: state.waiters, observers: Array(state.completionObservers.values))
    state.waiters.removeAll(keepingCapacity: false)
    state.completionObservers.removeAll(keepingCapacity: false)
    return completion
  }

  private func publish(_ completion: Completion) {
    outputCapture?.finish()
    onFinish?(dispatchID)
    for waiter in completion.waiters {
      waiter.resume()
    }
    for observer in completion.observers {
      observer()
    }
  }

  package func observeCompletion(
    _ observer: @escaping @Sendable () -> Void
  ) {
    let shouldCallNow = state.withLock { state in
      guard state.isFinished == false else { return true }
      state.completionObservers[UUID()] = observer
      return false
    }
    if shouldCallNow {
      observer()
    }
  }

  /// Cancels the dispatch: running work observes task and scope
  /// cancellation and keeps its activity until it returns, while shared work
  /// this dispatch only observes and work that has not started end their
  /// activities before this method returns. The dispatch publishes its
  /// cancellation (`onCancel`) before its termination (`onFinish`), from
  /// whichever thread it is cancelled: when its last work ends while the
  /// cancellation is being published, it finishes right after, within this
  /// method.
  package func cancel() {
    let snapshot:
      (
        tasks: [Task<Void, Never>],
        scopes: [EffectCancellationScope],
        sharedCompletions: [FlowTaskActivityID: SharedCompletion],
        unstartedReleases: [FlowTaskActivityID: @Sendable () -> Void],
        didCancel: Bool
      ) = state.withLock { state in
        guard state.isCancelled == false, state.isFinished == false else {
          return ([], [], [:], [:], false)
        }
        state.isCancelled = true
        // From here until `onCancel` returns, the dispatch cannot finish, so
        // its termination is never published before its cancellation.
        state.isPublishingCancellation = onCancel != nil
        let liveScopes = Self.pruneReleasedScopes(&state)
        let sharedCompletions = state.sharedCompletions
        state.sharedCompletions.removeAll(keepingCapacity: false)
        // Taken in the critical section that marks the dispatch cancelled, so
        // a claim either precedes it and starts the work, or follows it and
        // finds the work released.
        let unstartedReleases = state.unstartedReleases
        state.unstartedReleases.removeAll(keepingCapacity: false)
        return (Array(state.tasks.values), liveScopes, sharedCompletions, unstartedReleases, true)
      }
    for scope in snapshot.scopes {
      scope.cancelAll()
    }
    if snapshot.didCancel, let onCancel {
      onCancel(dispatchID)
      // Work that ended while the cancellation was being published left the
      // dispatch's completion here: it follows the cancellation.
      let completion = state.withLock { state -> Completion? in
        state.isPublishingCancellation = false
        guard state.isCompletionDeferred else { return nil }
        state.isCompletionDeferred = false
        return Self.takeCompletion(&state)
      }
      if let completion { publish(completion) }
    }
    for task in snapshot.tasks {
      task.cancel()
    }
    for (token, completion) in snapshot.sharedCompletions {
      completion.source.removeObserver(completion.observer)
      endActivity(token)
    }
    // Work that has not started holds nothing of this dispatch: drop what it
    // would have used, then end its activity.
    for (token, release) in snapshot.unstartedReleases {
      release()
      endActivity(token)
    }
  }

  package func finish() async {
    await withCheckedContinuation { continuation in
      let shouldResume = state.withLock { state in
        // A completion deferred to a cancellation being published has not
        // happened yet.
        guard state.isFinished == false,
          state.activities.isEmpty == false || state.isCompletionDeferred
        else { return true }
        state.waiters.append(continuation)
        return false
      }
      if shouldResume {
        continuation.resume()
      }
    }
  }

  deinit {
    outputCapture?.finish()
  }
}
