// MARK: - Store.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
public import Observation

/// A store that manages feature state and executes effects.
///
/// `Store` is the SwiftUI-facing adapter. State updates happen on `@MainActor`,
/// while effect lifecycle and cancellation are coordinated by support objects that
/// keep queueing, observer refresh, scoped cache, and runtime bookkeeping isolated.
@Observable
@MainActor
@dynamicMemberLookup
public final class Store<R: Reducer> {
  /// The current state.
  @ObservationIgnored private var storedState: R.State
  @ObservationIgnored private let stateKeyPath: KeyPath<Store<R>, R.State> = \Store<R>.state

  public var state: R.State {
    access(keyPath: stateKeyPath)
    return storedState
  }

  /// The current state without registering an Observation access.
  ///
  /// Creating a key-path selection reads state to seed its snapshot. That read
  /// is an implementation detail: recording it would make a view that selects
  /// a single value depend on every state change until its next evaluation.
  /// The owner keeps that selection alive for its reader instead. A
  /// closure-based selection has no such retention, so it seeds from ``state``:
  /// the recorded parent read is what still notifies a reader that created it
  /// in a body and kept no handle.
  package var untrackedState: R.State {
    storedState
  }

  /// Records the Observation access that reading ``state`` records, without
  /// reading the state.
  ///
  /// A reduction holds exclusive access to the stored state, so this is the
  /// form that is safe while one runs: a reducer can obtain a cached
  /// closure-based selection of its own store, which records this access.
  package func recordStateAccess() {
    access(keyPath: stateKeyPath)
  }

  private let reducer: R
  package let clock: StoreClock
  package let instrumentation: StoreInstrumentation<R.Action>
  package let diagnostics: StoreDiagnostics?
  package let lifetime = StoreLifetimeToken()
  private let actionQueue: StoreActionQueue<R.Action>
  package let effectBridge = StoreEffectBridge<R.Action, R.Output>()
  package let outputHub = StoreOutputHub<R.Output>()
  package let singleScopeCache = SingleScopeCache()
  package let collectionScopeCache = CollectionScopeCache()
  package let selectionCache = SelectionCache()
  private let observerRegistry = ProjectionObserverRegistry<R.State>()
  private let rootInterpreterLine = StoreRootInterpreterLine()

  private var walker: EffectWalker<Store<R>> {
    EffectWalker(driver: self)
  }

  /// Creates a store with an explicit initial state.
  public init(
    reducer: R,
    initialState: R.State,
    clock: StoreClock = .continuous,
    instrumentation: StoreInstrumentation<R.Action> = .disabled,
    diagnostics: StoreDiagnostics? = nil
  ) {
    self.reducer = reducer
    self.storedState = initialState
    self.clock = clock
    self.diagnostics = diagnostics
    if let diagnostics {
      self.instrumentation = .combined(instrumentation, diagnostics.instrumentation())
    } else {
      self.instrumentation = instrumentation
    }
    self.actionQueue = StoreActionQueue(collectingMetrics: self.instrumentation.isEnabled)
  }

  /// Creates a store with default-initialized state.
  public convenience init(
    reducer: R,
    clock: StoreClock = .continuous,
    instrumentation: StoreInstrumentation<R.Action> = .disabled,
    diagnostics: StoreDiagnostics? = nil
  ) where R.State: DefaultInitializable {
    self.init(
      reducer: reducer,
      initialState: R.State(),
      clock: clock,
      instrumentation: instrumentation,
      diagnostics: diagnostics
    )
  }

  /// Direct access to state properties (e.g. `store.count`).
  public subscript<Value>(dynamicMember keyPath: KeyPath<R.State, Value>) -> Value {
    state[keyPath: keyPath]
  }

  /// Direct access to low-level bindable storage values.
  public subscript<Value>(dynamicMember keyPath: KeyPath<R.State, BindableProperty<Value>>) -> Value
  where Value: Equatable & Sendable {
    state[keyPath: keyPath].value
  }

