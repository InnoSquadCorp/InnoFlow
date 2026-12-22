# Instrumentation Cookbook

`StoreInstrumentation` observes effect runtime events without changing reducer
or effect semantics. Keep adapters thin: convert InnoFlow events into the
logging, tracing, or metrics backend owned by the app.

## Effect Run Failures

`StoreInstrumentation.didFailRun` surfaces non-cancellation errors thrown from
an active `EffectTask.run(sequence:)` (and the `transform` overload) that
previously terminated the effect silently. Cancellation still propagates
without firing the hook so cooperative shutdown paths stay clean. Store
arbitrates failure eligibility against its MainActor cancellation boundary:
when cancellation is accepted first, a later domain error from uncooperative
work is discarded instead of firing `didFailRun`.

```swift
let instrumentation: StoreInstrumentation<Feature.Action> = .init(
  didFailRun: { event in
    metrics.increment("feature.effect.failed")
    logger.error("effect failed: \(event.errorTypeName)")
  }
)
```

`RunFailedEvent` carries the error as `errorDescription` and `errorTypeName`
(both `String`) instead of `any Error`, so adapters cannot accidentally cross
the Swift 6 `Sendable` boundary by capturing the original error reference.
The cancellation check and `didFailRun` invocation share one non-suspending
MainActor turn; keep instrumentation callbacks short and non-blocking.
This custom adapter deliberately omits `errorDescription` and dynamic
`cancellationID` values: either may contain private data or create unbounded
metrics cardinality. Audit and redact them before an app opts into recording.

## Built-in Metrics Counter

`StoreInstrumentationMetricsCollector` aggregates lifecycle events into a
counter snapshot so projects do not have to hand-roll a `OSAllocatedUnfairLock`
+ `.sink` pair just to count `runStarted` / `runFailed` / `actionEmitted`. The
collector itself is `Sendable` and exposes:

- `instrumentation()` — pluggable adapter that increments the counters
- `snapshot()` — copies the current counters into an immutable
  `StoreInstrumentationMetricsSnapshot`
- `reset()` — zeroes the counters (for per-window collection or test isolation)

```swift
let metrics = StoreInstrumentationMetricsCollector<Feature.Action>()
let store = Store(
  reducer: Feature(),
  initialState: .init(),
  instrumentation: .combined(
    metrics.instrumentation(),
    .osLog(logger: Logger(subsystem: "app", category: "innoflow"))
  )
)

// At any later point — typically a timer or a metrics-backend flush:
let snap = metrics.snapshot()
metricsBackend.gauge("innoflow.run.failed", value: snap.runFailed)
metricsBackend.gauge("innoflow.action.dropped", value: snap.actionDropped)
metricsBackend.gauge(
  "innoflow.action_queue.pending_high_water",
  value: snap.actionQueuePendingHighWaterMark
)
metricsBackend.gauge(
  "innoflow.action_queue.retained_bytes",
  value: snap.actionQueueLastRetainedByteEstimate
)
```

Reducer output delivery is counted without recording output payloads.
`outputDelivered` counts every output event, including outputs suppressed by
accepted cancellation. `outputWithoutSubscribers` counts the events that had
no live `outputs()` subscriber: besides outputs that reached no one, that
includes outputs delivered only to a `send(_:capturingOutputs:)` capture and
outputs suppressed by cancellation (also counted by
`outputSuppressedByCancellation`). It catches subscribe-after-send mistakes in
a store whose coordinator subscribes to `outputs()` and never captures; where
dispatch captures are in use, count instead the `outputDelivered` events whose
`subscriberCount` is zero, whose `dispatchCaptureDisposition` is `nil` and
whose `wasSuppressedByCancellation` is `false` in a custom sink. Use
`outputSubscriberDrops` and `outputDispatchCaptureDrops` to enforce bounded
buffer budgets, and `outputSuppressedByCancellation` to distinguish accepted
cancellation from a missing coordinator handler. The underlying
`outputDelivered` event also exposes enqueue/termination counts and sequence
metadata for custom sinks.

