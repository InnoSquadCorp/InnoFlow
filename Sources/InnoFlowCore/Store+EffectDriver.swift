import Foundation

extension Store: EffectDriver {
  package typealias Action = R.Action
  package typealias Output = R.Output

  /// Starts the orchestration task that owns a non-awaited merge or
  /// concatenate subtree.
  ///
  /// Priority semantics are deliberate: the orchestration `Task` carries no
  /// explicit priority, so it inherits the enqueuing MainActor context
  /// (typically user-initiated). It only awaits child completion — the
  /// actual work runs in the child `.run` tasks, which apply their declared
  /// `priority:` in `startRun`. Deriving a wrapper priority from the child
  /// tree would add a per-composite tree walk for no observable scheduling
  /// difference.
  @discardableResult
  private func startCompositeTask(
    context: EffectExecutionContext?,
    operation: @escaping @MainActor @Sendable () async -> Void
  ) -> Task<Void, Never> {
    let token = UUID()
    let bridge = effectBridge
    let flowTaskTracker = context?.flowTaskTracker
    let flowTaskActivity = flowTaskTracker?.beginActivity()
    // The task body is MainActor-isolated and this method runs on the
    // MainActor without suspending, so the body cannot start before the
    // registration below. No start gate is needed to order the two.
    let task = Task { @MainActor [weak flowTaskTracker] in
      defer {
        if let flowTaskActivity {
          flowTaskTracker?.endActivity(flowTaskActivity)
        }
      }
      defer {
        bridge.finishCompositeTask(token: token)
      }
      guard !Task.isCancelled else { return }
      await operation()
    }

    bridge.registerCompositeTask(
      token: token,
      ids: context?.cancellationIDs ?? [],
      sequence: context?.sequence ?? 0,
      context: context,
      task: task
    )
    if let flowTaskActivity {
      flowTaskTracker?.attach(task, to: flowTaskActivity)
    }
    return task
  }

  package func deliverAction(_ action: R.Action, context: EffectExecutionContext?) {
    guard effectBridge.shouldProceed(context: context) else {
      recordDrop(action, reason: .cancellationBoundary, context: context)
      return
    }
    recordEmission(action, context: context)
    enqueue(
      action,
      animation: context?.animation,
      flowTaskTracker: context?.flowTaskTracker,
      context: context
    )
  }

  package func deliverOutput(_ output: R.Output, context: EffectExecutionContext?) {
    guard effectBridge.shouldProceed(context: context) else {
      instrumentation.didDeliverOutput(
        .init(
          sequence: context?.sequence,
          subscriberCount: 0,
          enqueuedCount: 0,
          droppedCount: 0,
          terminatedCount: 0,
          dispatchCaptureDisposition: nil,
          wasSuppressedByCancellation: true,
          dispatchID: context?.dispatchID
        )
      )
      return
    }

    let summary = outputHub.yield(output)
    let captureDisposition = context?.flowTaskTracker?.captureOutput(output).map {
      switch $0 {
      case .enqueued:
        return StoreInstrumentation<R.Action>.OutputDeliveryDisposition.enqueued
      case .dropped:
        return StoreInstrumentation<R.Action>.OutputDeliveryDisposition.dropped
      case .terminated:
        return StoreInstrumentation<R.Action>.OutputDeliveryDisposition.terminated
      }
    }
    instrumentation.didDeliverOutput(
      .init(
        sequence: context?.sequence,
        subscriberCount: summary.subscriberCount,
        enqueuedCount: summary.enqueuedCount,
        droppedCount: summary.droppedCount,
        terminatedCount: summary.terminatedCount,
        dispatchCaptureDisposition: captureDisposition,
        wasSuppressedByCancellation: false,
        dispatchID: context?.dispatchID
      )
    )
  }

  package func reportActionDrop(
    _ action: R.Action,
    reason: ActionDropReason,
    context: EffectExecutionContext?
  ) {
    recordDrop(action, reason: reason, context: context)
  }