  /// Sends an action and returns a handle to its complete descendant effect tree.
  @discardableResult
  public func send(_ action: R.Action) -> FlowTask {
    let dispatchID = DispatchID()
    diagnostics?.recordSubmitted(dispatchID)
    let tracker = makeDispatchTracker(dispatchID: dispatchID)
    enqueue(action, animation: nil, flowTaskTracker: tracker)
    return FlowTask(tracker: tracker)
  }

  /// Sends an action and captures outputs from only its descendant effect tree.
  ///
  /// Unlike the store-wide live broadcast returned by ``outputs(bufferingPolicy:)``,
  /// this stream is installed before dispatch and therefore buffers synchronous
  /// root output as well as output from descendant effects. Callers choose the
  /// buffering policy explicitly because dropping output is a domain contract.
  @discardableResult
  public func send(
    _ action: R.Action,
    capturingOutputs bufferingPolicy: AsyncStream<R.Output>.Continuation.BufferingPolicy
  ) -> OutputFlowTask<R.Output> {
    let capture = TypedFlowTaskOutputCapture<R.Output>(bufferingPolicy: bufferingPolicy)
    let dispatchID = DispatchID()
    diagnostics?.recordSubmitted(dispatchID)
    let tracker = makeDispatchTracker(dispatchID: dispatchID, outputCapture: capture)
    capture.cancelDispatchOnConsumerTermination(tracker)
    enqueue(action, animation: nil, flowTaskTracker: tracker)
    return OutputFlowTask(
      flowTask: FlowTask(tracker: tracker),
      outputs: capture.stream
    )
  }

  private func makeDispatchTracker(
    dispatchID: DispatchID, outputCapture: (any FlowTaskOutputCapturing)? = nil
  ) -> FlowTaskTracker {
    guard let diagnostics else {
      return FlowTaskTracker(dispatchID: dispatchID, outputCapture: outputCapture)
    }
    return FlowTaskTracker(
      dispatchID: dispatchID, outputCapture: outputCapture,
      onFinish: { diagnostics.recordTerminated($0) },
      onCancel: { diagnostics.recordCancellationRequested($0) }
    )
  }

  /// Returns a non-replaying stream of outputs emitted after subscription.
  ///
  /// Each subscriber receives the same live outputs. The default is unbounded
  /// because outputs represent one-shot coordinator commands that must not be
  /// silently dropped. A host may opt into a bounded policy only when loss is
  /// an explicit part of that output's contract.
  public func outputs(
    bufferingPolicy: AsyncStream<R.Output>.Continuation.BufferingPolicy = .unbounded
  ) -> AsyncStream<R.Output> {
    outputHub.stream(bufferingPolicy: bufferingPolicy)
  }

  /// Cancels effects associated with an identifier.
  ///
  /// Cancellation is complete when this method returns: the cancelled effects
  /// can no longer emit actions, their tasks have been cancelled, and pending
  /// scheduled requests have returned their lane capacity. The method remains
  /// `async` for source compatibility; it does not suspend.
  public func cancelEffects<ID: Hashable & Sendable>(identifiedBy id: EffectID<ID>) async {
    acceptCancellation(.all(AnyEffectID(id)), context: nil)
  }

  /// Cancels every running effect. Like ``cancelEffects(identifiedBy:)``,
  /// cancellation is complete on return and the method does not suspend.
  public func cancelAllEffects() async {
    acceptCancellationOfAllEffects()
  }

