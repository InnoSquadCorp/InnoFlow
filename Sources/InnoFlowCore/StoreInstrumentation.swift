// MARK: - StoreInstrumentation.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

#if canImport(OSLog)
  import OSLog
  public import os
#endif

#if canImport(OSLog)
  /// Thread-safe slot registry used to pair `runStarted` and `runFinished`
  /// callbacks for the signpost adapter. Signpost interval state values must
  /// be carried verbatim from begin to end, so the registry stores them inside
  /// an `Mutex` slot keyed by the run's UUID token. The
  /// callbacks are synchronous fire-and-forget from the store runtime's
  /// perspective, so the lock is uncontended in the common case.
  final class OSSignpostIntervalStateRegistry: Sendable {
    private let lock = Mutex<[UUID: OSSignpostIntervalState]>([:])

    func store(_ state: OSSignpostIntervalState, for token: UUID) {
      lock.withLock { storage in
        storage[token] = state
      }
    }

    func take(token: UUID) -> OSSignpostIntervalState? {
      lock.withLock { storage in
        storage.removeValue(forKey: token)
      }
    }
  }
#endif

/// Why a produced action was dropped before re-entering the store queue.
public enum ActionDropReason: Sendable, Equatable {
  case storeReleased
  case cancellationBoundary
  case inactiveToken
  case throttledOrDebouncedCancellation
  /// A composition received a child action while the child's state was
  /// unavailable, so that dashboards can observe parent-child
  /// desynchronization. `IfLet`/`IfCaseLet` with the default `.assertOnly`
  /// policy report it in release builds, where `.assertOnly` does not assert;
  /// `.ignore` drops the action without this report and `.crash` traps.
  /// `ForEachReducer` and `ForEachIdentifiedReducer` report it in every build,
  /// without an assertion, for a row action whose element is gone.
  /// `optionalChild` never reports it: it passes the action only to its
  /// parent while the child is absent. The store reports the drop while it
  /// handles the action that was dropped, before it runs any work of the
  /// effect that action returned, with the cancellation ID of the innermost
  /// `cancellable`, `debounce` or `throttle` that effect declares around the
  /// report, or of the optional-child lifetime that owns it.
  ///
  /// A send through a collection row whose element was removed
  /// (`ScopedStore.send(_:)`) reports it in every build, with the parent
  /// action the row would have sent: SwiftUI runs a removed row's
  /// `onDisappear` and a control's binding setter after the removal, so the
  /// action is dropped without a diagnostic.
  case missingChildState
}

/// A unified stream of store instrumentation events.
public enum StoreInstrumentationEvent<Action: Sendable>: Sendable {
  case runStarted(StoreInstrumentation<Action>.RunEvent)
  case runFinished(StoreInstrumentation<Action>.RunEvent)
  case runFailed(StoreInstrumentation<Action>.RunFailedEvent)
  case actionEmitted(StoreInstrumentation<Action>.ActionEvent)
  case actionDropped(StoreInstrumentation<Action>.ActionDropEvent)
  case outputDelivered(StoreInstrumentation<Action>.OutputDeliveryEvent)
  case actionQueueDrained(StoreInstrumentation<Action>.ActionQueueEvent)
  case effectsCancelled(StoreInstrumentation<Action>.CancellationEvent)
}

/// Optional runtime hooks for observing effect execution without changing semantics.
public struct StoreInstrumentation<Action: Sendable>: Sendable {
  package private(set) var isEnabled = true
  public struct RunEvent: Sendable {
    public let token: UUID
    public let cancellationID: AnyEffectID?
    public let sequence: UInt64?
    public let dispatchID: DispatchID?

    public init(
      token: UUID,
      cancellationID: AnyEffectID?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.token = token
      self.cancellationID = cancellationID
      self.sequence = sequence
      self.dispatchID = dispatchID
    }

    public init<ID: Hashable & Sendable>(
      token: UUID,
      cancellationID: EffectID<ID>?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.init(
        token: token,
        cancellationID: cancellationID.map(AnyEffectID.init),
        sequence: sequence,
        dispatchID: dispatchID
      )
    }
  }

