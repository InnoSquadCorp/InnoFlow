// MARK: - StoreInstrumentation+Metrics.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

/// A snapshot of effect-runtime metrics observed by
/// ``StoreInstrumentationMetricsCollector``.
///
/// Snapshots are value types so they can be copied across actor boundaries
/// without locking. Use the snapshot for assertions or for forwarding to a
/// metrics backend.
public struct StoreInstrumentationMetricsSnapshot: Sendable, Equatable {
  public var runStarted: Int = 0
  public var runFinished: Int = 0
  public var runFailed: Int = 0
  public var actionEmitted: Int = 0
  public var actionDropped: Int = 0
  /// Every output event, including outputs suppressed by accepted cancellation.
  public var outputDelivered: Int = 0
  /// Output events with no live `outputs()` subscriber. Besides outputs that
  /// reached no one, this counts outputs delivered only to a
  /// `send(_:capturingOutputs:)` capture and outputs suppressed by
  /// cancellation, which ``outputSuppressedByCancellation`` also counts.
  public var outputWithoutSubscribers: Int = 0
  public var outputSubscriberDrops: Int = 0
  public var outputDispatchCaptureDrops: Int = 0
  public var outputSuppressedByCancellation: Int = 0
  public var actionQueueDrains: Int = 0
  public var actionQueueActionsProcessed: Int = 0
  public var actionQueuePendingHighWaterMark: Int = 0
  public var actionQueueStorageHighWaterMark: Int = 0
  public var actionQueueCapacityReleases: Int = 0
  public var actionQueueLastRetainedByteEstimate: Int = 0
  public var effectsCancelled: Int = 0

  public init() {}

  public init(
    runStarted: Int = 0,
    runFinished: Int = 0,
    runFailed: Int = 0,
    actionEmitted: Int = 0,
    actionDropped: Int = 0,
    outputDelivered: Int = 0,
    outputWithoutSubscribers: Int = 0,
    outputSubscriberDrops: Int = 0,
    outputDispatchCaptureDrops: Int = 0,
    outputSuppressedByCancellation: Int = 0,
    actionQueueDrains: Int = 0,
    actionQueueActionsProcessed: Int = 0,
    actionQueuePendingHighWaterMark: Int = 0,
    actionQueueStorageHighWaterMark: Int = 0,
    actionQueueCapacityReleases: Int = 0,
    actionQueueLastRetainedByteEstimate: Int = 0,
    effectsCancelled: Int = 0
  ) {
    self.runStarted = runStarted
    self.runFinished = runFinished
    self.runFailed = runFailed
    self.actionEmitted = actionEmitted
    self.actionDropped = actionDropped
    self.outputDelivered = outputDelivered
    self.outputWithoutSubscribers = outputWithoutSubscribers
    self.outputSubscriberDrops = outputSubscriberDrops
    self.outputDispatchCaptureDrops = outputDispatchCaptureDrops
    self.outputSuppressedByCancellation = outputSuppressedByCancellation
    self.actionQueueDrains = actionQueueDrains
    self.actionQueueActionsProcessed = actionQueueActionsProcessed
    self.actionQueuePendingHighWaterMark = actionQueuePendingHighWaterMark
    self.actionQueueStorageHighWaterMark = actionQueueStorageHighWaterMark
    self.actionQueueCapacityReleases = actionQueueCapacityReleases
    self.actionQueueLastRetainedByteEstimate = actionQueueLastRetainedByteEstimate
    self.effectsCancelled = effectsCancelled
  }
}

/// Reference-semantics counter that aggregates `StoreInstrumentation` events
/// into a `StoreInstrumentationMetricsSnapshot`.
///
/// Designed to be paired with one or more stores via `instrumentation()` —
/// the collector exposes a `Sendable` instrumentation value that increments
/// internal counters under an `Mutex`. Call `snapshot()` from
/// any thread (or `.combined(...)` it with other adapters) to read the
/// running totals as an immutable value.
///
/// Pairing pattern:
///
/// ```swift
/// let metrics = StoreInstrumentationMetricsCollector<Feature.Action>()
/// let store = Store(
///   reducer: Feature(),
///   initialState: .init(),
///   instrumentation: .combined(
///     metrics.instrumentation(),
///     .osLog(logger: logger)
///   )
/// )
///
/// // ... later ...
/// let snap = metrics.snapshot()
/// metricsBackend.gauge("innoflow.run.failed", value: snap.runFailed)
/// ```
public final class StoreInstrumentationMetricsCollector<Action: Sendable>: Sendable {
  private let storage = Mutex<StoreInstrumentationMetricsSnapshot>(.init())

  public init() {}

  /// Returns a copy of the current counters.
  public func snapshot() -> StoreInstrumentationMetricsSnapshot {
    storage.withLock { $0 }
  }

  /// Resets every counter to zero. Useful for testing or per-window metric
  /// collection.
  public func reset() {
    storage.withLock { $0 = .init() }
  }

  /// A `StoreInstrumentation` value that increments the collector's counters
  /// for every observed event.
  public func instrumentation() -> StoreInstrumentation<Action> {
    // The mutex is stored inline and cannot be copied out, so the sink keeps
    // the collector alive instead of a separately allocated lock.
    return .sink { [self] event in
      storage.withLock { snapshot in
        switch event {
        case .runStarted:
          snapshot.runStarted += 1
        case .runFinished:
          snapshot.runFinished += 1
        case .runFailed:
          snapshot.runFailed += 1
        case .actionEmitted:
          snapshot.actionEmitted += 1
        case .actionDropped:
          snapshot.actionDropped += 1
        case .outputDelivered(let event):
          snapshot.outputDelivered += 1
          snapshot.outputWithoutSubscribers += event.subscriberCount == 0 ? 1 : 0
          snapshot.outputSubscriberDrops += event.droppedCount
          snapshot.outputDispatchCaptureDrops +=
            event.dispatchCaptureDisposition == .dropped ? 1 : 0
          snapshot.outputSuppressedByCancellation += event.wasSuppressedByCancellation ? 1 : 0
        case .actionQueueDrained(let event):
          snapshot.actionQueueDrains += 1
          snapshot.actionQueueActionsProcessed += event.processedActionCount
          snapshot.actionQueuePendingHighWaterMark = max(
            snapshot.actionQueuePendingHighWaterMark,
            event.pendingActionHighWaterMark
          )
          snapshot.actionQueueStorageHighWaterMark = max(
            snapshot.actionQueueStorageHighWaterMark,
            event.storageHighWaterMark
          )
          snapshot.actionQueueCapacityReleases += event.didReleaseExcessCapacity ? 1 : 0
          snapshot.actionQueueLastRetainedByteEstimate = event.retainedByteEstimate
        case .effectsCancelled:
          snapshot.effectsCancelled += 1
        }
      }
    }
  }
}
