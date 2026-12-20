// MARK: - TestStoreDeliveryOrderEquivalenceTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

@testable import InnoFlowTesting

// Locks that a test store decides where a `Store` handles a delivered value
// exactly as it did when a rank stored its path of indices and an ordered
// placement scanned the buffer from its head. The reference model below is
// that representation; generated rank trees and buffer histories compare
// every decision of the two.

/// A rank as a path of indices, compared lexicographically: the
/// representation `TestStoreRank` replaced.
private struct ReferenceRank: Comparable {
  var path: [UInt64]

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.path.lexicographicallyPrecedes(rhs.path)
  }
}

/// The order of a delivered value with a reference rank.
private struct ReferenceOrder: Comparable {
  var event: UInt64
  var rank: ReferenceRank
  var order: UInt64

  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.event != rhs.event { return lhs.event < rhs.event }
    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
    return lhs.order < rhs.order
  }
}

/// A deterministic generator (SplitMix64).
private struct GeneratorState {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  mutating func below(_ bound: Int) -> Int {
    Int(next() % UInt64(bound))
  }
}

/// Ranks built the ways the delivery order builds them, each with its path.
@MainActor
private struct RankTree {
  var ranks: [TestStoreRank] = [.origin]
  var paths: [ReferenceRank] = [ReferenceRank(path: [])]
  /// The next index a walk appends, by the rank it was created from.
  private var nextIndices: [Int: UInt64] = [:]

  /// Grows the tree by `count` ranks.
  mutating func grow(by count: Int, using generator: inout GeneratorState) {
    for _ in 0..<count {
      let parent: Int
      switch generator.below(4) {
      case 0: parent = ranks.count - 1  // the newest: deep chains
      case 1: parent = max(0, ranks.count - 1 - generator.below(8))  // a recent one
      default: parent = generator.below(ranks.count)  // any one
      }
      switch generator.below(8) {
      case 0, 1:
        // A job queued when the job before it ends, or a walk that resumed.
        append(TestStoreRank.last, to: parent)
      case 2:
        // A child of a `merge`: its index among its siblings, then `last`.
        let child = append(UInt64(generator.below(4)), to: parent)
        append(TestStoreRank.last, to: child)
      case 3:
        // A path in use again: the same rank must come back.
        append(UInt64(generator.below(3)), to: parent)
      default:
        // What a walk delivers or creates next.
        let index = nextIndices[parent, default: 0]
        nextIndices[parent] = index + 1
        append(index, to: parent)
      }
    }
  }

  /// Appends one chain `length` deep under the newest rank.
  mutating func growChain(length: Int, using generator: inout GeneratorState) {
    for _ in 0..<length {
      let index = generator.below(3) == 0 ? TestStoreRank.last : UInt64(generator.below(2))
      append(index, to: ranks.count - 1)
    }
  }

  @discardableResult
  private mutating func append(_ index: UInt64, to parent: Int) -> Int {
    ranks.append(ranks[parent].appending(index))
    paths.append(ReferenceRank(path: paths[parent].path + [index]))
    return ranks.count - 1
  }
}

/// Compares the two representations on `pairs` pairs of ranks of `tree`,
/// and on every rank with its neighbors; returns the pairs that disagree.
@MainActor
private func disagreements(
  in tree: RankTree, pairs: Int, using generator: inout GeneratorState
) -> [String] {
  var found: [String] = []
  func check(_ lhs: Int, _ rhs: Int) {
    let rank = (tree.ranks[lhs], tree.ranks[rhs])
    let path = (tree.paths[lhs], tree.paths[rhs])
    if (rank.0 < rank.1) != (path.0 < path.1) || (rank.0 == rank.1) != (path.0 == path.1) {
      found.append(
        "\(path.0.path.suffix(6)) (\(path.0.path.count)) vs \(path.1.path.suffix(6)) (\(path.1.path.count))"
      )
    }
  }
  for index in tree.ranks.indices {
    check(index, index)
    if index > 0 { check(index, index - 1) }
    if index > 1 { check(index - 2, index) }
  }
  for _ in 0..<pairs {
    check(generator.below(tree.ranks.count), generator.below(tree.ranks.count))
  }
  return found
}