  public struct ActionEvent: Sendable {
    public let action: Action
    public let cancellationID: AnyEffectID?
    public let sequence: UInt64?
    public let dispatchID: DispatchID?

    public init(
      action: Action,
      cancellationID: AnyEffectID?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.action = action
      self.cancellationID = cancellationID
      self.sequence = sequence
      self.dispatchID = dispatchID
    }

    public init<ID: Hashable & Sendable>(
      action: Action,
      cancellationID: EffectID<ID>?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.init(
        action: action,
        cancellationID: cancellationID.map(AnyEffectID.init),
        sequence: sequence,
        dispatchID: dispatchID
      )
    }
  }

  public struct ActionDropEvent: Sendable {
    public let action: Action?
    public let reason: ActionDropReason
    public let cancellationID: AnyEffectID?
    public let sequence: UInt64?
    public let dispatchID: DispatchID?

    public init(
      action: Action?,
      reason: ActionDropReason,
      cancellationID: AnyEffectID?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.action = action
      self.reason = reason
      self.cancellationID = cancellationID
      self.sequence = sequence
      self.dispatchID = dispatchID
    }

    public init<ID: Hashable & Sendable>(
      action: Action?,
      reason: ActionDropReason,
      cancellationID: EffectID<ID>?,
      sequence: UInt64?,
      dispatchID: DispatchID? = nil
    ) {
      self.init(
        action: action,
        reason: reason,
        cancellationID: cancellationID.map(AnyEffectID.init),
        sequence: sequence,
        dispatchID: dispatchID
      )
    }
  }

  /// An error escaped from active `EffectTask.run(...)` work. Store arbitrates
  /// failure against its MainActor cancellation boundary before invoking
  /// `didFailRun`; cancellation accepted first suppresses a later error from
  /// uncooperative work. Values are carried as descriptions rather than the raw
  /// error because `any Error` is not unconditionally `Sendable` under Swift 6
  /// strict concurrency, and instrumentation is an observation hook (e.g., logs,
  /// metrics, traces) that does not need to re-throw or inspect the concrete type.
  public struct RunFailedEvent: Sendable {
    public let token: UUID
    public let cancellationID: AnyEffectID?
    public let sequence: UInt64?
    public let dispatchID: DispatchID?
    public let errorDescription: String
    public let errorTypeName: String

    public init(
      token: UUID,
      cancellationID: AnyEffectID?,
      sequence: UInt64?,
      errorDescription: String,
      errorTypeName: String,
      dispatchID: DispatchID? = nil
    ) {
      self.token = token
      self.cancellationID = cancellationID
      self.sequence = sequence
      self.errorDescription = errorDescription
      self.errorTypeName = errorTypeName
      self.dispatchID = dispatchID
    }

    public init<ID: Hashable & Sendable>(
      token: UUID,
      cancellationID: EffectID<ID>?,
      sequence: UInt64?,
      errorDescription: String,
      errorTypeName: String,
      dispatchID: DispatchID? = nil
    ) {
      self.init(
        token: token,
        cancellationID: cancellationID.map(AnyEffectID.init),
        sequence: sequence,
        errorDescription: errorDescription,
        errorTypeName: errorTypeName,
        dispatchID: dispatchID
      )
    }
  }

  public struct CancellationEvent: Sendable {
    public let id: AnyEffectID?
    public let sequence: UInt64
    public let dispatchID: DispatchID?

    public init(id: AnyEffectID?, sequence: UInt64, dispatchID: DispatchID? = nil) {
      self.id = id
      self.sequence = sequence
      self.dispatchID = dispatchID
    }

    public init<ID: Hashable & Sendable>(
      id: EffectID<ID>?,
      sequence: UInt64,
      dispatchID: DispatchID? = nil
    ) {
      self.init(id: id.map(AnyEffectID.init), sequence: sequence, dispatchID: dispatchID)
    }
  }

  /// Result of delivering one reducer output to a dispatch-scoped capture.
  public enum OutputDeliveryDisposition: Sendable, Equatable {
    case enqueued
    case dropped
    case terminated
  }

