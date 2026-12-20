// MARK: - EffectFoldScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

// Locks the cost of folding in, one at a time, effects that carry distinct
// cancellation identifiers: a step must not copy the identifiers of the
// effects the fold already holds. The check measures time, so it stays a host
// suite outside the focused platform runtime inventory, whose consistency
// suites hold deterministic assertions.

// MARK: - Measurement
//
// A measurement times chunks of `chunkSize` fold steps. The crowd is one fold
// of `crowdChunkCount` chunks, each chunk timed as it extends the fold; the
// reference is one chunk that starts a fold of its own. While a step costs the
// same however many effects the fold holds, a chunk of the crowd costs what a
// lone chunk costs: a ratio of about 1. A step that copies the identifiers of
// the fold costs in proportion to the fold, and measured a ratio above 10.
//
// The time is the CPU time of the measuring thread, so the time the thread
// waits for a core is not part of it. The thread can still run slowly for a
// while, which only adds time, so each round times a lone chunk right before
// the crowd and another right after it and counts the slower of the two.
// Every chunk keeps the fastest time seen at its position over the rounds.
// Rounds after `minimumRounds` run only while the ratio has not come below the
// limit.
private let chunkSize = 125
private let crowdChunkCount = 16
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

/// Effects with an identifier each, folded into one tree one at a time.
@MainActor
private struct IdentifiedFold {
  private(set) var effect: EffectTask<Int> = .none
  private(set) var count = 0

  /// Folds in `chunkSize` more effects and returns the seconds of CPU time
  /// that took.
  mutating func foldChunk() -> Double {
    let first = count
    count += chunkSize
    var effect = self.effect
    let time = cpuSeconds {
      for id in first..<(first + chunkSize) {
        effect = .merge(effect, EffectTask<Int>.send(id).cancellable(EffectID(id)))
      }
    }
    self.effect = effect
    return time
  }

  /// Whether the fold reports the identifier of every effect it holds.
  var reportsEveryIdentifier: Bool {
    effect.potentialCancellationIDs == Set((0..<count).map { AnyEffectID(EffectID($0)) })
  }
}

/// What the rounds measured, in seconds of CPU time.
private struct FoldCost: CustomStringConvertible {
  /// The slower lone chunk of the round in which that one was fastest.
  var alone = Double.infinity

  /// The fastest time seen at every chunk position of the crowd.
  var crowded = [Double](repeating: .infinity, count: crowdChunkCount)

  var rounds = 0

  /// Whether every fold reported the identifiers of all its effects. The
  /// times mean nothing otherwise.
  var reportedEveryIdentifier = true

  /// How many times longer a chunk of the crowd takes than a lone chunk.
  var ratio: Double {
    crowded.reduce(0, +) / (alone * Double(crowded.count))
  }

  var description: String {
    "after \(rounds) rounds a lone chunk took \(alone) s and the chunks of the crowd \(crowded) s"
  }
}

@MainActor
private func foldCost() async -> FoldCost {
  // One-time costs of the first use stay out of the first round.
  var first = IdentifiedFold()
  _ = first.foldChunk()
  var cost = FoldCost()
  for round in 1...maximumRounds {
    var before = IdentifiedFold()
    var crowd = IdentifiedFold()
    var after = IdentifiedFold()
    let aloneBefore = before.foldChunk()
    let crowded = (0..<crowdChunkCount).map { _ in crowd.foldChunk() }
    let aloneAfter = after.foldChunk()
    if ![before, crowd, after].allSatisfy(\.reportsEveryIdentifier) {
      cost.reportedEveryIdentifier = false
    }
    cost.alone = min(cost.alone, max(aloneBefore, aloneAfter))
    cost.crowded = zip(cost.crowded, crowded).map { min($0, $1) }
    cost.rounds = round
    await Task.yield()
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@MainActor
@Suite("Effect fold scaling", .serialized, .timeLimit(.minutes(5)))
struct EffectFoldScalingTests {
  @Test("Folding in effects with distinct cancellation IDs costs time linear in their number")
  func foldingIdentifiedEffectsIsLinear() async {
    let cost = await foldCost()

    #expect(cost.reportedEveryIdentifier, "a fold did not report every identifier it holds")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