  @discardableResult
  package func startRun(
    priority: TaskPriority?,
    operation: @escaping @concurrent @Sendable (Send<R.Action>, EffectContext) async -> Void,
    context: EffectExecutionContext?
  ) -> Task<Void, Never> {
    let context = context?.frozenForExecution()
    let sequence = context?.sequence ?? 0
    let token = UUID()
    let runEvent = makeRunEvent(token: token, context: context)

    let runtime = effectBridge.runtime
    let liveness = EffectRunLiveness()
    let instrumentation = self.instrumentation
    let clock = self.clock
    let lifetime = self.lifetime
    let flowTaskTracker = context?.flowTaskTracker
    let flowTaskActivity = flowTaskTracker?.beginActivity()
    let task = Task(priority: priority) { [weak self, weak flowTaskTracker] in
      defer {
        if let flowTaskActivity {
          flowTaskTracker?.endActivity(flowTaskActivity)
        }
      }
      guard
        !Task.isCancelled,
        !lifetime.isReleased,
        liveness.isActive,
        context?.shouldProceed != false
      else {
        // Run was cancelled before it could start. We never fired `didStartRun`,
        // so we deliberately do not fire `didFinishRun` either — the
        // start/finish pair stays balanced.
        runtime.finish(token: token)
        return
      }

      instrumentation.didStartRun(runEvent)

      // Tracks whether `reportError` fired `didFailRun` during this run. The
      // start/finish/fail/cancel contract is 1:1 per run, so if the run
      // failed we must not also emit `didFinishRun` below.
      let runFailedBox = RunFailureLatch()

      let send = Send<R.Action> { action in
        if lifetime.isReleased {
          instrumentation.didDropAction(
            .init(
              action: action,
              reason: .storeReleased,
              cancellationID: context?.cancellationID,
              sequence: sequence,
              dispatchID: context?.dispatchID
            )
          )
          return
        }

        // The emission decision and the delivery it authorizes happen in one
        // MainActor turn: no cancellation can be accepted between them.
        await MainActor.run {
          guard let self else {
            instrumentation.didDropAction(
              .init(
                action: action,
                reason: .storeReleased,
                cancellationID: context?.cancellationID,
                sequence: sequence,
                dispatchID: context?.dispatchID
              )
            )
            return
          }

          switch runtime.emissionDecision(
            token: token,
            ids: context?.cancellationIDs ?? [],
            sequence: sequence
          ) {
          case .allow:
            break

          case .drop(let reason):
            instrumentation.didDropAction(
              .init(
                action: action,
                reason: reason,
                cancellationID: context?.cancellationID,
                sequence: sequence,
                dispatchID: context?.dispatchID
              )
            )
            return
          }

          if self.effectBridge.shouldProceed(context: context) {
            self.recordEmission(action, context: context)
            self.enqueue(
              action,
              animation: context?.animation,
              flowTaskTracker: context?.flowTaskTracker,
              context: context
            )
          } else {
            self.recordDrop(action, reason: .cancellationBoundary, context: context)
          }
        }
      }

      // Every cancellation source is readable without leaving the run's task:
      // accepted cancellation marks the frozen context and retires liveness
      // before it cancels the task.
      let checkCancellation: @Sendable () async throws -> Void = {
        if Task.isCancelled
          || lifetime.isReleased
          || !liveness.isActive
          || context?.shouldProceed == false
        {
          throw CancellationError()
        }
      }

      let effectContext = EffectContext(
        now: {
          await clock.now()
        },
        sleep: { duration in
          try await clock.sleep(duration)
        },
        isCancellationRequested: {
          do {
            try await checkCancellation()
            return false
          } catch {
            return true
          }
        },
        checkCancellation: checkCancellation,
        reportError: { error in
          let errorDescription = String(describing: error)
          let errorTypeName = String(describing: type(of: error))

          await MainActor.run {
            // Cancellation-first and first-error-wins are decided atomically
            // with Store's MainActor-isolated cancellation boundaries. This
            // prevents an uncooperative operation from reclassifying a run as
            // failed after cancellation has already been accepted.
            guard
              !lifetime.isReleased,
              let self,
              self.effectBridge.shouldProceed(context: context),
              runFailedBox.setIfUnset()
            else { return }

            instrumentation.didFailRun(
              .init(
                token: token,
                cancellationID: context?.cancellationID,
                sequence: context?.sequence,
                errorDescription: errorDescription,
                errorTypeName: errorTypeName,
                dispatchID: context?.dispatchID
              )
            )
          }
        }
      )

      await operation(send, effectContext)
      runtime.finish(token: token)
      if !runFailedBox.isSet {
        instrumentation.didFinishRun(runEvent)
      }
    }

    // Registered in the MainActor turn that created the task: cancellation
    // accepted from now on finds the run, and none could be accepted earlier.
    runtime.register(
      token: token,
      ids: context?.cancellationIDs ?? [],
      sequence: sequence,
      context: context,
      task: task,
      liveness: liveness
    )
    if let flowTaskActivity {
      flowTaskTracker?.attach(task, to: flowTaskActivity)
    }
    return task
  }

