// MARK: - ReductionTurnLaterBranchFoldTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

// Locks the pass that accepts, in the reduction turn, the cancellation a deep
// fold requests when the fold nests its earlier effects in a later branch
// (`.merge(effect, $0)`) and adds identifiers at every level. Every level must
// cost what a level of a short fold costs, and the explicit-stack walk, which
// looks up what such a branch touches instead of counting it, must make the
// calls the recursive walk makes. The time check stays a host suite outside
// the focused platform runtime inventory, whose consistency suites hold
// deterministic assertions.

// MARK: - Time
//
// A round runs the pass over a fresh short fold, then over a fresh long fold
// `lengthFactor` times as long, then over another fresh short fold. While a
// level costs the same however deep the fold is, a level of the long fold
// costs what a level of a short fold costs: a ratio of about 1. A pass that
// collects the identifiers below every level measured a ratio above 6. The
// time is the CPU time of the measuring thread; each round counts the slower
// of the two short folds, and each length keeps its fastest time over the
// rounds.
private let shortFoldLength = 250
private let lengthFactor = 8
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0

/// What a later-branch fold adds at every level.
enum LaterBranchFoldLevel: Sendable, CaseIterable, CustomTestStringConvertible {
  /// A run that cancels in flight under an identifier of its own.
  case cancelInFlight
  /// A `latest` lane request and a `.cancel`, each under an identifier of its
  /// own.
  case laneAndCancel

  var testDescription: String {
    switch self {
    case .cancelInFlight: "a run that cancels in flight"
    case .laneAndCancel: "a lane request and a cancel"
    }
  }
}

/// A fold of `length` levels that nests the effects it folded so far in a
/// later branch, with new identifiers at every level.
private func laterBranchFold(length: Int, level: LaterBranchFoldLevel) -> EffectTask<Int> {
  var effect = EffectTask<Int>.none
  for index in 0..<length {
    let leaf: EffectTask<Int>
    switch level {
    case .cancelInFlight:
      leaf = EffectTask<Int>.run { _ in }.cancellable(EffectID(index), cancelInFlight: true)
    case .laneAndCancel:
      leaf = .merge(
        .run(id: EffectID("lane-\(index)"), policy: .latest) { _, _ in },
        .cancel(EffectID("cancel-\(index)")))
    }
    effect = .merge(leaf, effect)
  }
  return effect
}

/// Counts the cancellations and `latest` replacements the pass accepts.
private final class CountingAcceptor: ReductionTurnCancellationAcceptor {
  typealias Action = Int
  typealias Output = Never

  private(set) var accepted = 0
  private(set) var replaced = 0

  func acceptInReductionTurn(
    _ request: EffectCancellationRequest, context: EffectExecutionContext
  ) {
    accepted += 1
  }

  func runLane(for id: AnyEffectID) -> EffectRunLaneView? { nil }

