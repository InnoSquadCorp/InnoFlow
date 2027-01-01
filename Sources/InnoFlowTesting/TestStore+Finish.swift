// MARK: - TestStore+Finish.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation

@MainActor
package final class TestStoreFinishActivity {
  package enum Kind: Hashable, Sendable {
    case run
    case scheduled
    case composite
    case debounce
    case throttle
  }

  package struct Snapshot: Equatable, Sendable {
    package let revision: UInt64
    package let runCount: Int
    package let scheduledCount: Int
    package let compositeCount: Int
    package let debounceCount: Int
    package let throttleCount: Int

    package var activeCount: Int {
      runCount + scheduledCount + compositeCount + debounceCount + throttleCount
    }
  }

  private struct Waiter {
    let continuation: CheckedContinuation<Bool, Never>
    let timeoutTask: Task<Void, Never>
  }

  private let clock = ContinuousClock()
  private var activities: [UUID: Kind] = [:]
  private var revision: UInt64 = 0
  private var waiters: [UUID: Waiter] = [:]

  @discardableResult
  package func begin(_ kind: Kind, token: UUID = UUID()) -> UUID {
    activities[token] = kind
    notifyChange()
    return token
  }

  package func end(_ token: UUID) {
    guard activities.removeValue(forKey: token) != nil else { return }
    notifyChange()
  }

  package func noteProgress() {
    notifyChange()
  }

  package var snapshot: Snapshot {
    Snapshot(
      revision: revision,
      runCount: count(.run),
      scheduledCount: count(.scheduled),
      compositeCount: count(.composite),
      debounceCount: count(.debounce),
      throttleCount: count(.throttle)
    )
  }

  package var pendingWaiterCount: Int { waiters.count }
  package var waitTimeoutObserver: ((Duration) -> Void)?

  package func waitForChange(
    after expectedRevision: UInt64,
    until deadline: ContinuousClock.Instant
  ) async -> Bool {
    guard !Task.isCancelled else { return false }
    guard revision == expectedRevision else { return true }
    guard clock.now < deadline else { return false }

    waitTimeoutObserver?(max(clock.now.duration(to: deadline), .zero))
    let waiterID = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard revision == expectedRevision else {
          continuation.resume(returning: true)
          return
        }

        let clock = self.clock
        let timeoutTask = Task { @MainActor [weak self] in
          do {
            try await clock.sleep(until: deadline)
          } catch {
            return
          }
          guard Task.isCancelled == false else { return }
          self?.resolveWaiter(id: waiterID, returning: false)
        }
        waiters[waiterID] = Waiter(
          continuation: continuation,
          timeoutTask: timeoutTask
        )
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.resolveWaiter(id: waiterID, returning: false)
      }
    }
  }

  private func count(_ kind: Kind) -> Int {
    activities.values.lazy.filter { $0 == kind }.count
  }

  private func notifyChange() {
    revision &+= 1
    let currentWaiters = waiters
    waiters.removeAll(keepingCapacity: true)
    for waiter in currentWaiters.values {
      waiter.timeoutTask.cancel()
      waiter.continuation.resume(returning: true)
    }
  }

  private func resolveWaiter(id: UUID, returning didChange: Bool) {
    guard let waiter = waiters.removeValue(forKey: id) else { return }
    waiter.timeoutTask.cancel()
    waiter.continuation.resume(returning: didChange)
  }
}

package enum TestStoreFinishResult: Equatable, Sendable {
  case success
  case unhandledWork(TestStoreUnverifiedSnapshot)
  case timedOut(TestStoreFinishActivity.Snapshot)
  case cancelled
}

package struct TestStoreTerminalVerificationDiagnostic {
  package enum Severity {
    case failure
    case warning
  }

  package let severity: Severity
  package let message: String
  package let location: TestStoreSourceLocation
  package var file: StaticString { location.filePath }
  package var line: UInt { location.line }
}