  @discardableResult
  package func scheduleRun(
    id: AnyEffectID,
    policy: EffectExecutionPolicy,
    priority: TaskPriority?,
    onAdmission: (@Sendable (EffectAdmission) -> R.Action)?,
    operation: @escaping @concurrent @Sendable (Send<R.Action>, EffectContext) async -> Void,
    context: EffectExecutionContext?
  ) async -> Task<Void, Never>? {
    let context = context?.frozenForExecution()
    let scheduler = effectBridge.runScheduler
    let plan = await scheduler.admit(
      id: id,
      policy: policy,
      cancellationIDs: context?.cancellationIDs ?? [],
      sequence: context?.sequence ?? 0,
      dispatchID: context?.dispatchID,
      onCancellation: { [weak self] dispatchID, sequence in
        self?.diagnostics?.recordCancellationRequested(
          dispatchID,
          sequence: sequence,
          hasEffectID: true
        )
      },
      onStart: { [weak self] _ in
        guard let action = onAdmission?(.started) else { return }
        self?.deliverAction(action, context: context)
      },
      onPendingExit: { [weak self] scheduledToken in
        self?.diagnostics?.recordQueuedRunRemoved(
          dispatchID: context?.dispatchID,
          sequence: context?.sequence,
          scheduledToken: scheduledToken
        )
      },
      context: context,
      onAdmissionLifecycle: { [weak self] token, admission in
        self?.diagnostics?.recordAdmission(
          admission, dispatchID: context?.dispatchID,
          sequence: context?.sequence, scheduledToken: token
        )
      }
    )

    guard case .accepted(let ticket) = plan else {
      let admission: EffectAdmission
      switch plan {
      case .rejected(let reason): admission = .rejected(reason)
      case .terminal(let terminal): admission = terminal
      case .accepted: preconditionFailure("Accepted request must have a ticket")
      }
      if !Task.isCancelled, let action = onAdmission?(admission) {
        deliverAction(action, context: context)
      }
      return nil
    }

    if case .latest = policy {
      cancelInFlightEffects(id: id, context: context)
    }

    if case .queued = ticket.admission,
      let action = onAdmission?(ticket.admission)
    {
      deliverAction(action, context: context)
    }

    let flowTaskTracker = context?.flowTaskTracker
    let flowTaskActivity = flowTaskTracker?.beginActivity()
    let task = Task { @MainActor [weak self, weak flowTaskTracker] in
      defer {
        if let flowTaskActivity {
          flowTaskTracker?.endActivity(flowTaskActivity)
        }
      }

      let shouldStart = await withTaskCancellationHandler {
        await ticket.gate.wait()
      } onCancel: {
        Task { @MainActor in
          scheduler.cancel(token: ticket.token)
        }
      }
      guard shouldStart, !Task.isCancelled else {
        await scheduler.finish(ticket.token)
        return
      }
      let runContext = EffectExecutionContext.withRunCancellation(
        ticket.cancellationState,
        on: context
      ).frozenForExecution()
      guard
        let run = self?.startRun(
          priority: priority,
          operation: operation,
          context: runContext
        )
      else {
        await scheduler.finish(ticket.token)
        return
      }
      _ = scheduler.attachOperation(run, to: ticket)
      _ = await run.result
      await scheduler.finish(ticket.token)
    }

    if let flowTaskActivity {
      flowTaskTracker?.attach(task, to: flowTaskActivity)
    }
    guard await scheduler.attach(task, to: ticket) else { return task }
    return task
  }

  package func cancelEffects(id: AnyEffectID, context: EffectExecutionContext?) {
    applyCancellation(.all(id), context: context)
  }

  package func cancelInFlightEffects(id: AnyEffectID, context: EffectExecutionContext?) {
    applyCancellation(.inFlight(id), context: context)
  }

  package func shouldProceed(context: EffectExecutionContext?) -> Bool {
    effectBridge.shouldProceed(context: context)
  }

  package func reportCancelledBeforeRegistration(context: EffectExecutionContext) {
    guard let diagnostics, let dispatchID = context.dispatchID else { return }
    diagnostics.recordCancellationRequested(
      dispatchID, sequence: context.sequence, hasEffectID: true)
  }