The collector is intentionally optional. If you already ship a vendor SDK
(Datadog, Prometheus, swift-metrics) prefer the `.sink { event in ... }`
adapter and emit counters directly into that backend.

## Action Queue Pressure

Every lossless queue drain emits one `ActionQueueEvent`. The pending high-water
mark is the maximum number of actions waiting for reducer work at once. The
storage high-water mark also counts consumed elements that had not yet been
compacted from contiguous storage, so it is useful when investigating memory
bursts. `didReleaseExcessCapacity` reports when a drain exceeded the 64 KiB
post-drain retention budget and returned that allocation to the allocator.

The budget limits only reusable storage retained between drains. In-flight
actions are never dropped or capped because the runtime cannot infer which
domain events are safe to collapse. If pending high-water grows unexpectedly,
apply `EffectTask.throttle`, `EffectTask.debounce`, batching, or aggregation at
the domain boundary that owns those semantics.

## Phase Map Violations

`PhaseMapDiagnostics` is the matching observability surface for `PhaseMap`-
managed features. The default value `.disabled` keeps phase-map violations
silent in release builds, which is fine for prototypes but is rarely the right
choice in production. Pick one of the supplied adapters or compose them:

```swift
let diagnostics: PhaseMapDiagnostics<Feature.Action, Feature.State.Phase> = .combined(
  .osLog(logger: Logger(subsystem: "app", category: "phaseMap")),
  .signpost(signposter: OSSignposter(subsystem: "app", category: "phaseMap")),
  .sink { _ in
    metrics.increment("feature.phaseMap.violation")
  }
)

@InnoFlow(phaseManaged: true)
struct Feature {
  // ...
  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase, diagnostics: diagnostics) {
    // ...
  }
}
```

The map is a stored `static let` (*After 6.1.0*). 6.1.0's `PhaseMap` is not `Sendable`, so
with 6.1.0 declare it as a computed `static var phaseMap` in Swift 6 language mode.

Action payloads are redacted by default in `.osLog` and `.signpost` because
violation traces routinely escape the device. Pass `includeActionPayload:
true` only in local debugging sessions.

## Phase Transition Validation Violations

`validatePhaseTransitions(...)` has the same adapter surface for projects still
using explicit `PhaseTransitionGraph` guards instead of `PhaseMap`:

```swift
let diagnostics: PhaseValidationDiagnostics<Feature.Action, Feature.State.Phase> = .combined(
  .osLog(logger: Logger(subsystem: "app", category: "phaseValidation")),
  .signpost(signposter: OSSignposter(subsystem: "app", category: "phaseValidation")),
  .sink { _ in
    metrics.increment("feature.phaseValidation.violation")
  }
)

let reducer = Feature()
  .validatePhaseTransitions(
    tracking: \.phase,
    through: Feature.graph,
    diagnostics: diagnostics
  )
```

As with `PhaseMapDiagnostics`, action payloads are redacted by default and
`includeActionPayload: true` should stay limited to local debugging sessions.
The custom metrics sinks also omit violation descriptions: these may contain
action payloads or domain phase labels and create unbounded tag cardinality.
Phase labels are also redacted by default in the standard logging adapters; pass
`includePhaseInfo: true` only when those enum values are safe to show in Console
or Instruments traces.

## Capture Events In Tests

