// MARK: - FlowTaskUnstartedActivityTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Dispatch
import InnoFlowCore
import Synchronization
import Testing

// A dispatch can hold work that was handed off but has not started, such as
// a root interpreter walk waiting for its turn. Cancelling the dispatch
// releases that work and ends its activity before `cancel()` returns, unless
// the work was claimed as it started; one critical section decides between a
// claim and a cancellation.

private final class EventLog: Sendable {
  private let events = Mutex<[String]>([])

  func add(_ event: String) { events.withLock { $0.append(event) } }

  var all: [String] { events.withLock { $0 } }
}

@Suite("FlowTask unstarted activities", .timeLimit(.minutes(2)))
struct FlowTaskUnstartedActivityTests {
  @Test("Cancelling before the claim releases the work once and finishes the dispatch")
  func cancellationReleasesUnclaimedWork() {
    let log = EventLog()
    let tracker = FlowTaskTracker(
      onFinish: { _ in log.add("finish") },
      onCancel: { _ in log.add("cancel") })
    let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })
    tracker.observeCompletion { log.add("completion") }
    #expect(!tracker.isFinished)

    tracker.cancel()
    // The cancellation is recorded before the release, and the dispatch
    // finishes after it, all before `cancel()` returns.
    #expect(log.all == ["cancel", "release", "finish", "completion"])
    #expect(tracker.isFinished)
    #expect(!tracker.claimUnstartedActivity(token))

    tracker.cancel()
    tracker.endActivity(token)
    #expect(log.all == ["cancel", "release", "finish", "completion"])
  }

  @Test("Claimed work is not released by a later cancellation and holds the dispatch until it ends")
  func claimedWorkIsNotReleased() {
    let log = EventLog()
    let tracker = FlowTaskTracker()
    let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })
    #expect(tracker.claimUnstartedActivity(token))

    tracker.cancel()
    #expect(tracker.isCancelled)
    #expect(!tracker.isFinished)

    tracker.endActivity(token)
    #expect(tracker.isFinished)
    #expect(log.all.isEmpty)
  }

  @Test("Beginning on a cancelled dispatch releases the work at once and holds nothing")
  func beginningOnCancelledDispatchReleasesAtOnce() {
    let log = EventLog()
    let tracker = FlowTaskTracker()
    let running = tracker.beginActivity()
    tracker.cancel()

    let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })
    #expect(log.all == ["release"])
    #expect(!tracker.claimUnstartedActivity(token))

    // Only the running activity holds the dispatch.
    #expect(!tracker.isFinished)
    tracker.endActivity(running)
    #expect(tracker.isFinished)
  }

  @Test("Beginning on a finished dispatch holds nothing and leaves the work free to start")
  func beginningOnFinishedDispatchLeavesWorkFree() {
    let log = EventLog()
    let tracker = FlowTaskTracker()
    tracker.endActivity(tracker.beginActivity())
    #expect(tracker.isFinished)

    let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })
    #expect(tracker.claimUnstartedActivity(token))
    tracker.endActivity(token)
    #expect(tracker.isFinished)
    #expect(log.all.isEmpty)
  }

  @Test("Ending unclaimed work forgets its release")
  func endingUnclaimedWorkForgetsItsRelease() {
    let log = EventLog()
    let tracker = FlowTaskTracker()
    let running = tracker.beginActivity()
    let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })

    tracker.endActivity(token)
    tracker.cancel()
    #expect(log.all.isEmpty)
    #expect(!tracker.isFinished)

    tracker.endActivity(running)
    #expect(tracker.isFinished)
  }

  @Test("The release runs outside the tracker's lock, before its activity ends")
  func releaseRunsOutsideTheLock() {
    let log = EventLog()
    let tracker = FlowTaskTracker()
    _ = tracker.beginUnstartedActivity(releasingOnCancel: { [weak tracker] in
      // Each read takes the tracker's lock, which is not reentrant.
      let isCancelled = tracker?.isCancelled == true
      let isFinished = tracker?.isFinished == true
      log.add("cancelled=\(isCancelled) finished=\(isFinished)")
    })

    tracker.cancel()
    #expect(log.all == ["cancelled=true finished=false"])
    #expect(tracker.isFinished)
  }

  @Test("A claim racing a cancellation either starts the work or releases it, never both")
  func claimRacingCancellationDecidesOnce() {
    var outcomes: [[String]: Int] = [:]
    var holdsWhenClaimed = true
    var finishedWhenReleased = true
    for _ in 0..<2_000 {
      let log = EventLog()
      let tracker = FlowTaskTracker()
      let token = tracker.beginUnstartedActivity(releasingOnCancel: { log.add("release") })
      DispatchQueue.concurrentPerform(iterations: 2) { index in
        if index == 0 {
          if tracker.claimUnstartedActivity(token) { log.add("claim") }
        } else {
          tracker.cancel()
        }
      }
      let outcome = log.all
      outcomes[outcome, default: 0] += 1
      // Claimed work holds the dispatch until it ends; released work does
      // not hold it at all.
      if outcome == ["claim"], tracker.isFinished { holdsWhenClaimed = false }
      if outcome == ["release"], !tracker.isFinished { finishedWhenReleased = false }
      // Only claimed work ends its activity; a cancellation that released
      // the work has ended it.
      if outcome == ["claim"] { tracker.endActivity(token) }
      #expect(tracker.isFinished)
    }
    #expect(Set(outcomes.keys).isSubset(of: [["claim"], ["release"]]))
    #expect(holdsWhenClaimed)
    #expect(finishedWhenReleased)
  }
}