  @discardableResult
  package func scheduleDebounce(
    _ nested: ReducerEffect<R.Action, R.Output>,
    id: AnyEffectID,
    interval: Duration,
    context: EffectExecutionContext?,
    scope: DelayedEffectScope,
    nestedAwaited: Bool,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<R.Action, R.Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async -> Task<Void, Never>? {
    cancelInFlightEffects(id: id, context: context)
    guard shouldProceed(context: context) else { return nil }
    guard let generation = effectBridge.beginDebounce(scope) else { return nil }
    let clock = self.clock
    let flowTaskTracker = context?.flowTaskTracker
    let flowTaskActivity = flowTaskTracker?.beginActivity()

    let task = Task { [weak self, weak flowTaskTracker] in
      defer {
        if let flowTaskActivity {
          flowTaskTracker?.endActivity(flowTaskActivity)
        }
      }
      do {
        try await clock.sleep(interval)
      } catch {
        await MainActor.run {
          guard let self else { return }
          if self.effectBridge.debounceGeneration(for: id) == generation {
            self.effectBridge.finishDebounceState(for: id, generation: generation)
          }
          self.recordDrop(nil, reason: .throttledOrDebouncedCancellation, context: context)
        }
        return
      }

      let shouldRun = await MainActor.run { [weak self] in
        guard let self else { return false }
        guard self.effectBridge.debounceGeneration(for: id) == generation else { return false }
        defer {
          self.effectBridge.finishDebounceState(for: id, generation: generation)
        }
        return self.shouldProceed(context: context)
      }

      guard shouldRun else { return }
      await recurse(nested, context, nestedAwaited)
    }

    guard effectBridge.setDebounceDelayTask(task, for: id, generation: generation) else {
      return nil
    }
    if let flowTaskActivity {
      flowTaskTracker?.attach(task, to: flowTaskActivity)
    }
    return task
  }

  package var throttleState: ThrottleStateMap<R.Action, R.Output> {
    effectBridge.throttleState
  }

  @discardableResult
  package func scheduleTrailingDrain(
    for id: AnyEffectID,
    interval: Duration,
    schedulingContext: EffectExecutionContext,
    awaited: Bool,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<R.Action, R.Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) -> Task<Void, Never> {
    let schedulingContext = schedulingContext.frozenForExecution()
    throttleState.cancelTrailingTask(for: id)
    let generation = throttleState.nextGeneration(for: id)

    let clock = self.clock
    let completion = ThrottleWindowCompletion()
    let task = Task { [weak self] in
      defer { completion.complete() }
      do {
        try await clock.sleep(interval)
      } catch {
        await MainActor.run {
          guard let self else { return }
          if self.throttleState.generation(for: id) == generation {
            self.throttleState.finishState(for: id, generation: generation)
          }
          // A later request replaced the window past its deadline, when it
          // held nothing left to fire: no work was dropped.
          guard !completion.isExpired else { return }
          self.recordDrop(
            nil,
            reason: .throttledOrDebouncedCancellation,
            context: schedulingContext
          )
        }
        return
      }

      let pending: ThrottleStateMap<R.Action, R.Output>.PendingTrailing? =
        await MainActor.run { [weak self] in
          guard let self else { return nil }
          guard self.throttleState.generation(for: id) == generation else { return nil }
          defer {
            if self.throttleState.generation(for: id) == generation {
              self.throttleState.finishState(for: id, generation: generation)
            }
          }
          guard let pending = self.throttleState.pendingToFire(for: id) else { return nil }
          guard self.shouldProceed(context: pending.context) else { return nil }
          // The window ends here: only the fired request's dispatch waits
          // for the work fired on its behalf.
          completion.didFire(pending.scope?.requestID)
          return pending
        }

      guard let pending else { return }
      await recurse(
        pending.effect,
        pending.context,
        awaited || pending.requiresAwaitedCompletion
      )
    }

    // A trailing timer can outlive and serve more than one dispatch. The
    // runtime owns the shared timer; each dispatch waits only for the window
    // on behalf of its own request (`ThrottleStateMap.holdWindow`), so
    // cancelling an older FlowTask cannot cancel a newer pending effect.
    throttleState.setTrailingTask(task, completion: completion, for: id)
    return task
  }

  package func refreshTrailingDrainOwnership(
    for id: AnyEffectID,
    context: EffectExecutionContext
  ) {
    // The timer is runtime-owned and indexed by nothing a dispatch owns. The
    // newer request's dispatch waits for the window through `throttleState`,
    // without authority over the shared task.
  }

  package var now: ContinuousClock.Instant {
    get async {
      await clock.now()
    }
  }

  package func runConcurrently(
    _ children: [ReducerEffect<R.Action, R.Output>],
    context: EffectExecutionContext?,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<R.Action, R.Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async {
    let bridge = effectBridge
    startCompositeTask(context: context) {
      await withTaskGroup(of: Void.self) { group in
        for child in children {
          group.addTask {
            guard !Task.isCancelled else { return }
            guard await MainActor.run(body: { bridge.shouldProceed(context: context) }) else {
              return
            }
            await recurse(child, context, false)
          }
        }
        await group.waitForAll()
      }
    }
  }

  package func runSequentially(
    _ children: [ReducerEffect<R.Action, R.Output>],
    context: EffectExecutionContext?,
    recurse:
      @escaping @MainActor @Sendable (
        ReducerEffect<R.Action, R.Output>, EffectExecutionContext?, Bool
      ) async -> Void
  ) async {
    let bridge = effectBridge
    startCompositeTask(context: context) {
      for child in children {
        guard !Task.isCancelled else { return }
        guard bridge.shouldProceed(context: context) else { return }
        await recurse(child, context, true)
      }
    }
  }
}
