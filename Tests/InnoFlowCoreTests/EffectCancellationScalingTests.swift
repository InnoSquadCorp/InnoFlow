// MARK: - EffectCancellationScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

// Locks two costs that must not grow with the number of live effects: an ID
// cancellation (`cancelInFlight: true`, a newer debounce request), which must
// visit only the effects and throttle windows that can carry its ID, and the
// registration of a new
// effect with its dispatch, which must not walk the dispatch's other effects.
// The checks measure time, so they stay a host suite outside the focused
// platform runtime inventory, whose consistency suites hold deterministic
// assertions.

/// Blocks runs until it opens.
private final class ScalingGate: Sendable {
  private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>(
    (false, [])
  )

  func wait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let resumesNow = state.withLock { state in
        if state.isOpen { return true }
        state.waiters.append(continuation)
        return false
      }
      if resumesNow { continuation.resume() }
    }
  }

  func open() {
    let waiters = state.withLock { state in
      state.isOpen = true
      defer { state.waiters.removeAll() }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
  }
}

private struct RowID: Hashable, Sendable {
  let row: Int
}

/// Each row request starts work under the row's own ID and keeps it alive.
private struct RowRequestFeature: Reducer {
  struct State: Equatable, Sendable {
    var requests = 0
    var fired = 0
  }

  enum Action: Sendable {
    /// A run that lives until the gate opens, restartable under its row.
    case restart(Int)
    /// A debounce that stays pending for the test's lifetime.
    case debounce(Int)
    /// Restarts the row's throttled work: cancels the row's earlier work and
    /// opens a throttle window under the row that stays open for the test's
    /// lifetime.
    case rethrottle(Int)
    case settle
    case fired
  }

  let gate: ScalingGate

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .restart(let row):
      state.requests += 1
      let gate = gate
      return EffectTask<Action>.run { _ in await gate.wait() }
        .cancellable(EffectID(RowID(row: row)), cancelInFlight: true)
    case .debounce(let row):
      state.requests += 1
      return EffectTask<Action>.send(.fired)
        .debounce(EffectID(RowID(row: row)), for: .seconds(86_400))
    case .rethrottle(let row):
      state.requests += 1
      let id = EffectID(RowID(row: row))
      return EffectTask<Action>.send(.fired)
        .throttle(id, for: .seconds(86_400), leading: true, trailing: true)
        .cancellable(id, cancelInFlight: true)
    case .settle:
      // Walks run one at a time in send order, so this one ends after every
      // walk of an earlier request.
      return .run { _ in }
    case .fired:
      state.fired += 1
      return .none
    }
  }
}

// MARK: - Measurement
//
// A measurement issues chunks of `chunkSize` requests and times each chunk.
// The crowd is `crowdChunkCount` chunks issued into one workload, whose work
// stays alive, so each chunk meets the work of the chunks before it; the
// reference is one chunk issued into a workload of its own. While a request
// costs the same however much other work is alive, a chunk of the crowd costs
// what a lone chunk costs: a ratio of about 1. A request that visits every
// live effect makes the ratio grow with the crowd.
//
// As in `ProjectionReleaseScalingTests`, the time is the CPU time of the
// measuring thread, each round issues a lone chunk right before the crowd and
// another right after it and counts the slower of the two, and every chunk
// keeps the fastest time seen at its position over the rounds. A chunk is
// issued on the MainActor without suspending; the work it started settles
// between chunks, outside the measured time.
private let chunkSize = 100
private let crowdChunkCount = 24
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0

/// Seconds of CPU time the calling thread spends in `body`.
@MainActor
private func cpuSeconds(_ body: () -> Void) -> Double {
  func threadTime() -> timespec {
    var time = timespec()
    let status = clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    precondition(status == 0, "the CPU time of the thread is unavailable")
    return time
  }
  let start = threadTime()
  body()
  let end = threadTime()
  return Double(end.tv_sec - start.tv_sec) + Double(end.tv_nsec - start.tv_nsec) / 1e9
}

/// Work that requests are issued into, chunk by chunk.
@MainActor
private protocol ChunkedWorkload: AnyObject, Sendable {
  init()

  /// Issues the requests of one chunk without suspending.
  func issueChunk()

  /// Lets the work of the chunks issued so far reach its steady state.
  func settle() async

  /// How many requests the workload served, read after `settle()`.
  var servedCount: Int { get }

  /// Ends every piece of work the workload started.
  func tearDown() async
}

/// The request a row sends.
private protocol RowRequestKind {
  static func request(row: Int) -> RowRequestFeature.Action

  /// How many requests reached the state the measurement needs.
  static func served(_ state: RowRequestFeature.State) -> Int
}

extension RowRequestKind {
  static func served(_ state: RowRequestFeature.State) -> Int { state.requests }
}

private enum RestartableRun: RowRequestKind {
  static func request(row: Int) -> RowRequestFeature.Action { .restart(row) }
}

private enum PendingDebounce: RowRequestKind {
  static func request(row: Int) -> RowRequestFeature.Action { .debounce(row) }
}

private enum RethrottledRow: RowRequestKind {
  static func request(row: Int) -> RowRequestFeature.Action { .rethrottle(row) }

  /// Every window opened: its leading effect was delivered.
  static func served(_ state: RowRequestFeature.State) -> Int { state.fired }
}

