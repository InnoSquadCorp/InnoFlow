import Foundation
import Testing
import os

@testable import InnoFlowAuthoringTestSupport
@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowSwiftUITestSupport
@testable import InnoFlowTesting

// MARK: - TestStoreCoreTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

// MARK: - TestStore Core Tests

@Suite("TestStore Core Tests", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct TestStoreCoreTests {
  @Test("TestStore releases completed dynamic cancellation boundaries")
  func testStoreReleasesCompletedDynamicCancellationBoundaries() async {
    let store = TestStore(reducer: CounterFeature(), initialState: .init())

    for _ in 0..<64 {
      await store.send(.increment) {
        $0.count += 1
      }
      await store.cancelEffects(identifiedBy: EffectID(UUID()))
    }

    #expect(store.retainedCancellationIDCount == 0)
    #expect(
      store.cancellationScopeMetrics
        == .init(
          liveScopes: 0,
          liveInterpreters: 0,
          retainedPotentialIDs: 0,
          pendingCancellationIDs: 0,
          liveExactTokens: 0
        )
    )
    await store.finish()
  }

  @Test("TestStore validates send + receive with deterministic flow")
  func testStoreReceive() async {
    let store = TestStore(
      reducer: AsyncFeature(),
      initialState: .init(),
      // CI can heavily saturate the cooperative executor while multiple suites
      // start together. Keep this basic smoke test tolerant of startup jitter;
      // the stronger 40-iteration test below still validates deterministic
      // first-delivery behavior under the tighter budget.
      effectTimeout: scaledTestDeadline(.seconds(60))
    )

    await store.send(.load) {
      $0.isLoading = true
    }

    await store.receive(._loaded("Hello, InnoFlow")) {
      $0.value = "Hello, InnoFlow"
      $0.isLoading = false
    }

    await store.finish()
  }

  @Test("ActionQueue timeout does not consume actions delivered after timeout")
  func actionQueueTimeoutDoesNotConsumeLaterAction() async {
    let queue = ActionQueue<Int>()

    let timedOut = await queue.next(timeout: .milliseconds(1))
    #expect(timedOut == nil)

    queue.enqueue(42, context: nil)
    let next = await queue.next(timeout: scaledTestDeadline(.seconds(1)))

    #expect(next?.action == 42)
  }

  @Test("ActionQueue returns an action that arrives before timeout")
  func actionQueueReturnsActionBeforeTimeout() async {
    let queue = ActionQueue<Int>()
    let pendingReceive = Task { @MainActor in
      await queue.next(timeout: scaledTestDeadline(.seconds(1)))
    }

    await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
      queue.pendingWaiterCount == 1
    }
    queue.enqueue(7, context: nil)

    let received = await pendingReceive.value
    #expect(received?.action == 7)
  }

  @Test("ActionQueue releases exceptional burst storage without changing FIFO order")
  func actionQueueReleasesExceptionalBurstStorage() {
    let queue = ActionQueue<Int>()
    let expected = Array(0..<10_000)

    for value in expected {
      queue.enqueue(value, context: nil)
    }

    var received: [Int] = []
    while let queuedAction = queue.popBuffered() {
      received.append(queuedAction.action)
    }

    #expect(received == expected)
    #expect(queue.retainedByteEstimate <= testStoreActionQueueRetainedStorageBudget)
  }

  @Test("ActionQueue waiter keeps exact cancellation ownership until filtering")
  func actionQueueWaiterKeepsCancellationOwnership() async throws {
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let id = AnyEffectID(StaticEffectID("waiter-cancellation-ownership"))
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )
    let pending = Task { @MainActor in
      await store.queue.next(timeout: scaledTestDeadline(.seconds(1)))
    }

    await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
      store.queue.pendingWaiterCount == 1
    }
    store.queue.enqueue(.increment, context: context)
    let delivered = try #require(await pending.value)

    await store.cancelEffects(id: id, context: context)

    #expect(delivered.context?.shouldProceed == false)
  }

  @Test("TestStore run effects deliver their first emission deterministically")
  func testStoreRunEffectsDeliverFirstEmissionDeterministically() async {
    for _ in 0..<40 {
      let store = TestStore(
        reducer: AsyncFeature(),
        initialState: .init(),
        effectTimeout: scaledTestDeadline(.seconds(60))
      )

      await store.send(.load) {
        $0.isLoading = true
      }

      await store.receive(._loaded("Hello, InnoFlow")) {
        $0.value = "Hello, InnoFlow"
        $0.isLoading = false
      }

      await store.finish()
    }
  }

  @Test("TestStore async cancellation API prevents pending effect emission")
  func testStoreCancelEffects() async {
    let store = TestStore(reducer: CancellableFeature(), initialState: .init())

    await store.send(.start(1)) {
      $0.requested = 1
    }

    await store.cancelEffects(identifiedBy: "load")
    await store.finish()
  }

  @Test("TestStore drops emissions from cancelled uncooperative effects")
  func testStoreDropsCancelledEffectEmission() async {
    let store = TestStore(
      reducer: UncooperativeCancellableFeature(),
      initialState: .init()
    )

    await store.send(.start)
    await store.cancelEffects(identifiedBy: "uncooperative")
    await store.finish()
  }

  @Test("TestStore outer cancellation reaches nested cancellable run tasks")
  func testStoreOuterCancellationReachesNestedCancellableRunTasks() async {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: NestedCancellableFeature(),
      initialState: .init(),
      clock: clock,
      effectTimeout: scaledTestDeadline(.milliseconds(20))
    )

    await store.send(.start)
    _ = await waitUntilAsync {
      await clock.sleeperCount == 1
    }

    await store.cancelEffects(identifiedBy: "outer-cancellation")
    await clock.advance(by: .milliseconds(100))

    await store.finish(timeout: scaledTestDeadline(.seconds(1)))
  }

  @Test("TestStore drops direct .send actions after a cancellation boundary")
  func testStoreDirectSendDropsAfterCancellationBoundary() async {
    let store = TestStore(
      reducer: DirectSendCancellationBoundaryFeature(),
      initialState: .init(),
      effectTimeout: scaledTestDeadline(.milliseconds(100))
    )

    await store.send(.start)
    await store.finish(timeout: scaledTestDeadline(.seconds(1)))
  }

  @Test("TestStore stops a nested concatenate after its cancellation boundary")
  func testStoreStopsNestedConcatenateAfterCancellationBoundary() async {
    let outerID = AnyEffectID(StaticEffectID("nested-concatenate-outer"))
    let victimID = AnyEffectID(StaticEffectID("nested-concatenate-victim"))
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let sequence = store.nextSequence()
    let effect = EffectTask<CounterFeature.Action>.concatenate(
      .concatenate(
        .cancel(outerID),
        .cancel(victimID)
      ),
      .send(.increment)
    )
    .cancellable(outerID)
    let context = store.makeEffectContext(
      sequence: sequence,
      potentialCancellationIDs: effect.potentialCancellationIDs
    )

    await store.walker.walk(
      effect,
      context: context,
      awaited: true
    )

    #expect(context.cancellationScope?.isCancelled(id: outerID) == true)
    #expect(context.cancellationScope?.isCancelled(id: victimID) == false)
    #expect(await store.popBufferedAction() == nil)
  }

  @Test("TestStore blocks a future cancellable sibling discovered after suspension")
  func testStoreBlocksFutureCancellableSibling() async throws {
    let futureID = AnyEffectID(StaticEffectID("teststore-future-concatenate-sibling"))
    let firstStarted = AsyncTestSignal()
    let releaseFirst = RunStartGate()
    let secondProbe = RunStartGateRaceProbe()
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let effect = EffectTask<CounterFeature.Action>.concatenate(
      .run { _, _ in
        firstStarted.signal()
        await releaseFirst.wait()
      },
      .run { _, _ in
        await secondProbe.markStarted()
      }
      .cancellable(futureID)
    )
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      potentialCancellationIDs: effect.potentialCancellationIDs
    )
    let walkTask = Task { @MainActor in
      await store.walker.walk(effect, context: context, awaited: true)
    }

    try #require(await firstStarted.wait())
    await store.cancelEffects(id: futureID, context: context)
    await releaseFirst.open()
    _ = await walkTask.result

    #expect(await secondProbe.started == 0)
    await store.finish()
  }

  @Test("TestStore blocks an inner cancellable ID discovered after debounce")
  func testStoreBlocksFutureDebouncedCancellationID() async throws {
    let clock = ManualTestClock()
    let timingID = AnyEffectID(StaticEffectID("teststore-future-debounce-timer"))
    let futureID = AnyEffectID(StaticEffectID("teststore-future-debounce-inner"))
    let probe = RunStartGateRaceProbe()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let effect = EffectTask<CounterFeature.Action>.run { _, _ in
      await probe.markStarted()
    }
    .cancellable(futureID)
    .debounce(timingID, for: .seconds(1))
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      potentialCancellationIDs: effect.potentialCancellationIDs
    )

    await store.walker.walk(effect, context: context, awaited: false)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )
    await store.cancelEffects(id: futureID, context: context)
    await clock.advance(by: .seconds(1))
    await store.finish()

    #expect(await probe.started == 0)
  }

  @Test("TestStore trailing throttle retains future cancellation ownership")
  func testStoreTrailingThrottleRetainsFutureCancellationOwnership() async throws {
    let clock = ManualTestClock()
    let timingID = AnyEffectID(StaticEffectID("teststore-future-throttle-timer"))
    let futureID = AnyEffectID(StaticEffectID("teststore-future-throttle-inner"))
    let probe = RunStartGateRaceProbe()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let effect = EffectTask<CounterFeature.Action>.run { _, _ in
      await probe.markStarted()
    }
    .cancellable(futureID)
    .throttle(timingID, for: .seconds(1), leading: false, trailing: true)
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      potentialCancellationIDs: effect.potentialCancellationIDs
    )

    await store.walker.walk(effect, context: context, awaited: false)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )
    await store.cancelEffects(id: futureID, context: context)
    await clock.advance(by: .seconds(1))
    await store.finish()

    #expect(await probe.started == 0)
  }

  @Test("TestStore stale cancellation preserves a newer run sequence")
  func testStoreStaleCancellationPreservesNewerRunSequence() async throws {
    let staleCancellationReady = AsyncTestSignal()
    let releaseStaleCancellation = LateSendGate()
    let staleCancellationApplied = AsyncTestSignal()
    let newerRunReady = AsyncTestSignal()
    let releaseNewerRun = LateSendGate()
    let newerRunFinished = AsyncTestSignal()
    let probe = SequenceCancellationProbe()
    let store = TestStore(
      reducer: SequenceBoundedCancellationFeature(
        staleCancellationReady: staleCancellationReady,
        releaseStaleCancellation: releaseStaleCancellation,
        staleCancellationApplied: staleCancellationApplied,
        newerRunReady: newerRunReady,
        releaseNewerRun: releaseNewerRun,
        newerRunFinished: newerRunFinished,
        probe: probe
      ),
      initialState: .init(),
      effectTimeout: scaledTestDeadline(.seconds(60))
    )

    await store.send(.scheduleStaleCancellation)
    try #require(await staleCancellationReady.wait())

    await store.send(.startNewerRun)
    try #require(await newerRunReady.wait())

    await releaseStaleCancellation.open()
    try #require(await staleCancellationApplied.wait())

    let cancellationID = AnyEffectID(StaticEffectID("sequence-bounded-run"))
    #expect(store.taskIDsByEffectID[cancellationID]?.count == 1)

    await releaseNewerRun.open()
    try #require(await newerRunFinished.wait())

    #expect(await probe.wasCancellationRequested == false)
    await store.finish()
  }

  @Test("TestStore filters stale queued actions at assertion time")
  func testStoreFiltersStaleQueuedActionsAtAssertionTime() async {
    let id = AnyEffectID(StaticEffectID("queued-stale-action"))
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      effectTimeout: scaledTestDeadline(.milliseconds(20))
    )
    let dispatch = FlowTaskTracker()
    _ = dispatch.beginActivity()
    let context = store.effectBoundaries.makeContext(
      sequence: store.nextSequence(),
      cancellationIDs: [id],
      potentialCancellationIDs: [id],
      flowTaskTracker: dispatch
    )

    store.deliverAction(.increment, context: context)
    await drainAsyncWork()
    // Its dispatch is cancelled while the action stays buffered. A later
    // cancellation of the ID by an effect would leave the action receivable,
    // because a Store already reduced it.
    dispatch.cancel()

    await store.assertNoBufferedActions()
    await store.finish()
  }

  @Test("TestStore cancelled run tasks do not start after the gate opens")
  func testStoreCancelledRunTasksDoNotStartAfterGateOpens() async {
    let probe = RunStartGateRaceProbe()
    let store = TestStore(
      reducer: RunStartGateRaceFeature(probe: probe),
      initialState: .init(),
      effectTimeout: scaledTestDeadline(.milliseconds(20))
    )

    await store.send(.start) {
      $0.requested = true
    }
    await store.cancelEffects(identifiedBy: "start-gate-race")
    await drainAsyncWork()

    #expect(await probe.started == 0)
    await store.finish(timeout: scaledTestDeadline(.seconds(1)))
  }

  @Test("TestStore release cancels pending debounce without retaining TestStore")
  func testStoreReleaseCancelsPendingDebounceWithoutRetainingTestStore() async throws {
    let clock = ManualTestClock()
    weak var weakStore: TestStore<DebounceFeature>?

    do {
      var store: TestStore<DebounceFeature>? = TestStore(
        reducer: DebounceFeature(),
        initialState: .init(),
        clock: clock
      )
      store?.exhaustivity = .off
      weakStore = store
      await store?.send(.trigger(1))
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      store = nil
    }

    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(1))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
    #expect(weakStore == nil)
  }

  @Test("TestStore release cancels pending trailing throttle without retaining TestStore")
  func testStoreReleaseCancelsPendingTrailingThrottleWithoutRetainingTestStore() async throws {
    let clock = ManualTestClock()
    weak var weakStore: TestStore<ThrottleTrailingFeature>?

    do {
      var store: TestStore<ThrottleTrailingFeature>? = TestStore(
        reducer: ThrottleTrailingFeature(),
        initialState: .init(),
        clock: clock
      )
      store?.exhaustivity = .off
      weakStore = store
      await store?.send(.trigger(1))
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      store = nil
    }

    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(1))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
    #expect(weakStore == nil)
  }

  @Test("TestStore release breaks awaited trailing throttle composite ownership")
  func testStoreReleaseBreaksAwaitedTrailingThrottleCompositeOwnership() async throws {
    let clock = ManualTestClock()
    weak var weakStore: TestStore<AwaitedTrailingReleaseFeature>?

    do {
      var store: TestStore<AwaitedTrailingReleaseFeature>? = TestStore(
        reducer: AwaitedTrailingReleaseFeature(),
        initialState: .init(),
        clock: clock
      )
      store?.exhaustivity = .off
      weakStore = store
      await store?.send(.start)
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      store = nil
    }

    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(60))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
    #expect(weakStore == nil)
  }

  @Test("TestStore release breaks awaited debounce composite ownership")
  func testStoreReleaseBreaksAwaitedDebounceCompositeOwnership() async throws {
    let clock = ManualTestClock()
    weak var weakStore: TestStore<AwaitedDebounceReleaseFeature>?

    do {
      var store: TestStore<AwaitedDebounceReleaseFeature>? = TestStore(
        reducer: AwaitedDebounceReleaseFeature(),
        initialState: .init(),
        clock: clock
      )
      store?.exhaustivity = .off
      weakStore = store
      await store?.send(.start)
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      store = nil
    }

    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(60))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
    #expect(weakStore == nil)
  }

  @Test("TestStore release breaks awaited run composite ownership")
  func testStoreReleaseBreaksAwaitedRunCompositeOwnership() async throws {
    let clock = ManualTestClock()
    var store: TestStore<AwaitedRunReleaseFeature>? = TestStore(
      reducer: AwaitedRunReleaseFeature(),
      initialState: .init(),
      clock: clock
    )
    store?.exhaustivity = .off
    weak var weakStore: TestStore<AwaitedRunReleaseFeature>?
    weakStore = store

    do {
      await store?.send(.start)
      await store?.receive(._runStarted) {
        $0.runStarted = true
      }
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      #expect(store?.state.runCompleted == false)
      #expect(store?.state.continued == false)
      await store?.assertNoBufferedActions()
    } catch {
      await store?.cancelAllEffects()
      await clock.advance(by: .seconds(60))
      store = nil
      throw error
    }

    store = nil
    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(60))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    #expect(weakStore == nil)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
  }

  @Test(
    "TestStore release is not retained by a post-fire delayed nested effect",
    arguments: PostFireDelayedEffectKind.allCases
  )
  func testStoreReleaseIsNotRetainedByPostFireDelayedNestedEffect(
    kind: PostFireDelayedEffectKind
  ) async throws {
    let clock = ManualTestClock()
    var store: TestStore<PostFireDelayedReleaseFeature>? = TestStore(
      reducer: PostFireDelayedReleaseFeature(kind: kind),
      initialState: .init(),
      clock: clock
    )
    store?.exhaustivity = .off
    weak var weakStore: TestStore<PostFireDelayedReleaseFeature>?
    weakStore = store

    do {
      await store?.send(.start)
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      await clock.advance(by: .seconds(60))
      await store?.receive(._nestedStarted) {
        $0.nestedStarted = true
      }
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      #expect(store?.state.completed == false)
      #expect(store?.state.continued == false)
      await store?.assertNoBufferedActions()
      switch kind {
      case .debounce:
        #expect(store?.debounceTasksByID[kind.outerID] == nil)
      case .trailingThrottle:
        #expect(store?.throttleState.generation(for: kind.outerID) == nil)
      }
    } catch {
      await store?.cancelAllEffects()
      await clock.advance(by: .seconds(60))
      store = nil
      throw error
    }

    store = nil
    let released = await waitUntil {
      weakStore == nil
    }
    if !released {
      await clock.advance(by: .seconds(60))
      await waitUntil {
        weakStore == nil
      }
    }

    #expect(released)
    #expect(weakStore == nil)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
        await clock.sleeperCount == 0
      }
    )
  }

  @Test("TestStore debounce skips stale effects at cancellation boundaries")
  func testStoreDebounceSkipsStaleEffectsAtCancellationBoundaries() async {
    let id = AnyEffectID(StaticEffectID("teststore-stale-debounce"))
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let probe = InstrumentationProbe()
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )

    await store.cancelEffects(id: id, context: context)
    let task = await store.scheduleDebounce(
      EffectTask<CounterFeature.Action>.none,
      id: id,
      interval: .milliseconds(0),
      context: context,
      scope: .init(
        ownerID: id,
        sequence: sequence,
        cancellationContext: context
      ),
      nestedAwaited: true
    ) { _, _, _ in
      probe.record("recursed")
    }
    if let task {
      _ = await task.result
    }

    #expect(probe.events.isEmpty)
  }

  @Test("TestStore debounce forwards unawaited recursion")
  func testStoreDebounceForwardsUnawaitedRecursion() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-debounce-awaited-forwarding"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let sequence = store.nextSequence()
    let didRecurse = AsyncTestSignal()
    let releaseRecursion = RunStartGate()
    let probe = InstrumentationProbe()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )

    let task = try #require(
      await store.scheduleDebounce(
        .none,
        id: id,
        interval: .zero,
        context: context,
        scope: .init(
          ownerID: id,
          sequence: sequence,
          cancellationContext: context
        ),
        nestedAwaited: false
      ) { _, _, awaited in
        probe.record("awaited:\(awaited)")
        didRecurse.signal()
        await releaseRecursion.wait()
      }
    )

    do {
      try #require(await didRecurse.wait())
      #expect(store.debounceTasksByID[id] == nil)
      await releaseRecursion.open()
      _ = await task.result
    } catch {
      await releaseRecursion.open()
      await store.cancelAllEffects()
      throw error
    }

    #expect(probe.events == ["awaited:false"])
    #expect(store.debounceTasksByID[id] == nil)
  }

  @Test("TestStore awaited debounce completes before concatenate continues")
  func testStoreAwaitedDebounceCompletesBeforeConcatenateContinues() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-awaited-debounce"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let debouncedRunStarted = AsyncTestSignal()
    let walkFinished = AsyncTestSignal()
    let releaseDebouncedRun = RunStartGate()
    let effect = EffectTask<CounterFeature.Action>.concatenate(
      .run { send in
        debouncedRunStarted.signal()
        await releaseDebouncedRun.wait()
        await send(.increment)
      }
      .debounce(id, for: .seconds(60)),
      .send(.decrement)
    )
    let sequence = store.nextSequence()
    let walkTask = Task { @MainActor in
      await store.walker.walk(
        effect,
        context: .unmanaged(sequence: sequence),
        awaited: true
      )
      walkFinished.signal()
    }

    do {
      try #require(
        await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(5)) {
          await clock.sleeperCount == 1
        }
      )
      #expect(await store.popBufferedAction() == nil)

      await clock.advance(by: .seconds(60))
      try #require(await debouncedRunStarted.wait())
      #expect(await store.popBufferedAction() == nil)

      await releaseDebouncedRun.open()
      try #require(await walkFinished.wait())
      _ = await walkTask.result

      #expect(await store.popBufferedAction() == .increment)
      #expect(await store.popBufferedAction() == .decrement)
      #expect(await store.popBufferedAction() == nil)
    } catch {
      await releaseDebouncedRun.open()
      await store.cancelAllEffects()
      _ = await walkTask.result
      throw error
    }
  }

  @Test("TestStore awaited trailing throttle completes before concatenate continues")
  func testStoreAwaitedTrailingThrottleCompletesBeforeConcatenateContinues() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-awaited-trailing-throttle"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let trailingRunStarted = AsyncTestSignal()
    let walkFinished = AsyncTestSignal()
    let releaseTrailingRun = RunStartGate()
    let effect = EffectTask<CounterFeature.Action>.concatenate(
      .run { send in
        trailingRunStarted.signal()
        await releaseTrailingRun.wait()
        await send(.increment)
      }
      .throttle(id, for: .zero, leading: false, trailing: true),
      .send(.decrement)
    )
    let sequence = store.nextSequence()
    let walkTask = Task { @MainActor in
      await store.walker.walk(
        effect,
        context: .unmanaged(sequence: sequence),
        awaited: true
      )
      walkFinished.signal()
    }

    do {
      try #require(await trailingRunStarted.wait())

      #expect(await store.popBufferedAction() == nil)

      await releaseTrailingRun.open()
      try #require(await walkFinished.wait())
      _ = await walkTask.result

      #expect(await store.popBufferedAction() == .increment)
      #expect(await store.popBufferedAction() == .decrement)
      #expect(await store.popBufferedAction() == nil)
    } catch {
      await releaseTrailingRun.open()
      await store.cancelAllEffects()
      _ = await walkTask.result
      throw error
    }
  }

  @Test("TestStore awaits late trailing work at the original throttle deadline")
  func testStoreAwaitsLateTrailingWorkAtOriginalThrottleDeadline() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-late-trailing-activation"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let leadingSequence = store.nextSequence()
    let leadingEffect = EffectTask<CounterFeature.Action>.send(.reset)
      .throttle(id, for: .milliseconds(80), leading: true, trailing: false)

    await store.walker.walk(
      leadingEffect,
      context: .unmanaged(sequence: leadingSequence),
      awaited: true
    )

    #expect(await store.popBufferedAction() == .reset)
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )
    let originalSleepRegistrationCount = await clock.sleepRegistrationCount
    let originalActivityToken = try #require(store.throttleActivityTokenByID[id])
    let originalDeadline = try #require(store.throttleState.windowEnd(for: id))

    await clock.advance(by: .milliseconds(30))

    let trailingSequence = store.nextSequence()
    let awaitedEffect = EffectTask<CounterFeature.Action>.concatenate(
      .send(.increment)
        .throttle(id, for: .milliseconds(80), leading: false, trailing: true),
      .send(.decrement)
    )
    let walkCompletion = InstrumentationProbe()
    let walkTask = Task { @MainActor in
      await store.walker.walk(
        awaitedEffect,
        context: .unmanaged(sequence: trailingSequence),
        awaited: true
      )
      walkCompletion.record("finished")
    }

    do {
      try #require(
        await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
          store.throttleState.scope(for: id)?.sequence == trailingSequence
            && store.throttleState.pending(for: id)?.context?.sequence == trailingSequence
        }
      )

      #expect(await clock.sleeperCount == 1)
      #expect(store.throttleState.windowEnd(for: id) == originalDeadline)
      #expect(store.throttleState.scope(for: id)?.sequence == trailingSequence)
      #expect(store.throttleState.pending(for: id)?.context?.sequence == trailingSequence)
      #expect(store.throttleState.pending(for: id)?.requiresAwaitedCompletion == true)
      #expect(store.throttleActivityTokenByID[id] == originalActivityToken)
      #expect(await clock.sleepRegistrationCount == originalSleepRegistrationCount)

      await clock.advance(by: .milliseconds(49))

      #expect(await store.popBufferedAction() == nil)
      #expect(walkCompletion.events.isEmpty)
      #expect(await clock.sleeperCount == 1)
      #expect(store.throttleState.pending(for: id) != nil)

      await clock.advance(by: .milliseconds(1))
      try #require(
        await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
          walkCompletion.events == ["finished"]
        }
      )
      _ = await walkTask.result
    } catch {
      await store.cancelAllEffects()
      await clock.advance(by: .milliseconds(80))
      _ = await walkTask.result
      throw error
    }

    #expect(await store.popBufferedAction() == .increment)
    #expect(await store.popBufferedAction() == .decrement)
    #expect(await store.popBufferedAction() == nil)
    #expect(walkCompletion.events == ["finished"])
    #expect(await clock.sleeperCount == 0)
    #expect(store.throttleState.scope(for: id) == nil)
    #expect(store.throttleState.generation(for: id) == nil)
    #expect(store.throttleState.pending(for: id) == nil)
    #expect(store.throttleState.windowEnd(for: id) == nil)
    #expect(store.throttleState.trailingTask(for: id) == nil)
    #expect(store.throttleActivityTokenByID[id] == nil)
    #expect(store.throttleState.latestAdmissionSequence(for: id) == nil)
  }

  @Test("TestStore expires leading-only throttle state at the window deadline")
  func testStoreExpiresLeadingOnlyThrottleState() async {
    let id = AnyEffectID(StaticEffectID("teststore-leading-only-expiry"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )

    await store.walker.walk(
      EffectTask<CounterFeature.Action>.send(.increment)
        .throttle(id, for: .seconds(60), leading: true, trailing: false),
      context: .unmanaged(sequence: store.nextSequence()),
      awaited: true
    )

    await store.receive(.increment) {
      $0.count = 1
    }
    #expect(store.throttleState.scope(for: id) != nil)
    #expect(store.throttleState.windowEnd(for: id) != nil)
    #expect(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )

    await clock.advance(by: .seconds(60))
    #expect(
      await waitUntil(timeout: .seconds(1), pollInterval: .milliseconds(1)) {
        store.finishActivity.snapshot.activeCount == 0
      }
    )
    #expect(store.throttleState.scope(for: id) == nil)
    #expect(store.throttleState.windowEnd(for: id) == nil)
    #expect(store.throttleState.trailingTask(for: id) == nil)
    #expect(store.throttleState.generation(for: id) == nil)
    #expect(store.throttleState.pending(for: id) == nil)
    #expect(store.throttleState.latestAdmissionSequence(for: id) == nil)
    #expect(store.throttleActivityTokenByID[id] == nil)
    #expect(store.runningTasks.isEmpty)
    #expect(await clock.sleeperCount == 0)
    await store.finish()
  }

  @Test("TestStore active trailing throttle keeps awaited completion after replacement")
  func testStoreActiveTrailingThrottleKeepsAwaitedCompletionAfterReplacement() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-active-awaited-trailing-throttle"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let replacementRunStarted = AsyncTestSignal()
    let walkFinished = AsyncTestSignal()
    let releaseReplacementRun = RunStartGate()
    let firstSequence = store.nextSequence()
    let initialEffect = EffectTask<CounterFeature.Action>.send(.increment)
      .throttle(id, for: .seconds(60), leading: false, trailing: true)

    await store.walker.walk(
      initialEffect,
      context: .unmanaged(sequence: firstSequence),
      awaited: false
    )
    try #require(
      await waitUntilAsync(timeout: .seconds(60), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )

    let awaitedSequence = store.nextSequence()
    let awaitedEffect = EffectTask<CounterFeature.Action>.concatenate(
      .send(.increment)
        .throttle(id, for: .seconds(60), leading: false, trailing: true),
      .send(.decrement)
    )
    let walkTask = Task { @MainActor in
      await store.walker.walk(
        awaitedEffect,
        context: .unmanaged(sequence: awaitedSequence),
        awaited: true
      )
      walkFinished.signal()
    }

    do {
      try #require(
        await waitUntil(timeout: .seconds(60), pollInterval: .milliseconds(1)) {
          store.throttleState.pending(for: id)?.context?.sequence == awaitedSequence
        }
      )
      #expect(store.throttleState.pending(for: id)?.requiresAwaitedCompletion == true)

      let replacementSequence = store.nextSequence()
      let replacementEffect = EffectTask<CounterFeature.Action>.run { send in
        replacementRunStarted.signal()
        await releaseReplacementRun.wait()
        await send(.increment)
      }
      .throttle(id, for: .seconds(60), leading: false, trailing: true)
      await store.walker.walk(
        replacementEffect,
        context: .unmanaged(sequence: replacementSequence),
        awaited: false
      )

      #expect(store.throttleState.pending(for: id)?.context?.sequence == replacementSequence)
      #expect(store.throttleState.pending(for: id)?.requiresAwaitedCompletion == true)

      await clock.advance(by: .seconds(60))
      try #require(await replacementRunStarted.wait())
      #expect(await store.popBufferedAction() == nil)

      await releaseReplacementRun.open()
      try #require(await walkFinished.wait())
      _ = await walkTask.result

      #expect(await store.popBufferedAction() == .increment)
      #expect(await store.popBufferedAction() == .decrement)
      #expect(await store.popBufferedAction() == nil)
    } catch {
      await releaseReplacementRun.open()
      await store.cancelAllEffects()
      await clock.advance(by: .seconds(60))
      _ = await walkTask.result
      throw error
    }
  }

  @Test(
    "TestStore latest trailing throttle survives stale cancellation",
    arguments: StaleThrottleCancellationKind.allCases
  )
  func testStoreLatestTrailingThrottleSurvivesStaleCancellation(
    kind: StaleThrottleCancellationKind
  ) async throws {
    let timingID = AnyEffectID(StaticEffectID("teststore-stale-trailing-owner"))
    let firstOuterID = AnyEffectID(StaticEffectID("teststore-stale-trailing-first-outer"))
    let latestOuterID = AnyEffectID(StaticEffectID("teststore-stale-trailing-latest-outer"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let firstSequence = store.nextSequence()
    let firstEffect = EffectTask<CounterFeature.Action>.send(.increment)
      .throttle(timingID, for: .seconds(60), leading: false, trailing: true)
      .cancellable(firstOuterID)
    let firstContext = store.makeEffectContext(
      sequence: firstSequence,
      potentialCancellationIDs: [timingID, firstOuterID]
    )

    await store.walker.walk(
      firstEffect,
      context: firstContext,
      awaited: false
    )
    try #require(
      await waitUntilAsync(timeout: .seconds(2), pollInterval: .milliseconds(1)) {
        await clock.sleeperCount == 1
      }
    )
    let trailingTask = try #require(store.throttleState.trailingTask(for: timingID))

    let latestSequence = store.nextSequence()
    let latestEffect = EffectTask<CounterFeature.Action>.send(.decrement)
      .throttle(timingID, for: .seconds(60), leading: false, trailing: true)
      .cancellable(latestOuterID)
    let latestContext = store.makeEffectContext(
      sequence: latestSequence,
      potentialCancellationIDs: [timingID, latestOuterID]
    )
    await store.walker.walk(
      latestEffect,
      context: latestContext,
      awaited: false
    )

    #expect(store.throttleState.scope(for: timingID)?.sequence == latestSequence)
    #expect(store.throttleState.pending(for: timingID)?.context?.sequence == latestSequence)
    let activityToken = try #require(store.throttleActivityTokenByID[timingID])
    #expect(store.runningTasks[activityToken]?.sequence == latestSequence)
    #expect(store.taskIDsByEffectID[firstOuterID]?.contains(activityToken) != true)
    #expect(store.taskIDsByEffectID[latestOuterID]?.contains(activityToken) == true)

    switch kind {
    case .effectID:
      await store.cancelEffects(id: firstOuterID, context: latestContext)
    case .allEffects:
      store.markCancelledAll(upTo: firstSequence)
      store.cancelAllEffectsSynchronously(upTo: firstSequence)
    }

    #expect(trailingTask.isCancelled == false)
    #expect(store.throttleState.scope(for: timingID)?.sequence == latestSequence)

    await clock.advance(by: .seconds(60))
    _ = await trailingTask.result

    await store.receive(.decrement) {
      $0.count = -1
    }
    await store.assertNoBufferedActions()
    await store.finish()
    #expect(store.finishActivity.snapshot.activeCount == 0)
    #expect(store.throttleActivityTokenByID[timingID] == nil)
    #expect(store.runningTasks.isEmpty)
    #expect(store.taskIDsByEffectID[firstOuterID] == nil)
    #expect(store.taskIDsByEffectID[latestOuterID] == nil)
    #expect(store.taskIDsByEffectID[timingID] == nil)
  }

  @Test("TestStore debounce replaces equal sequences and preserves newer work from stale calls")
  func testStoreDebounceSequenceOwnership() async throws {
    let debounceID = AnyEffectID(StaticEffectID("teststore-sequence-debounce"))
    let outerID = AnyEffectID(StaticEffectID("teststore-sequence-debounce-outer"))
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: clock
    )
    let olderSequence = store.nextSequence()
    let newerSequence = store.nextSequence()
    let newerContext = store.makeEffectContext(
      sequence: newerSequence,
      cancellationIDs: [outerID, debounceID],
      potentialCancellationIDs: [outerID, debounceID]
    )
    let newerScope = DelayedEffectScope(
      ownerID: debounceID,
      inheritedCancellationIDs: [outerID],
      sequence: newerSequence,
      cancellationContext: newerContext
    )

    await store.scheduleDebounce(
      .none,
      id: debounceID,
      interval: .seconds(60),
      context: newerContext,
      scope: newerScope,
      nestedAwaited: false
    ) { _, _, _ in }
    let first = try #require(store.debounceTasksByID[debounceID])
    let firstTask = try #require(first.task)

    await store.scheduleDebounce(
      .none,
      id: debounceID,
      interval: .seconds(60),
      context: newerContext,
      scope: newerScope,
      nestedAwaited: false
    ) { _, _, _ in }
    let replacement = try #require(store.debounceTasksByID[debounceID])
    let replacementTask = try #require(replacement.task)

    #expect(firstTask.isCancelled)
    #expect(replacement.generation > first.generation)
    #expect(replacementTask.isCancelled == false)

    let olderContext = store.makeEffectContext(
      sequence: olderSequence,
      cancellationIDs: [outerID, debounceID],
      potentialCancellationIDs: [outerID, debounceID]
    )
    let olderScope = DelayedEffectScope(
      ownerID: debounceID,
      inheritedCancellationIDs: [outerID],
      sequence: olderSequence,
      cancellationContext: olderContext
    )
    await store.scheduleDebounce(
      .none,
      id: debounceID,
      interval: .seconds(60),
      context: olderContext,
      scope: olderScope,
      nestedAwaited: false
    ) { _, _, _ in }

    #expect(store.debounceTasksByID[debounceID]?.generation == replacement.generation)
    #expect(replacementTask.isCancelled == false)

    await store.cancelEffects(id: outerID, context: newerContext)

    #expect(replacementTask.isCancelled)
    #expect(store.debounceTasksByID[debounceID] == nil)
    _ = await firstTask.result
    _ = await replacementTask.result
  }

  @Test("TestStore debounce cancellation does not clear unrelated throttle state")
  func testStoreDebounceCancellationPreservesThrottleState() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-debounce-throttle-isolation"))
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )
    let scope = DelayedEffectScope(
      ownerID: id,
      sequence: sequence,
      cancellationContext: context
    )

    await store.scheduleDebounce(
      .none,
      id: id,
      interval: .seconds(60),
      context: context,
      scope: scope,
      nestedAwaited: false
    ) { _, _, _ in }
    let trackedDebounce = try #require(store.debounceTasksByID[id])
    let debounceTask = try #require(trackedDebounce.task)

    #expect(store.throttleState.beginAdmission(scope))
    #expect(store.throttleState.admit(scope))
    #expect(store.throttleState.setScope(scope))
    store.throttleState.endAdmission(for: id)
    store.throttleState.setWindowEnd(ContinuousClock().now, for: id)
    store.throttleState.storePending(.none, context: nil, for: id)
    let throttleGeneration = store.throttleState.nextGeneration(for: id)
    let hold = RunStartGate()
    let throttleTask = Task<Void, Never> { await hold.wait() }
    store.throttleState.setTrailingTask(throttleTask, for: id)
    #expect(throttleGeneration == trackedDebounce.generation)

    debounceTask.cancel()
    _ = await debounceTask.result

    #expect(store.debounceTasksByID[id] == nil)
    #expect(store.throttleState.scope(for: id)?.sequence == sequence)
    #expect(store.throttleState.generation(for: id) == throttleGeneration)
    #expect(store.throttleState.pending(for: id) != nil)
    #expect(throttleTask.isCancelled == false)

    store.throttleState.clearAll()
    await hold.open()
    _ = await throttleTask.result
  }

  @Test("TestStore stale outer cancellation preserves newer inner debounce")
  func testStoreStaleOuterCancellationPreservesNewerInnerDebounce() async throws {
    let debounceID = AnyEffectID(StaticEffectID("teststore-outer-inner-debounce"))
    let outerID = AnyEffectID(StaticEffectID("teststore-outer-inner-cancellation"))
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: ManualTestClock()
    )
    let staleSequence = store.nextSequence()
    let newerSequence = store.nextSequence()
    let staleContext = store.makeEffectContext(
      sequence: staleSequence,
      cancellationIDs: [outerID],
      potentialCancellationIDs: [outerID]
    )
    let context = store.makeEffectContext(
      sequence: newerSequence,
      cancellationIDs: [outerID, debounceID],
      potentialCancellationIDs: [outerID, debounceID]
    )
    let scope = DelayedEffectScope(
      ownerID: debounceID,
      inheritedCancellationIDs: [outerID],
      sequence: newerSequence,
      cancellationContext: context
    )

    await store.scheduleDebounce(
      .none,
      id: debounceID,
      interval: .seconds(60),
      context: context,
      scope: scope,
      nestedAwaited: false
    ) { _, _, _ in }
    let task = try #require(store.debounceTasksByID[debounceID]?.task)

    await store.cancelEffects(id: outerID, context: staleContext)

    #expect(task.isCancelled == false)
    #expect(store.debounceTasksByID[debounceID]?.scope.sequence == newerSequence)

    await store.cancelEffects(id: outerID, context: context)

    #expect(task.isCancelled)
    #expect(store.debounceTasksByID[debounceID] == nil)
    _ = await task.result
  }

  @Test("TestStore trailing throttle skips stale effects at cancellation boundaries")
  func testStoreTrailingThrottleSkipsStaleEffectsAtCancellationBoundaries() async {
    let id = AnyEffectID(StaticEffectID("teststore-stale-throttle"))
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let probe = InstrumentationProbe()
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )

    await store.cancelEffects(id: id, context: context)
    store.throttleState.storePending(
      EffectTask<CounterFeature.Action>.none, context: context, for: id)
    store.scheduleTrailingDrain(
      for: id,
      interval: .milliseconds(0),
      schedulingContext: context,
      awaited: false
    ) { _, _, _ in
      probe.record("recursed")
    }

    await waitUntil {
      store.throttleState.pending(for: id) == nil
    }

    #expect(probe.events.isEmpty)
  }

  @Test("TestStore trailing throttle cancellation clears its delayed state")
  func testStoreTrailingThrottleCancellationClearsState() async throws {
    let id = AnyEffectID(StaticEffectID("teststore-trailing-cancellation-cleanup"))
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let sequence = store.nextSequence()
    let context = store.makeEffectContext(
      sequence: sequence,
      cancellationIDs: [id],
      potentialCancellationIDs: [id]
    )
    let scope = DelayedEffectScope(
      ownerID: id,
      sequence: sequence,
      cancellationContext: context
    )

    #expect(store.throttleState.beginAdmission(scope))
    #expect(store.throttleState.admit(scope))
    #expect(store.throttleState.setScope(scope))
    store.throttleState.endAdmission(for: id)
    store.throttleState.setWindowEnd(ContinuousClock().now, for: id)
    store.throttleState.storePending(
      .none,
      context: context,
      for: id
    )
    store.scheduleTrailingDrain(
      for: id,
      interval: .seconds(60),
      schedulingContext: context,
      awaited: false
    ) { _, _, _ in }
    let trailingTask = try #require(store.throttleState.trailingTask(for: id))

    trailingTask.cancel()
    _ = await trailingTask.result

    #expect(store.throttleState.scope(for: id) == nil)
    #expect(store.throttleState.generation(for: id) == nil)
    #expect(store.throttleState.pending(for: id) == nil)
    #expect(store.throttleState.windowEnd(for: id) == nil)
    #expect(store.throttleState.trailingTask(for: id) == nil)
  }

  @Test("TestStore throttle cleanup honors inherited ID effective boundaries")
  func testStoreThrottleCleanupHonorsInheritedIDEffectiveBoundaries() async {
    let store = TestStore(reducer: CounterFeature(), initialState: .init())
    let outerID = AnyEffectID(StaticEffectID("teststore-throttle-outer"))
    let effectiveID = AnyEffectID(StaticEffectID("teststore-throttle-effective"))
    let newerID = AnyEffectID(StaticEffectID("teststore-throttle-newer"))
    let staleSequence = store.nextSequence()
    let effectiveSequence = store.nextSequence()
    let newerSequence = store.nextSequence()
    let effectiveContext = store.makeEffectContext(
      sequence: effectiveSequence,
      cancellationIDs: [outerID, effectiveID],
      potentialCancellationIDs: [outerID, effectiveID]
    )
    let newerContext = store.makeEffectContext(
      sequence: newerSequence,
      cancellationIDs: [outerID, newerID],
      potentialCancellationIDs: [outerID, newerID]
    )
    let hold = RunStartGate()
    let effectiveTask = Task<Void, Never> { await hold.wait() }
    let newerTask = Task<Void, Never> { await hold.wait() }
    let effectiveScope = DelayedEffectScope(
      ownerID: effectiveID,
      inheritedCancellationIDs: [outerID],
      sequence: effectiveSequence,
      cancellationContext: effectiveContext
    )
    let newerScope = DelayedEffectScope(
      ownerID: newerID,
      inheritedCancellationIDs: [outerID],
      sequence: newerSequence,
      cancellationContext: newerContext
    )

    #expect(store.throttleState.beginAdmission(effectiveScope))
    #expect(store.throttleState.admit(effectiveScope))
    #expect(store.throttleState.setScope(effectiveScope))
    store.throttleState.endAdmission(for: effectiveID)
    _ = store.throttleState.nextGeneration(for: effectiveID)
    store.throttleState.setTrailingTask(effectiveTask, for: effectiveID)

    #expect(store.throttleState.beginAdmission(newerScope))
    #expect(store.throttleState.admit(newerScope))
    #expect(store.throttleState.setScope(newerScope))
    store.throttleState.endAdmission(for: newerID)
    _ = store.throttleState.nextGeneration(for: newerID)
    store.throttleState.setTrailingTask(newerTask, for: newerID)

    store.markCancelled(id: outerID, upTo: effectiveSequence)
    await store.cancelEffects(
      id: outerID,
      context: store.makeEffectContext(sequence: staleSequence)
    )

    #expect(effectiveTask.isCancelled)
    #expect(newerTask.isCancelled == false)
    #expect(store.throttleState.scope(for: effectiveID) == nil)
    #expect(store.throttleState.scope(for: newerID)?.sequence == newerSequence)

    await store.cancelEffects(id: outerID, context: newerContext)

    #expect(newerTask.isCancelled)
    await hold.open()
    _ = await effectiveTask.result
    _ = await newerTask.result
  }

  @Test("TestStore delayed cancel-all honors effective global boundaries")
  func testStoreDelayedCancelAllHonorsEffectiveGlobalBoundaries() async throws {
    let effectiveDebounceID = AnyEffectID(StaticEffectID("teststore-global-debounce-effective"))
    let newerDebounceID = AnyEffectID(StaticEffectID("teststore-global-debounce-newer"))
    let effectiveThrottleID = AnyEffectID(StaticEffectID("teststore-global-throttle-effective"))
    let newerThrottleID = AnyEffectID(StaticEffectID("teststore-global-throttle-newer"))
    let store = TestStore(
      reducer: CounterFeature(),
      initialState: .init(),
      clock: ManualTestClock()
    )
    let staleSequence = store.nextSequence()
    let effectiveSequence = store.nextSequence()
    let newerSequence = store.nextSequence()
    let effectiveContext = store.makeEffectContext(
      sequence: effectiveSequence,
      cancellationIDs: [effectiveDebounceID],
      potentialCancellationIDs: [effectiveDebounceID]
    )
    let newerContext = store.makeEffectContext(
      sequence: newerSequence,
      cancellationIDs: [newerDebounceID],
      potentialCancellationIDs: [newerDebounceID]
    )
    let hold = RunStartGate()
    let effectiveThrottleTask = Task<Void, Never> { await hold.wait() }
    let newerThrottleTask = Task<Void, Never> { await hold.wait() }

    await store.scheduleDebounce(
      .none,
      id: effectiveDebounceID,
      interval: .seconds(60),
      context: effectiveContext,
      scope: .init(
        ownerID: effectiveDebounceID,
        sequence: effectiveSequence,
        cancellationContext: effectiveContext
      ),
      nestedAwaited: false
    ) { _, _, _ in }
    let effectiveDebounceTask = try #require(
      store.debounceTasksByID[effectiveDebounceID]?.task
    )

    await store.scheduleDebounce(
      .none,
      id: newerDebounceID,
      interval: .seconds(60),
      context: newerContext,
      scope: .init(
        ownerID: newerDebounceID,
        sequence: newerSequence,
        cancellationContext: newerContext
      ),
      nestedAwaited: false
    ) { _, _, _ in }
    let newerDebounceTask = try #require(store.debounceTasksByID[newerDebounceID]?.task)

    let effectiveThrottleScope = DelayedEffectScope(
      ownerID: effectiveThrottleID,
      sequence: effectiveSequence,
      cancellationContext: effectiveContext
    )
    #expect(store.throttleState.beginAdmission(effectiveThrottleScope))
    #expect(store.throttleState.admit(effectiveThrottleScope))
    #expect(store.throttleState.setScope(effectiveThrottleScope))
    store.throttleState.endAdmission(for: effectiveThrottleID)
    _ = store.throttleState.nextGeneration(for: effectiveThrottleID)
    store.throttleState.setTrailingTask(effectiveThrottleTask, for: effectiveThrottleID)

    let newerThrottleScope = DelayedEffectScope(
      ownerID: newerThrottleID,
      sequence: newerSequence,
      cancellationContext: newerContext
    )
    #expect(store.throttleState.beginAdmission(newerThrottleScope))
    #expect(store.throttleState.admit(newerThrottleScope))
    #expect(store.throttleState.setScope(newerThrottleScope))
    store.throttleState.endAdmission(for: newerThrottleID)
    _ = store.throttleState.nextGeneration(for: newerThrottleID)
    store.throttleState.setTrailingTask(newerThrottleTask, for: newerThrottleID)

    store.markCancelledAll(upTo: effectiveSequence)
    store.cancelAllEffectsSynchronously(upTo: staleSequence)

    #expect(effectiveDebounceTask.isCancelled)
    #expect(effectiveThrottleTask.isCancelled)
    #expect(store.debounceTasksByID[effectiveDebounceID] == nil)
    #expect(store.throttleState.scope(for: effectiveThrottleID) == nil)
    #expect(newerDebounceTask.isCancelled == false)
    #expect(newerThrottleTask.isCancelled == false)
    #expect(store.debounceTasksByID[newerDebounceID]?.scope.sequence == newerSequence)
    #expect(store.throttleState.scope(for: newerThrottleID)?.sequence == newerSequence)

    store.cancelAllEffectsSynchronously(upTo: newerSequence)

    #expect(newerDebounceTask.isCancelled)
    #expect(newerThrottleTask.isCancelled)
    await hold.open()
    _ = await effectiveDebounceTask.result
    _ = await newerDebounceTask.result
    _ = await effectiveThrottleTask.result
    _ = await newerThrottleTask.result
  }

  @Test("TestStore repeated cancellation stress keeps queue clean")
  func testStoreCancellationStress() async {
    let store = TestStore(
      reducer: UncooperativeCancellableFeature(),
      initialState: .init()
    )
    let iterations = isHeavyStressEnabled ? 1_000 : 120

    for _ in 0..<iterations {
      await store.send(.start)
      await store.cancelEffects(identifiedBy: "uncooperative")
    }

    await store.finish(timeout: scaledTestDeadline(.seconds(5)))
  }

  @Test("TestStore diff renderer reports nested paths")
  func stateDiffRenderer() {
    struct NestedState: Equatable, Sendable {
      var phase = "loading"
      var items = [Item(title: "Draft"), Item(title: "Draft")]

      struct Item: Equatable, Sendable {
        var title: String
      }
    }

    let diff = renderStateDiff(
      expected: NestedState(phase: "loaded", items: [.init(title: "Draft"), .init(title: "Done")]),
      actual: NestedState(phase: "loading", items: [.init(title: "Draft"), .init(title: "Draft")])
    )

    #expect(diff?.contains("phase: expected \"loaded\", actual \"loading\"") == true)
    #expect(diff?.contains("items[1].title: expected \"Done\", actual \"Draft\"") == true)
  }

  @Test("TestStore diff renderer uses the default 12-line cap")
  func stateDiffRendererUsesDefaultCap() {
    let diff = renderStateDiff(
      expected: Array(0..<20),
      actual: Array(100..<120)
    )

    // Twelve differences, then a line that says more were cut.
    let lines = diff?.split(separator: "\n").map(String.init) ?? []
    #expect(lines.count == 13)
    #expect(lines.dropLast().allSatisfy { $0.hasPrefix("[") })
    #expect(lines.last?.hasPrefix("… more differences not shown (limit 12;") == true)
  }

  @Test("TestStore diff renderer returns nil when lineLimit is non-positive")
  func stateDiffRendererNilForNonPositiveLineLimit() {
    let diff = renderStateDiff(
      expected: [1, 2, 3],
      actual: [4, 5, 6],
      lineLimit: 0
    )

    #expect(diff == nil)
  }

  @Test("TestStore diff renderer uses stable summary output for sets")
  func stateDiffRendererUsesStableSetSummary() {
    let diff = renderStateDiff(
      expected: Set(["beta", "alpha"]),
      actual: Set(["gamma", "alpha"])
    )

    #expect(diff == #"state: expected Set(["alpha", "beta"]), actual Set(["alpha", "gamma"])"#)
  }

  @Test("TestStore diff renderer treats reordered dictionaries as equal")
  func stateDiffRendererIgnoresDictionaryInsertionOrder() {
    let expected = ["alpha": 1, "beta": 2]
    let actual = Dictionary(uniqueKeysWithValues: [("beta", 2), ("alpha", 1)])

    let diff = renderStateDiff(expected: expected, actual: actual)

    #expect(diff == nil)
  }

  @Test("TestStore diff line limit resolves env and explicit overrides")
  func testStoreDiffLineLimitResolution() {
    #expect(
      resolveDiffLineLimit(
        explicit: nil,
        environment: [testStoreDiffLineLimitEnvironmentKey: "18"]
      ) == 18
    )
    #expect(
      resolveDiffLineLimit(
        explicit: 5,
        environment: [testStoreDiffLineLimitEnvironmentKey: "18"]
      ) == 5
    )
    #expect(
      resolveDiffLineLimit(
        explicit: 0,
        environment: [testStoreDiffLineLimitEnvironmentKey: "18"]
      ) == 0
    )
    #expect(
      resolveDiffLineLimit(
        explicit: nil,
        environment: [testStoreDiffLineLimitEnvironmentKey: "0"]
      ) == 0
    )
    #expect(
      resolveDiffLineLimit(
        explicit: nil,
        environment: [testStoreDiffLineLimitEnvironmentKey: "-3"]
      ) == defaultStateDiffLineLimit
    )
    #expect(
      resolveDiffLineLimit(
        explicit: nil,
        environment: [testStoreDiffLineLimitEnvironmentKey: "abc"]
      ) == defaultStateDiffLineLimit
    )
  }

  @Test("ScopedTestStore inherits the resolved parent diff line limit")
  func scopedTestStoreInheritsParentDiffLimit() {
    let store = TestStore(
      reducer: ScopedTestHarnessFeature(),
      initialState: .init(),
      diffLineLimit: 3
    )
    let child = store.scope(state: \.child, action: ScopedTestHarnessFeature.Action.childCasePath)

    #expect(store.resolvedDiffLineLimit == 3)
    #expect(child.resolvedDiffLineLimit == 3)
  }

  @Test("TestStore phase helper ignores same-phase actions and validates legal transitions")
  func testStorePhaseHelperSamePhase() async {
    let store = TestStore(reducer: ValidatedPhaseReducer(), initialState: .init())

    await store.send(.noop, tracking: \.phase, through: ValidatedPhaseReducer.graph)
    await store.send(.load, tracking: \.phase, through: ValidatedPhaseReducer.graph) {
      $0.phase = .loading
    }
    await store.send(.finish, tracking: \.phase, through: ValidatedPhaseReducer.graph) {
      $0.phase = .loaded
    }
  }

  @Test("PhaseMap applies basic and payload-aware transitions through the testing helper")
  func phaseMapBasicAndPayloadAwareTransitions() async {
    let map: PhaseMap<PhaseMapHarness.State, PhaseMapHarness.Action, PhaseMapHarness.State.Phase> =
      PhaseMapHarness.phaseMap
    let store = TestStore(reducer: PhaseMapHarness(), initialState: .init())

    await store.send(.load, through: map) {
      $0.phase = .loading
      $0.errorMessage = nil
    }

    await store.send(.loaded([1, 2, 3]), through: map) {
      $0.phase = .loaded
      $0.values = [1, 2, 3]
      $0.errorMessage = nil
    }
  }

  @Test("PhaseMap ignores unmatched actions and source phases")
  func phaseMapIgnoresUnmatchedTransitions() async {
    let map: PhaseMap<PhaseMapHarness.State, PhaseMapHarness.Action, PhaseMapHarness.State.Phase> =
      PhaseMapHarness.phaseMap
    let store = TestStore(reducer: PhaseMapHarness(), initialState: .init())

    await store.send(.noop, through: map)
    #expect(store.state.phase == .idle)

    await store.send(.loaded([42]), through: map) {
      $0.values = [42]
      $0.errorMessage = nil
    }
    #expect(store.state.phase == .idle)
  }

  @Test("PhaseMap guard uses post-reduce state for conditional targets")
  func phaseMapGuardUsesPostReduceState() async {
    let map: PhaseMap<PhaseMapHarness.State, PhaseMapHarness.Action, PhaseMapHarness.State.Phase> =
      PhaseMapHarness.phaseMap
    let store = TestStore(
      reducer: PhaseMapHarness(),
      initialState: .init(phase: .failed, values: [], errorMessage: "boom")
    )

    await store.send(.replaceAndDismiss([7]), through: map) {
      $0.phase = .loaded
      $0.values = [7]
      $0.errorMessage = nil
    }
  }

  @Test("PhaseMap treats nil or same-phase guard results as no-op transitions")
  func phaseMapGuardNoOps() async {
    let map: PhaseMap<PhaseMapHarness.State, PhaseMapHarness.Action, PhaseMapHarness.State.Phase> =
      PhaseMapHarness.phaseMap
    let store = TestStore(
      reducer: PhaseMapHarness(),
      initialState: .init(phase: .failed, values: [1], errorMessage: "boom")
    )

    await store.send(.maybeRecover(false), through: map)
    #expect(store.state.phase == .failed)

    await store.send(.replaceAndDismiss([]), through: map) {
      $0.phase = .idle
      $0.values = []
      $0.errorMessage = nil
    }
  }

  @Test("PhaseMap diagnostics exposes direct phase mutation events")
  func phaseMapDiagnosticsReportsDirectMutation() {
    enum Phase: Equatable, Hashable, Sendable {
      case idle
      case loaded
      case failed
    }
    struct State: Equatable, Sendable {
      var phase: Phase = .idle
    }
    enum Action: Equatable, Sendable {
      case load
    }

    let probe = InstrumentationProbe()
    let diagnostics = PhaseMapDiagnostics<Action, Phase> { violation in
      if case .directPhaseMutation(
        action: _,
        previousPhase: let previousPhase,
        postReducePhase: let postReducePhase
      ) = violation {
        probe.record("direct:\(previousPhase):\(postReducePhase)")
      }
    }

    diagnostics.report(
      .directPhaseMutation(action: .load, previousPhase: .idle, postReducePhase: .failed)
    )

    #expect(probe.events == ["direct:idle:failed"])
  }

  @Test("PhaseMap diagnostics can be attached without changing legal transitions")
  func phaseMapDiagnosticsPreservesLegalTransitionSemantics() {
    enum Phase: Equatable, Hashable, Sendable {
      case idle
      case loaded
    }
    struct State: Equatable, Sendable {
      var phase: Phase = .idle
    }
    enum Action: Equatable, Sendable {
      case load
    }

    let probe = InstrumentationProbe()
    let map: PhaseMap<State, Action, Phase> = PhaseMap(
      \State.phase,
      diagnostics: .init { _ in
        probe.record("violation")
      }
    ) {
      From(.idle) {
        On(.load, to: .loaded)
      }
    }
    let reducer = Reduce<State, Action, Never> { _, action in
      switch action {
      case .load:
        return .none
      }
    }
    .phaseMap(map)

    var state = State()
    _ = reducer.reduce(into: &state, action: Action.load)

    #expect(state.phase == .loaded)
    #expect(probe.events.isEmpty)
  }

  @Test("PhaseMap diagnostics reports undeclared dynamic targets")
  func phaseMapDiagnosticsReportsUndeclaredTarget() {
    enum Phase: Equatable, Hashable, Sendable {
      case idle
      case loaded
      case failed
    }
    struct State: Equatable, Sendable {
      var phase: Phase = .idle
      var reducerWork = 0
    }
    enum Action: Equatable, Sendable {
      case load
    }

    let probe = InstrumentationProbe()
    let diagnostics = PhaseMapDiagnostics<Action, Phase> { violation in
      if case .undeclaredTarget(
        action: _,
        sourcePhase: let sourcePhase,
        target: let target,
        declaredTargets: let declaredTargets
      ) = violation {
        probe.record("undeclared:\(sourcePhase):\(target):\(declaredTargets.contains(.loaded))")
      }
    }

    diagnostics.report(
      .undeclaredTarget(
        action: .load,
        sourcePhase: .idle,
        target: .failed,
        declaredTargets: [.loaded]
      )
    )

    #expect(probe.events == ["undeclared:idle:failed:true"])
  }

  @Test("PhaseMap uses declared ordering when multiple transitions match")
  func phaseMapFirstMatchWins() async {
    let map:
      PhaseMap<
        PhaseMapOrderingHarness.State, PhaseMapOrderingHarness.Action,
        PhaseMapOrderingHarness.State.Phase
      > = PhaseMapOrderingHarness.phaseMap
    let store = TestStore(reducer: PhaseMapOrderingHarness(), initialState: .init())

    await store.send(.advance, through: map) {
      $0.phase = .first
    }
  }

  @Test("PhaseMap preserves ordering across separate rule blocks for the same source phase")
  func phaseMapPreservesOrderingAcrossSeparateRuleBlocks() async {
    struct Harness: Reducer {
      struct State: Equatable, Sendable, DefaultInitializable {
        enum Phase: Equatable, Hashable, Sendable {
          case idle
          case first
          case second
        }

        var phase: Phase = .idle
      }

      enum Action: Equatable, Sendable {
        case advance
      }

      static var phaseMap: PhaseMap<State, Action, State.Phase> {
        PhaseMap(\State.phase) {
          From(.idle) {
            On(.advance, to: .first)
          }
          From(.idle) {
            On(where: { $0 == .advance }, targets: [.second]) { _, _ in .second }
          }
        }
      }

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        Reduce<State, Action, Never> { _, _ in .none }
          .phaseMap(Self.phaseMap)
          .reduce(into: &state, action: action)
      }
    }

    let store = TestStore(reducer: Harness(), initialState: .init())

    await store.send(.advance, through: Harness.phaseMap) {
      $0.phase = .first
    }
    await store.finish()
  }

  @Test("PhaseMap derivedGraph can be validated with existing graph helpers")
  func phaseMapDerivedGraphValidation() {
    let graph: PhaseTransitionGraph<PhaseMapHarness.State.Phase> = PhaseMapHarness.phaseGraph
    assertValidGraph(
      graph,
      allPhases: [.idle, .loading, .loaded, .failed],
      root: .idle
    )
    #expect(graph.successors(from: .failed) == [.idle, .loaded])
  }

  @Test("PhaseMap derivedGraph infers the root for an acyclic topology")
  func phaseMapDerivedGraphInfersRootWhenUnambiguous() {
    let acyclicMap = PhaseMap<
      PhaseMapHarness.State, PhaseMapHarness.Action, PhaseMapHarness.State.Phase
    >(\.phase) {
      From(.idle) {
        On(.load, to: .loading)
      }
      From(.loading) {
        On(PhaseMapHarness.loadedCasePath, to: .loaded)
        On(PhaseMapHarness.failedCasePath, to: .failed)
      }
    }

    // `.idle` is the only source phase that never appears as a target, so
    // the root-inferring overload must validate without an explicit root.
    let report = acyclicMap.derivedGraph.validationReport(
      allPhases: [.idle, .loading],
      terminalPhases: [.loaded, .failed]
    )
    #expect(report.issues.isEmpty)
    #expect(report.unreachable.isEmpty)
  }

  @Test("PhaseMap derivedGraph(root:) supplies the root for cyclic topologies")
  func phaseMapDerivedGraphExplicitRootForCyclicTopology() {
    let allPhases: Set<PhaseMapHarness.State.Phase> = [.idle, .loading, .loaded, .failed]

    // The harness map cycles back into `.idle` (failed → idle) and
    // `.loading` (loaded → loading), so no unambiguous entry phase exists
    // and the root-inferring overload reports `.missingRoot`.
    let inferred = PhaseMapHarness.phaseMap.derivedGraph.validationReport(allPhases: allPhases)
    #expect(inferred.issues == [.missingRoot])

    let rooted = PhaseMapHarness.phaseMap.derivedGraph(root: .idle)
    let report = rooted.validationReport(allPhases: allPhases)
    #expect(report.issues.isEmpty)
    #expect(report.unreachable.isEmpty)
  }

  @Test("PhaseMap opt-in validation reports clean coverage when expected triggers are declared")
  func phaseMapValidationReportCoveredTriggers() {
    let report = PhaseMapHarness.phaseMap.validationReport(
      expectedTriggersByPhase: [
        .idle: [
          .action(.load)
        ],
        .loading: [
          .casePath(PhaseMapHarness.loadedCasePath, label: "loaded", sample: [1, 2, 3]),
          .casePath(PhaseMapHarness.failedCasePath, label: "failed", sample: "boom"),
        ],
        .failed: [
          .casePath(
            PhaseMapHarness.replaceAndDismissCasePath, label: "replaceAndDismiss", sample: [7]),
          .casePath(PhaseMapHarness.maybeRecoverCasePath, label: "maybeRecover", sample: true),
        ],
      ]
    )

    #expect(report.isEmpty)
    #expect(report.missingTriggers.isEmpty)
  }

  @Test("PhaseMap strict validation throws when a declared contract is incomplete")
  func phaseMapStrictValidationThrowsForIncompleteContract() {
    #expect(throws: PhaseMapValidationError<PhaseMapHarness.State.Phase>.self) {
      try PhaseMapHarness.phaseMap.requireComplete(
        expectedTriggersByPhase: [
          .idle: [
            .action(.noop, label: "noop")
          ]
        ]
      )
    }
  }

  @Test("PhaseTransitionGraph exports deterministic Mermaid and DOT diagrams")
  func phaseTransitionGraphExportsDiagrams() {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
      case loaded
    }

    let graph = PhaseTransitionGraph<Phase>.linear(.idle, .loading, .loaded)

    #expect(graph.mermaidDiagram() == graph.mermaidDiagram())
    #expect(graph.mermaidDiagram().contains("stateDiagram-v2"))
    #expect(graph.mermaidDiagram().contains("idle"))
    #expect(graph.mermaidDiagram().contains("-->"))
    #expect(graph.dotGraph(name: "Load flow").contains("digraph \"Load flow\""))
    #expect(graph.dotGraph().contains("->"))
  }

  @Test("PhaseMap testing helper asserts clean coverage for expected triggers")
  func phaseMapTestingHelperAssertsCoverage() {
    let report = assertPhaseMapCovers(
      PhaseMapHarness.phaseMap,
      expectedTriggersByPhase: [
        .idle: [
          .action(.load)
        ],
        .loading: [
          .casePath(PhaseMapHarness.loadedCasePath, label: "loaded", sample: [1, 2, 3]),
          .casePath(PhaseMapHarness.failedCasePath, label: "failed", sample: "boom"),
        ],
        .failed: [
          .casePath(
            PhaseMapHarness.replaceAndDismissCasePath,
            label: "replaceAndDismiss",
            sample: [7]
          ),
          .casePath(PhaseMapHarness.maybeRecoverCasePath, label: "maybeRecover", sample: true),
        ],
      ]
    )

    #expect(report.isEmpty)
    #expect(report.missingTriggers.isEmpty)
  }

  @Test(
    "PhaseMap opt-in validation reports missing triggers while runtime semantics stay partial-by-default"
  )
  func phaseMapValidationReportMissingTriggers() async {
    let report = PhaseMapHarness.phaseMap.validationReport(
      expectedTriggersByPhase: [
        .idle: [
          .action(.noop, label: "noop")
        ],
        .failed: [
          .action(.load, label: "retry load")
        ],
      ]
    )

    #expect(report.isEmpty == false)
    #expect(
      Set(report.missingTriggers)
        == Set([
          .init(sourcePhase: .idle, trigger: "noop"),
          .init(sourcePhase: .failed, trigger: "retry load"),
        ])
    )

    let store = TestStore(reducer: PhaseMapHarness(), initialState: .init())
    await store.send(.noop, through: PhaseMapHarness.phaseMap)
    #expect(store.state.phase == .idle)
  }

  @Test("PhaseMap validation report combines repeated source-phase blocks via the source index")
  func phaseMapValidationReportUsesIndexedRulesForRepeatedSourcePhases() {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
      case loaded
      case failed
    }

    struct State: Equatable, Sendable {
      var phase: Phase
    }

    enum Action: Equatable, Sendable {
      case load
      case loaded([Int])
      case failed(String)
    }

    let loadedCasePath = CasePath<Action, [Int]>(
      embed: Action.loaded,
      extract: { action in
        guard case .loaded(let payload) = action else { return nil }
        return payload
      }
    )

    let failedCasePath = CasePath<Action, String>(
      embed: Action.failed,
      extract: { action in
        guard case .failed(let payload) = action else { return nil }
        return payload
      }
    )

    let map = PhaseMap<State, Action, Phase>(\.phase) {
      From(.idle) {
        On(.load, to: .loading)
      }
      From(.loading) {
        On(loadedCasePath, to: .loaded)
      }
      From(.loading) {
        On(failedCasePath, to: .failed)
      }
    }

    let report = map.validationReport(
      expectedTriggersByPhase: [
        .loading: [
          .casePath(loadedCasePath, label: "loaded", sample: [1, 2, 3]),
          .casePath(failedCasePath, label: "failed", sample: "boom"),
        ]
      ]
    )

    // Trigger coverage still resolves through the source-phase index even when
    // the author splits `.loading` across multiple `From(...)` blocks.
    #expect(report.missingTriggers.isEmpty)
    // The split itself is now surfaced as a duplicate-From diagnostic so the
    // author can collapse it into a single block.
    #expect(report.duplicateSourcePhases == [.loading])
    #expect(report.isEmpty == false)
  }

  @Test("PhaseMap validation report surfaces duplicate From blocks in first-seen order")
  func phaseMapValidationReportSurfacesDuplicateFromBlocks() {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
      case loaded
      case failed
    }

    struct State: Equatable, Sendable {
      var phase: Phase
    }

    enum Action: Equatable, Sendable {
      case load
      case retry
      case finish
      case fail
    }

    let map = PhaseMap<State, Action, Phase>(\.phase) {
      From(.idle) {
        On(.load, to: .loading)
      }
      From(.loading) {
        On(.finish, to: .loaded)
      }
      From(.idle) {
        On(.retry, to: .loading)
      }
      From(.loading) {
        On(.fail, to: .failed)
      }
    }

    let report = map.validationReport()
    #expect(report.missingTriggers.isEmpty)
    #expect(report.duplicateSourcePhases == [.idle, .loading])
    #expect(report.isEmpty == false)
  }

  @Test("PhaseMap validation report is clean when each source phase has a single From block")
  func phaseMapValidationReportCleanWhenNoDuplicateFromBlocks() {
    let report = PhaseMapHarness.phaseMap.validationReport()
    #expect(report.duplicateSourcePhases.isEmpty)
    #expect(report.isEmpty)
  }

  @Test("On(selfTransitionPolicy: .ignore) silently skips same-phase resolutions")
  func phaseMapSelfTransitionPolicyIgnoreSilent() {
    enum Phase: Hashable, Sendable {
      case running
      case stopped
    }
    struct State: Equatable, Sendable {
      var phase: Phase = .running
    }
    enum Action: Equatable, Sendable {
      case tick
    }

    let probe = InstrumentationProbe()
    let map = PhaseMap<State, Action, Phase>(
      \.phase,
      diagnostics: .init { _ in probe.record("violation") }
    ) {
      From(.running) {
        On(
          .tick,
          targets: [.running, .stopped],
          resolve: { _ in .running }
        )
      }
    }
    let reducer = Reduce<State, Action, Never> { _, _ in .none }.phaseMap(map)

    var state = State()
    _ = reducer.reduce(into: &state, action: .tick)

    #expect(state.phase == .running)
    #expect(probe.events.isEmpty)
  }

  @Test("PhaseMap diagnostics exposes illegalSelfTransition events")
  func phaseMapDiagnosticsReportsIllegalSelfTransition() {
    enum Phase: Hashable, Sendable {
      case running
      case stopped
    }
    enum Action: Equatable, Sendable {
      case tick
    }

    let probe = InstrumentationProbe()
    let diagnostics = PhaseMapDiagnostics<Action, Phase> { violation in
      if case .illegalSelfTransition(action: _, phase: let phase) = violation {
        probe.record("self:\(phase)")
      }
    }

    diagnostics.report(.illegalSelfTransition(action: .tick, phase: .running))

    #expect(probe.events == ["self:running"])
  }

  @Test("On(selfTransitionPolicy: .allow) writes the resolved phase even when equal to the source")
  func phaseMapSelfTransitionPolicyAllowWritesPhase() {
    enum Phase: Hashable, Sendable {
      case running
      case stopped
    }
    struct State: Equatable, Sendable {
      var phase: Phase = .running
      var observerTicks = 0
    }
    enum Action: Equatable, Sendable {
      case tick
    }

    let probe = InstrumentationProbe()
    let map = PhaseMap<State, Action, Phase>(
      \.phase,
      diagnostics: .init { _ in probe.record("violation") }
    ) {
      From(.running) {
        On(
          .tick,
          targets: [.running, .stopped],
          selfTransitionPolicy: .allow,
          resolve: { _ in .running }
        )
      }
    }
    let reducer = Reduce<State, Action, Never> { state, _ in
      state.observerTicks += 1
      return .none
    }
    .phaseMap(map)

    var state = State()
    _ = reducer.reduce(into: &state, action: .tick)

    #expect(state.phase == .running)
    #expect(state.observerTicks == 1)
    #expect(probe.events.isEmpty)
  }

  @Test("PhaseMap supports predicate-based fixed-target, nil-guard, and same-phase guard paths")
  func phaseMapPredicatePaths() async {
    let map:
      PhaseMap<
        PhaseMapPredicateHarness.State,
        PhaseMapPredicateHarness.Action,
        PhaseMapPredicateHarness.State.Phase
      > = PhaseMapPredicateHarness.phaseMap
    let store = TestStore(reducer: PhaseMapPredicateHarness(), initialState: .init())

    await store.send(.start, through: map) {
      $0.phase = .loading
    }

    await store.send(.configure(false), through: map) {
      $0.phase = .loading
      $0.shouldAdvance = false
    }

    await store.send(.refresh, through: map) {
      $0.phase = .loading
    }

    await store.send(.configure(true), through: map) {
      $0.phase = .loaded
      $0.shouldAdvance = true
    }
  }

  @Test("CasePath round-trips embedded values")
  func casePathRoundTrip() {
    let childAction = ScopedTestHarnessFeature.ChildAction.finished
    let rootAction = ScopedTestHarnessFeature.Action.childCasePath.embed(childAction)

    #expect(rootAction == .child(.finished))
    #expect(ScopedTestHarnessFeature.Action.childCasePath.extract(rootAction) == childAction)
    #expect(ScopedTestHarnessFeature.Action.childCasePath.extract(.child(.start)) == .start)
  }

  @Test("assertCasePathExtracts returns the matched case payload")
  func assertCasePathExtractsSuccess() throws {
    let rootAction = ScopedTestHarnessFeature.Action.child(.finished)
    let extracted = try #require(
      assertCasePathExtracts(
        rootAction,
        via: ScopedTestHarnessFeature.Action.childCasePath,
        caseName: "child"
      )
    )

    #expect(extracted == .finished)
  }

  @Test("assertCasePathExtracts formats mismatch context for diagnostics")
  func assertCasePathExtractsFailureFormatting() {
    enum ProbeRoot: Equatable, Sendable {
      case child(Int)
      case other(String)
    }

    let message = casePathExtractionFailureMessage(
      root: ProbeRoot.other("unexpected"),
      caseName: "child"
    )

    #expect(message.contains("expected case path did not match") == true)
    #expect(message.contains("Expected case: child") == true)
    #expect(message.contains("ProbeRoot") == true)
    #expect(message.contains("other") == true)
  }

  @Test("CollectionActionPath round-trips embedded values")
  func collectionActionPathRoundTrip() {
    let childAction = ScopedCollectionFeature.TodoAction.setDone(true)
    let id = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let rootAction = ScopedCollectionFeature.Action.todoActionPath.embed(id, childAction)

    #expect(rootAction == .todo(id: id, action: .setDone(true)))
    #expect(ScopedCollectionFeature.Action.todoActionPath.extract(rootAction)?.0 == id)
    #expect(ScopedCollectionFeature.Action.todoActionPath.extract(rootAction)?.1 == childAction)
    #expect(ScopedCollectionFeature.Action.todoActionPath.extract(.moveLastToFront) == nil)
  }

  @Test("ScopedTestStore forwards child actions through the parent TestStore")
  func scopedTestStoreSendAndReceive() async {
    let store = TestStore(
      reducer: ScopedTestHarnessFeature(),
      initialState: .init()
    )
    let child = store.scope(state: \.child, action: ScopedTestHarnessFeature.Action.childCasePath)

    await child.send(.start) {
      $0.log = ["start"]
    }
    await child.receive(.finished) {
      $0.log = ["start", "finished"]
    }
    await child.finish()
  }

  @Test("ScopedTestStore collection helper targets a single element by id")
  func scopedTestStoreCollectionProjection() async {
    let store = TestStore(
      reducer: ScopedCollectionFeature(),
      initialState: .init()
    )
    let targetID = store.state.todos[1].id
    let todo = store.scope(
      collection: \.todos,
      id: targetID,
      action: ScopedCollectionFeature.Action.todoActionPath
    )

    #expect(todo.title == "Two")
    #expect(todo.isDone == false)

    await todo.send(.setDone(true)) {
      $0.isDone = true
    }

    #expect(store.state.todos[0].isDone == false)
    #expect(store.state.todos[1].isDone == true)
    #expect(store.state.todos[2].isDone == false)
  }

  @Test("ScopedTestStore assert helper verifies current child state")
  func scopedTestStoreAssertHelper() async {
    let store = TestStore(
      reducer: ScopedCollectionFeature(),
      initialState: .init()
    )
    let targetID = store.state.todos[1].id
    let todo = store.scope(
      collection: \.todos,
      id: targetID,
      action: ScopedCollectionFeature.Action.todoActionPath
    )
    todo.exhaustivity = .off

    await todo.send(.setDone(true))
    todo.assert {
      $0.isDone = true
    }
  }
}

enum StaleThrottleCancellationKind: String, CaseIterable, Sendable {
  case effectID
  case allEffects
}