  /// Payload-free delivery metrics for one reducer output.
  ///
  /// Output values are intentionally omitted so instrumentation stays safe by
  /// default for coordinator commands that may carry identifiers or user data.
  public struct OutputDeliveryEvent: Sendable, Equatable {
    public let sequence: UInt64?
    public let dispatchID: DispatchID?
    public let subscriberCount: Int
    public let enqueuedCount: Int
    public let droppedCount: Int
    public let terminatedCount: Int
    public let dispatchCaptureDisposition: OutputDeliveryDisposition?
    public let wasSuppressedByCancellation: Bool

    public init(
      sequence: UInt64?,
      subscriberCount: Int,
      enqueuedCount: Int,
      droppedCount: Int,
      terminatedCount: Int,
      dispatchCaptureDisposition: OutputDeliveryDisposition?,
      wasSuppressedByCancellation: Bool,
      dispatchID: DispatchID? = nil
    ) {
      self.sequence = sequence
      self.subscriberCount = subscriberCount
      self.enqueuedCount = enqueuedCount
      self.droppedCount = droppedCount
      self.terminatedCount = terminatedCount
      self.dispatchCaptureDisposition = dispatchCaptureDisposition
      self.wasSuppressedByCancellation = wasSuppressedByCancellation
      self.dispatchID = dispatchID
    }
  }

  /// A lossless action-queue drain completed.
  ///
  /// `pendingActionHighWaterMark` measures reducer work waiting at once, while
  /// `storageHighWaterMark` includes already-processed elements that had not
  /// yet been compacted out of the queue's contiguous storage.
  public struct ActionQueueEvent: Sendable, Equatable {
    /// Dequeued entries, including descendants discarded at the cancellation boundary.
    public let processedActionCount: Int
    public let pendingActionHighWaterMark: Int
    public let storageHighWaterMark: Int
    public let retainedCapacity: Int
    public let retainedByteEstimate: Int
    public let retentionBudgetBytes: Int
    public let didReleaseExcessCapacity: Bool

    public init(
      processedActionCount: Int,
      pendingActionHighWaterMark: Int,
      storageHighWaterMark: Int,
      retainedCapacity: Int,
      retainedByteEstimate: Int,
      retentionBudgetBytes: Int,
      didReleaseExcessCapacity: Bool
    ) {
      self.processedActionCount = processedActionCount
      self.pendingActionHighWaterMark = pendingActionHighWaterMark
      self.storageHighWaterMark = storageHighWaterMark
      self.retainedCapacity = retainedCapacity
      self.retainedByteEstimate = retainedByteEstimate
      self.retentionBudgetBytes = retentionBudgetBytes
      self.didReleaseExcessCapacity = didReleaseExcessCapacity
    }
  }

  public var didStartRun: @Sendable (RunEvent) -> Void { didSet { isEnabled = true } }
  public var didFinishRun: @Sendable (RunEvent) -> Void { didSet { isEnabled = true } }
  public var didFailRun: @Sendable (RunFailedEvent) -> Void { didSet { isEnabled = true } }
  public var didEmitAction: @Sendable (ActionEvent) -> Void { didSet { isEnabled = true } }
  public var didDropAction: @Sendable (ActionDropEvent) -> Void { didSet { isEnabled = true } }
  public var didDeliverOutput: @Sendable (OutputDeliveryEvent) -> Void {
    didSet { isEnabled = true }
  }
  public var didDrainActionQueue: @Sendable (ActionQueueEvent) -> Void {
    didSet { isEnabled = true }
  }
  public var didCancelEffects: @Sendable (CancellationEvent) -> Void { didSet { isEnabled = true } }

