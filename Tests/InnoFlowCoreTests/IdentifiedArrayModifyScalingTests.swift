// MARK: - IdentifiedArrayModifyScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

// Locks that `IdentifiedArray.modify(id:_:)` mutates the stored element in
// place: appending to an array the element holds costs the same whether that
// array is short or long. A write through `subscript(id:)` copies the element
// out and back, so while the copy is mutated the stored element still shares
// the array and every append copies all of it; before `modify(id:_:)` that
// was the only id-keyed mutation, and it measured a ratio of about 35 here.
// The array here is shared with no other value. In a store's reducer the
// state from before the action shares it, so the first write in each action
// copies either way and only the later writes in that action are saved.

// MARK: - Measurement
//
// A measurement appends `appendsPerMeasurement` values to the payload of one
// element of a small array, through `modify(id:_:)`. The payload holds
// `longPayloadCount` values in the long measurement and `shortPayloadCount`
// in the short one, with room for the appends, so an in-place append never
// reallocates and costs the same in both: a ratio of about 1.
//
// The time is the CPU time of the measuring thread, so the time the thread
// waits for a core is not part of it. The thread can still run slowly for a
// while, which only adds time. So each round measures a short payload right
// before the long one and another right after it and counts the slower of
// the two: a slow period that begins or ends during the long measurement
// slows the round's short time as well. Each measurement keeps the fastest
// time seen over the rounds. Rounds after `minimumRounds` run only while the
// ratio has not come below the limit.

private let shortPayloadCount = 16
private let longPayloadCount = 65_536
private let appendsPerMeasurement = 256
private let minimumRounds = 3
private let maximumRounds = 8
private let costRatioLimit = 3.0

private struct PayloadRow: Identifiable, Sendable {
  let id: Int
  var payload: [Int]
}

/// Seconds of CPU time the calling thread spends in `body`.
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

/// One measurement: the CPU time of the appends, and whether the payload
/// holds every appended value afterwards.
private func appendSeconds(payloadCount: Int) -> (seconds: Double, appendedEveryValue: Bool) {
  var rows = IdentifiedArrayOf<PayloadRow>(
    uniqueElements: (0..<3).map { id in
      var payload = [Int](repeating: id, count: payloadCount)
      payload.reserveCapacity(payloadCount + appendsPerMeasurement)
      return PayloadRow(id: id, payload: payload)
    }
  )
  let seconds = cpuSeconds {
    for value in 0..<appendsPerMeasurement {
      rows.modify(id: 1) { $0.payload.append(value) }
    }
  }
  let payload = rows[id: 1]?.payload ?? []
  let appendedEveryValue =
    payload.count == payloadCount + appendsPerMeasurement
    && payload.suffix(appendsPerMeasurement).elementsEqual(0..<appendsPerMeasurement)
  return (seconds, appendedEveryValue)
}

/// What the rounds measured, in seconds of CPU time.
private struct AppendCost: CustomStringConvertible {
  /// The slower short measurement of the round in which that one was fastest.
  var short = Double.infinity

  /// The fastest long measurement.
  var long = Double.infinity

  var rounds = 0

  /// Whether every measurement appended every value. The times mean nothing
  /// otherwise.
  var appendedEveryValue = true

  /// How many times longer the appends to a long payload take.
  var ratio: Double { long / short }

  var description: String {
    """
    after \(rounds) rounds \(appendsPerMeasurement) appends took \(short) s to a payload of \
    \(shortPayloadCount) values and \(long) s to one of \(longPayloadCount)
    """
  }
}

private func appendCost() -> AppendCost {
  // One-time costs of the first use stay out of the first round.
  _ = appendSeconds(payloadCount: shortPayloadCount)
  var cost = AppendCost()
  for round in 1...maximumRounds {
    let before = appendSeconds(payloadCount: shortPayloadCount)
    let long = appendSeconds(payloadCount: longPayloadCount)
    let after = appendSeconds(payloadCount: shortPayloadCount)
    cost.appendedEveryValue =
      cost.appendedEveryValue && before.appendedEveryValue && long.appendedEveryValue
      && after.appendedEveryValue
    cost.short = min(cost.short, max(before.seconds, after.seconds))
    cost.long = min(cost.long, long.seconds)
    cost.rounds = round
    if round >= minimumRounds, cost.ratio < costRatioLimit { break }
  }
  return cost
}

@Suite("IdentifiedArray in-place modification scaling", .serialized, .timeLimit(.minutes(5)))
struct IdentifiedArrayModifyScalingTests {
  @Test("Mutating an element through modify(id:_:) costs the same however much storage it holds")
  func modifyCostIsIndependentOfElementStorage() {
    let cost = appendCost()

    #expect(cost.appendedEveryValue, "a measurement did not append every value")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
