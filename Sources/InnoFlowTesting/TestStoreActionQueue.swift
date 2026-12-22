// MARK: - TestStoreActionQueue.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization

package let testStoreActionQueueRetainedStorageBudget = 64 * 1024

private final class ActionQueueWaiterResolution: Sendable {
  private enum State: Equatable {
    case pending
    case delivered
    case cancelled
    case timedOut
  }

  private let state = Mutex(State.pending)

  var isCancellationClaimed: Bool {
    state.withLock { $0 == .cancelled }
  }

  func claimDelivery() -> Bool {
    claim(.delivered)
  }

  func claimCancellation() -> Bool {
    claim(.cancelled)
  }

  func claimTimeout() -> Bool {
    claim(.timedOut)
  }

  private func claim(_ terminalState: State) -> Bool {
    state.withLock { state in
      guard state == .pending else { return false }
      state = terminalState
      return true
    }
  }
}

/// An entry owns dispatch progress until reduction has registered all descendants.
/// Explicit release is idempotent; deinitialization covers discard and store teardown.
package final class TestStoreDispatchActivity: Sendable {
  let tracker: FlowTaskTracker
  let token: FlowTaskActivityID

  init(_ tracker: FlowTaskTracker) {
    self.tracker = tracker
    token = tracker.beginActivity()
  }

  func attach(_ task: Task<Void, Never>) { tracker.attach(task, to: token) }
  func finish() { tracker.endActivity(token) }
  deinit { finish() }
}

