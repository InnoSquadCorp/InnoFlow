// MARK: - ProjectionReleaseScalingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

// Locks two costs that must not grow with the number of selections sharing
// one dependency bucket: releasing a selection, and removing an observer from
// the bucket, which must not copy the whole bucket. The checks measure time,
// so they stay a host suite outside the focused platform runtime inventory,
// whose consistency suites hold deterministic assertions.

private struct ScalingFeature: Reducer {
  struct State: Equatable, Sendable {
    var count = 0
  }

  enum Action: Sendable {
    case increment
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .increment:
      state.count += 1
    }
    return .none
  }
}

@MainActor
private final class IdleObserver: ProjectionObserver {
  func refreshFromParentStore() -> Bool { false }
}

// MARK: - Measurement
//
// A measurement builds chunks of `chunkSize` items in one bucket and times
// the release of each chunk, first built first. The crowd is
// `crowdChunkCount` chunks in one bucket; the reference is one chunk alone in
// a bucket of its own. While a release is O(1), a chunk of the crowd costs
// what a lone chunk costs, however many others share its bucket, and the
// crowd costs about as much as that many lone chunks: a ratio of about 1. A
// release that copies its bucket measured a ratio above 10.
//
// The time is the CPU time of the measuring thread, so the time the thread
// waits for a core is not part of it, however many other threads its system
// runs. The thread can still run slowly for a while, on a slower core, with a
// cache to refill, or in a virtual machine that waits for its host, which
// only adds time. So each round releases a lone chunk right before the crowd
// and another right after it and counts the slower of the two: a slow period
// that begins or ends while the crowd is released slows the round's lone
// time as well. Every chunk keeps the fastest time seen at its position over
// the rounds. Rounds after `minimumRounds` run only while the ratio has not
// come below the limit; they bring each minimum closer to the true cost,
// never below it.

// Every round runs on the MainActor without suspending, so the sizes stay
// small and the rounds yield in between: tests that run in the same process
// must not be starved past their own deadlines.
private let chunkSize = 125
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

/// Chunks of `chunkSize` items that share one bucket.
@MainActor
private protocol ChunkedBucket {
  /// Builds `chunkCount` chunks in a new bucket.
  init(chunkCount: Int)

  /// The items the registry of the bucket still serves.
  var registeredCount: Int { get }

  /// Releases the chunks, first built first, and returns the seconds of CPU
  /// time each took.
  mutating func release() -> [Double]
}

/// Selections that depend on one key path of one store.
@MainActor
private struct SelectionBucket: ChunkedBucket {
  private let store: Store<ScalingFeature>
  private var chunks: [[SelectedStore<Int>]]

  init(chunkCount: Int) {
    let store = Store(reducer: ScalingFeature(), initialState: .init())
    chunks = (0..<chunkCount).map { _ in
      (0..<chunkSize).map { _ in store.select(dependingOn: \.count) { $0 } }
    }
    self.store = store
  }

  var registeredCount: Int { store.projectionObserverStats.registeredObservers }

  mutating func release() -> [Double] {
    chunks.indices.map { index in
      cpuSeconds { chunks[index].removeAll() }
    }
  }
}

/// Observers that share one dependency of one registry.
@MainActor
private struct ObserverBucket: ChunkedBucket {
  private let registry: ProjectionObserverRegistry<Int>
  private let chunks: [[IdleObserver]]

  init(chunkCount: Int) {
    let registry = ProjectionObserverRegistry<Int>()
    chunks = (0..<chunkCount).map { _ in
      (0..<chunkSize).map { _ in
        let observer = IdleObserver()
        registry.register(
          observer,
          registration: .dependency(.keyPath(\Int.self), hasChanged: { $0 != $1 })
        )
        return observer
      }
    }
    self.registry = registry
  }

  var registeredCount: Int { registry.statsSnapshot.registeredObservers }

  func release() -> [Double] {
    chunks.map { chunk in
      cpuSeconds {
        for observer in chunk {
          registry.unregister(ObjectIdentifier(observer))
        }
      }
    }
  }
}

/// What the rounds measured, in seconds of CPU time.
private struct ReleaseCost: CustomStringConvertible {
  /// The slower lone chunk of the round in which that one was fastest.
  var alone = Double.infinity

  /// The fastest release seen at every chunk position of the crowd.
  var crowded = [Double](repeating: .infinity, count: crowdChunkCount)

  var rounds = 0

  /// Whether the registries served every item before the releases of every
  /// round and none after them. The times mean nothing otherwise.
  var releasedEveryItem = true

  /// How many times longer the crowd takes to release than as many lone chunks.
  var ratio: Double {
    crowded.reduce(0, +) / (alone * Double(crowded.count))
  }

  var description: String {
    "after \(rounds) rounds a lone chunk took \(alone) s and the chunks of the crowd \(crowded) s"
  }
}

@MainActor
private func releaseCost<Bucket: ChunkedBucket>(of _: Bucket.Type) async -> ReleaseCost {
  // One-time costs of the first use stay out of the first round.
  var first = Bucket(chunkCount: 1)
  _ = first.release()
  var cost = ReleaseCost()
  for round in 1...maximumRounds {
    var crowd = Bucket(chunkCount: crowdChunkCount)
    var before = Bucket(chunkCount: 1)
    var after = Bucket(chunkCount: 1)
    let built = [crowd.registeredCount, before.registeredCount, after.registeredCount]
    let aloneBefore = before.release()[0]
    let crowded = crowd.release()
    let aloneAfter = after.release()[0]
    let left = [crowd.registeredCount, before.registeredCount, after.registeredCount]
    if built != [crowdChunkCount * chunkSize, chunkSize, chunkSize] || left != [0, 0, 0] {
      cost.releasedEveryItem = false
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
@Suite("Projection release scaling", .serialized, .timeLimit(.minutes(5)))
struct ProjectionReleaseScalingTests {
  @Test("Releasing selections that share one dependency costs time linear in their number")
  func releasingSelectionsOfOneDependencyIsLinear() async {
    let cost = await releaseCost(of: SelectionBucket.self)

    #expect(cost.releasedEveryItem, "the rounds did not register and release every item")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }

  // A released selection only retires. The registry removes an observer's
  // entry when asked to, and when an observer registers at the address of a
  // released one; that removal must not copy the bucket out of its storage.
  @Test("Removing observers that share one dependency costs time linear in their number")
  func removingObserversOfOneDependencyIsLinear() async {
    let cost = await releaseCost(of: ObserverBucket.self)

    #expect(cost.releasedEveryItem, "the rounds did not register and release every item")
    #expect(cost.ratio < costRatioLimit, "\(cost)")
  }
}