/// A buffer of values with reference orders, placed the way the action
/// queue placed them before: an ordered placement scans from the head.
private struct ReferenceBuffer {
  var values: [(id: Int, order: ReferenceOrder, delivery: TestStoreDelivery)] = []

  mutating func placeOrdered(_ id: Int, _ order: ReferenceOrder, _ delivery: TestStoreDelivery) {
    let index = values.firstIndex { $0.order > order } ?? values.endIndex
    values.insert((id, order, delivery), at: index)
  }

  mutating func placeFront(
    _ id: Int, _ order: ReferenceOrder, _ delivery: TestStoreDelivery,
    behind predecessor: TestStoreDelivery?
  ) {
    let index =
      predecessor.flatMap { predecessor in
        values.firstIndex { $0.delivery === predecessor }.map { $0 + 1 }
      } ?? 0
    values.insert((id, order, delivery), at: index)
  }
}

/// A delivery placed at `storeOrder` whose anchor chain queues no further
/// marker: it has no unsettled member.
@MainActor
private func placedDelivery(at storeOrder: TestStoreOrder) -> TestStoreDelivery {
  let delivery = TestStoreDelivery.sent(at: storeOrder, opening: nil)
  delivery.settle()
  return delivery
}

@MainActor
private func bufferedIDs(of queue: ActionQueue<Int>) -> [Int] {
  var ids: [Int] = []
  queue.forEachBuffered { ids.append($0.action) }
  return ids
}

/// Replays one generated buffer history on an action queue and on the
/// reference buffer, and returns the first step after which they differ.
@MainActor
private func firstDivergence(seed: UInt64, steps: Int) -> String? {
  var generator = GeneratorState(state: seed)
  var tree = RankTree()
  tree.grow(by: 120, using: &generator)
  tree.growChain(length: 200, using: &generator)
  let queue = ActionQueue<Int>(opensAnchorChains: false)
  var reference = ReferenceBuffer()
  var nextID = 0
  var popped: [(id: Int, order: ReferenceOrder, delivery: TestStoreDelivery)] = []
  /// Where the current walk delivers: an event, and ranks under one rank.
  var walk = (event: UInt64(1), rank: 0, next: 0)

  func order(event: UInt64, rank: Int, order: UInt64) -> (TestStoreOrder, ReferenceOrder) {
    (
      TestStoreOrder(event: event, rank: tree.ranks[rank], order: order),
      ReferenceOrder(event: event, rank: tree.paths[rank], order: order)
    )
  }

  for step in 0..<steps {
    nextID += 1
    let id = nextID
    switch generator.below(16) {
    case 0, 1, 2, 3, 4, 5:
      // A walk delivers in order; now and then it moves to another place.
      if generator.below(10) == 0 {
        walk = (UInt64(1 + generator.below(4)), generator.below(tree.ranks.count), 0)
      }
      walk.next += 1
      // At one rank in delivery order, or at the ranks created after it.
      let sameRank = generator.below(2) == 0
      let rank = sameRank ? walk.rank : min(walk.rank + walk.next, tree.ranks.count - 1)
      let (storeOrder, referenceOrder) = order(
        event: walk.event, rank: rank,
        order: sameRank ? UInt64(walk.next) : UInt64(generator.below(3)))
      let delivery = placedDelivery(at: storeOrder)
      queue.enqueue(
        id, context: nil, tracksActivity: false, delivery: delivery, placement: .ordered)
      reference.placeOrdered(id, referenceOrder, delivery)
    case 6, 7:
      // Any order, with ties.
      let (storeOrder, referenceOrder) = order(
        event: UInt64(1 + generator.below(4)), rank: generator.below(tree.ranks.count),
        order: UInt64(generator.below(3)))
      let delivery = placedDelivery(at: storeOrder)
      queue.enqueue(
        id, context: nil, tracksActivity: false, delivery: delivery, placement: .ordered)
      reference.placeOrdered(id, referenceOrder, delivery)
    case 8:
      // A value handled at its own delivery, behind every buffered one.
      let delivery = queue.enqueue(id, context: nil, tracksActivity: false)
      let storeOrder = delivery.storeOrder
      reference.values.append(
        (
          id,
          ReferenceOrder(
            event: storeOrder.event, rank: ReferenceRank(path: []), order: storeOrder.order),
          delivery
        ))
    case 9:
      // A plain follow-up, right behind the value its action was handled with.
      guard let handled = reference.values.randomElement(using: &generator) else { continue }
      let predecessor =
        generator.below(2) == 0 ? nil : reference.values.randomElement(using: &generator)?.delivery
      let delivery = TestStoreDelivery.drained(after: handled.delivery, isAction: false)
      queue.enqueue(
        id, context: nil, tracksActivity: false, delivery: delivery,
        placement: .front(behind: predecessor))
      reference.placeFront(id, handled.order, delivery, behind: predecessor)
    case 10, 11, 12:
      // The test receives the first buffered value.
      let entry = queue.popBuffered()
      if let first = reference.values.first {
        reference.values.removeFirst()
        popped.append(first)
      }
      _ = entry
    case 13:
      // The first value taken is put back.
      guard let last = popped.popLast() else { continue }
      queue.restoreFirst(
        ActionQueue<Int>.QueuedAction(
          action: last.id, context: nil, delivery: last.delivery, tracksActivity: false))
      reference.values.insert(last, at: 0)
    case 14:
      // A cancellation withdraws some buffered values.
      let modulus = 2 + generator.below(5)
      queue.withdraw { entry, _ in entry.action % modulus == 0 }
      reference.values.removeAll { $0.id % modulus == 0 }
    default:
      // Many values are taken at once, so the buffer compacts its storage.
      for _ in 0..<generator.below(80) {
        _ = queue.popBuffered()
        if let first = reference.values.first {
          reference.values.removeFirst()
          popped.append(first)
        }
      }
    }
    let actual = bufferedIDs(of: queue)
    let expected = reference.values.map(\.id)
    if actual != expected {
      return
        "seed \(seed), step \(step): buffered \(actual.suffix(12)), expected \(expected.suffix(12))"
    }
  }
  return nil
}