  // NOTE: `@_optimize(none)` is intentional. The SIL `EarlyPerfInliner` under
  // Swift 6.3 release optimization crashes in
  // `isCallerAndCalleeLayoutConstraintsCompatible` while scanning this
  // isolated deinit for inlining candidates — the generic `R.Action` context
  // combined with the builder-emitted composition types that `Store` stores
  // appears to trip the layout-compatibility check. Disabling optimization on
  // just this one function sidesteps the crash. `deinit` is not a hot path, so
  // the lost optimization opportunity is negligible. Lifecycle semantics
  // (`@MainActor isolated deinit`) are unchanged. Retest when
  // swiftlang/swift#88173 is fixed:
  // https://github.com/swiftlang/swift/issues/88173
  // Tracked in docs/SWIFT_TOOLCHAIN_TRACKING.md.
  @_optimize(none)
  isolated deinit {
    lifetime.markReleased()
    let shutdownSequence = effectBridge.shutdown()
    instrumentation.didCancelEffects(.init(id: nil, sequence: shutdownSequence))
    // Projection handles can outlive this Store. Notify their observable
    // liveness while the registry is still available on MainActor; weak
    // registrations avoid extending the handles' lifetime.
    observerRegistry.refreshAll()
    observerRegistry.pruneAllObservers()
  }

  private func executeEffect(
    _ reducedEffect: ReducerEffect<R.Action, R.Output>,
    sequence: UInt64,
    flowTaskTracker: FlowTaskTracker?
  ) {
    // A drop report is not work: it is reported here, while the store
    // handles the action, with the cancellation ID an interpreter would have
    // reported it with, and the rest of the effect is classified as if the
    // report were `.none`, so the report never creates an interpreter task.
    let effect = reducedEffect.strippingDiagnosticDrops { action, reason, cancellationID in
      recordDrop(
        action, reason: reason,
        context: .dropReport(
          cancellationID: cancellationID, sequence: sequence, flowTaskTracker: flowTaskTracker))
    }
    let context: EffectExecutionContext
    switch effect.operation {
    case .none:
      return
    case .send, .output:
      context = .unmanaged(sequence: sequence, flowTaskTracker: flowTaskTracker)
    default:
      // The scope and interpreter lease are registered synchronously before
      // the root Task can race with store-level cancellation.
      context = effectBridge.makeEffectContext(
        sequence: sequence,
        potentialCancellationIDs: effect.potentialCancellationIDs,
        flowTaskTracker: flowTaskTracker
      )
      // Cancellation the reducer just requested takes effect in this turn;
      // the interpreter task below finds it already applied.
      if effect.mayRequestCancellation {
        acceptSynchronousCancellations(in: effect, context: context)
      }
    }
    executeEffect(effect, context: context)
  }

  private func executeEffect(
    _ effect: ReducerEffect<R.Action, R.Output>,
    context: EffectExecutionContext
  ) {
    switch effect.operation {
    case .none:
      return
    case .owned(let owner, let nested):
      // Ownership is metadata, not a scheduling boundary. Keep the immediate
      // emission and queue cancellation checks of the wrapped effect.
      executeEffect(nested, context: .withOwner(owner, on: context))
    case .send(let action):
      recordEmission(action, context: context)
      enqueue(action, animation: nil, flowTaskTracker: context.flowTaskTracker, context: context)
    case .output(let output):
      deliverOutput(output, context: context)
    default:
      let flowTaskTracker = context.flowTaskTracker
      // Until the walk starts, cancelling its dispatch drops the effect and
      // context, from whichever thread cancels, and ends the activity: a
      // dispatch cancelled while its walk waits for its turn does not wait
      // for the walks before it.
      let payload = StoreRootWalkPayload(effect: effect, context: context)
      let activity = flowTaskTracker?.beginUnstartedActivity(releasingOnCancel: payload.drop)
      // The line creates the interpreter task here, and starts the walk in
      // that task or, when an earlier walk has not finished by the time it
      // runs, in a MainActor task it creates at the end of the job in which
      // that walk finishes.
      rootInterpreterLine.enqueue(
        .init(
          run: { [weak self, weak flowTaskTracker] in
            // The walk's context, the other reference here, is released
            // before the deferred end below runs; when the sender dropped its
            // handle, a weak reference alone would let the dispatch go
            // without finishing.
            let flowTaskTracker = flowTaskTracker
            // The turn of a walk that cancellation released walks nothing and
            // leaves the walk's activity to that cancellation, which ends it
            // once it has dropped the effect and context. It may still be
            // dropping them on the thread that cancels: ending the activity
            // here could finish the dispatch before they are released.
            if let activity, let flowTaskTracker,
              !flowTaskTracker.claimUnstartedActivity(activity)
            {
              return
            }
            // Otherwise the claim makes the walk running work: cancellation
            // from here on reaches it through its task and scope, and the
            // turn holds the dispatch until it has ended the walk's activity.
            defer {
              if let activity {
                flowTaskTracker?.endActivity(activity)
              }
            }
            // The closure holds the effect and context only through the
            // payload, so that a release drops them.
            guard let work = payload.take() else { return }
            guard let self else { return }
            guard !Task.isCancelled else { return }
            // Keep the root interpreter unawaited so its frame never owns
            // Store across user or delayed work. Every concrete descendant
            // registers its own FlowTask activity before this walk returns.
            work.context.cancellationScope?.beginInterpretation()
            await self.walkEffect(work.effect, context: work.context, awaited: false)
          },
          adopt: { [weak flowTaskTracker] task in
            if let activity {
              flowTaskTracker?.attach(task, to: activity)
            }
          }
        )
      )
    }
  }