/// Row requests sent to one store, each as a dispatch of its own.
@MainActor
private final class RowRequests<Kind: RowRequestKind>: ChunkedWorkload {
  private let gate = ScalingGate()
  private let store: Store<RowRequestFeature>
  private var dispatches: [FlowTask] = []
  private var nextRow = 0

  init() {
    store = Store(reducer: RowRequestFeature(gate: gate), initialState: .init())
    dispatches.reserveCapacity(crowdChunkCount * chunkSize)
  }

  func issueChunk() {
    for _ in 0..<chunkSize {
      dispatches.append(store.send(Kind.request(row: nextRow)))
      nextRow += 1
    }
  }

  func settle() async {
    await store.send(.settle).finish()
  }

  var servedCount: Int { Kind.served(store.state) }

  func tearDown() async {
    gate.open()
    await store.cancelAllEffects()
    for dispatch in dispatches { await dispatch.finish() }
  }
}

/// Effect contexts registered with one dispatch, all kept alive.
@MainActor
private final class DispatchEffects: ChunkedWorkload {
  private let boundaries = EffectCancellationBoundaries()
  private let tracker = FlowTaskTracker()
  private let activity: FlowTaskActivityID
  private var contexts: [EffectExecutionContext] = []

  init() {
    activity = tracker.beginActivity()
    contexts.reserveCapacity(crowdChunkCount * chunkSize)
  }

  func issueChunk() {
    for _ in 0..<chunkSize {
      contexts.append(
        boundaries.makeContext(sequence: boundaries.nextSequence(), flowTaskTracker: tracker)
      )
    }
  }

  func settle() async {}

  var servedCount: Int { boundaries.liveScopeCount }

  func tearDown() async {
    contexts.removeAll()
    tracker.endActivity(activity)
  }
}

/// What the rounds measured, in seconds of CPU time.
private struct IssueCost: CustomStringConvertible {
  /// The slower lone chunk of the round in which that one was fastest.
  var alone = Double.infinity

  /// The fastest issue seen at every chunk position of the crowd.
  var crowded = [Double](repeating: .infinity, count: crowdChunkCount)

  var rounds = 0

  /// Whether every round's workloads served every request they issued. The
  /// times mean nothing otherwise.
  var servedEveryRequest = true

  /// How many times longer the crowd takes than as many lone chunks.
  var ratio: Double {
    crowded.reduce(0, +) / (alone * Double(crowded.count))
  }

  var description: String {
    "after \(rounds) rounds a lone chunk took \(alone) s and the chunks of the crowd \(crowded) s"
  }
}

@MainActor
private func issueLoneChunk<Workload: ChunkedWorkload>(
  _: Workload.Type,
  cost: inout IssueCost
) async -> Double {
  let workload = Workload()
  let seconds = cpuSeconds { workload.issueChunk() }
  await workload.settle()
  if workload.servedCount != chunkSize { cost.servedEveryRequest = false }
  await workload.tearDown()
  return seconds
}

@MainActor
private func issueCost<Workload: ChunkedWorkload>(of _: Workload.Type) async -> IssueCost {
  var cost = IssueCost()
  // One-time costs of the first use stay out of the first round.
  _ = await issueLoneChunk(Workload.self, cost: &cost)
  for round in 1...maximumRounds {
    let aloneBefore = await issueLoneChunk(Workload.self, cost: &cost)
    let crowd = Workload()
    var crowded: [Double] = []
    for _ in 0..<crowdChunkCount {
      crowded.append(cpuSeconds { crowd.issueChunk() })
      await crowd.settle()
    }
    if crowd.servedCount != crowdChunkCount * chunkSize { cost.servedEveryRequest = false }
    await crowd.tearDown()
    let aloneAfter = await issueLoneChunk(Workload.self, cost: &cost)
    cost.alone = min(cost.alone, max(aloneBefore, aloneAfter))
    cost.crowded = zip(cost.crowded, crowded).map { min($0, $1) }
    cost.rounds = round
    await Task.yield()
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@MainActor
@Suite("Effect cancellation scaling", .serialized, .timeLimit(.minutes(5)))
struct EffectCancellationScalingTests {
  @Test("Restarting work under one ID costs time independent of the work alive under other IDs")
  func restartingWorkUnderOneIDIgnoresOtherIDs() async {
    let cost = await issueCost(of: RowRequests<RestartableRun>.self)

    #expect(cost.servedEveryRequest, "the rounds did not serve every request")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }

  @Test("A debounce request costs time independent of the debounces pending under other IDs")
  func debounceRequestIgnoresDebouncesOfOtherIDs() async {
    let cost = await issueCost(of: RowRequests<PendingDebounce>.self)

    #expect(cost.servedEveryRequest, "the rounds did not serve every request")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }

  @Test("Restarting throttled work costs time independent of the windows open under other IDs")
  func cancellationIgnoresThrottleWindowsOfOtherIDs() async {
    let cost = await issueCost(of: RowRequests<RethrottledRow>.self)

    #expect(cost.servedEveryRequest, "the rounds did not serve every request")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }

  @Test("Registering an effect with its dispatch costs time independent of its live effects")
  func registeringAnEffectIgnoresTheDispatchsLiveEffects() async {
    let cost = await issueCost(of: DispatchEffects.self)

    #expect(cost.servedEveryRequest, "the rounds did not serve every request")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
