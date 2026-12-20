// MARK: - TestStoreWithdrawalScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import InnoFlowTesting
import Testing

@testable import InnoFlowCoreTestSupport

// Locks the cost of a cancellation that a walk the test store follows deep
// inside a `merge` fold interprets: for a buffered value it does not cover, it
// must not cost in proportion to how deep the walk is nested. The check
// measures time, so it stays a host suite outside the focused platform runtime
// inventory, whose consistency suites hold deterministic assertions.

// MARK: - Measurement
//
// Both folds nest `foldDepth` effects, one at a time; every `sendInterval`-th
// one sends an action and the others cancel an identifier no sent action is
// under. The reference fold runs work in place of each send, so its
// cancellations find nothing buffered. While a cancellation checks whether it
// covers a buffered value before it compares where a store handles that
// value, the fold that sends costs about what the reference costs: a ratio of
// about 1. Comparing first costs, for every cancellation and buffered value,
// time in proportion to the nesting, and measured a ratio above 6.
//
// The time is the CPU time of the main thread, which runs the test store's
// work. Other work can run there meanwhile, which only adds time, so each round
// runs the reference right before the fold that sends and again right after
// it and counts the slower of the two, and each fold keeps its fastest time
// over the rounds. Rounds after `minimumRounds` run only while the ratio has
// not come below the limit.
private let foldDepth = 300
private let sendInterval = 10
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0

private struct WithdrawalFold: Reducer {
  struct State: Equatable, Sendable {
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(sends: Bool)
    case leaf
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let sends):
      var effect = EffectTask<Action>.none
      for index in 0..<foldDepth {
        let leaf: EffectTask<Action>
        if index.isMultiple(of: sendInterval) {
          leaf = sends ? .send(.leaf) : .run { _ in }
        } else {
          leaf = .cancel(EffectID("withdrawal"))
        }
        effect = .merge(effect, leaf)
      }
      return effect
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

/// The main-thread CPU time a test store spends on one fold, and whether it
/// reduced every action the fold sends.
@MainActor
private func foldCost(sends: Bool) async -> (seconds: Double, reducedAll: Bool) {
  let store = TestStore(
    reducer: WithdrawalFold(), initialState: .init(),
    effectTimeout: scaledTestDeadline(.seconds(60)))
  store.exhaustivity = .off
  let start = threadSeconds()
  await store.send(.start(sends: sends))
  await store.finish()
  let seconds = threadSeconds() - start
  let expected = sends ? (foldDepth + sendInterval - 1) / sendInterval : 0
  return (seconds, store.state.received == expected)
}

/// What the rounds measured, in seconds of CPU time.
private struct FoldCosts: CustomStringConvertible {
  var reference = Double.infinity
  var sending = Double.infinity
  var rounds = 0

  /// Whether every fold reduced every action it sends. The times mean
  /// nothing otherwise.
  var reducedAll = true

  /// How many times longer the fold that sends takes than the reference.
  var ratio: Double {
    sending / reference
  }

  var description: String {
    "after \(rounds) rounds the reference fold took \(reference) s and the fold that sends "
      + "\(sending) s"
  }
}

@MainActor
private func measure() async -> FoldCosts {
  // One-time costs of the first use stay out of the first round.
  _ = await foldCost(sends: true)
  var costs = FoldCosts()
  for round in 1...maximumRounds {
    let before = await foldCost(sends: false)
    let sending = await foldCost(sends: true)
    let after = await foldCost(sends: false)
    if ![before, sending, after].allSatisfy(\.reducedAll) {
      costs.reducedAll = false
    }
    costs.reference = min(costs.reference, max(before.seconds, after.seconds))
    costs.sending = min(costs.sending, sending.seconds)
    costs.rounds = round
    if round >= minimumRounds, costs.ratio < costRatioLimit { break }
  }
  return costs
}

@MainActor
@Suite("Test store withdrawal scaling", .serialized, .timeLimit(.minutes(5)))
struct TestStoreWithdrawalScalingTests {
  @Test("A cancellation deep in a merge fold skips the buffered values it does not cover cheaply")
  func cancellationDeepInMergeFoldSkipsUncoveredValuesCheaply() async {
    let costs = await measure()

    #expect(costs.reducedAll, "a fold did not reduce every action it sends")
    #expect(costs.ratio < costRatioLimit, "\(costs)")
  }
}