extension TestStore {
  /// Waits for all in-flight effects to finish and asserts that every emitted
  /// action has been received.
  ///
  /// When ``exhaustivity`` is `.off`, unreceived actions are reduced and their
  /// follow-up effects are drained until the harness becomes idle. Exhaustive
  /// stores continue to report every unreceived action.
  ///
  /// The timeout uses wall time and never advances a supplied
  /// ``ManualTestClock``. Advance the manual clock before calling `finish()`
  /// when delayed effects are expected to complete.
  ///
  /// On failure, cancellation is requested for all remaining framework-owned
  /// effects and their subsequent action emissions are suppressed. An effect
  /// that ignores cooperative cancellation may still continue its own work.
  ///
  /// This is the canonical terminal assertion. As a safety net, deinitializing
  /// a store with valid buffered actions or active framework-owned effects
  /// reports one failure in exhaustive mode, one warning when skipped
  /// assertions are enabled, or remains silent in `.off`. The deinitializer
  /// does not wait or reduce actions, and an idle store does not fail merely
  /// because `finish()` was omitted. A completed or failed `finish()` is not
  /// reported again unless new work begins or arrives afterward.
  ///
  /// - Parameters:
  ///   - timeout: The total wall-clock deadline. Pass `nil` to use the timeout
  ///     configured when this `TestStore` was initialized. A deadline above
  ///     one day is clamped to one day.
  ///   - fileID: The source file identifier reported when terminal verification fails.
  ///   - filePath: The source file path reported when terminal verification fails.
  ///   - line: The source line reported when terminal verification fails.
  ///   - column: The source column reported when terminal verification fails.
  public func finish(
    timeout: Duration? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async {
    await finish(
      timeout: timeout,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  public func finish(
    timeout: Duration? = nil,
    file: StaticString,
    line: UInt = #line
  ) async {
    await finish(
      timeout: timeout, location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  package func finish(
    timeout: Duration? = nil,
    location: TestStoreSourceLocation
  ) async {
    let resolvedTimeout = effectiveTimeout(timeout)
    let result = await finishResult(
      timeout: resolvedTimeout,
      location: location
    )

    switch result {
    case .success, .cancelled:
      return

    case .unhandledWork(let snapshot):
      issueReporter(
        "TestStore finished with unverified work.\n\n" + snapshot.description
          + "\n\nEvery effect action and reducer output must be verified with `receive` and `receiveOutput` before the test finishes.",
        location
      )

    case .timedOut(let snapshot):
      issueReporter(
        """
        Timed out waiting for TestStore to become idle after \(resolvedTimeout).

        Active effects at timeout:
        - run: \(snapshot.runCount)
        - scheduled: \(snapshot.scheduledCount)
        - composite: \(snapshot.compositeCount)
        - debounce: \(snapshot.debounceCount)
        - throttle: \(snapshot.throttleCount)

        Complete or cancel long-running effects before finishing. A continuously emitted action chain can also prevent the harness from becoming idle. When using `ManualTestClock`, advance it far enough for delayed effects to fire before calling `finish()`.
        """,
        location
      )
    }
  }

  package func finishResult(
    timeout: Duration? = nil,
    location: TestStoreSourceLocation = .init()
  ) async -> TestStoreFinishResult {
    _ = beginTerminalVerification(location: location)
    let resolvedTimeout = effectiveTimeout(timeout)
    let deadline = wallClock.now.advanced(by: resolvedTimeout)
    var didDrainWork = false

    while true {
      if Task.isCancelled {
        cancelRemainingEffectsForFinish()
        markTerminalVerificationHandled(terminalVerificationRevision)
        return .cancelled
      }
      // A composite task the test store follows can still buffer a value
      // ahead of the ones buffered now: an exhaustive store reports what it
      // buffers, a non-exhaustive one drains in order. Waiting for it counts
      // against the timeout and ends when this task is cancelled. An
      // undeliverable value at a head would hide the value taken behind it,
      // so a non-exhaustive store drops it first, as taking it would.
      if !exhaustivity.isOn { dropUndeliverableHeads() }
      let next =
        exhaustivity.isOn
        ? nil
        : (queue.firstBuffered?.delivery.storeOrder
          ?? outputQueue.firstBuffered?.delivery.storeOrder)
      var settlement = TestStoreSettlement.progressed
      if followedTasks.canDeliver(before: next) {
        settlement = await followedTasks.waitForProgress(until: deadline)
        if settlement == .progressed { continue }
      }
      if settlement == .cancelled {
        cancelRemainingEffectsForFinish()
        markTerminalVerificationHandled(terminalVerificationRevision)
        return .cancelled
      }
      if settlement == .timedOut {
        // Snapshot both queues before cancellation invalidates either side.
        let pending = exhaustivity.isOn ? unverifiedSnapshot() : .init()
        let snapshot = finishActivity.snapshot
        cancelRemainingEffectsForFinish()
        markTerminalVerificationHandled(terminalVerificationRevision)
        return pending.isEmpty ? .timedOut(snapshot) : .unhandledWork(pending)
      }

      if exhaustivity.isOn {
        // Snapshot both queues before cancellation invalidates either side.
        let pending = unverifiedSnapshot()
        if !pending.isEmpty {
          cancelRemainingEffectsForFinish()
          markTerminalVerificationHandled(terminalVerificationRevision)
          return .unhandledWork(pending)
        }
      } else if let action = popBufferedQueuedAction() {
        // Always allow one already-buffered action to be reduced, even for a
        // zero timeout. Subsequent actions remain bounded by the total
        // deadline so a self-reenqueuing reducer cannot trap finish forever.
        if didDrainWork, wallClock.now >= deadline {
          let snapshot = finishActivity.snapshot
          cancelRemainingEffectsForFinish()
          markTerminalVerificationHandled(terminalVerificationRevision)
          action.finish()
          return .timedOut(snapshot)
        }
        reportSkippedAction(
          action.action,
          context: "finishing",
          location: location
        )
        await applyUnassertedAction(action, location: location)
        didDrainWork = true
        continue
      } else if let output = takeBufferedOutput() {
        // Match action draining: allow one already-buffered value even for a
        // zero timeout, then enforce the same total deadline for the rest.
        if didDrainWork, wallClock.now >= deadline {
          let snapshot = finishActivity.snapshot
          cancelRemainingEffectsForFinish()
          markTerminalVerificationHandled(terminalVerificationRevision)
          return .timedOut(snapshot)
        }
        if exhaustivity.showsSkippedAssertions {
          warningReporter(
            "TestStore skipped reducer output while finishing:\n\(output)",
            location
          )
        }
        didDrainWork = true
        continue
      }

      let snapshot = finishActivity.snapshot
      if snapshot.activeCount == 0 {
        markTerminalVerificationHandled(terminalVerificationRevision)
        return .success
      }

      if wallClock.now >= deadline {
        cancelRemainingEffectsForFinish()
        markTerminalVerificationHandled(terminalVerificationRevision)
        return .timedOut(snapshot)
      }

      _ = await finishActivity.waitForChange(
        after: snapshot.revision,
        until: deadline
      )
    }
  }

  /// Drops the undeliverable values at the head of both buffers.
  private func dropUndeliverableHeads() {
    while let head = queue.firstBuffered, !head.isDeliverable {
      queue.popBuffered()?.finish()
    }
    while let head = outputQueue.firstBuffered, !head.isDeliverable {
      _ = outputQueue.popBuffered()
    }
  }

  private func cancelRemainingEffectsForFinish() {
    let sequence = markCancelledAll()
    cancelAllEffectsSynchronously(upTo: sequence)
    // Every pending value goes: the buffered ones, and one a waiting
    // `receive` was handed but has not resumed to reduce.
    queue.withdraw { _, _ in true }
    outputQueue.withdraw { _, _ in true }
  }

  package func noteTestInteraction(
    location: TestStoreSourceLocation
  ) {
    terminalVerificationRevision &+= 1
    terminalVerificationSource = location
  }

  /// Where a failure that no call site of its own led to is reported, such
  /// as a scenario or exploration step built without call-site parameters:
  /// the latest assertion the test made on this store, or, before the first
  /// one, the running test, or the test that created this store where the
  /// running one cannot be observed, as
  /// `TestStoreSourceLocation.unattributed(ownedBy:)` resolves it.
  package var latestInteractionLocation: TestStoreSourceLocation {
    terminalVerificationSource ?? .unattributed(ownedBy: ownerTestLocation)
  }

  package func noteUnverifiedWorkAfterTerminalVerification() {
    guard
      lastHandledTerminalVerificationRevision == terminalVerificationRevision
    else { return }
    terminalVerificationRevision &+= 1
  }

  @discardableResult
  package func beginFinishActivity(
    _ kind: TestStoreFinishActivity.Kind,
    token: UUID = UUID(),
    context: EffectExecutionContext?
  ) -> UUID {
    if shouldProceed(context: context) {
      noteUnverifiedWorkAfterTerminalVerification()
    }
    return finishActivity.begin(kind, token: token)
  }

  private func beginTerminalVerification(
    location: TestStoreSourceLocation
  ) -> UInt64 {
    terminalVerificationSource = location
    return terminalVerificationRevision
  }

  private func markTerminalVerificationHandled(_ revision: UInt64) {
    guard
      lastHandledTerminalVerificationRevision.map({ $0 >= revision }) != true
    else { return }
    lastHandledTerminalVerificationRevision = revision
  }

  package func makeTerminalVerificationDiagnostic()
    -> TestStoreTerminalVerificationDiagnostic?
  {
    guard
      lastHandledTerminalVerificationRevision != terminalVerificationRevision
    else { return nil }

    var actionCount = 0
    var actionDescriptions: [String] = []
    queue.forEachBuffered { queuedAction in
      guard queuedAction.isDeliverable else { return }
      actionCount += 1
      if actionDescriptions.count < 20 {
        actionDescriptions.append(String(describing: queuedAction.action))
      }
    }

    var outputCount = 0
    var outputDescriptions: [String] = []
    outputQueue.forEachBuffered { queuedOutput in
      guard queuedOutput.isDeliverable else { return }
      outputCount += 1
      if outputDescriptions.count < 20 {
        outputDescriptions.append(String(describing: queuedOutput.action))
      }
    }

    let activity = finishActivity.snapshot
    guard actionCount > 0 || outputCount > 0 || activity.activeCount > 0 else { return nil }

    let severity: TestStoreTerminalVerificationDiagnostic.Severity
    let header: String
    let actionLabel: String
    let activityLabel: String
    let guidance: String
    switch exhaustivity {
    case .on:
      severity = .failure
      header = "TestStore was deinitialized with unverified work."
      actionLabel = "Unhandled effect actions"
      activityLabel = "Active framework-owned effects"
      guidance =
        "Call `await store.finish()` before the store leaves scope. In exhaustive mode, receive every effect-emitted action first. Advance `ManualTestClock` or cancel intentionally long-running effects before finishing."

    case .off(let showSkippedAssertions):
      guard showSkippedAssertions else { return nil }
      severity = .warning
      header = "TestStore skipped terminal verification while deinitializing."
      actionLabel = "Skipped effect actions"
      activityLabel = "Active framework-owned effects cancelled during deinitialization"
      guidance =
        "The remaining actions were not reduced. Call `await store.finish()` to drain non-exhaustive actions and effects before the store leaves scope."
    }

    var sections: [String] = [header]
    if actionCount > 0 {
      var actionLines = actionDescriptions.map { "- \($0)" }
      let omittedCount = actionCount - actionDescriptions.count
      if omittedCount > 0 {
        actionLines.append("- ... \(omittedCount) more action(s)")
      }
      sections.append(
        "\(actionLabel) (\(actionCount)):\n\(actionLines.joined(separator: "\n"))"
      )
    }
    if outputCount > 0 {
      var outputLines = outputDescriptions.map { "- \($0)" }
      let omittedCount = outputCount - outputDescriptions.count
      if omittedCount > 0 {
        outputLines.append("- ... \(omittedCount) more output(s)")
      }
      sections.append(
        "Unhandled reducer outputs (\(outputCount)):\n\(outputLines.joined(separator: "\n"))"
      )
    }
    if activity.activeCount > 0 {
      sections.append(
        """
        \(activityLabel):
        - run: \(activity.runCount)
        - scheduled: \(activity.scheduledCount)
        - composite: \(activity.compositeCount)
        - debounce: \(activity.debounceCount)
        - throttle: \(activity.throttleCount)
        """
      )
    }
    sections.append(guidance)

    let source = latestInteractionLocation
    return TestStoreTerminalVerificationDiagnostic(
      severity: severity,
      message: sections.joined(separator: "\n\n"),
      location: source
    )
  }
}
