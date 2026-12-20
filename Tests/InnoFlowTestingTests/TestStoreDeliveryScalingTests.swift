// MARK: - TestStoreDeliveryScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import InnoFlowTesting
import Testing

@testable import InnoFlowCoreTestSupport

// Locks the cost of buffering and reducing the actions of one deep effect: a
// test store must not spend time on each action in proportion to how many
// came before it or to how deep the effect nests. The checks measure time, so
// they stay a host suite outside the focused platform runtime inventory,
// whose consistency suites hold deterministic assertions.

// MARK: - Measurement
//
// Each shape runs a small effect of `smallCount` sends and a large one
// `sizeFactor` times larger. A cost linear in the number of sends gives the
// large effect about `sizeFactor` times the small one's time: a ratio of about
// 1 per send. Before ranks became shared nodes and an ordered placement
// started behind the one before it, a chain of 2,000 sends measured a ratio
// of about 7 and a merge fold of 2,000 levels a ratio of about 8.
//
// The time is the CPU time of the main thread, which runs the test store's
// work. Other work can run there meanwhile, which only adds time, so each round
// runs the small effect right before the large one and again right after it
// and counts the slower of the two, and each size keeps its fastest time over
// the rounds. Rounds after `minimumRounds` run only while the ratio has not
// come below the limit.
private let smallCount = 125
private let sizeFactor = 16
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0

/// An effect of many sends, nested one level per send.
enum DeepDeliveryShape: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// `.concatenate(send, .concatenate(send, …))`: one walk delivers every
  /// action in one job.
  case concatenationChain
  /// `.merge(.merge(…, send), send)`: every level runs in a task of its own,
  /// nested one deeper than the one before it.
  case mergeFold

  var testDescription: String { rawValue }

  func effect<Action: Sendable>(_ leaves: [EffectTask<Action>]) -> EffectTask<Action> {
    switch self {
    case .concatenationChain:
      return leaves.reversed().reduce(.none) { .concatenate($1, $0) }
    case .mergeFold:
      return leaves.reduce(.none) { .merge($0, $1) }
    }
  }
}

private struct DeepDelivery: Reducer {
  struct State: Equatable, Sendable {
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(DeepDeliveryShape, count: Int)
    case leaf
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let shape, let count):
      return shape.effect((0..<count).map { _ in .send(.leaf) })
    case .leaf:
      state.received += 1
      return .none
    }
  }
}

/// Seconds of CPU time the calling thread has used.
private func threadSeconds() -> Double {
  var time = timespec()
  let status = clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  precondition(status == 0, "the CPU time of the thread is unavailable")
  return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
}

/// The main-thread CPU time a test store spends on one effect of `count`
/// sends, and whether it reduced every one.
@MainActor
private func deliveryCost(
  of shape: DeepDeliveryShape, count: Int
) async -> (seconds: Double, reducedAll: Bool) {
  // The timeout is a failure backstop, not pacing.
  let store = TestStore(
    reducer: DeepDelivery(), initialState: .init(), effectTimeout: .seconds(30) * testWaitScale)
  store.exhaustivity = .off
  let start = threadSeconds()
  await store.send(.start(shape, count: count))
  await store.finish()
  let seconds = threadSeconds() - start
  return (seconds, store.state.received == count)
}

/// What the rounds measured, in seconds of CPU time.
private struct DeliveryCosts: CustomStringConvertible {
  var small = Double.infinity
  var large = Double.infinity
  var rounds = 0

  /// Whether every effect reduced every action it sends. The times mean
  /// nothing otherwise.
  var reducedAll = true

  /// How many times longer a send of the large effect takes than a send of
  /// the small one.
  var ratio: Double {
    large / (small * Double(sizeFactor))
  }

  var description: String {
    "after \(rounds) rounds \(smallCount) sends took \(small) s and "
      + "\(smallCount * sizeFactor) sends \(large) s"
  }
}

@MainActor
private func measure(_ shape: DeepDeliveryShape) async -> DeliveryCosts {
  // One-time costs of the first use stay out of the first round.
  _ = await deliveryCost(of: shape, count: smallCount)
  var costs = DeliveryCosts()
  for round in 1...maximumRounds {
    let before = await deliveryCost(of: shape, count: smallCount)
    let large = await deliveryCost(of: shape, count: smallCount * sizeFactor)
    let after = await deliveryCost(of: shape, count: smallCount)
    if ![before, large, after].allSatisfy(\.reducedAll) {
      costs.reducedAll = false
    }
    costs.small = min(costs.small, max(before.seconds, after.seconds))
    costs.large = min(costs.large, large.seconds)
    costs.rounds = round
    if round >= minimumRounds, costs.ratio < costRatioLimit { break }
  }
  return costs
}

@MainActor
@Suite("Test store delivery scaling", .serialized, .timeLimit(.minutes(5)))
struct TestStoreDeliveryScalingTests {
  @Test(
    "A test store buffers and reduces the actions of a deep effect in time linear in their number",
    arguments: DeepDeliveryShape.allCases)
  func deepEffectCostsLinearTime(shape: DeepDeliveryShape) async {
    let costs = await measure(shape)

    #expect(costs.reducedAll, "an effect did not reduce every action it sends")
    #expect(costs.ratio < costRatioLimit, "\(costs)")
  }
}
