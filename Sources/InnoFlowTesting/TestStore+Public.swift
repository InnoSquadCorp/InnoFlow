// MARK: - TestStore+Public.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
@_exported public import InnoFlowCore

extension TestStore {
  // MARK: - Public APIs

  /// Sends a user action and verifies its state transition.
  ///
  /// Buffered effect actions delivered before the send are reduced first, as
  /// a `Store` reduced them at their delivery. Exhaustive stores report
  /// those actions as unreceived; non-exhaustive stores continue silently or
  /// emit warnings according to ``exhaustivity``. Recovery is bounded by the
  /// store's effect timeout so a recursively emitted action cannot block the
  /// send forever.
  ///
  /// When a reduction returns an effect a `Store` interprets in a MainActor
  /// task it creates — anything but `.none` or a plain `.send` or `.output`,
  /// also under ownership metadata — the send starts that effect where a
  /// `Store` starts its walk: where that task runs, once the MainActor jobs
  /// queued before it have run, or, when the walk of the task created before
  /// it has not finished by then, in the job queued when that walk finishes.
  /// It buffers what the effect delivers there, and, after each suspension,
  /// where a `Store` resumes the walk at the earliest: a `Store` resumes a
  /// suspended walk through the global executor, so where it continues, and
  /// where a walk waiting for it then starts, is a race, and the test store
  /// takes the earliest point. The tasks in which a `concatenate` or a
  /// `merge` walks its children buffer what they deliver, until they await
  /// other work, where a `Store` runs them at the earliest; the send does not
  /// wait for them, and the next call that takes a buffered value does. Two
  /// exceptions can place a value before jobs a `Store` runs first: positions
  /// more than sixteen interpreter jobs behind a delivery or send share the
  /// sixteenth job's position, and what a run, a timer or the children of an
  /// awaited `merge` deliver is buffered at its delivery. A buffered action
  /// reduced first whose walk had not started when the send began, and every
  /// interpreted one reduced after it, is walked after the new action is
  /// reduced, as in a `Store`.
  ///
  /// These rules describe sends and receives a test awaits one after
  /// another. A call that begins in another task while an earlier one is
  /// still walking an effect does not wait for that walk, so what it
  /// delivers can come before values a `Store` handles first.
  @discardableResult
  public func send(
    _ action: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async -> TestStoreDispatch {
    await send(
      action, assert: updateExpectedState,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  @discardableResult
  public func send(
    _ action: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    file: StaticString,
    line: UInt = #line
  ) async -> TestStoreDispatch {
    await send(
      action, assert: updateExpectedState,
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  @discardableResult
  package func send(
    _ action: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    location: TestStoreSourceLocation
  ) async -> TestStoreDispatch {
    await send(action, assert: updateExpectedState, location: location, didReduce: { _ in })
  }

  /// Sends `action` and verifies its state transition.
  ///
  /// - Parameter didReduce: Runs with the state right before the sent
  ///   action's reduction, right after that reduction and its state
  ///   assertion. The buffered actions the send reduces first have been
  ///   reduced by then, so the two states differ by that one reduction.
  @discardableResult
  func send(
    _ action: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)?,
    location: TestStoreSourceLocation,
    didReduce: (_ previousState: R.State) -> Void
  ) async -> TestStoreDispatch {
    let prepared = await prepareForSend(location: location)
    let dispatch = makeDispatch()
    defer { dispatch.tracker.endActivity(dispatch.activity) }
    let previousState = state

    let (effect, context) = reduceSentAction(
      at: prepared, location: location, flowTaskTracker: dispatch.tracker
    ) {
      reduceAction(action, source: .send, location: location)
    }
    assertStateTransition(
      from: previousState,
      expectedStateMutation: updateExpectedState.map { update in
        { state in
          update(&state)
          return true
        }
      },
      eventDescription: "mismatch after action.",
      location: location
    )
    didReduce(previousState)

    await walkSentEffect(effect, context: context, prepared: prepared)
    return dispatch.task
  }

  /// Receives the next buffered effect action, requires it to equal
  /// `expectedAction`, and verifies its state transition.
  ///
  /// A received action's effect starts where a `Store` starts it, as for
  /// ``send(_:assert:fileID:filePath:line:column:)``: an effect the `Store`
  /// interprets in a MainActor task of its own starts where that task runs,
  /// once the MainActor jobs queued before it have run, or, when the walk of
  /// the task created before it has not finished by then, in the job queued
  /// when that walk finishes — for a walk that suspended, the earliest point
  /// at which a `Store` resumes and finishes it. What it delivers is buffered
  /// as for a send, with the same two exceptions, which can place a value
  /// before jobs a `Store` runs first: positions more than sixteen
  /// interpreter jobs behind a delivery or send share the sixteenth job's
  /// position, and what a run, a timer or the children of an awaited `merge`
  /// deliver is buffered at its delivery. Before it takes a buffered value,
  /// the receive waits for the tasks of a `concatenate` or `merge` the store
  /// follows, which can buffer a value ahead of the ones already buffered.
  public func receive(
    _ expectedAction: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async where R.Action: Equatable {
    await receive(
      expectedAction, assert: updateExpectedState,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  public func receive(
    _ expectedAction: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    file: StaticString,
    line: UInt = #line
  ) async where R.Action: Equatable {
    await receive(
      expectedAction, assert: updateExpectedState,
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  package func receive(
    _ expectedAction: R.Action,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    location: TestStoreSourceLocation
  ) async where R.Action: Equatable {
    await receiveExact(
      expectedAction,
      timeout: nil,
      assert: updateExpectedState,
      location: location
    )
  }

  /// Receives an exact action using a timeout for this assertion only.
  ///
  /// The timeout is one total wall-clock budget, including time spent
  /// waiting for a composite task the store follows, discarding actions
  /// invalidated by effect cancellation, or reducing mismatches in
  /// non-exhaustive mode. A timeout above one day is clamped to one day.
  public func receive(
    _ expectedAction: R.Action,
    timeout: Duration,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async where R.Action: Equatable {
    await receive(
      expectedAction, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  public func receive(
    _ expectedAction: R.Action,
    timeout: Duration,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    file: StaticString,
    line: UInt = #line
  ) async where R.Action: Equatable {
    await receive(
      expectedAction, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  package func receive(
    _ expectedAction: R.Action,
    timeout: Duration,
    assert updateExpectedState: ((inout R.State) -> Void)? = nil,
    location: TestStoreSourceLocation
  ) async where R.Action: Equatable {
    await receiveExact(
      expectedAction,
      timeout: timeout,
      assert: updateExpectedState,
      location: location
    )
  }

  /// Receives the next action, requires it to match a case path, and returns
  /// its payload.
  ///
  /// In exhaustive mode, a valid action that does not match is reduced and
  /// reported immediately. In non-exhaustive mode, mismatches are reduced and
  /// receiving continues under one total timeout. When `Value` is optional,
  /// the nested optional return distinguishes a matched `nil` payload from a
  /// mismatch, timeout, or cancellation.
  @discardableResult
  public func receive<Value>(
    _ path: CasePath<R.Action, Value>,
    caseName: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, Value) -> Void)? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async -> Value? {
    await receive(
      path, caseName: caseName, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  @discardableResult
  public func receive<Value>(
    _ path: CasePath<R.Action, Value>,
    caseName: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, Value) -> Void)? = nil,
    file: StaticString,
    line: UInt = #line
  ) async -> Value? {
    await receive(
      path, caseName: caseName, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  @discardableResult
  package func receive<Value>(
    _ path: CasePath<R.Action, Value>,
    caseName: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, Value) -> Void)? = nil,
    location: TestStoreSourceLocation
  ) async -> Value? {
    let result = await receiveMatchingResult(timeout: timeout, location: location) { action in
      switch path.extract(action) {
      case .some(let value):
        return .matched(value)
      case .none:
        return .mismatched
      }
    }

    let expectation = caseName.map { "case path '\($0)'" } ?? "the supplied case path"

    switch result {
    case .matched(let action, let value):
      let stateAssertion: ((inout R.State) -> Void)? = updateExpectedState.map { update in
        { state in update(&state, value) }
      }
      await applyReceivedAction(
        action,
        assert: stateAssertion,
        location: location
      )
      return .some(value)

    case .mismatched(let action):
      issueReporter(
        """
        Received action did not match \(expectation).

        Received:
        \(action.action)
        """,
        location
      )
      return nil

    case .timedOut(let resolvedTimeout):
      issueReporter(
        """
        Expected to receive an action matching \(expectation).

        But timed out after \(resolvedTimeout).
        """,
        location
      )
      return nil

    case .cancelled:
      return nil
    }
  }

  /// Receives and returns the next action accepted by a predicate.
  ///
  /// In exhaustive mode, a valid action rejected by the predicate is reduced
  /// and reported immediately. In non-exhaustive mode, rejected actions are
  /// reduced and receiving continues under one total timeout. The predicate
  /// and assertion execute on the main actor.
  @discardableResult
  public func receive(
    where predicate: (R.Action) -> Bool,
    description: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, R.Action) -> Void)? = nil,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async -> R.Action? {
    await receive(
      where: predicate, description: description, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  @discardableResult
  public func receive(
    where predicate: (R.Action) -> Bool,
    description: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, R.Action) -> Void)? = nil,
    file: StaticString,
    line: UInt = #line
  ) async -> R.Action? {
    await receive(
      where: predicate, description: description, timeout: timeout, assert: updateExpectedState,
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  @discardableResult
  package func receive(
    where predicate: (R.Action) -> Bool,
    description: String? = nil,
    timeout: Duration? = nil,
    assert updateExpectedState: ((inout R.State, R.Action) -> Void)? = nil,
    location: TestStoreSourceLocation
  ) async -> R.Action? {
    let result = await receiveMatchingResult(timeout: timeout, location: location) { action in
      predicate(action) ? .matched(action) : .mismatched
    }
    let expectation = description.map { "predicate '\($0)'" } ?? "the supplied predicate"

    switch result {
    case .matched(let action, _):
      let stateAssertion: ((inout R.State) -> Void)? = updateExpectedState.map { update in
        { state in update(&state, action.action) }
      }
      await applyReceivedAction(
        action,
        assert: stateAssertion,
        location: location
      )
      return .some(action.action)

    case .mismatched(let action):
      issueReporter(
        """
        Received action did not satisfy \(expectation).

        Received:
        \(action.action)
        """,
        location
      )
      return nil

    case .timedOut(let resolvedTimeout):
      issueReporter(
        """
        Expected to receive an action satisfying \(expectation).

        But timed out after \(resolvedTimeout).
        """,
        location
      )
      return nil

    case .cancelled:
      return nil
    }
  }

  /// Receives the next buffered effect action, requires it to equal
  /// `expectedAction`, and verifies its state transition.
  ///
  /// - Parameter didReduce: Runs with the state right before the received
  ///   action's reduction, right after that reduction and its state
  ///   assertion. A non-exhaustive store has reduced the actions it skips by
  ///   then, so the two states differ by that one reduction. It does not run
  ///   when `expectedAction` is not received.
  func receiveExact(
    _ expectedAction: R.Action,
    timeout: Duration?,
    assert updateExpectedState: ((inout R.State) -> Void)?,
    location: TestStoreSourceLocation,
    didReduce: (_ previousState: R.State) -> Void = { _ in }
  ) async where R.Action: Equatable {
    let result = await receiveMatchingResult(timeout: timeout, location: location) { action in
      action == expectedAction ? .matched(()) : .mismatched
    }

    switch result {
    case .matched(let action, _):
      await applyReceivedAction(
        action,
        assert: updateExpectedState,
        location: location,
        didReduce: didReduce
      )

    case .mismatched(let action):
      issueReporter(
        """
        Received unexpected action.

        Expected:
        \(expectedAction)

        Received:
        \(action.action)
        """,
        location
      )

    case .timedOut(let resolvedTimeout):
      issueReporter(
        """
        Expected to receive action:
        \(expectedAction)

        But timed out after \(resolvedTimeout).
        """,
        location
      )

    case .cancelled:
      return
    }
  }

  private func applyReceivedAction(
    _ queuedAction: ActionQueue<R.Action>.QueuedAction,
    assert updateExpectedState: ((inout R.State) -> Void)?,
    location: TestStoreSourceLocation,
    didReduce: (_ previousState: R.State) -> Void = { _ in }
  ) async {
    await reduceReceivedAction(
      queuedAction, source: .receive, location: location,
      willReduce: { _ in },
      didReduce: { previousState in
        assertStateTransition(
          from: previousState,
          expectedStateMutation: updateExpectedState.map { update in
            { state in
              update(&state)
              return true
            }
          },
          eventDescription: "mismatch after receiving action.",
          location: location
        )
        didReduce(previousState)
      })
  }

  /// Asserts, as an intermediate checkpoint, that no effect action is
  /// buffered.
  ///
  /// When one is, the checkpoint reports the first buffered action and
  /// reduces it, as `receive` reduces an unexpected action: a `Store`
  /// reduced that action at its delivery, so the assertions after the
  /// checkpoint see the state a `Store` reaches. Any other buffered action
  /// stays buffered.
  public func assertNoBufferedActions(
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) async {
    await assertNoBufferedActions(
      location: .init(fileID: fileID, filePath: filePath, line: line, column: column))
  }

  /// Compatibility overload for an explicitly supplied legacy source file.
  public func assertNoBufferedActions(
    file: StaticString,
    line: UInt = #line
  ) async {
    await assertNoBufferedActions(
      location: .init(fileID: file, filePath: file, line: line, column: 1))
  }

  package func assertNoBufferedActions(
    location: TestStoreSourceLocation
  ) async {
    noteTestInteraction(location: location)
    // A composite task the test store follows can still buffer a value ahead
    // of the first one buffered now.
    await followedTasks.settle()
    guard let buffered = popBufferedQueuedAction() else { return }
    // A `Store` already reduced the action. Dropping it would leave the test
    // store in a state no `Store` reaches, so it is reduced like an
    // unexpected received action, effects included.
    await applyUnassertedAction(buffered, location: location)
    issueReporter(
      """
      Unhandled buffered action:
      \(buffered.action)

      All already-buffered effect actions should be verified with `receive(_:assert:)`. The action was reduced to preserve runtime order.
      """,
      location
    )
  }

  /// Cancels the effects identified by `id` and removes every buffered action
  /// and output they delivered, as if the cancellation landed before them.
  public func cancelEffects<ID: Hashable & Sendable>(identifiedBy id: EffectID<ID>) async {
    let erasedID = AnyEffectID(id)
    let sequence = markCancelled(id: erasedID)
    purgeDeliveries(cancelledBy: erasedID, upTo: sequence)
    cancelEffectsSynchronously(identifiedBy: erasedID, upTo: sequence)
  }

  /// Cancels every effect and removes every buffered action and output they
  /// delivered, as if the cancellation landed before them.
  public func cancelAllEffects() async {
    let sequence = markCancelledAll()
    purgeDeliveries(cancelledBy: nil, upTo: sequence)
    cancelAllEffectsSynchronously(upTo: sequence)
  }

  fileprivate func makeScopedTestStore<ChildState: Equatable, ChildAction>(
    state: WritableKeyPath<R.State, ChildState>,
    extractAction: @escaping @Sendable (R.Action) -> ChildAction?,
    embedAction: @escaping @Sendable (ChildAction) -> R.Action
  ) -> ScopedTestStore<R, ChildState, ChildAction> {
    ScopedTestStore(
      parent: self,
      stateReader: { $0[keyPath: state] },
      expectedStateUpdater: { rootState, update in
        var childState = rootState[keyPath: state]
        update(&childState)
        rootState[keyPath: state] = childState
        return true
      },
      actionExtractor: extractAction,
      actionEmbedder: embedAction
    )
  }

  public func scope<ChildState: Equatable, ChildAction>(
    state: WritableKeyPath<R.State, ChildState>,
    action: CasePath<R.Action, ChildAction>
  ) -> ScopedTestStore<R, ChildState, ChildAction> {
    makeScopedTestStore(
      state: state,
      extractAction: action.extract,
      embedAction: action.embed
    )
  }

  fileprivate func makeScopedCollectionTestStore<CollectionState, ChildAction>(
    collection: WritableKeyPath<R.State, CollectionState>,
    id: CollectionState.Element.ID,
    extractAction: @escaping @Sendable (R.Action) -> (CollectionState.Element.ID, ChildAction)?,
    embedAction: @escaping @Sendable (CollectionState.Element.ID, ChildAction) -> R.Action
  ) -> ScopedTestStore<R, CollectionState.Element, ChildAction>
  where
    CollectionState: MutableCollection & RandomAccessCollection,
    CollectionState.Element: Identifiable & Equatable,
    CollectionState.Element.ID: Sendable
  {
    let staleMessage = scopedStoreFailureMessage(
      parentType: R.self,
      childType: CollectionState.Element.self,
      stableID: AnyHashable(id),
      kind: .collectionEntryRemoved
    )

    return ScopedTestStore(
      parent: self,
      stateReader: { rootState in
        guard let element = rootState[keyPath: collection].first(where: { $0.id == id }) else {
          preconditionFailure(staleMessage)
        }
        return element
      },
      expectedStateUpdater: { rootState, update in
        var collectionState = rootState[keyPath: collection]
        guard let index = collectionState.firstIndex(where: { $0.id == id }) else {
          return false
        }
        update(&collectionState[index])
        rootState[keyPath: collection] = collectionState
        return true
      },
      actionExtractor: { rootAction in
        guard let (receivedID, childAction) = extractAction(rootAction), receivedID == id else {
          return nil
        }
        return childAction
      },
      actionEmbedder: { childAction in
        embedAction(id, childAction)
      },
      valuePresence: { rootState in
        rootState[keyPath: collection].contains { $0.id == id }
      },
      stableID: AnyHashable(id)
    )
  }

  /// Projects the parent harness onto a single identifiable child element of a
  /// collection slice (`\.todos[id: targetID]`-style targeting).
  ///
  /// ## Identity caching
  ///
  /// The returned `ScopedTestStore` caches its child snapshot keyed by `id`.
  /// Sibling updates within the same collection do not invalidate this row's
  /// observers — only state changes that touch the *element matching `id`*
  /// trigger refresh. This mirrors the runtime `ScopedStore` collection
  /// scoping contract so test harnesses observe the same per-element
  /// invalidation surface as the production runtime.
  ///
  /// ## Stale-row policy
  ///
  /// Once the parent reducer removes the element with the supplied `id`, any
  /// further interaction with the previously returned `ScopedTestStore` is
  /// treated as programmer error and traps via `preconditionFailure`. The
  /// recommended pattern is:
  ///
  /// 1. assert removal at the parent `TestStore` level (`store.send(...)`)
  /// 2. discard the old row-scoped handle
  /// 3. recreate any later projection from the parent `TestStore`
  ///
  /// Direct access to a removed row's `ScopedTestStore` is intentionally
  /// loud, not silently no-op, because tests that hold stale row handles
  /// almost always reflect a real bug in the feature under test.
  ///
  /// The trap applies to a call that begins after the removal. A row removed
  /// while a call reduces actions — by the action the call sends or receives,
  /// by a buffered action a `send` reduces before its own, or by one a
  /// non-exhaustive `receive` skips — makes that call fail with a recorded
  /// issue instead: its state assertion fails, and a `send` whose row a
  /// buffered action removed does not send its action, as a removed row's
  /// `ScopedStore` drops it. A non-exhaustive call without a state assertion
  /// asserts nothing about the row, so only that `send` reports.
  ///
  /// A call looks for the row where it needs it: a `receive` when it begins,
  /// and both calls on the state right before the action they send or
  /// receive is reduced. The row is the element with `id` on that state. A
  /// `send` therefore applies to a row that a buffered action added before
  /// it, a row that buffered or skipped actions removed and put back with
  /// the same `id` is the row the call applies to, and a reduction that
  /// replaces the row with another of the same `id` updates the row. A
  /// `send` that finds no row there reads the state it began with, to tell a
  /// row a buffered action removed from a stale handle.
  ///
  /// Before the call's own action is reduced, `collection` is read on those
  /// states only, as in 6.1.0. A key path through a force unwrap or a
  /// positional subscript, such as `\.child!.rows`, therefore need not be
  /// readable in between: buffered actions may close and reopen `child`
  /// before the call's own action. A state assertion closure reads it once
  /// more, on the state its expectation starts from: in an exhaustive store
  /// that is the state right before the action, which the call has already
  /// read, and in a non-exhaustive store the state the action leaves. A
  /// `send` or `receive` without a closure reads it no further.
  public func scope<CollectionState, ChildAction>(
    collection: WritableKeyPath<R.State, CollectionState>,
    id: CollectionState.Element.ID,
    action: CollectionActionPath<R.Action, CollectionState.Element.ID, ChildAction>
  ) -> ScopedTestStore<R, CollectionState.Element, ChildAction>
  where
    CollectionState: MutableCollection & RandomAccessCollection,
    CollectionState.Element: Identifiable & Equatable,
    CollectionState.Element.ID: Sendable
  {
    makeScopedCollectionTestStore(
      collection: collection,
      id: id,
      extractAction: action.extract,
      embedAction: action.embed
    )
  }

  package func applyScopedAction(
    _ action: R.Action,
    source: TestStoreReductionSource,
    location: TestStoreSourceLocation
  ) -> ReducerEffect<R.Action, R.Output> {
    reduceAction(action, source: source, location: location)
  }

  package func walkScopedEffect(
    _ effect: ReducerEffect<R.Action, R.Output>,
    context: EffectExecutionContext? = nil,
    flowTaskTracker: FlowTaskTracker? = nil,
    location: TestStoreSourceLocation
  ) async {
    let context = reductionTurnContext(
      for: effect, location: location,
      flowTaskTracker: flowTaskTracker ?? context?.flowTaskTracker)
    await walkSentEffect(
      effect, context: context,
      prepared: TestStorePreparedSend(markerCount: queue.anchorMarkerCount))
  }

  package func walkScopedEffect(_ effect: ReducerEffect<R.Action, R.Output>) async {
    await walkScopedEffect(effect, location: latestInteractionLocation)
  }

  package var resolvedDiffLineLimit: Int {
    diffLineLimit
  }
}
