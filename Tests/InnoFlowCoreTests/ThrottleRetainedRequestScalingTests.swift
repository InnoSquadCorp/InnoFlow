// MARK: - ThrottleRetainedRequestScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

// Locks that an ID cancellation costs time independent of the throttle
// windows that retain trailing requests under other IDs: it visits only the
// windows whose requests carry its ID. The check measures time, so it stays a
// host suite outside the focused platform runtime inventory, whose
// consistency suites hold deterministic assertions.

private struct SaveID: Hashable, Sendable {
  let row: Int
}

private struct LoadID: Hashable, Sendable {
  let row: Int
}

/// Each row saves through a throttle window of its own and cancels its load.
private struct RowSaveFeature: Reducer {
  struct State: Equatable, Sendable {
    var saved = 0
  }

  enum Action: Sendable {
    /// A save throttled under the row's window, which stays open for the
    /// test's lifetime: the first opens the window, a second joins it as
    /// the trailing request the window retains.
    case save(Int)
    /// Cancels the row's load, an ID no window carries.
    case cancelLoad(Int)
    case settle
    case saved
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .save(let row):
      return EffectTask<Action>.send(.saved)
        .throttle(
          EffectID(SaveID(row: row)), for: .seconds(86_400), leading: true, trailing: true)
    case .cancelLoad(let row):
      return .cancel(EffectID(LoadID(row: row)))
    case .settle:
      // Walks run one at a time in send order, so this one ends after every
      // walk of an earlier request.
      return .run { _ in }
    case .saved:
      state.saved += 1
      return .none
    }
  }
}

// MARK: - Measurement
//
// As in `EffectCancellationScalingTests`: a measurement issues chunks of
// `chunkSize` rows and times each chunk. The crowd is `crowdChunkCount` chunks
// issued into one store, whose windows stay open, so each chunk meets the
// windows of the chunks before it; the reference is one chunk issued into a
// store of its own. While a cancellation costs the same however many windows
// retain requests, a chunk of the crowd costs what a lone chunk costs: a ratio
// of about 1. A cancellation that visits every window that retains a request
// makes the ratio grow with the crowd.
//
// The time is the CPU time of the measuring thread, each round issues a lone
// chunk right before the crowd and another right after it and counts the
// slower of the two, and every chunk keeps the fastest time seen at its
// position over the rounds. A chunk is issued on the MainActor without
// suspending; the windows it opens settle between chunks, outside the
// measured time.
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

/// Rows sent to one store, each request as a dispatch of its own.
@MainActor
private final class RowSaves {
  private let store = Store(reducer: RowSaveFeature(), initialState: .init())
  private var dispatches: [FlowTask] = []
  private var nextRow = 0

  init() {
    dispatches.reserveCapacity(2 * crowdChunkCount * chunkSize)
  }

  /// Opens the windows of one chunk of rows and fills each with a trailing
  /// request, and cancels each row's load, without suspending. A window
  /// opens once its walk reads the clock, after this returns.
  func issueChunk() {
    for _ in 0..<chunkSize {
      dispatches.append(store.send(.save(nextRow)))
      dispatches.append(store.send(.save(nextRow)))
      _ = store.send(.cancelLoad(nextRow))
      nextRow += 1
    }
  }

  func settle() async {
    await store.send(.settle).finish()
  }

  /// Rows whose window fired its leading save and retains a trailing one.
  var servedCount: Int {
    let throttleState = store.effectBridge.throttleState
    let retaining = (0..<nextRow).filter { row in
      throttleState.pending(for: AnyEffectID(EffectID(SaveID(row: row)))) != nil
    }
    return min(retaining.count, store.state.saved)
  }

  func tearDown() async {
    await store.cancelAllEffects()
    for dispatch in dispatches { await dispatch.finish() }
  }
}

/// What the rounds measured, in seconds of CPU time.
private struct IssueCost: CustomStringConvertible {
  /// The slower lone chunk of the round in which that one was fastest.
  var alone = Double.infinity

  /// The fastest issue seen at every chunk position of the crowd.
  var crowded = [Double](repeating: .infinity, count: crowdChunkCount)

  var rounds = 0

  /// Whether every round's stores served every row they issued. The times
  /// mean nothing otherwise.
  var servedEveryRow = true

  /// How many times longer the crowd takes than as many lone chunks.
  var ratio: Double {
    crowded.reduce(0, +) / (alone * Double(crowded.count))
  }

  var description: String {
    "after \(rounds) rounds a lone chunk took \(alone) s and the chunks of the crowd \(crowded) s"
  }
}

@MainActor
private func issueLoneChunk(cost: inout IssueCost) async -> Double {
  let rows = RowSaves()
  let seconds = cpuSeconds { rows.issueChunk() }
  await rows.settle()
  if rows.servedCount != chunkSize { cost.servedEveryRow = false }
  await rows.tearDown()
  return seconds
}

@MainActor
private func measureIssueCost() async -> IssueCost {
  var cost = IssueCost()
  // One-time costs of the first use stay out of the first round.
  _ = await issueLoneChunk(cost: &cost)
  for round in 1...maximumRounds {
    let aloneBefore = await issueLoneChunk(cost: &cost)
    let crowd = RowSaves()
    var crowded: [Double] = []
    for _ in 0..<crowdChunkCount {
      crowded.append(cpuSeconds { crowd.issueChunk() })
      await crowd.settle()
    }
    if crowd.servedCount != crowdChunkCount * chunkSize { cost.servedEveryRow = false }
    await crowd.tearDown()
    let aloneAfter = await issueLoneChunk(cost: &cost)
    cost.alone = min(cost.alone, max(aloneBefore, aloneAfter))
    cost.crowded = zip(cost.crowded, crowded).map { min($0, $1) }
    cost.rounds = round
    await Task.yield()
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@MainActor
@Suite("Throttle retained request scaling", .serialized, .timeLimit(.minutes(5)))
struct ThrottleRetainedRequestScalingTests {
  @Test("An ID cancellation costs time independent of windows that retain requests of other IDs")
  func cancellationIgnoresWindowsRetainingRequestsOfOtherIDs() async {
    let cost = await measureIssueCost()

    #expect(cost.servedEveryRow, "the rounds did not serve every row")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
