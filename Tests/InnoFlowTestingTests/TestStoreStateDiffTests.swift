// MARK: - TestStoreStateDiffTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowTesting

// The `Diff:` section must point at the field that differs for values whose
// reflection is not their content: `Data` reflects a storage address, a class
// is reflected by identity, and `Duration` keeps private encoded fields.

private final class Box: Equatable {
  let value: Int
  init(_ value: Int) { self.value = value }
  static func == (lhs: Box, rhs: Box) -> Bool { lhs.value == rhs.value }
}

/// A node of an object graph that counts how often the diff reflects it. Its
/// debug description is fixed, so only the diff's walk reflects it.
private final class GraphNode: CustomReflectable, CustomDebugStringConvertible {
  final class Counter { var reflections = 0 }

  let next: GraphNode?
  let other: GraphNode?
  var value: Int
  let counter: Counter

  init(next: GraphNode?, other: GraphNode?, value: Int, counter: Counter) {
    self.next = next
    self.other = other
    self.value = value
    self.counter = counter
  }

  var customMirror: Mirror {
    counter.reflections += 1
    return Mirror(
      self, children: ["next": next as Any, "other": other as Any, "value": value],
      displayStyle: .class)
  }

  var debugDescription: String { "GraphNode" }

  /// A chain of `depth` nodes in which both references of a node lead to the
  /// same next node, so the number of paths doubles with every node.
  static func diamondChain(depth: Int, leafValue: Int, counter: Counter) -> GraphNode {
    var node = GraphNode(next: nil, other: nil, value: leafValue, counter: counter)
    for _ in 0..<depth {
      node = GraphNode(next: node, other: node, value: 0, counter: counter)
    }
    return node
  }

  /// A chain of `length` nodes in which a node's `next` leads to the node after
  /// it and its `other` skips one, so a node is reached by paths of many
  /// lengths. The last node holds `leafValue`.
  static func skipChain(length: Int, leafValue: Int, counter: Counter) -> GraphNode {
    var later: [GraphNode] = [GraphNode(next: nil, other: nil, value: leafValue, counter: counter)]
    for _ in 1..<length {
      let next = later[later.count - 1]
      let other = later.count >= 2 ? later[later.count - 2] : nil
      later.append(GraphNode(next: next, other: other, value: 0, counter: counter))
    }
    return later[later.count - 1]
  }
}

/// An object that only its stored properties tell apart: it is not
/// `Equatable`, and its description is fixed.
private final class Leaf: CustomDebugStringConvertible {
  let value: Int
  init(value: Int) { self.value = value }
  var debugDescription: String { "Leaf" }
}

/// A link of a chain that is one level deeper with every link.
private final class Link {
  let next: Any
  init(next: Any) { self.next = next }

  /// A chain of `count` links (at least one) that ends in `end`.
  static func chain(count: Int, to end: AnyObject) -> Link {
    var link = Link(next: end)
    for _ in 1..<count { link = Link(next: link) }
    return link
  }
}

/// A node whose reference can point back at itself.
private final class CycleNode {
  var next: CycleNode?
  let value: Int
  init(value: Int) { self.value = value }
}

private class BaseRecord {
  let base: Int
  init(base: Int) { self.base = base }
}

private final class DerivedRecord: BaseRecord, Equatable {
  let own: Int
  init(base: Int, own: Int) {
    self.own = own
    super.init(base: base)
  }
  static func == (lhs: DerivedRecord, rhs: DerivedRecord) -> Bool {
    lhs.base == rhs.base && lhs.own == rhs.own
  }
}

private struct DiffState: Equatable {
  var blob = Data()
  var box = Box(0)
  var timeout: Duration = .zero
  var count = 0
}

/// Two values that `==` tells apart but that print the same.
private struct Opaque: Equatable, CustomStringConvertible {
  var hidden: Int
  var description: String { "opaque" }
  var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension Opaque: CustomReflectable {}

@Suite("TestStore state diff", .timeLimit(.minutes(1)))
struct TestStoreStateDiffTests {
  @Test("Data reports its first differing byte instead of its storage address")
  func dataReportsBytes() throws {
    let diff = try #require(
      renderStateDiff(
        expected: DiffState(blob: Data(repeating: 0, count: 100)),
        actual: DiffState(blob: Data(repeating: 1, count: 100))))
    #expect(
      diff
        == "blob: expected 100 bytes, actual 100 bytes (first difference at offset 0: expected 0x00, actual 0x01)"
    )