@MainActor
package final class ActionQueue<Action: Sendable> {
  package struct QueuedAction: Sendable {
    let action: Action
    let context: EffectExecutionContext?
    let delivery: TestStoreDelivery
    private let activity: TestStoreDispatchActivity?

    init(
      action: Action,
      context: EffectExecutionContext?,
      delivery: TestStoreDelivery,
      tracksActivity: Bool
    ) {
      self.action = action
      self.context = context?.frozenForExecution()
      self.delivery = delivery
      activity =
        tracksActivity ? (context?.flowTaskTracker).map(TestStoreDispatchActivity.init) : nil
    }

    /// Whether the test may still receive the value: no cancellation removed
    /// it and its dispatch was not cancelled. Other cancellation of its effect
    /// does not matter, because a `Store` has already handled the value.
    @MainActor package var isDeliverable: Bool {
      !delivery.isWithdrawn && context?.flowTaskTracker?.isCancelled != true
    }

    /// Whether a cancellation of `id`, or of every effect when `id` is `nil`,
    /// up to the sequence `boundary` covers the effect that delivered the value.
    @MainActor func isCovered(byCancellationOf id: AnyEffectID?, upTo boundary: UInt64) -> Bool {
      guard let scope = context?.cancellationScope, scope.sequence <= boundary else { return false }
      return id.map { context?.cancellationIDs.contains($0) == true } ?? true
    }

    /// The value is done: it was reduced, or it left the buffer unreduced.
    @MainActor func finish() {
      activity?.finish()
      delivery.settle()
    }
  }

  /// Where a value no waiter takes is buffered.
  enum Placement {
    /// Behind every buffered value.
    case back
    /// Ahead of every buffered value, except `predecessor` and the values
    /// ahead of it while `predecessor` is still buffered.
    case front(behind: TestStoreDelivery?)
    /// Ahead of the first buffered value a `Store` handles after this one.
    case ordered
  }

  private struct Waiter {
    let id: UUID
    let continuation: CheckedContinuation<QueuedAction?, Never>
    let timeoutTask: Task<Void, Never>?
    let resolution: ActionQueueWaiterResolution
  }

  /// Counts the markers of the anchor chains its deliveries open; `nil` for
  /// outputs, which are never reduced.
  let anchorMarkerCount: TestStoreAnchorMarkerCount?
  private var buffer: [QueuedAction] = []
  private var headIndex = 0
  /// The value the last ordered placement buffered, and its index in
  /// `buffer`: every value buffered ahead of it is handled no later than it,
  /// since it went ahead of the first one handled after it. Only removing
  /// values from the head, and adding them behind it, keep that true;
  /// everything else that moves buffered values forgets it.
  private var lastOrderedPlacement: (index: Int, delivery: TestStoreDelivery)?
  // Waiters intentionally use an ordered array instead of a dictionary so
  // resumption is FIFO. The previous dictionary-based implementation woke
  // an arbitrary waiter via `waiters.keys.first`, which made multi-waiter
  // test scenarios non-deterministic across runs.
  private var waiters: [Waiter] = []
  /// Values resumed to a waiter that has not run yet; they are still pending.
  private var handedOff: [QueuedAction] = []

  /// - Parameter opensAnchorChains: Whether a value delivered at its own
  ///   delivery opens an anchor chain: an action does, an output does not.
  package init(opensAnchorChains: Bool = true) {
    anchorMarkerCount = opensAnchorChains ? TestStoreAnchorMarkerCount() : nil
  }

  package var pendingWaiterCount: Int {
    waiters.count
  }

  package var retainedByteEstimate: Int {
    estimatedBytes(forCapacity: buffer.capacity)
  }

  /// The first buffered value, without taking it.
  var firstBuffered: QueuedAction? {
    headIndex < buffer.count ? buffer[headIndex] : nil
  }

  func forEachBuffered(_ body: (QueuedAction) -> Void) {
    guard headIndex < buffer.count else { return }
    for index in headIndex..<buffer.count {
      body(buffer[index])
    }
  }

  // Internal diagnostics hook for verifying forwarded wait budgets without
  // coupling tests to scheduler-dependent wall-clock completion thresholds.
  var waitTimeoutObserver: ((Duration) -> Void)?

  /// Delivers a value to the first waiter, or buffers it at `placement`.
  ///
  /// - Parameter delivery: Where a `Store` handles the value; by default at
  ///   its own delivery. It is recorded, and the anchor marker of an action
  ///   it opens is queued, before a waiter is resumed.
  /// - Returns: The record of the delivery.
  @discardableResult
  func enqueue(
    _ action: Action,
    context: EffectExecutionContext?,
    tracksActivity: Bool = true,
    delivery: TestStoreDelivery? = nil,
    placement: Placement = .back
  ) -> TestStoreDelivery {
    let queuedAction = QueuedAction(
      action: action,
      context: context,
      delivery: delivery ?? .delivered(opening: anchorMarkerCount),
      tracksActivity: tracksActivity
    )
    while !waiters.isEmpty {
      let head = waiters.removeFirst()
      head.timeoutTask?.cancel()
      guard head.resolution.claimDelivery() else {
        head.continuation.resume(returning: nil)
        continue
      }
      handedOff.append(queuedAction)
      head.continuation.resume(returning: queuedAction)
      return queuedAction.delivery
    }

    switch placement {
    case .back:
      buffer.append(queuedAction)
    case .front(let predecessor):
      let index =
        predecessor.flatMap { predecessor in
          buffer[headIndex...].firstIndex { $0.delivery === predecessor }.map { $0 + 1 }
        } ?? headIndex
      buffer.insert(queuedAction, at: index)
      lastOrderedPlacement = nil
    case .ordered:
      let storeOrder = queuedAction.delivery.storeOrder
      let index =
        buffer[orderedSearchStart(for: storeOrder)...].firstIndex {
          $0.delivery.storeOrder > storeOrder
        } ?? buffer.endIndex
      buffer.insert(queuedAction, at: index)
      lastOrderedPlacement = (index, queuedAction.delivery)
    }
    return queuedAction.delivery
  }

  /// Where the search for the first buffered value a `Store` handles after
  /// `storeOrder` begins: behind the value the last ordered placement
  /// buffered when that value is handled no later than `storeOrder`, since
  /// every value ahead of it is handled no later than it; otherwise at the
  /// head. A walk mostly delivers its values in the order a `Store` handles them,
  /// so each one is then placed without passing the ones placed before it.
  private func orderedSearchStart(for storeOrder: TestStoreOrder) -> Int {
    guard let last = lastOrderedPlacement, last.index >= headIndex, last.index < buffer.count,
      buffer[last.index].delivery === last.delivery,
      !(storeOrder < last.delivery.storeOrder)
    else { return headIndex }
    return last.index + 1
  }

  /// Withdraws the pending values `predicate` selects: removes the buffered
  /// ones and marks each one withdrawn, so a waiter already handed one
  /// discards it. The predicate learns whether a value is still buffered.
  func withdraw(where predicate: (QueuedAction, _ isBuffered: Bool) -> Bool) {
    for entry in handedOff where predicate(entry, false) {
      entry.delivery.isWithdrawn = true
    }
    removeBuffered { entry in
      guard predicate(entry, true) else { return false }
      entry.delivery.isWithdrawn = true
      return true
    }
  }

  func removeBuffered(where predicate: (QueuedAction) -> Bool) {
    let remaining = buffer.dropFirst(headIndex).filter { entry in
      guard predicate(entry) else { return true }
      entry.finish()
      return false
    }
    buffer = remaining
    headIndex = 0
    lastOrderedPlacement = nil
  }

  func next(timeout: Duration) async -> QueuedAction? {
    if headIndex < buffer.count {
      let queuedAction = buffer[headIndex]
      headIndex += 1
      compactBufferIfNeeded()
      return queuedAction
    }

    waitTimeoutObserver?(timeout)

    let waiterID = UUID()
    let resolution = ActionQueueWaiterResolution()
    let received: QueuedAction? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !resolution.isCancellationClaimed else {
          continuation.resume(returning: nil)
          return
        }

        let timeoutTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard !Task.isCancelled else { return }
          guard resolution.claimTimeout() else { return }
          self?.resolveWaiter(id: waiterID, returning: nil)
        }
        waiters.append(
          Waiter(
            id: waiterID,
            continuation: continuation,
            timeoutTask: timeoutTask,
            resolution: resolution
          )
        )
      }
    } onCancel: {
      guard resolution.claimCancellation() else { return }
      Task { @MainActor [weak self] in
        self?.resolveWaiter(id: waiterID, returning: nil)
      }
    }
    if let received {
      handedOff.removeAll { $0.delivery === received.delivery }
    }
    return received
  }

  /// Puts a value just taken from the head of the buffer back at its head.
  func restoreFirst(_ queuedAction: QueuedAction) {
    buffer.insert(queuedAction, at: headIndex)
    lastOrderedPlacement = nil
  }

  /// Removes and returns the first buffered value when `isEligible` accepts it.
  func popBuffered(if isEligible: (QueuedAction) -> Bool = { _ in true }) -> QueuedAction? {
    guard headIndex < buffer.count, isEligible(buffer[headIndex]) else { return nil }
    let queuedAction = buffer[headIndex]
    headIndex += 1
    compactBufferIfNeeded()
    return queuedAction
  }

  private func resolveWaiter(id waiterID: UUID, returning queuedAction: QueuedAction?) {
    guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
    let waiter = waiters.remove(at: index)
    waiter.timeoutTask?.cancel()
    waiter.continuation.resume(returning: queuedAction)
  }

  private func compactBufferIfNeeded() {
    guard headIndex > 0 else { return }
    if headIndex == buffer.count {
      if retainedByteEstimate > testStoreActionQueueRetainedStorageBudget {
        buffer = []
      } else {
        buffer.removeAll(keepingCapacity: true)
      }
      headIndex = 0
      lastOrderedPlacement = nil
    } else if headIndex >= 64, headIndex * 2 >= buffer.count {
      buffer.removeFirst(headIndex)
      lastOrderedPlacement = lastOrderedPlacement.flatMap { last in
        last.index >= headIndex ? (last.index - headIndex, last.delivery) : nil
      }
      headIndex = 0
    }
  }

  private func estimatedBytes(forCapacity capacity: Int) -> Int {
    let result = capacity.multipliedReportingOverflow(
      by: MemoryLayout<QueuedAction>.stride
    )
    return result.overflow ? .max : result.partialValue
  }
}
