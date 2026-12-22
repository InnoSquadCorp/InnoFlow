// MARK: - EffectDriver.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

/// Ownership metadata for delayed debounce and throttle work.
///
/// A timing identifier owns the delayed work directly. Cancellation identifiers
/// inherited from enclosing effect scopes also own it, so cancelling any member
/// can tear the delayed state down without waiting for a nested `.run` to start.
package struct DelayedEffectScope: Sendable {
  package let ownerID: AnyEffectID
  package let inheritedCancellationIDs: [AnyEffectID]
  package let sequence: UInt64
  package let cancellationContext: EffectExecutionContext?
  /// Identifies the request this scope belongs to, through every copy.
  package let requestID: UUID

  package init(
    ownerID: AnyEffectID,
    inheritedCancellationIDs: [AnyEffectID] = [],
    sequence: UInt64? = nil,
    cancellationContext: EffectExecutionContext? = nil
  ) {
    self.ownerID = ownerID
    self.inheritedCancellationIDs = inheritedCancellationIDs
    self.sequence = sequence ?? 0
    self.cancellationContext = cancellationContext?.frozenForExecution()
    self.requestID = UUID()
  }

  package func contains(_ id: AnyEffectID) -> Bool {
    ownerID == id || inheritedCancellationIDs.contains(id)
  }

  package var shouldProceed: Bool {
    cancellationContext?.shouldProceed ?? true
  }
}

package func shouldAdmitDelayedScope(
  _ candidate: DelayedEffectScope,
  replacing current: DelayedEffectScope?
) -> Bool {
  guard let current else { return true }
  return candidate.sequence >= current.sequence
}