  public init(
    didStartRun: @escaping @Sendable (RunEvent) -> Void = { _ in },
    didFinishRun: @escaping @Sendable (RunEvent) -> Void = { _ in },
    didFailRun: @escaping @Sendable (RunFailedEvent) -> Void = { _ in },
    didEmitAction: @escaping @Sendable (ActionEvent) -> Void = { _ in },
    didDropAction: @escaping @Sendable (ActionDropEvent) -> Void = { _ in },
    didDeliverOutput: @escaping @Sendable (OutputDeliveryEvent) -> Void = { _ in },
    didDrainActionQueue: @escaping @Sendable (ActionQueueEvent) -> Void = { _ in },
    didCancelEffects: @escaping @Sendable (CancellationEvent) -> Void = { _ in }
  ) {
    self.didStartRun = didStartRun
    self.didFinishRun = didFinishRun
    self.didFailRun = didFailRun
    self.didEmitAction = didEmitAction
    self.didDropAction = didDropAction
    self.didDeliverOutput = didDeliverOutput
    self.didDrainActionQueue = didDrainActionQueue
    self.didCancelEffects = didCancelEffects
  }

  public static var disabled: Self {
    var value = Self()
    value.isEnabled = false
    return value
  }

  public static func sink(
    _ receive: @escaping @Sendable (StoreInstrumentationEvent<Action>) -> Void
  ) -> Self {
    .init(
      didStartRun: { receive(.runStarted($0)) },
      didFinishRun: { receive(.runFinished($0)) },
      didFailRun: { receive(.runFailed($0)) },
      didEmitAction: { receive(.actionEmitted($0)) },
      didDropAction: { receive(.actionDropped($0)) },
      didDeliverOutput: { receive(.outputDelivered($0)) },
      didDrainActionQueue: { receive(.actionQueueDrained($0)) },
      didCancelEffects: { receive(.effectsCancelled($0)) }
    )
  }

  public static func combined(_ instrumentations: Self...) -> Self {
    combined(instrumentations)
  }

  /// Array-backed variant of `combined(_:)`. Use this when the set of
  /// instrumentations is computed dynamically (e.g. assembled from a feature
  /// flag matrix or a host application's optional adapters) where the
  /// variadic form would require call-site splatting.
  public static func combined(_ instrumentations: [Self]) -> Self {
    guard instrumentations.contains(where: \.isEnabled) else { return .disabled }
    return .init(
      didStartRun: { event in
        for instrumentation in instrumentations {
          instrumentation.didStartRun(event)
        }
      },
      didFinishRun: { event in
        for instrumentation in instrumentations {
          instrumentation.didFinishRun(event)
        }
      },
      didFailRun: { event in
        for instrumentation in instrumentations {
          instrumentation.didFailRun(event)
        }
      },
      didEmitAction: { event in
        for instrumentation in instrumentations {
          instrumentation.didEmitAction(event)
        }
      },
      didDropAction: { event in
        for instrumentation in instrumentations {
          instrumentation.didDropAction(event)
        }
      },
      didDeliverOutput: { event in
        for instrumentation in instrumentations {
          instrumentation.didDeliverOutput(event)
        }
      },
      didDrainActionQueue: { event in
        for instrumentation in instrumentations {
          instrumentation.didDrainActionQueue(event)
        }
      },
      didCancelEffects: { event in
        for instrumentation in instrumentations {
          instrumentation.didCancelEffects(event)
        }
      }
    )
  }
}

