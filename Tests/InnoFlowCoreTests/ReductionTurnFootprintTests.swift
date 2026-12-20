// MARK: - ReductionTurnFootprintTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

#if canImport(Darwin)
  import Darwin
  import Foundation
  import Testing

  @testable import InnoFlowCore

  // Locks what the pass that accepts the cancellation a deep `merge` fold
  // requests keeps and spends. It keeps no copy of a growing set of IDs per
  // level; a fold that nests its earlier effects in its first branch costs the
  // same at every level however many IDs it holds; a fold that nests them in
  // a later branch does while it holds few. The checks measure memory and
  // time, so they stay a host suite outside the focused platform runtime
  // inventory, whose consistency suites hold deterministic assertions.

  // MARK: - Memory
  //
  // The memory a pass keeps is what the allocator holds after the pass and
  // did not hold before it, while the fold is still alive. Other threads can
  // allocate meanwhile, so each fold keeps the least it measured over the
  // rounds. A pass that kept the IDs below every level kept about 12 MiB for
  // a fold of 500 levels that adds an ID at every level.
  private let memoryFoldDepth = 500
  private let memoryRounds = 2
  private let retainedByteLimit = 4 << 20

  // MARK: - Time
  //
  // A round runs the pass over a fresh short fold, then over a fresh long fold
  // `lengthFactor` times as long, then over another fresh short fold. While a
  // level costs the same however deep the fold is, a level of the long fold
  // costs what a level of a short fold costs: a ratio of about 1. A pass that
  // copies the IDs below every level measured a ratio above 7. The time is
  // the CPU time of the measuring thread; each round counts the slower of the
  // two short folds, and each length keeps its fastest time over the rounds.
  private let shortFoldLength = 250
  private let lengthFactor = 8
  private let minimumRounds = 3
  private let maximumRounds = 8
  private let costRatioLimit = 3.0

  /// Where a fold nests the effects it folded in so far.
  enum FootprintFoldShape: Sendable, CustomTestStringConvertible {
    /// `.merge($0, effect)`, the fold `reduce(.none) { .merge($0, $1) }` makes.
    case firstBranch
    /// `.merge(effect, $0)`.
    case laterBranch

    var testDescription: String {
      switch self {
      case .firstBranch: "first branch"
      case .laterBranch: "later branch"
      }
    }
  }

  /// A fold of `length` runs that each cancel in flight under their own ID,
  /// or all under one ID.
  private func fold(length: Int, shape: FootprintFoldShape, distinctIDs: Bool) -> EffectTask<Int> {
    var effect = EffectTask<Int>.none
    for index in 0..<length {
      let run = EffectTask<Int>.run { _ in }
        .cancellable(EffectID(distinctIDs ? index : 0), cancelInFlight: true)
      switch shape {
      case .firstBranch: effect = .merge(effect, run)
      case .laterBranch: effect = .merge(run, effect)
      }
    }
    return effect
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

    func acceptLatestReplacementInReductionTurn(
      id: AnyEffectID, context: EffectExecutionContext
    ) {}
  }

  /// The bytes the allocator holds.
  private func bytesInUse() -> Int {
    var statistics = malloc_statistics_t()
    malloc_zone_statistics(nil, &statistics)
    return Int(statistics.size_in_use)
  }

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

  /// The CPU time of one pass over a fresh fold, and whether it accepted the
  /// cancellation of every run.
  @MainActor
  private func passCost(
    length: Int, shape: FootprintFoldShape, distinctIDs: Bool
  ) -> (seconds: Double, acceptedAll: Bool) {
    let effect = fold(length: length, shape: shape, distinctIDs: distinctIDs)
    let acceptor = CountingAcceptor()
    let seconds = cpuSeconds {
      _ = acceptor.acceptSynchronousCancellations(in: effect, context: .unmanaged(sequence: 1))
    }
    return (seconds, acceptor.accepted == length)
  }

  /// What the rounds measured, in seconds of CPU time.
  private struct PassCost: CustomStringConvertible {
    var short = Double.infinity
    var long = Double.infinity
    var rounds = 0
    /// Whether every pass accepted every cancellation. The times mean
    /// nothing otherwise.
    var acceptedAll = true

    /// How many times longer a level of the long fold takes than a level of
    /// a short fold.
    var ratio: Double {
      long / (short * Double(lengthFactor))
    }

    var description: String {
      "after \(rounds) rounds a fold of \(shortFoldLength) took \(short) s and a fold of "
        + "\(shortFoldLength * lengthFactor) took \(long) s"
    }
  }

  @MainActor
  private func measure(shape: FootprintFoldShape, distinctIDs: Bool) async -> PassCost {
    let longFoldLength = shortFoldLength * lengthFactor
    // One-time costs of the first use stay out of the first round.
    _ = passCost(length: shortFoldLength, shape: shape, distinctIDs: distinctIDs)
    var cost = PassCost()
    for round in 1...maximumRounds {
      let before = passCost(length: shortFoldLength, shape: shape, distinctIDs: distinctIDs)
      await Task.yield()
      let long = passCost(length: longFoldLength, shape: shape, distinctIDs: distinctIDs)
      await Task.yield()
      let after = passCost(length: shortFoldLength, shape: shape, distinctIDs: distinctIDs)
      let acceptedAll = before.acceptedAll && long.acceptedAll && after.acceptedAll
      cost.acceptedAll = cost.acceptedAll && acceptedAll
      cost.short = min(cost.short, max(before.seconds, after.seconds))
      cost.long = min(cost.long, long.seconds)
      cost.rounds = round
      await Task.yield()
      if round >= minimumRounds, cost.ratio < costRatioLimit { break }
    }
    return cost
  }

  @MainActor
  @Suite("Reduction-turn footprints", .serialized, .timeLimit(.minutes(5)))
  struct ReductionTurnFootprintTests {
    @Test(
      "The pass keeps no copy of a growing set of IDs per level",
      arguments: [FootprintFoldShape.firstBranch, .laterBranch])
    func passKeepsNoGrowingSetPerLevel(shape: FootprintFoldShape) async {
      var retained = Int.max
      var acceptedAll = true
      for _ in 0..<memoryRounds {
        let effect = fold(length: memoryFoldDepth, shape: shape, distinctIDs: true)
        let acceptor = CountingAcceptor()
        let before = bytesInUse()
        _ = acceptor.acceptSynchronousCancellations(in: effect, context: .unmanaged(sequence: 1))
        let after = bytesInUse()
        withExtendedLifetime(effect) {}
        retained = min(retained, after - before)
        acceptedAll = acceptedAll && acceptor.accepted == memoryFoldDepth
        await Task.yield()
      }

      #expect(acceptedAll, "a pass did not accept the cancellation of every run")
      #expect(
        retained < retainedByteLimit,
        "the pass kept \(retained) bytes with a fold of \(memoryFoldDepth) levels")
    }

    @Test(
      "A fold nesting its effects in its first branch costs the same per level with an ID per level"
    )
    func firstBranchFoldWithAnIDPerLevelIsLinear() async {
      let cost = await measure(shape: .firstBranch, distinctIDs: true)

      #expect(cost.acceptedAll, "a pass did not accept the cancellation of every run")
      #expect(cost.ratio < costRatioLimit, "\(cost)")
    }

    @Test("A fold nesting its effects in a later branch costs the same per level with one ID")
    func laterBranchFoldWithOneIDIsLinear() async {
      let cost = await measure(shape: .laterBranch, distinctIDs: false)

      #expect(cost.acceptedAll, "a pass did not accept the cancellation of every run")
      #expect(cost.ratio < costRatioLimit, "\(cost)")
    }
  }
#endif