/// One throttle window, as the requests it holds wait for it: through their
/// dispatches, and through the interpreter frames of awaited requests.
///
/// The window's timer is shared by the dispatches whose requests it holds,
/// but each request waits through an entry of its own, in the order the
/// window took the requests:
///
/// - A request's hold keeps its dispatch waiting until the window ends: when
///   its timer fires the newest trailing request that can still proceed
///   (``didFire(_:walkedBy:owner:)``), or ends the window with nothing to
///   fire (``complete()``), or a later request replaces the window that
///   expired with nothing to fire (``expire()``). From the fire on, the
///   dispatch of the fired request owns the timer's task, which walks that
///   request's effect, its own work: the dispatch waits for that walk until
///   ``complete()``, and cancelling the dispatch cancels the task. Until the
///   fire, no single dispatch owns the shared timer.
/// - The interpreter frame of an awaited request waits until the window has
///   ended and the work it fired has completed (``complete()``), so an
///   awaited request keeps its order behind the window's trailing work, also
///   when that work is another request's: the frame keeps its own dispatch
///   waiting for it. The window owes this to every frame it still holds,
///   whichever of its requests carry the wait
///   (``ThrottleStateMap/PendingTrailing/requiresAwaitedCompletion``): the
///   frame of a request pushed out of the retained requests keeps it after
///   every request that inherited it has left. When the window fires, it
///   reports whether it still holds such a frame
///   (``didFire(_:walkedBy:owner:)``), and its timer then walks the fired
///   work awaited. A frame stops waiting at once when its task is
///   cancelled: the dispatch the task belongs to was cancelled — for a frame
///   inside the fired request's walk, the fired request's dispatch — or a
///   cancellation stopped the composite it runs in. The window owes such a
///   frame nothing from then on.
///
/// A request that an ID cancellation removes from the window is released at
/// once (``release(_:)``), dispatch and frame, while the window keeps its
/// timer for the requests that remain.
package final class ThrottleWindowCompletion: Sendable {
  private struct Waiter {
    let id: UInt64
    /// Resumed with `true` when the frame is released in its turn, and must
    /// then hand the release to the next frame (``handOverRelease()``).
    let continuation: CheckedContinuation<Bool, Never>
  }

  private struct Entry {
    /// When the window took the request, among its requests.
    let order: UInt64
    /// The completion the request's dispatch tracks, until the window
    /// releases the dispatch.
    var dispatchCompletion: FlowTaskCompletion?
    /// Interpreter frames of the request that await the window.
    var waiters: [Waiter] = []
    /// Whether the request's interpreter frame awaits the window: from
    /// ``hold(_:for:awaited:)``, also before the frame starts waiting, until
    /// its task's cancellation stops its wait. One frame at most awaits a
    /// request, its own.
    var hasAwaitingFrame: Bool
  }

  private struct State {
    var isComplete = false
    var isExpired = false
    var entries: [UUID: Entry] = [:]
    var nextOrder: UInt64 = 0
    var nextWaiter: UInt64 = 0
    /// Released frames that have not resumed yet, oldest request first.
    var releasing: [Waiter] = []
    /// A released frame is resuming and has not handed the release over.
    var isHandingOver = false
    /// The activity through which the fired request's dispatch owns the
    /// timer's walk of its effect, until ``complete()``.
    var firedWalk: FiredWalk?
  }

  private struct FiredWalk {
    let owner: FlowTaskTracker
    let activity: FlowTaskActivityID
  }

  private let state = Mutex(State())

  package init() {}

  /// Whether a later request replaced the window after its deadline, with
  /// nothing left to fire (``expire()``).
  package var isExpired: Bool {
    state.withLock(\.isExpired)
  }

  /// Makes the window hold `request`, and `tracker`'s dispatch wait for it
  /// on that request's behalf. A completed window holds nothing.
  ///
  /// - Parameter awaited: whether the request's interpreter frame awaits the
  ///   window (``waitForRelease(of:)``): the window then owes that frame the
  ///   work it fires.
  package func hold(_ request: UUID, for tracker: FlowTaskTracker?, awaited: Bool) {
    let dispatchCompletion = tracker.map { _ in FlowTaskCompletion() }
    let isHeld = state.withLock { state -> Bool in
      guard !state.isComplete, state.entries[request] == nil else { return false }
      state.nextOrder += 1
      state.entries[request] = Entry(
        order: state.nextOrder, dispatchCompletion: dispatchCompletion,
        hasAwaitingFrame: awaited)
      return true
    }
    // A completion the window completed in between is observed as complete.
    if isHeld, let tracker, let dispatchCompletion {
      tracker.trackCompletion(of: dispatchCompletion)
    }
  }

  /// Suspends until the window releases the frames of `request`: when the
  /// window and the work it fired have completed, or when a cancellation
  /// removes the request first, or when the calling task is cancelled.
  /// Returns at once for a request the window does not hold.
  ///
  /// Frames the window releases together continue one at a time, in the
  /// order the window took their requests: a released frame resumes the
  /// next one once it runs on the MainActor, so the next one runs after it.
  /// Continuations resumed together reach the MainActor in no particular
  /// order. A frame its task's cancellation releases continues at once.
  @MainActor
  package func waitForRelease(of request: UUID) async {
    let waiter = state.withLock { state -> UInt64 in
      state.nextWaiter += 1
      return state.nextWaiter
    }
    let isReleasedInTurn = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        let isHeld = state.withLock { state -> Bool in
          guard state.entries[request] != nil else { return false }
          state.entries[request]?.waiters.append(Waiter(id: waiter, continuation: continuation))
          return true
        }
        guard isHeld else {
          continuation.resume(returning: false)
          return
        }
        // A cancellation that came before the waiter was registered found
        // nothing to release.
        if Task.isCancelled {
          stopWaiting(waiter, for: request)
        }
      }
    } onCancel: {
      stopWaiting(waiter, for: request)
    }
    if isReleasedInTurn {
      handOverRelease()
    }
  }

  /// Resumes one frame of `request` that its task's cancellation releases,
  /// at most once: one still waiting, or one released but not in its turn yet.
  /// The window owes a frame that stopped waiting nothing.
  private func stopWaiting(_ waiter: UInt64, for request: UUID) {
    let continuation = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      if let index = state.entries[request]?.waiters.firstIndex(where: { $0.id == waiter }) {
        state.entries[request]?.hasAwaitingFrame = false
        return state.entries[request]?.waiters.remove(at: index).continuation
      }
      if let index = state.releasing.firstIndex(where: { $0.id == waiter }) {
        return state.releasing.remove(at: index).continuation
      }
      return nil
    }
    continuation?.resume(returning: false)
  }

  /// Releases `request`, which the window no longer holds.
  package func release(_ request: UUID) {
    guard let entry = state.withLock({ $0.entries.removeValue(forKey: request) }) else { return }
    finish([entry])
  }

  /// The window fires `fired`, whose effect `timer` walks from now on: every
  /// request's hold on the window ends, in the order the window took them,
  /// while awaiting frames keep waiting for the work it fires.
  ///
  /// `owner`, the dispatch of `fired`, owns `timer` from now on, never
  /// before: it waits for the walk until ``complete()``, and cancelling it
  /// cancels the task, which stops the fired work, also a frame of that work
  /// that awaits another window, so that the frames waiting on this window
  /// continue. Without an owner or a timer, `fired`'s hold lasts until
  /// ``complete()``.
  ///
  /// - Returns: whether the window still holds an interpreter frame that
  ///   awaits it, whichever request that frame belongs to. The frame waits
  ///   until the work the window fires has returned, so the timer must
  ///   await that work before ``complete()``.
  @discardableResult
  package func didFire(
    _ fired: UUID?, walkedBy timer: Task<Void, Never>?, owner: FlowTaskTracker?
  ) -> Bool {
    // The walk's activity begins before the hold ends, so the dispatch
    // never runs out of activity in between.
    let firedWalk = timer.flatMap { timer in
      owner.map { owner in
        let activity = owner.beginActivity()
        owner.attach(timer, to: activity)
        return FiredWalk(owner: owner, activity: activity)
      }
    }
    let released = state.withLock {
      state -> (completions: [FlowTaskCompletion], unowned: FiredWalk?, holdsAwaitingFrame: Bool) in
      guard !state.isComplete else { return ([], firedWalk, false) }
      state.firedWalk = firedWalk
      var released: [(order: UInt64, completion: FlowTaskCompletion)] = []
      for request in Array(state.entries.keys) where request != fired || firedWalk != nil {
        guard let completion = state.entries[request]?.dispatchCompletion,
          let order = state.entries[request]?.order
        else { continue }
        state.entries[request]?.dispatchCompletion = nil
        released.append((order, completion))
      }
      return (
        released.sorted { $0.order < $1.order }.map(\.completion), nil,
        state.entries.values.contains(where: \.hasAwaitingFrame)
      )
    }
    for completion in released.completions {
      completion.complete()
    }
    if let unowned = released.unowned {
      unowned.owner.endActivity(unowned.activity)
    }
    return released.holdsAwaitingFrame
  }

  /// Ends the window and releases every request it still holds, in the
  /// order the window took them, and the fired request's walk.
  package func complete() {
    let ended = state.withLock { state -> (entries: [Entry], firedWalk: FiredWalk?) in
      state.isComplete = true
      let entries = state.entries.values.sorted { $0.order < $1.order }
      state.entries.removeAll(keepingCapacity: false)
      defer { state.firedWalk = nil }
      return (entries, state.firedWalk)
    }
    finish(ended.entries)
    if let firedWalk = ended.firedWalk {
      firedWalk.owner.endActivity(firedWalk.activity)
    }
  }

  /// Ends a window that a later request replaced after its deadline, with
  /// nothing left to fire: its requests are released at once, and its timer,
  /// which the replacement stops, reports no dropped work.
  package func expire() {
    state.withLock { $0.isExpired = true }
    complete()
  }

  /// Releases the dispatches of `entries` at once, and their frames one at a
  /// time in order (``waitForRelease(of:)``).
  private func finish(_ entries: [Entry]) {
    for entry in entries {
      entry.dispatchCompletion?.complete()
    }
    let first = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      state.releasing.append(contentsOf: entries.flatMap(\.waiters))
      guard !state.isHandingOver, !state.releasing.isEmpty else { return nil }
      state.isHandingOver = true
      return state.releasing.removeFirst().continuation
    }
    first?.resume(returning: true)
  }

  /// A frame released in its turn runs: the next released frame resumes
  /// after it.
  private func handOverRelease() {
    let next = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      guard !state.releasing.isEmpty else {
        state.isHandingOver = false
        return nil
      }
      return state.releasing.removeFirst().continuation
    }
    next?.resume(returning: true)
  }
}