  package func walkEffect(
    _ effect: ReducerEffect<R.Action, R.Output>,
    context: EffectExecutionContext?,
    awaited: Bool
  ) async {
    await walker.walk(effect, context: context, awaited: awaited)
  }

  package func enqueue(
    _ action: R.Action,
    animation: EffectAnimation?,
    flowTaskTracker: FlowTaskTracker? = nil,
    context: EffectExecutionContext? = nil
  ) {
    actionQueue.enqueue(
      action,
      animation: animation,
      flowTaskTracker: flowTaskTracker,
      context: context
    )
    drainActionQueueIfNeeded()
  }

  private func drainActionQueueIfNeeded() {
    guard actionQueue.beginDrain() else { return }

    defer {
      if instrumentation.isEnabled {
        let snapshot = actionQueue.finishDrain()
        instrumentation.didDrainActionQueue(
          .init(
            processedActionCount: snapshot.processedActionCount,
            pendingActionHighWaterMark: snapshot.pendingActionHighWaterMark,
            storageHighWaterMark: snapshot.storageHighWaterMark,
            retainedCapacity: snapshot.retainedCapacity,
            retainedByteEstimate: snapshot.retainedByteEstimate,
            retentionBudgetBytes: storeActionQueueRetainedStorageBudget,
            didReleaseExcessCapacity: snapshot.didReleaseExcessCapacity
          )
        )
      } else {
        actionQueue.finishDrainDiscardingMetrics()
      }
    }

    while let queuedAction = actionQueue.next() {
      defer {
        if let activity = queuedAction.flowTaskActivity {
          queuedAction.flowTaskTracker?.endActivity(activity)
        }
      }
      let sequence = effectBridge.nextSequence()
      // Cancellation can arrive after emission but before this FIFO entry is
      // reduced (including inside a synchronous observation/instrumentation
      // callback). Do not let a cancelled tree mutate state or start new work.
      guard queuedAction.flowTaskTracker?.isCancelled != true,
        queuedAction.context?.shouldProceed != false
      else {
        recordDrop(
          queuedAction.action,
          reason: .cancellationBoundary,
          context: .unmanaged(
            sequence: sequence,
            flowTaskTracker: queuedAction.flowTaskTracker
          )
        )
        continue
      }
      let previousState = storedState
      let effect: ReducerEffect<R.Action, R.Output>

      if let animation = queuedAction.animation {
        var animatedEffect: ReducerEffect<R.Action, R.Output> = .none
        animation.perform {
          animatedEffect = withMutation(keyPath: stateKeyPath) {
            let reduced = reducer.reduce(into: &storedState, action: queuedAction.action)
            guard effectBridge.childLifetimeRegistry.requiresPreparation(for: reduced) else {
              return reduced
            }
            return effectBridge.prepareLifetimes(reduced, state: storedState)
          }
          observerRegistry.refresh(from: previousState, to: storedState)
          collectionScopeCache.ownerDidRefresh()
        }
        effect = animatedEffect
      } else {
        effect = withMutation(keyPath: stateKeyPath) {
          let reduced = reducer.reduce(into: &storedState, action: queuedAction.action)
          guard effectBridge.childLifetimeRegistry.requiresPreparation(for: reduced) else {
            return reduced
          }
          return effectBridge.prepareLifetimes(reduced, state: storedState)
        }
        observerRegistry.refresh(from: previousState, to: storedState)
        collectionScopeCache.ownerDidRefresh()
      }
      selectionCache.ownerDidRefresh()

      executeEffect(
        effect,
        sequence: sequence,
        flowTaskTracker: queuedAction.flowTaskTracker
      )
    }
  }