  func acceptLatestReplacementInReductionTurn(id: AnyEffectID, context: EffectExecutionContext) {
    replaced += 1
  }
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

/// The CPU time of one pass over a fresh fold, and whether it accepted
/// everything the fold requests.
@MainActor
private func passCost(
  length: Int, level: LaterBranchFoldLevel
) -> (seconds: Double, acceptedAll: Bool) {
  let effect = laterBranchFold(length: length, level: level)
  let acceptor = CountingAcceptor()
  let seconds = cpuSeconds {
    _ = acceptor.acceptSynchronousCancellations(in: effect, context: .unmanaged(sequence: 1))
  }
  let replacements = level == .laneAndCancel ? length : 0
  return (seconds, acceptor.accepted == length && acceptor.replaced == replacements)
}

/// What the rounds measured, in seconds of CPU time.
private struct PassCost: CustomStringConvertible {
  var short = Double.infinity
  var long = Double.infinity
  var rounds = 0
  /// Whether every pass accepted everything its fold requests. The times
  /// mean nothing otherwise.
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
private func measure(level: LaterBranchFoldLevel) async -> PassCost {
  let longFoldLength = shortFoldLength * lengthFactor
  // One-time costs of the first use stay out of the first round.
  _ = passCost(length: shortFoldLength, level: level)
  var cost = PassCost()
  for round in 1...maximumRounds {
    let before = passCost(length: shortFoldLength, level: level)
    await Task.yield()
    let long = passCost(length: longFoldLength, level: level)
    await Task.yield()
    let after = passCost(length: shortFoldLength, level: level)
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

// MARK: - Calls

/// SplitMix64, so every run builds the same trees.
private struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

/// Random deep folds that mostly nest what they folded so far in a later
/// branch. Work runs under eight identifiers and four of them are cancelled,
/// so that what the walk looks up in such a branch decides many nodes before
/// it either way.
private struct FoldGenerator {
  private var random: SeededGenerator

  init(seed: UInt64) {
    random = SeededGenerator(seed: seed)
  }

  private mutating func number(_ count: Int) -> Int {
    Int.random(in: 0..<count, using: &random)
  }

  /// An identifier of work, a lane or a debounce.
  private mutating func id() -> EffectID<Int> { EffectID(number(8)) }

  /// An identifier a `.cancel` cancels.
  private mutating func cancelledID() -> EffectID<Int> { EffectID(number(4)) }

  private mutating func leaf() -> EffectTask<Int> {
    switch number(12) {
    case 0: return .send(number(100))
    case 1: return .run { _ in }
    case 2: return .run(id: id(), policy: .latest) { _, _ in }
    case 3: return .run(id: id(), policy: .serial(maxPending: 1)) { _, _ in }
    case 4: return .run(id: id(), policy: .dropWhileRunning) { _, _ in }
    case 5: return .cancel(cancelledID())
    case 6: return EffectTask<Int>.send(1).debounce(id(), for: .seconds(1))
    case 7, 8:
      return EffectTask<Int>.run { _ in }.cancellable(id(), cancelInFlight: number(2) == 0)
    default:
      return EffectTask<Int>.send(2).cancellable(id(), cancelInFlight: number(2) == 0)
    }
  }

  /// A fold `levels` levels deep. Some levels put a short fold of their own
  /// in an earlier branch, so that the walk looks up branches inside a
  /// branch before one it looks up.
  mutating func fold(levels: Int) -> EffectTask<Int> {
    var effect = leaf()
    for _ in 0..<levels {
      switch number(9) {
      case 0, 1, 2: effect = .merge(leaf(), effect)
      case 3: effect = .merge(leaf(), effect, leaf())
      case 4: effect = .merge(leaf(), .concatenate(effect, leaf()))
      case 5: effect = .merge(leaf(), .concatenate(leaf(), effect))
      case 6:
        // Rarely under an identifier another branch cancels, which leaves
        // everything below to admission.
        let wrapping = EffectID(number(16) == 0 ? number(4) : 4 + number(4))
        effect = effect.cancellable(wrapping, cancelInFlight: number(2) == 0)
      case 7: effect = .merge(fold(levels: 1 + number(4)), effect)
      default: effect = .merge(effect, leaf())
      }
    }
    return effect
  }

  /// Run lanes for the identifiers the folds request, of every policy.
  mutating func lanes() -> [AnyEffectID: EffectRunLaneView] {
    var lanes: [AnyEffectID: EffectRunLaneView] = [:]
    for raw in 0..<8 {
      let id = AnyEffectID(EffectID(raw))
      let holder = AnyEffectID(EffectID(number(8)))
      let holderSequence = UInt64(number(10))
      switch number(4) {
      case 0:
        continue
      case 1:
        lanes[id] = EffectRunLaneView(
          policy: .latest, holderSequence: holderSequence, pendingCount: 0,
          ownerCancellationIDs: [holder])
      case 2:
        let pending = number(2)
        lanes[id] = EffectRunLaneView(
          policy: .serial(maxPending: 1), holderSequence: holderSequence, pendingCount: pending,
          pendingCancellationIDs: Array(repeating: [holder], count: pending))
      default:
        lanes[id] = EffectRunLaneView(
          policy: .dropWhileRunning, holderSequence: holderSequence, pendingCount: 0)
      }
    }
    return lanes
  }
}

/// Records, in order, every call the reduction-turn pass makes.
@MainActor
private final class RecordingAcceptor: ReductionTurnCancellationAcceptor {
  typealias Action = Int
  typealias Output = Never

  private let lanes: [AnyEffectID: EffectRunLaneView]
  private(set) var events: [String] = []

  init(lanes: [AnyEffectID: EffectRunLaneView]) {
    self.lanes = lanes
  }

  func acceptInReductionTurn(
    _ request: EffectCancellationRequest, context: EffectExecutionContext
  ) {
    events.append("accept \(request) under \(context.cancellationIDs)")
  }

  func runLane(for id: AnyEffectID) -> EffectRunLaneView? {
    events.append("lane \(id)")
    return lanes[id]
  }

  func acceptLatestReplacementInReductionTurn(id: AnyEffectID, context: EffectExecutionContext) {
    events.append("latest \(id) under \(context.cancellationIDs)")
  }
}

@MainActor
@Suite("Reduction-turn later-branch folds", .serialized, .timeLimit(.minutes(5)))
struct ReductionTurnLaterBranchFoldTests {
  @Test(
    "A fold nesting its effects in a later branch costs the same per level with new IDs per level",
    arguments: LaterBranchFoldLevel.allCases)
  func laterBranchFoldWithNewIDsPerLevelIsLinear(level: LaterBranchFoldLevel) async {
    let cost = await measure(level: level)

    #expect(cost.acceptedAll, "a pass did not accept everything its fold requests")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }

  @Test("Both walks make the same calls for folds that nest their effects in later branches")
  func walksAgreeOnLaterBranchFolds() async {
    let context = EffectExecutionContext.unmanaged(sequence: 5)
    var deepFolds = 0
    var events = 0
    var accepted = 0
    for seed in 0..<UInt64(160) {
      var generator = FoldGenerator(seed: seed)
      let lanes = generator.lanes()
      let fold = generator.fold(levels: 40 + Int(seed % 120))
      let recursive = RecordingAcceptor(lanes: lanes)
      let iterative = RecordingAcceptor(lanes: lanes)

      let recursiveCompletes = recursive.acceptSynchronousCancellations(
        in: fold, context: context, traversal: .recursive)
      let iterativeCompletes = iterative.acceptSynchronousCancellations(
        in: fold, context: context, traversal: .explicitStack)

      #expect(iterative.events == recursive.events, "seed \(seed)")
      #expect(iterativeCompletes == recursiveCompletes, "seed \(seed)")
      if fold.isDeep { deepFolds += 1 }
      events += recursive.events.count
      accepted += recursive.events.filter { $0.hasPrefix("accept") }.count
      // Each seed is one short turn of the MainActor.
      await Task.yield()
    }
    // The folds exercise the pass: all deep, with many calls and acceptances.
    #expect(deepFolds == 160)
    #expect(events >= 1_100)
    #expect(accepted >= 1_000)
  }

  @Test("The walk looks up later branches of one deep subtree after another")
  func walkLooksUpOneSubtreeAfterAnother() {
    // Folds of sends complete without awaiting, so the `concatenate` reaches
    // its second child, and each child nests a deep later branch.
    func sends(_ levels: Int) -> EffectTask<Int> {
      (0..<levels).reduce(EffectTask<Int>.none) { .merge(.send($1), $0) }
    }
    let first = sends(40)
    // The later branch cancels the identifier the `.cancel` before it runs
    // under, so that `.cancel` is left to the interpreter.
    let second = EffectTask<Int>.merge(
      EffectTask<Int>.cancel(EffectID("other")).cancellable(EffectID("work")),
      .merge(sends(40), .cancel(EffectID("work"))))
    let tree = EffectTask<Int>.merge(.concatenate(first, second), .send(0))
    let recursive = RecordingAcceptor(lanes: [:])
    let iterative = RecordingAcceptor(lanes: [:])

    let recursiveCompletes = recursive.acceptSynchronousCancellations(
      in: tree, context: .unmanaged(sequence: 5), traversal: .recursive)
    let iterativeCompletes = iterative.acceptSynchronousCancellations(
      in: tree, context: .unmanaged(sequence: 5), traversal: .explicitStack)

    #expect(iterative.events == recursive.events)
    #expect(iterativeCompletes == recursiveCompletes)
    // Only the `.cancel` in the later branch is accepted.
    #expect(recursive.events.count == 1, "\(recursive.events)")
    #expect(recursive.events.first?.hasPrefix("accept all(work)") == true, "\(recursive.events)")
  }
}
