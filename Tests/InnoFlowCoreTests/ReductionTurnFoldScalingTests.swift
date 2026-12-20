// MARK: - ReductionTurnFoldScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

// Locks the cost of the pass that accepts, in the reduction turn, the
// cancellation a deep `merge` fold requests: every level must cost what a
// level of a short fold costs, whatever the fold nests below it. The check
// measures time, so it stays a host suite outside the focused platform
// runtime inventory, whose consistency suites hold deterministic assertions.

// MARK: - Measurement
//
// A round runs the pass over a fresh short fold, then over a fresh long fold
// `lengthFactor` times as long, then over another fresh short fold. While a
// level costs the same however deep the fold is, a level of the long fold
// costs what a level of a short fold costs: a ratio of about 1. A pass that
// examines everything nested below every level, or asks every enclosing level
// about each run, costs in proportion to the fold, and measured ratios above 4.
//
// The time is the CPU time of the measuring thread, so the time the thread
// waits for a core is not part of it. The thread can still run slowly for a
// while, which only adds time, so each round counts the slower of the two
// short folds, and every fold length keeps its fastest time over the rounds.
// Rounds after `minimumRounds` run only while the ratio has not come below the
// limit. The trees are built outside the timed part, and every pass gets a
// tree of its own, since a deep tree keeps what a pass derived from it.
private let shortFoldLength = 250
private let lengthFactor = 8
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0
private let foldID = AnyEffectID(EffectID("fold"))
private let otherID = AnyEffectID(EffectID("other"))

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

/// Counts the cancellations the pass accepts.
private final class CountingAcceptor: ReductionTurnCancellationAcceptor {
  typealias Action = Int
  typealias Output = Never

  private(set) var accepted = 0

  func acceptInReductionTurn(
    _ request: EffectCancellationRequest, context: EffectExecutionContext
  ) {
    accepted += 1
  }

  func runLane(for id: AnyEffectID) -> EffectRunLaneView? { nil }

  func acceptLatestReplacementInReductionTurn(id: AnyEffectID, context: EffectExecutionContext) {}
}

/// A fold of `length` effects, one at a time, that cycles through a
/// cancellation of `foldID`, work under `foldID`, and a run under an
/// identifier nothing cancels, about which the pass asks every enclosing
/// level.
private func cancellingFold(length: Int) -> EffectTask<Int> {
  var effect = EffectTask<Int>.none
  for index in 0..<length {
    let leaf: EffectTask<Int>
    switch index % 3 {
    case 0: leaf = .cancel(foldID)
    case 1: leaf = EffectTask<Int>.send(index).cancellable(foldID)
    default: leaf = EffectTask<Int>.run { _ in }.cancellable(otherID)
    }
    effect = .merge(effect, leaf)
  }
  return effect
}

/// The CPU time of one pass over `fold`, and whether it accepted every
/// cancellation the fold requests.
@MainActor
private func passCost(
  over fold: EffectTask<Int>, length: Int
) -> (seconds: Double, acceptedAll: Bool) {
  let acceptor = CountingAcceptor()
  let seconds = cpuSeconds {
    _ = acceptor.acceptSynchronousCancellations(in: fold, context: .unmanaged(sequence: 1))
  }
  return (seconds, acceptor.accepted == (length + 2) / 3)
}

/// What the rounds measured, in seconds of CPU time.
private struct PassCost: CustomStringConvertible {
  var short = Double.infinity
  var long = Double.infinity
  var rounds = 0

  /// Whether every pass accepted every cancellation its fold requests. The
  /// times mean nothing otherwise.
  var acceptedAll = true

  /// How many times longer a level of the long fold takes than a level of a
  /// short fold.
  var ratio: Double {
    long / (short * Double(lengthFactor))
  }

  var description: String {
    "after \(rounds) rounds a fold of \(shortFoldLength) took \(short) s and a fold of "
      + "\(shortFoldLength * lengthFactor) took \(long) s"
  }
}

@MainActor
private func measure() async -> PassCost {
  let longFoldLength = shortFoldLength * lengthFactor
  // One-time costs of the first use stay out of the first round.
  _ = passCost(over: cancellingFold(length: shortFoldLength), length: shortFoldLength)
  var cost = PassCost()
  for round in 1...maximumRounds {
    let before = cancellingFold(length: shortFoldLength)
    let long = cancellingFold(length: longFoldLength)
    let after = cancellingFold(length: shortFoldLength)
    let shortBefore = passCost(over: before, length: shortFoldLength)
    await Task.yield()
    let longCost = passCost(over: long, length: longFoldLength)
    await Task.yield()
    let shortAfter = passCost(over: after, length: shortFoldLength)
    if ![shortBefore, longCost, shortAfter].allSatisfy(\.acceptedAll) {
      cost.acceptedAll = false
    }
    cost.short = min(cost.short, max(shortBefore.seconds, shortAfter.seconds))
    cost.long = min(cost.long, longCost.seconds)
    cost.rounds = round
    await Task.yield()
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@MainActor
@Suite("Reduction-turn fold scaling", .serialized, .timeLimit(.minutes(5)))
struct ReductionTurnFoldScalingTests {
  @Test("Accepting the cancellation a merge fold requests costs time linear in its depth")
  func acceptingCancellationOfMergeFoldIsLinear() async {
    let cost = await measure()

    #expect(cost.acceptedAll, "a pass did not accept every cancellation its fold requests")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