@MainActor
package final class ThrottleStateMap<Action: Sendable, Output: Sendable> {
  private struct AdmissionState {
    var latestSequence: UInt64
    var outstandingCount: Int
  }

  package struct PendingTrailing: Sendable {
    package let effect: ReducerEffect<Action, Output>
    package let context: EffectExecutionContext?
    /// Whether the window's timer awaits the work it fires for the request:
    /// the request is awaited, or the window took it while retaining a
    /// request that required it. The request a window fires requires it also
    /// while the window still holds the interpreter frame of an awaited
    /// request, whichever requests carry that frame's wait (``fire(for:)``).
    package let requiresAwaitedCompletion: Bool
    /// The request's ownership metadata. A window whose owner an ID
    /// cancellation removes passes back to the newest remaining request
    /// through it.
    package let scope: DelayedEffectScope?
  }

  /// What a cancellation did to one window.
  package enum WindowCancellation {
    /// The cancellation covers neither the window's owner nor a request the
    /// window retains.
    case unaffected
    /// The cancellation removed retained requests other than the owner.
    case pruned
    /// The cancellation removed the window's owner. The newest remaining
    /// request that can still proceed owns the window now, and the window
    /// keeps its timer.
    case handedOver(to: PendingTrailing)
    /// No request was left to own the window, so it was reset and its timer
    /// cancelled.
    case reset
  }

  private var windowEndByID: [AnyEffectID: ContinuousClock.Instant] = [:]
  /// Trailing requests of the current window, oldest first.
  ///
  /// The window fires the newest request that can still proceed. Requests it
  /// supersedes are kept so that cancelling the newest request — through its
  /// dispatch or through an ID only it carries — gives the window back to
  /// the request it replaced instead of silently taking that request down
  /// with it: a cancellation affects only the work it covers. The list is
  /// bounded by ``supersededPendingLimit``.
  private var pendingByID: [AnyEffectID: [PendingTrailing]] = [:]

  /// How many trailing requests one window retains: the newest and the
  /// requests it can fall back to. Older ones are dropped first.
  package static var supersededPendingLimit: Int { 8 }
  private var trailingTaskByID: [AnyEffectID: Task<Void, Never>] = [:]
  private var trailingCompletionByID: [AnyEffectID: ThrottleWindowCompletion] = [:]
  private var generationByID: [AnyEffectID: UInt64] = [:]
  private var scopeByID: [AnyEffectID: DelayedEffectScope] = [:]
  private var admissionStateByID: [AnyEffectID: AdmissionState] = [:]
  private var nextGenerationValue: UInt64 = 0
  /// The windows whose owner or retained requests carry each ID, and the IDs
  /// each window is indexed under, so that an ID cancellation visits only
  /// the windows it can change (``clearStates(carrying:where:)``).
  private var windowIDsByCarriedID: [AnyEffectID: Set<AnyEffectID>] = [:]
  private var carriedIDsByWindowID: [AnyEffectID: Set<AnyEffectID>] = [:]

  package init() {}

  package func windowEnd(for id: AnyEffectID) -> ContinuousClock.Instant? {
    windowEndByID[id]
  }

  package func setWindowEnd(_ instant: ContinuousClock.Instant, for id: AnyEffectID) {
    windowEndByID[id] = instant
  }

  /// Whether a request that read `now` belongs to the window under `id`.
  ///
  /// A window ends when its timer fires the newest trailing request that can
  /// still proceed. Until then a request belongs to it, also one that reads
  /// the clock after the window's deadline but before the timer, which can
  /// wake late, has fired: the window's trailing request is not given up for
  /// a new window. A window past its deadline that holds no such request has
  /// ended; the request opens a new one.
  package func isWindowOpen(for id: AnyEffectID, at now: ContinuousClock.Instant) -> Bool {
    guard let windowEnd = windowEndByID[id] else { return false }
    if now < windowEnd { return true }
    return trailingTaskByID[id] != nil && pendingToFire(for: id) != nil
  }

  package func storePending(
    _ effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext?,
    requiresAwaitedCompletion: Bool = false,
    scope: DelayedEffectScope? = nil,
    for id: AnyEffectID
  ) {
    var requests = pendingByID[id] ?? []
    let requiresAwaitedCompletion =
      requests.contains { $0.requiresAwaitedCompletion } || requiresAwaitedCompletion
    // A request that can no longer proceed will never fire; only requests
    // that could still be fallen back to are worth retaining.
    requests.removeAll { $0.context?.shouldProceed == false }
    requests.append(
      .init(
        effect: effect,
        context: context,
        requiresAwaitedCompletion: requiresAwaitedCompletion,
        scope: scope
      )
    )
    if requests.count > Self.supersededPendingLimit {
      requests.removeFirst(requests.count - Self.supersededPendingLimit)
    }
    pendingByID[id] = requests
    reindexWindow(id)
  }

  /// The newest trailing request stored for the window, whether or not it
  /// can still proceed.
  package func pending(for id: AnyEffectID) -> PendingTrailing? {
    pendingByID[id]?.last
  }

  /// The trailing request the window fires when it closes: the newest one
  /// whose context can still proceed.
  package func pendingToFire(for id: AnyEffectID) -> PendingTrailing? {
    pendingByID[id]?.last { $0.context?.shouldProceed ?? true }
  }

  /// Selects the trailing request the window under `id` fires as its timer
  /// runs (``pendingToFire(for:)``), in the timer's MainActor turn, before
  /// the timer walks its effect: every request's hold on the window ends,
  /// and the fired request's dispatch owns the timer's task from now on
  /// (``ThrottleWindowCompletion/didFire(_:walkedBy:owner:)``). The caller
  /// ends the window's state (``finishState(for:generation:)``).
  ///
  /// The fired request requires awaited completion also while the window
  /// still holds an interpreter frame that awaits it, whichever requests
  /// carry that frame's wait: the frame waits until the work the window
  /// fires has returned.
  package func fire(for id: AnyEffectID) -> PendingTrailing? {
    let fired = pendingToFire(for: id)
    let holdsAwaitingFrame =
      trailingCompletionByID[id]?.didFire(
        fired?.scope?.requestID, walkedBy: trailingTaskByID[id],
        owner: fired?.context?.flowTaskTracker) ?? false
    guard let fired, holdsAwaitingFrame, !fired.requiresAwaitedCompletion else { return fired }
    return PendingTrailing(
      effect: fired.effect,
      context: fired.context,
      requiresAwaitedCompletion: true,
      scope: fired.scope
    )
  }

  package func setTrailingTask(
    _ task: Task<Void, Never>,
    completion: ThrottleWindowCompletion? = nil,
    for id: AnyEffectID
  ) {
    trailingTaskByID[id] = task
    trailingCompletionByID[id] = completion
  }

  package func trailingCompletion(for id: AnyEffectID) -> ThrottleWindowCompletion? {
    trailingCompletionByID[id]
  }

  /// Makes the window under `id` hold `request`: the request's dispatch
  /// waits for the window until it ends, or until a cancellation removes
  /// the request from it (``ThrottleWindowCompletion``).
  ///
  /// - Parameter awaited: whether the request's interpreter frame awaits the
  ///   window: the window then owes it the work it fires (``fire(for:)``).
  /// - Returns: the window that now holds the request, for an awaited request
  ///   to wait on.
  @discardableResult
  package func holdWindow(
    for id: AnyEffectID,
    request: DelayedEffectScope,
    awaited: Bool
  ) -> ThrottleWindowCompletion? {
    guard let window = trailingCompletionByID[id] else { return nil }
    window.hold(
      request.requestID, for: request.cancellationContext?.flowTaskTracker, awaited: awaited)
    return window
  }

  package func scope(for id: AnyEffectID) -> DelayedEffectScope? {
    scopeByID[id]
  }

  package func trailingTask(for id: AnyEffectID) -> Task<Void, Never>? {
    trailingTaskByID[id]
  }

  package func latestAdmissionSequence(for id: AnyEffectID) -> UInt64? {
    admissionStateByID[id]?.latestSequence
  }

  /// Registers a throttle request before its asynchronous clock read.
  ///
  /// The short-lived ledger prevents an older suspended clock read from
  /// recreating state after a newer request overtakes and finishes. Entries are
  /// removed when every overlapping clock read completes, so dynamic timing IDs
  /// are not retained for the lifetime of the store.
  @discardableResult
  package func beginAdmission(_ scope: DelayedEffectScope) -> Bool {
    let activeSequence = scopeByID[scope.ownerID]?.sequence
    let pendingSequence = admissionStateByID[scope.ownerID]?.latestSequence
    if let latest = [activeSequence, pendingSequence].compactMap({ $0 }).max(),
      scope.sequence < latest
    {
      return false
    }

    if var state = admissionStateByID[scope.ownerID] {
      state.latestSequence = max(state.latestSequence, scope.sequence)
      state.outstandingCount += 1
      admissionStateByID[scope.ownerID] = state
    } else {
      admissionStateByID[scope.ownerID] = .init(
        latestSequence: scope.sequence,
        outstandingCount: 1
      )
    }
    return true
  }

  package func admit(_ scope: DelayedEffectScope) -> Bool {
    guard let state = admissionStateByID[scope.ownerID] else { return false }
    guard scope.sequence >= state.latestSequence else { return false }
    guard let activeScope = scopeByID[scope.ownerID] else { return true }
    return shouldAdmitDelayedScope(scope, replacing: activeScope)
  }

  package func endAdmission(for id: AnyEffectID) {
    guard var state = admissionStateByID[id] else { return }
    state.outstandingCount -= 1
    if state.outstandingCount == 0 {
      admissionStateByID.removeValue(forKey: id)
    } else {
      admissionStateByID[id] = state
    }
  }

  /// Assigns ownership to work that actually occupies the active window.
  @discardableResult
  package func setScope(_ scope: DelayedEffectScope) -> Bool {
    guard admissionStateByID[scope.ownerID]?.latestSequence == scope.sequence else {
      return false
    }
    scopeByID[scope.ownerID] = scope
    reindexWindow(scope.ownerID)
    return true
  }

  package func cancelTrailingTask(for id: AnyEffectID) {
    trailingTaskByID.removeValue(forKey: id)?.cancel()
    trailingCompletionByID.removeValue(forKey: id)
  }

  package func generation(for id: AnyEffectID) -> UInt64? {
    generationByID[id]
  }

  @discardableResult
  package func nextGeneration(for id: AnyEffectID) -> UInt64 {
    nextGenerationValue &+= 1
    generationByID[id] = nextGenerationValue
    return nextGenerationValue
  }

  package func resetWindow(for id: AnyEffectID) {
    cancelTrailingTask(for: id)
    generationByID.removeValue(forKey: id)
    pendingByID.removeValue(forKey: id)
    reindexWindow(id)
  }

  /// Ends the window under `id` before a request opens a new one: the
  /// window is past its deadline with nothing left to fire
  /// (``isWindowOpen(for:at:)``), or there is none. Its requests are released
  /// at once, and its timer stops without reporting dropped work.
  package func endExpiredWindow(for id: AnyEffectID) {
    trailingCompletionByID[id]?.expire()
    resetWindow(for: id)
  }

  /// Applies a cancellation to one window.
  ///
  /// The retained trailing requests the cancellation covers, and any that can
  /// no longer proceed, are removed. When it covers the request that owns
  /// the window, ownership passes to the newest remaining request that can
  /// still proceed, and the window keeps its timer and deadline; only a
  /// window with no such request left is reset.
  ///
  /// The window releases every request the cancellation covers, so their
  /// dispatches no longer wait for a timer that now serves other requests.
  @discardableResult
  package func clearState(
    for id: AnyEffectID,
    where shouldClear: (DelayedEffectScope) -> Bool
  ) -> WindowCancellation {
    let window = trailingCompletionByID[id]
    var released: [UUID] = []
    defer {
      // Once the window's state is final: releasing a request runs its
      // dispatch's completion callbacks.
      for request in released {
        window?.release(request)
      }
    }
    // Runs before the releases above: the indexes are part of the final
    // state. A window the cancellation leaves as it is keeps its entries.
    var isChanged = false
    defer { if isChanged { reindexWindow(id) } }
    let retained = pendingByID[id] ?? []
    let remaining = retained.filter { request in
      if let scope = request.scope, shouldClear(scope) {
        released.append(scope.requestID)
        return false
      }
      return request.context?.shouldProceed != false
    }
    if remaining.count != retained.count {
      pendingByID[id] = remaining.isEmpty ? nil : remaining
      isChanged = true
    }
    guard let owner = scopeByID[id], shouldClear(owner) else {
      return remaining.count == retained.count ? .unaffected : .pruned
    }
    isChanged = true
    released.append(owner.requestID)
    guard let successor = remaining.last, let successorScope = successor.scope else {
      resetWindow(for: id)
      windowEndByID.removeValue(forKey: id)
      scopeByID.removeValue(forKey: id)
      return .reset
    }
    scopeByID[id] = successorScope
    return .handedOver(to: successor)
  }

  /// Applies a cancellation to every window.
  ///
  /// - Returns: the context of the request that took over each window whose
  ///   owner the cancellation removed. A runtime that tracks the shared timer
  ///   under its owner's IDs moves it to that request.
  @discardableResult
  package func clearStates(
    where shouldClear: (DelayedEffectScope) -> Bool
  ) -> [AnyEffectID: EffectExecutionContext] {
    var newOwners: [AnyEffectID: EffectExecutionContext] = [:]
    for id in Set(scopeByID.keys).union(pendingByID.keys) {
      if case .handedOver(let owner) = clearState(for: id, where: shouldClear),
        let context = owner.context
      {
        newOwners[id] = context
      }
    }
    return newOwners
  }

  /// Applies a cancellation of `id` to the windows whose owner or retained
  /// requests carry `id` (``clearState(for:where:)``), asking `shouldClear`
  /// only about requests that carry `id`.
  ///
  /// A cancellation changes only the work it covers: every other window
  /// stays as it is, also the retained requests it holds that can no longer
  /// proceed. The window never fires or falls back to those, and drops them
  /// when a cancellation of an ID it carries visits it, when it takes a new
  /// trailing request, or when it ends.
  ///
  /// - Returns: as ``clearStates(where:)``.
  @discardableResult
  package func clearStates(
    carrying id: AnyEffectID,
    where shouldClear: (DelayedEffectScope) -> Bool
  ) -> [AnyEffectID: EffectExecutionContext] {
    let covers: (DelayedEffectScope) -> Bool = { $0.contains(id) && shouldClear($0) }
    var newOwners: [AnyEffectID: EffectExecutionContext] = [:]
    for windowID in windowIDsByCarriedID[id] ?? [] {
      if case .handedOver(let owner) = clearState(for: windowID, where: covers),
        let context = owner.context
      {
        newOwners[windowID] = context
      }
    }
    return newOwners
  }

  /// ``cancellationTargetDispatchIDs(where:)`` of a cancellation of `id`,
  /// whose targets are requests that carry `id`.
  package func cancellationTargetDispatchIDs(
    carrying id: AnyEffectID,
    where isTarget: (DelayedEffectScope) -> Bool
  ) -> Set<DispatchID> {
    var dispatchIDs: Set<DispatchID> = []
    for windowID in windowIDsByCarriedID[id] ?? [] {
      for scope in windowScopes(windowID) where scope.contains(id) && isTarget(scope) {
        if let dispatchID = scope.cancellationContext?.dispatchID {
          dispatchIDs.insert(dispatchID)
        }
      }
    }
    return dispatchIDs
  }

  /// Windows indexed under at least one ID.
  package var indexedWindowCount: Int {
    carriedIDsByWindowID.count
  }

  /// The scopes of the owner and of the retained requests of a window.
  private func windowScopes(_ id: AnyEffectID) -> [DelayedEffectScope] {
    ([scopeByID[id]] + (pendingByID[id] ?? []).map(\.scope)).compactMap { $0 }
  }

  /// Brings the indexes of the window under `id` up to date after its owner
  /// or its retained requests changed.
  private func reindexWindow(_ id: AnyEffectID) {
    var carried: Set<AnyEffectID> = []
    for scope in windowScopes(id) {
      carried.insert(scope.ownerID)
      carried.formUnion(scope.inheritedCancellationIDs)
    }
    let previous = carriedIDsByWindowID[id] ?? []
    guard carried != previous else { return }
    for carriedID in previous.subtracting(carried) {
      windowIDsByCarriedID[carriedID]?.remove(id)
      if windowIDsByCarriedID[carriedID]?.isEmpty == true {
        windowIDsByCarriedID.removeValue(forKey: carriedID)
      }
    }
    for carriedID in carried.subtracting(previous) {
      windowIDsByCarriedID[carriedID, default: []].insert(id)
    }
    carriedIDsByWindowID[id] = carried.isEmpty ? nil : carried
  }

  /// Dispatches that lose throttled work to a cancellation: the owner of a
  /// window, and the owners of the trailing requests a window retains.
  package func cancellationTargetDispatchIDs(
    where isTarget: (DelayedEffectScope) -> Bool
  ) -> Set<DispatchID> {
    var dispatchIDs: Set<DispatchID> = []
    for scope in scopeByID.values where isTarget(scope) {
      if let dispatchID = scope.cancellationContext?.dispatchID {
        dispatchIDs.insert(dispatchID)
      }
    }
    for requests in pendingByID.values {
      for request in requests {
        guard let scope = request.scope, isTarget(scope),
          let dispatchID = scope.cancellationContext?.dispatchID
        else { continue }
        dispatchIDs.insert(dispatchID)
      }
    }
    return dispatchIDs
  }

  @discardableResult
  package func finishState(for id: AnyEffectID, generation: UInt64) -> Bool {
    guard generationByID[id] == generation else { return false }
    trailingTaskByID.removeValue(forKey: id)
    trailingCompletionByID.removeValue(forKey: id)
    generationByID.removeValue(forKey: id)
    pendingByID.removeValue(forKey: id)
    windowEndByID.removeValue(forKey: id)
    scopeByID.removeValue(forKey: id)
    reindexWindow(id)
    return true
  }

  package func clearAll() {
    for task in trailingTaskByID.values {
      task.cancel()
    }
    trailingTaskByID.removeAll(keepingCapacity: true)
    trailingCompletionByID.removeAll(keepingCapacity: true)
    pendingByID.removeAll(keepingCapacity: true)
    windowEndByID.removeAll(keepingCapacity: true)
    generationByID.removeAll(keepingCapacity: true)
    scopeByID.removeAll(keepingCapacity: true)
    admissionStateByID.removeAll(keepingCapacity: true)
    windowIDsByCarriedID.removeAll(keepingCapacity: true)
    carriedIDsByWindowID.removeAll(keepingCapacity: true)
  }
}