extension GeneratorState: RandomNumberGenerator {}

@MainActor
@Suite("Test store delivery order equivalence", .timeLimit(.minutes(2)))
struct TestStoreDeliveryOrderEquivalenceTests {
  @Test(
    "Ranks compare as the paths of indices they stand for",
    arguments: [UInt64(1), 2, 3, 4, 5, 6, 7, 8])
  func ranksCompareAsPaths(seed: UInt64) {
    var generator = GeneratorState(state: seed)
    var tree = RankTree()
    tree.grow(by: 250, using: &generator)
    tree.growChain(length: 300, using: &generator)
    tree.grow(by: 250, using: &generator)

    let found = disagreements(in: tree, pairs: 3_000, using: &generator)

    #expect(found.count == 0, "pairs disagree, first: \(found.prefix(3))")
  }

  @Test(
    "Orders of delivered values compare as before",
    arguments: [UInt64(11), 12, 13, 14])
  func ordersCompareAsBefore(seed: UInt64) {
    var generator = GeneratorState(state: seed)
    var tree = RankTree()
    tree.grow(by: 300, using: &generator)
    var orders: [(TestStoreOrder, ReferenceOrder)] = []
    for _ in 0..<400 {
      let event = UInt64(1 + generator.below(3))
      let rank = generator.below(tree.ranks.count)
      let order = UInt64(generator.below(3))
      orders.append(
        (
          TestStoreOrder(event: event, rank: tree.ranks[rank], order: order),
          ReferenceOrder(event: event, rank: tree.paths[rank], order: order)
        ))
    }

    var disagreeing = 0
    for lhs in orders {
      for rhs in orders.prefix(100) where (lhs.0 < rhs.0) != (lhs.1 < rhs.1) {
        disagreeing += 1
      }
    }

    #expect(disagreeing == 0)
  }

  @Test(
    "An ordered placement buffers a value where a scan from the head placed it",
    arguments: [UInt64(21), 22, 23, 24, 25, 26])
  func orderedPlacementMatchesHeadScan(seed: UInt64) {
    let divergence = firstDivergence(seed: seed, steps: 1_500)

    #expect(divergence == nil, "\(divergence ?? "")")
  }
}