    let shorter = try #require(
      renderStateDiff(
        expected: DiffState(blob: Data([1, 2, 3])), actual: DiffState(blob: Data([1, 2]))))
    #expect(shorter == "blob: expected 3 bytes, actual 2 bytes (the first 2 bytes are equal)")
  }

  @Test("equal Data in separate storage adds no line")
  func equalDataAddsNoLine() throws {
    var expected = DiffState(blob: Data(repeating: 7, count: 100))
    var actual = DiffState(blob: Data(Array(repeating: 7, count: 100)))
    expected.count = 1
    actual.count = 2
    #expect(
      try #require(renderStateDiff(expected: expected, actual: actual))
        == "count: expected 1, actual 2")
  }

  @Test("a class field is compared by its stored properties, inherited ones included")
  func classFieldReportsProperties() throws {
    #expect(
      try #require(
        renderStateDiff(expected: DiffState(box: Box(3)), actual: DiffState(box: Box(2))))
        == "box.value: expected 3, actual 2")

    struct RecordState: Equatable { var record: DerivedRecord }
    let diff = try #require(
      renderStateDiff(
        expected: RecordState(record: DerivedRecord(base: 1, own: 2)),
        actual: RecordState(record: DerivedRecord(base: 5, own: 6))))
    #expect(diff == "record.base: expected 1, actual 5\nrecord.own: expected 2, actual 6")
  }

  @Test("Duration is compared by its description, not its encoded fields")
  func durationReportsDescription() throws {
    let diff = try #require(
      renderStateDiff(
        expected: DiffState(timeout: .seconds(1)), actual: DiffState(timeout: .seconds(2))))
    #expect(diff == "timeout: expected 1.0 seconds, actual 2.0 seconds")
  }

  @Test("values that differ but print the same still get a line")
  func identicalRenderingStillReported() throws {
    struct OpaqueState: Equatable { var value: Opaque }
    let diff = try #require(
      renderStateDiff(
        expected: OpaqueState(value: Opaque(hidden: 1)),
        actual: OpaqueState(value: Opaque(hidden: 2))))
    #expect(
      diff == "value: expected opaque, actual opaque (the values differ but render identically)")
  }

  @Test("an object both states share is not walked")
  func sharedObjectIsSkipped() throws {
    struct GraphState {
      var graph: GraphNode
      var count: Int
    }
    let counter = GraphNode.Counter()
    let shared = GraphNode.diamondChain(depth: 16, leafValue: 1, counter: counter)
    let diff = try #require(
      renderStateDiff(
        expected: GraphState(graph: shared, count: 1), actual: GraphState(graph: shared, count: 2)))
    #expect(diff == "count: expected 1, actual 2")
    #expect(counter.reflections == 0)
  }

  @Test("equal graphs of separate objects are walked once per pair of objects")
  func equalGraphsAreWalkedOncePerPair() throws {
    struct GraphState {
      var graph: GraphNode
      var count: Int
    }
    let depth = 16
    let counter = GraphNode.Counter()
    let expected = GraphNode.diamondChain(depth: depth, leafValue: 1, counter: counter)
    let actual = GraphNode.diamondChain(depth: depth, leafValue: 1, counter: counter)
    let diff = try #require(
      renderStateDiff(
        expected: GraphState(graph: expected, count: 1),
        actual: GraphState(graph: actual, count: 2)))
    #expect(diff == "count: expected 1, actual 2")
    // Walking every path would reflect each side 2^17 times.
    #expect(counter.reflections <= 4 * (depth + 1))
  }

  @Test("a difference that many paths reach is reported once")
  func sharedDifferenceIsReportedOnce() throws {
    struct GraphState { var graph: GraphNode }
    let counter = GraphNode.Counter()
    let expected = GraphNode.diamondChain(depth: 16, leafValue: 1, counter: counter)
    let actual = GraphNode.diamondChain(depth: 16, leafValue: 2, counter: counter)
    let lines = try #require(
      renderStateDiff(expected: GraphState(graph: expected), actual: GraphState(graph: actual))
    ).split(separator: "\n").map(String.init)
    #expect(lines.count == 1)
    #expect(lines.first?.hasSuffix("next.value: expected 1, actual 2") == true)
  }

  @Test("a reference cycle ends the walk")
  func referenceCycleIsWalkedOnce() throws {
    struct CycleState { var head: CycleNode }
    let expected = CycleNode(value: 1)
    let actual = CycleNode(value: 2)
    expected.next = expected
    actual.next = actual
    defer {
      expected.next = nil
      actual.next = nil
    }
    let diff = try #require(
      renderStateDiff(expected: CycleState(head: expected), actual: CycleState(head: actual)))
    #expect(diff == "head.value: expected 1, actual 2")
  }

  @Test("a pair the depth limit cut short is compared again from a shorter path")
  func depthCutPairIsComparedAgainFromShorterPath() {
    // `long` reaches the pair of leaves at the depth limit, where only their
    // equal descriptions are compared; `short` reaches the same pair at the
    // top, where their stored properties show the difference.
    struct LongFirst {
      var long: Link
      var short: Leaf
    }
    struct ShortFirst {
      var short: Leaf
      var long: Link
    }
    let expectedLeaf = Leaf(value: 1)
    let actualLeaf = Leaf(value: 2)
    let expectedChain = Link.chain(count: 63, to: expectedLeaf)
    let actualChain = Link.chain(count: 63, to: actualLeaf)
    #expect(
      renderStateDiff(
        expected: LongFirst(long: expectedChain, short: expectedLeaf),
        actual: LongFirst(long: actualChain, short: actualLeaf))
        == "short.value: expected 1, actual 2")
    #expect(
      renderStateDiff(
        expected: ShortFirst(short: expectedLeaf, long: expectedChain),
        actual: ShortFirst(short: actualLeaf, long: actualChain))
        == "short.value: expected 1, actual 2")
  }

  @Test("a difference that a shorter path reaches again is reported once")
  func differenceReachedAgainFromShorterPathIsReportedOnce() {
    struct Holder { var leaf: Leaf }
    struct HolderState {
      var wrapped: Holder
      var direct: Leaf
    }
    let expectedLeaf = Leaf(value: 1)
    let actualLeaf = Leaf(value: 2)
    #expect(
      renderStateDiff(
        expected: HolderState(wrapped: Holder(leaf: expectedLeaf), direct: expectedLeaf),
        actual: HolderState(wrapped: Holder(leaf: actualLeaf), direct: actualLeaf))
        == "wrapped.leaf.value: expected 1, actual 2")
  }

  @Test("paths of many lengths to a pair find its difference within the depth limit")
  func pathsOfManyLengthsFindDifferenceWithinDepthLimit() throws {
    struct GraphState { var graph: GraphNode }
    let length = 60
    let counter = GraphNode.Counter()
    let expected = GraphNode.skipChain(length: length, leafValue: 1, counter: counter)
    let actual = GraphNode.skipChain(length: length, leafValue: 2, counter: counter)
    // Along `next` alone the last node is past the depth limit; along `other`,
    // which skips a node, it is within it.
    let lines = try #require(
      renderStateDiff(expected: GraphState(graph: expected), actual: GraphState(graph: actual))
    ).split(separator: "\n").map(String.init)
    #expect(lines.count == 1)
    #expect(lines.first?.hasSuffix(".value: expected 1, actual 2") == true)
    // Walking every path would reflect each side Fibonacci(60) times; a pair is
    // compared at most once per depth it is reached at.
    #expect(counter.reflections <= 2 * 65 * length)
  }

  @Test("a state as deep as the depth limit is compared on a small thread stack")
  func depthLimitStateIsComparedOnSmallThreadStack() async {
    // The walk keeps the values it is inside on a stack of its own, so the
    // thread's stack does not grow with the state's depth: a quarter of a
    // secondary thread's default 512 KiB holds a walk to the depth limit. A
    // walk that recursed once per level would overflow it in an unoptimized
    // build, and a sanitizer build would overflow even the default.
    let diff = await withCheckedContinuation {
      (continuation: CheckedContinuation<String?, Never>) in
      let thread = Thread {
        struct ChainState {
          var chain: Link
          var leaf: Leaf
        }
        let expectedLeaf = Leaf(value: 1)
        let actualLeaf = Leaf(value: 2)
        continuation.resume(
          returning: renderStateDiff(
            expected: ChainState(
              chain: Link.chain(count: 63, to: expectedLeaf), leaf: expectedLeaf),
            actual: ChainState(chain: Link.chain(count: 63, to: actualLeaf), leaf: actualLeaf)))
      }
      thread.stackSize = 128 * 1024
      thread.start()
    }
    #expect(diff == "leaf.value: expected 1, actual 2")
  }

  @Test("a cut diff ends with a line that says so")
  func truncationIsMarked() throws {
    let expected = DiffState(blob: Data([1]), box: Box(1), timeout: .seconds(1), count: 1)
    let actual = DiffState(blob: Data([2]), box: Box(2), timeout: .seconds(2), count: 2)
    let lines = try #require(renderStateDiff(expected: expected, actual: actual, lineLimit: 2))
      .split(separator: "\n").map(String.init)
    #expect(lines.count == 3)
    #expect(lines[0].hasPrefix("blob:"))
    #expect(lines[1].hasPrefix("box.value:"))
    #expect(lines[2].hasPrefix("… more differences not shown (limit 2;"))
    #expect(
      try #require(renderStateDiff(expected: expected, actual: actual, lineLimit: 4))
        .contains("more differences") == false)
  }
}
