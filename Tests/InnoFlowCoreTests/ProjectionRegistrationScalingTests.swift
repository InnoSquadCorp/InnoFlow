// MARK: - ProjectionRegistrationScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

// Locks that registering projections costs amortised constant time however
// many the registry already serves. The first `scope(collection:)` of a
// collection registers one row per element, and a body that creates many
// selections registers one each; a registry that compacted its entries at a
// fixed interval of registrations made both quadratic. The rows of one
// collection are measured, where a compaction costs the most per entry, and
// the registry is measured directly, because the scoping work that surrounds
// a registration would hide the quadratic term at sizes that keep a
// MainActor job short.
// The checks measure time, so they stay a host suite outside the focused
// platform runtime inventory, whose consistency suites hold deterministic
// assertions.

@MainActor
private final class IdleObserver: ProjectionObserver {
  func refreshFromParentStore() -> Bool { false }
}

// MARK: - Measurement
//
// A measurement registers `smallCount` observers in a new registry alone,
// then `scaleFactor` times as many in another, then `smallCount` again. While
// a registration costs amortised constant time the larger registry costs
// about `scaleFactor` times what the small one costs: a ratio of about 1. A
// registry that compacts every entry at a fixed interval of registrations
// measured a ratio of about 18, six times the limit: its excess grows with
// `scaleFactor`, which is chosen to keep that margin.
//
// As in `ProjectionReleaseScalingTests`, the time is the CPU time of the
// measuring thread, the small registry is measured right before and right
// after the large one and the slower of the two counts, every size keeps its
// fastest time over the rounds, and rounds after `minimumRounds` run only
// while the ratio has not come below the limit. Every round stays a short
// MainActor job and the rounds yield in between, so tests that run in the
// same process are not starved past their own deadlines.

private let smallCount = 1_000
private let scaleFactor = 32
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

/// The registration of the row of element `index` of one collection, as the
/// first `scope(collection:)` registers its rows.
private func rowRegistration(for index: Int) -> ProjectionObserverRegistration<[Int]> {
  .collectionElement(
    .init(
      collection: \[Int].self as AnyKeyPath,
      elementID: AnyHashable(index),
      change: { _, _ in .none },
      prepareStructuralRefresh: { _, _ in nil }
    )
  )
}

/// Registers `count` observers in a new registry and returns the seconds of
/// CPU time the registrations took, and how many observers the registry then
/// served.
@MainActor
private func registrationCost(count: Int) -> (Double, Int) {
  let registry = ProjectionObserverRegistry<[Int]>()
  let observers = (0..<count).map { _ in IdleObserver() }
  let registrations = (0..<count).map(rowRegistration(for:))
  let seconds = cpuSeconds {
    for (observer, registration) in zip(observers, registrations) {
      registry.register(observer, registration: registration)
    }
  }
  let registered = registry.statsSnapshot.registeredObservers
  withExtendedLifetime(observers) {}
  return (seconds, registered)
}

/// What the rounds measured, in seconds of CPU time.
private struct RegistrationCost: CustomStringConvertible {
  /// The slower small registry of the round in which that one was fastest.
  var small = Double.infinity

  /// The fastest large registry.
  var large = Double.infinity

  var rounds = 0

  /// Whether every registry served every observer it registered. The times
  /// mean nothing otherwise.
  var registeredEveryObserver = true

  /// How many times longer the large registry takes than `scaleFactor` small
  /// ones.
  var ratio: Double {
    large / (small * Double(scaleFactor))
  }

  var description: String {
    "after \(rounds) rounds \(smallCount) registrations took \(small) s and "
      + "\(smallCount * scaleFactor) took \(large) s"
  }
}

@MainActor
private func measuredRegistrationCost() async -> RegistrationCost {
  // One-time costs of the first use stay out of the first round.
  _ = registrationCost(count: smallCount)
  var cost = RegistrationCost()
  for round in 1...maximumRounds {
    let (smallBefore, registeredBefore) = registrationCost(count: smallCount)
    let (large, registeredLarge) = registrationCost(count: smallCount * scaleFactor)
    let (smallAfter, registeredAfter) = registrationCost(count: smallCount)
    if [registeredBefore, registeredLarge, registeredAfter]
      != [smallCount, smallCount * scaleFactor, smallCount]
    {
      cost.registeredEveryObserver = false
    }
    cost.small = min(cost.small, max(smallBefore, smallAfter))
    cost.large = min(cost.large, large)
    cost.rounds = round
    await Task.yield()
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@MainActor
@Suite("Projection registration scaling", .serialized, .timeLimit(.minutes(5)))
struct ProjectionRegistrationScalingTests {
  @Test("Registering the rows of one collection costs time linear in their number")
  func registeringRowsIsLinear() async {
    let cost = await measuredRegistrationCost()

    #expect(cost.registeredEveryObserver, "the rounds did not register every observer")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