// MARK: - Effect Driver Protocol

/// Runtime-specific primitives for effect interpretation.
///
/// The walker (`EffectWalker`) owns the recursive tree-traversal and structural rules.
/// The driver provides leaf operations that differ between `Store` and `TestStore`.
@MainActor
package protocol EffectDriver<Action, Output>: AnyObject {
  associatedtype Action: Sendable
  associatedtype Output: Sendable

  // MARK: - Leaf Operations

  /// Deliver an action back to the reduce cycle.
  func deliverAction(_ action: Action, context: EffectExecutionContext?)

  /// Deliver a reducer output after the action's state mutation is visible.
  func deliverOutput(_ output: Output, context: EffectExecutionContext?)

  /// Surface a structural action drop (e.g., `IfLet` child state missing)
  /// without re-delivering the action. Stores route this to
  /// `StoreInstrumentation.didDropAction`; test runtimes may no-op.
  func reportActionDrop(
    _ action: Action,
    reason: ActionDropReason,
    context: EffectExecutionContext?
  )

  /// Starts and registers a `.run` effect, returning its tracked task.
  /// The walker decides whether to await completion after the driver's strong
  /// reference has left scope.
  @discardableResult
  func startRun(
    priority: TaskPriority?,
    operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void,
    context: EffectExecutionContext?
  ) async -> Task<Void, Never>

  /// Admits a run into a Store-local execution lane and returns the task that
  /// owns both queue waiting and physical operation completion.
  @discardableResult
  func scheduleRun(
    id: AnyEffectID,
    policy: EffectExecutionPolicy,
    priority: TaskPriority?,
    onAdmission: (@Sendable (EffectAdmission) -> Action)?,
    operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void,
    context: EffectExecutionContext?
  ) async -> Task<Void, Never>?

  // MARK: - Cancellation

  /// Cancel all effects for the given id.
  /// Used by `.cancel(id)` — includes the current sequence in the boundary.
  func cancelEffects(id: AnyEffectID, context: EffectExecutionContext?) async

  /// Cancel in-flight effects for the given id, preserving the current
  /// sequence's eligibility.
  /// Used by `.cancellable(cancelInFlight: true)` and `.debounce`.
  func cancelInFlightEffects(id: AnyEffectID, context: EffectExecutionContext?) async

  /// Whether execution should proceed for the given context.
  /// Store and TestStore both check sequence boundaries for cancellable effects.
  func shouldProceed(context: EffectExecutionContext?) -> Bool

  /// Reports work declared under an effect ID that an ID cancellation
  /// released before the interpreter reached it.
  ///
  /// The cancellation was accepted while the work was declared but not yet
  /// registered (an earlier sibling was still running, or the issuing
  /// effect's own `.cancel` was interpreted first), so its token is created
  /// already cancelled and the work is skipped without anything recording
  /// the cancellation for the dispatch that owns it. `context` is the
  /// work's own context. A runtime without dispatch diagnostics ignores it.
  func reportCancelledBeforeRegistration(context: EffectExecutionContext)

  // MARK: - Debounce

  /// Schedules a debounced effect and returns its registered delay task.
  /// The driver owns timer and generation tracking. When the timer fires, it
  /// interprets the nested effect using the requested awaited semantics.
  ///
  /// The walker decides whether to await the returned task after the driver's
  /// strong reference has left scope.
  @discardableResult
  func scheduleDebounce(
    _ nested: ReducerEffect<Action, Output>,
    id: AnyEffectID,
    interval: Duration,
    context: EffectExecutionContext?,
    scope: DelayedEffectScope,
    nestedAwaited: Bool,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<Action, Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async -> Task<Void, Never>?

  // MARK: - Throttle State

  /// Shared throttle bookkeeping for the driver.
  var throttleState: ThrottleStateMap<Action, Output> { get }

  /// Schedules the generation-scoped drain task for the throttle id.
  ///
  /// Every window gets a drain so leading-only state expires at its deadline;
  /// the task recurses only when a trailing effect is pending.
  /// `awaited` records whether the call that opened the window needs the
  /// trailing window to complete. Later pending replacements can only promote
  /// that requirement through `PendingTrailing.requiresAwaitedCompletion`.
  /// `schedulingContext` identifies the effect frame that created the sleeper;
  /// a successful drain still recurses with the latest pending context.
  ///
  /// The drain installs a ``ThrottleWindowCompletion`` with its task through
  /// ``ThrottleStateMap/setTrailingTask(_:completion:for:)`` and completes it
  /// when the task returns. The walker makes each request's dispatch wait on
  /// that window, never on the task itself. The drain selects the request it
  /// fires through ``ThrottleStateMap/fire(for:)``, in the MainActor turn in
  /// which it fires, before walking its effect: every request's hold on the
  /// window ends there, and the fired request's dispatch owns the task from
  /// then on, so cancelling that dispatch stops the walk. A drain stopped
  /// because a later request replaced its expired window
  /// (``ThrottleWindowCompletion/isExpired``) dropped nothing.
  @discardableResult
  func scheduleTrailingDrain(
    for id: AnyEffectID,
    interval: Duration,
    schedulingContext: EffectExecutionContext,
    awaited: Bool,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<Action, Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) -> Task<Void, Never>

  /// Refreshes runtime-specific ownership when an active trailing drain is
  /// reused by a newer pending effect. Production Store ownership lives in
  /// `throttleState`; TestStore also reindexes its finish/cancellation task.
  /// The newer request's dispatch waits for the window through
  /// ``ThrottleStateMap/holdWindow(for:request:)``.
  func refreshTrailingDrainOwnership(
    for id: AnyEffectID,
    context: EffectExecutionContext
  )

  /// Current clock instant for throttle window comparison.
  var now: ContinuousClock.Instant { get async }

  // MARK: - Concurrency Primitives

  /// Start children concurrently (merge) without waiting for them. The
  /// walker awaits an awaited merge itself, so a driver only ever owns the
  /// detached form.
  func runConcurrently(
    _ children: [ReducerEffect<Action, Output>],
    context: EffectExecutionContext?,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<Action, Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async

  /// Start children sequentially (concatenate) in a driver-owned task without
  /// waiting for it. The walker runs an awaited concatenation itself.
  func runSequentially(
    _ children: [ReducerEffect<Action, Output>],
    context: EffectExecutionContext?,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<Action, Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async
}

extension EffectDriver {
  /// A runtime without dispatch diagnostics has nothing to record.
  package func reportCancelledBeforeRegistration(context: EffectExecutionContext) {}
}