// The adapters below bridge to Apple's unified logging and signposts. They
// exist only where OSLog does, so the rest of the module builds on other
// platforms.
#if canImport(OSLog)
  extension StoreInstrumentation {
    /// Bridges store instrumentation to `OSSignposter`, surfacing run lifecycle
    /// inside Instruments without changing reducer or effect semantics.
    ///
    /// Each `.runStarted` event opens an interval signpost named after the
    /// supplied `name`, identified by the run's UUID token. The matching
    /// `.runFinished` event closes the same interval. Action emissions and
    /// cancellations are surfaced as `emitEvent` signposts on the same name
    /// so they appear inline with the interval in Instruments' timeline.
    ///
    /// Pair with the existing `.osLog(logger:)` adapter through `.combined(...)`
    /// when you want both Console-readable output and signpost-driven Instruments
    /// traces from the same store.
    ///
    /// Action, error, and cancellation-ID payloads are redacted by default because
    /// `String(describing:)` and error descriptions can expose user data in
    /// Instruments traces. Opt in with `includeActions: true` and
    /// `includeErrorPayload: true` and `includeCancellationIDs: true` only for local
    /// debugging sessions where payload visibility is intentional.
    ///
    /// An action or cancellation-ID payload you opt into is marked public, so it
    /// appears in captured traces instead of `<private>`, and counters and flags
    /// stay public, including the numeric sequence of a cancellation. Tokens,
    /// error types, drop reasons and sequence numbers rendered as text stay
    /// private, and so does an error description, also with
    /// `includeErrorPayload: true`, as in `osLog(logger:...)`.
    public static func signpost(
      signposter: OSSignposter,
      name: StaticString = "InnoFlow.run",
      includeActions: Bool = false,
      includeErrorPayload: Bool = false,
      includeCancellationIDs: Bool = false
    ) -> Self {
      let intervalStates = OSSignpostIntervalStateRegistry()

      return .init(
        didStartRun: { event in
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.cancellationID) : "<redacted>"
          let state = signposter.beginInterval(
            name,
            id: signposter.makeSignpostID(),
            "token=\(event.token.uuidString, privacy: .private) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
          intervalStates.store(state, for: event.token)
        },
        didFinishRun: { event in
          guard let state = intervalStates.take(token: event.token) else { return }
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.cancellationID) : "<redacted>"
          signposter.endInterval(
            name,
            state,
            "token=\(event.token.uuidString, privacy: .private) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
        },
        didFailRun: { event in
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.cancellationID) : "<redacted>"
          // Close the interval so signposter pairing remains balanced even when
          // the run terminates abnormally, then surface the failure as an event.
          if let state = intervalStates.take(token: event.token) {
            signposter.endInterval(
              name,
              state,
              "token=\(event.token.uuidString, privacy: .private) failed cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
            )
          }
          let renderedErrorDescription =
            includeErrorPayload ? event.errorDescription : "<redacted>"
          signposter.emitEvent(
            name,
            id: .exclusive,
            "fail token=\(event.token.uuidString, privacy: .private) errorType=\(event.errorTypeName, privacy: .private) errorDescription=\(renderedErrorDescription, privacy: .private) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
        },
        didEmitAction: { event in
          let actionDescription =
            includeActions ? String(describing: event.action) : "<redacted>"
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.cancellationID) : "<redacted>"
          signposter.emitEvent(
            name,
            id: .exclusive,
            "emit action=\(actionDescription, privacy: .public) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
        },
        didDropAction: { event in
          let renderedAction =
            includeActions ? event.action.map(String.init(describing:)) ?? "<none>" : "<redacted>"
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.cancellationID) : "<redacted>"
          signposter.emitEvent(
            name,
            id: .exclusive,
            "drop action=\(renderedAction, privacy: .public) reason=\(String(describing: event.reason), privacy: .private) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
        },
        didDeliverOutput: { event in
          signposter.emitEvent(
            name,
            id: .exclusive,
            "output subscribers=\(event.subscriberCount, privacy: .public) enqueued=\(event.enqueuedCount, privacy: .public) dropped=\(event.droppedCount, privacy: .public) terminated=\(event.terminatedCount, privacy: .public) dispatchCapture=\(String(describing: event.dispatchCaptureDisposition), privacy: .private) suppressed=\(event.wasSuppressedByCancellation, privacy: .public) sequence=\(String(describing: event.sequence), privacy: .private)"
          )
        },
        didDrainActionQueue: { event in
          signposter.emitEvent(
            name,
            id: .exclusive,
            "queue-drain processed=\(event.processedActionCount, privacy: .public) pendingHighWater=\(event.pendingActionHighWaterMark, privacy: .public) storageHighWater=\(event.storageHighWaterMark, privacy: .public) retainedBytes=\(event.retainedByteEstimate, privacy: .public) releasedExcess=\(event.didReleaseExcessCapacity, privacy: .public)"
          )
        },
        didCancelEffects: { event in
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: event.id) : "<redacted>"
          signposter.emitEvent(
            name,
            id: .exclusive,
            "cancel id=\(renderedCancellationID, privacy: .public) sequence=\(event.sequence, privacy: .public)"
          )
        }
      )
    }

    /// Bridges store instrumentation to `Logger` for Console-readable runtime
    /// events.
    ///
    /// Action and cancellation-ID payloads are redacted by default. Set the
    /// corresponding opt-in only when those descriptions are safe to expose in
    /// public Console output.
    public static func osLog(
      logger: Logger,
      includeActions: Bool = false,
      includeCancellationIDs: Bool = false
    ) -> Self {
      .sink { event in
        switch event {
        case .runStarted(let runEvent):
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: runEvent.cancellationID) : "<redacted>"
          logger.debug(
            "InnoFlow run started token=\(runEvent.token.uuidString, privacy: .public) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: runEvent.sequence), privacy: .public)"
          )

        case .runFinished(let runEvent):
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: runEvent.cancellationID) : "<redacted>"
          logger.debug(
            "InnoFlow run finished token=\(runEvent.token.uuidString, privacy: .public) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: runEvent.sequence), privacy: .public)"
          )

        case .runFailed(let failedEvent):
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: failedEvent.cancellationID) : "<redacted>"
          logger.error(
            "InnoFlow run failed token=\(failedEvent.token.uuidString, privacy: .public) errorType=\(failedEvent.errorTypeName, privacy: .public) errorDescription=\(failedEvent.errorDescription, privacy: .private) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: failedEvent.sequence), privacy: .public)"
          )

        case .actionEmitted(let actionEvent):
          let actionDescription =
            includeActions ? String(describing: actionEvent.action) : "<redacted>"
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: actionEvent.cancellationID) : "<redacted>"
          logger.debug(
            "InnoFlow emitted action=\(actionDescription, privacy: .public) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: actionEvent.sequence), privacy: .public)"
          )

        case .actionDropped(let dropEvent):
          let renderedAction =
            includeActions
            ? dropEvent.action.map(String.init(describing:)) ?? "<none>" : "<redacted>"
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: dropEvent.cancellationID) : "<redacted>"
          logger.debug(
            "InnoFlow dropped action=\(renderedAction, privacy: .public) reason=\(String(describing: dropEvent.reason), privacy: .public) cancellationID=\(renderedCancellationID, privacy: .public) sequence=\(String(describing: dropEvent.sequence), privacy: .public)"
          )

        case .outputDelivered(let outputEvent):
          logger.debug(
            "InnoFlow delivered output subscribers=\(outputEvent.subscriberCount, privacy: .public) enqueued=\(outputEvent.enqueuedCount, privacy: .public) dropped=\(outputEvent.droppedCount, privacy: .public) terminated=\(outputEvent.terminatedCount, privacy: .public) dispatchCapture=\(String(describing: outputEvent.dispatchCaptureDisposition), privacy: .public) suppressed=\(outputEvent.wasSuppressedByCancellation, privacy: .public) sequence=\(String(describing: outputEvent.sequence), privacy: .public)"
          )

        case .actionQueueDrained(let queueEvent):
          logger.debug(
            "InnoFlow action queue drained processed=\(queueEvent.processedActionCount, privacy: .public) pendingHighWater=\(queueEvent.pendingActionHighWaterMark, privacy: .public) storageHighWater=\(queueEvent.storageHighWaterMark, privacy: .public) retainedBytes=\(queueEvent.retainedByteEstimate, privacy: .public) releasedExcess=\(queueEvent.didReleaseExcessCapacity, privacy: .public)"
          )

        case .effectsCancelled(let cancellationEvent):
          let renderedCancellationID =
            includeCancellationIDs ? String(describing: cancellationEvent.id) : "<redacted>"
          logger.debug(
            "InnoFlow cancelled effects id=\(renderedCancellationID, privacy: .public) sequence=\(cancellationEvent.sequence, privacy: .public)"
          )
        }
      }
    }
  }
#endif