```swift
actor EventBuffer<Action: Sendable> {
  enum Timeout: Error {
    case timedOut
  }

  private(set) var events: [StoreInstrumentationEvent<Action>] = []
  private var nextWaiterID = 0
  private var waiters:
    [Int: (count: Int, continuation: CheckedContinuation<[StoreInstrumentationEvent<Action>], Error>)] = [:]

  func append(_ event: StoreInstrumentationEvent<Action>) {
    events.append(event)
    resumeReadyWaiters()
  }

  func waitForEvents(
    count: Int,
    timeout: Duration = .seconds(1)
  ) async throws -> [StoreInstrumentationEvent<Action>] {
    if events.count >= count {
      return events
    }

    let waiterID = nextWaiterID
    nextWaiterID += 1

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        waiters[waiterID] = (count, continuation)
        Task {
          do {
            try await Task.sleep(for: timeout)
          } catch {
            return
          }
          failWaiter(waiterID, with: Timeout.timedOut)
        }
      }
    } onCancel: {
      Task {
        await failWaiter(waiterID, with: CancellationError())
      }
    }
  }

  private func resumeReadyWaiters() {
    let readyWaiterIDs = waiters
      .filter { events.count >= $0.value.count }
      .map(\.key)

    for waiterID in readyWaiterIDs {
      waiters.removeValue(forKey: waiterID)?.continuation.resume(returning: events)
    }
  }

  private func failWaiter(_ waiterID: Int, with error: Error) {
    waiters.removeValue(forKey: waiterID)?.continuation.resume(throwing: error)
  }
}

let buffer = EventBuffer<Feature.Action>()

let store = Store(
  reducer: Feature(),
  instrumentation: .sink { event in
    Task { await buffer.append(event) }
  }
)

store.send(.load)
let events = try await buffer.waitForEvents(count: 2)
#expect(events.count == 2)
```

Use `.sink` when tests or diagnostics need the raw event stream, and wait on
the buffer instead of sleeping so assertions only run after the async sink has
observed the expected events.

## Write OSLog Entries

```swift
import OSLog

let logger = Logger(subsystem: "com.example.app", category: "Feature")

let store = Store(
  reducer: Feature(),
  instrumentation: .osLog(logger: logger)
)
```

Use `.osLog` for lightweight local diagnostics and Console inspection.

## Add Instruments Signposts

```swift
import OSLog
import os

let signposter = OSSignposter(
  logger: Logger(subsystem: "com.example.app", category: "FeatureTiming")
)

let store = Store(
  reducer: Feature(),
  instrumentation: .signpost(
    signposter: signposter,
    name: "Feature.effect",
    includeActions: false
  )
)
```

Keep `includeActions` false unless action payloads are safe to show in traces.
Keep `includeErrorPayload` false unless effect error descriptions are safe to
show in traces. Keep `includeCancellationIDs` false unless dynamic effect IDs
cannot contain user or tenant data. A signpost marks public only what you opt
into (action payloads, cancellation IDs, and phase information where an adapter
offers `includePhaseInfo`), so it appears in captured traces instead of
`<private>` (*After 6.1.0*; 6.1.0 shows them as `<private>`); counters stay public. Tokens, error types and sequence numbers stay
private, and so does an error description, also with `includeErrorPayload`, as
in the `osLog` adapter. `PhaseMapDiagnostics.signpost(...)` keeps its phase
values private, because a phase can carry associated values. The signpost
adapter opens intervals for effect runs and emits inline events for action
emissions, run failures, drops, and cancellations.

## Correlate One Dispatch Without Recording Payloads

```swift
let diagnostics = StoreDiagnostics(capacity: 256)
let store = Store(
  reducer: Feature(),
  diagnostics: diagnostics
)

let task = store.send(.load)
await task.finish()

let snapshot = diagnostics.snapshot(activeLimit: 32)
```

Every root send receives a `DispatchID`, which is propagated through its
descendant actions, scheduled-run admission, output, cancellation, and
termination records. A dispatch ID is not an effect ID or domain identifier.
Records contain lifecycle metadata only; action, state, output, error, and
effect-ID payloads are not stored. The history is bounded by `capacity`, and
`droppedRecordCount` makes truncation visible. Omit `diagnostics` entirely when
history is not needed.

## Fan Out To Multiple Adapters

```swift
let instrumentation: StoreInstrumentation<Feature.Action> = .combined(
  .osLog(logger: logger),
  .signpost(signposter: signposter, name: "Feature.effect"),
  .sink { event in
    metrics.record(event)
  }
)
```

Use `.combined` when the app wants both human-readable logs and backend-owned
metrics or traces.

## Adapter Boundaries

- InnoFlow owns the runtime event vocabulary.
- The app owns backend naming, tags, sampling, and privacy policy.
- Optional ecosystem packages can wrap `.sink` later without changing core.