  package func registerProjectionObserver(
    _ observer: any ProjectionObserver,
    registration: ProjectionObserverRegistration<R.State> = .alwaysRefresh
  ) {
    observerRegistry.register(observer, registration: registration)
  }

  /// Whether the projection refresh of the latest reduction has yet to
  /// classify the change of `collection`; see
  /// ``ProjectionObserverRegistry/isAwaitingClassification(of:)``.
  package func isAwaitingProjectionClassification(of collection: AnyKeyPath) -> Bool {
    observerRegistry.isAwaitingClassification(of: collection)
  }

  package var scopedObserverRefreshCount: UInt64 {
    observerRegistry.statsSnapshot.refreshPassCount
  }

  package var projectionObserverStats: ProjectionObserverRegistryStats {
    observerRegistry.statsSnapshot
  }

  package var effectRuntimeMetrics: EffectRuntime<R.Action>.MetricsSnapshot {
    get async {
      effectBridge.runtime.metricsSnapshot()
    }
  }

  package func singleScopeCallsite(
    fileID: StaticString,
    line: UInt,
    column: UInt
  ) -> SingleScopeCallsite {
    .init(fileID: fileID.description, line: line, column: column)
  }

  package func selectionCallsite(
    fileID: StaticString,
    line: UInt,
    column: UInt
  ) -> SelectionCallsite {
    .init(fileID: fileID.description, line: line, column: column)
  }

  package func recordEmission(_ action: R.Action, context: EffectExecutionContext?) {
    instrumentation.didEmitAction(
      .init(
        action: action,
        cancellationID: context?.cancellationID,
        sequence: context?.sequence,
        dispatchID: context?.dispatchID
      )
    )
  }

  package func recordDrop(
    _ action: R.Action?,
    reason: ActionDropReason,
    context: EffectExecutionContext?
  ) {
    instrumentation.didDropAction(
      .init(
        action: action,
        reason: reason,
        cancellationID: context?.cancellationID,
        sequence: context?.sequence,
        dispatchID: context?.dispatchID
      )
    )
  }

  package func recordCancellation(
    id: AnyEffectID?,
    sequence: UInt64,
    dispatchID: DispatchID? = nil
  ) {
    instrumentation.didCancelEffects(
      .init(id: id, sequence: sequence, dispatchID: dispatchID)
    )
  }

  package func recordDiagnosticCancellations(
    _ dispatchIDs: Set<DispatchID>,
    sequence: UInt64?,
    hasEffectID: Bool
  ) {
    for dispatchID in dispatchIDs {
      diagnostics?.recordCancellationRequested(
        dispatchID,
        sequence: sequence,
        hasEffectID: hasEffectID
      )
    }
  }

  package func makeRunEvent(token: UUID, context: EffectExecutionContext?)
    -> StoreInstrumentation<R.Action>.RunEvent
  {
    .init(
      token: token,
      cancellationID: context?.cancellationID,
      sequence: context?.sequence,
      dispatchID: context?.dispatchID
    )
  }
}
