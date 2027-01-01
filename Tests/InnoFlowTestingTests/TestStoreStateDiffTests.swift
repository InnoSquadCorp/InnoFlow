// MARK: - TestStoreStateDiffTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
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

/// An object whose `==` compares only its leaf's value.
private final class LeafBox: Equatable {
  let leaf: Leaf
  init(leaf: Leaf) { self.leaf = leaf }
  static func == (lhs: LeafBox, rhs: LeafBox) -> Bool { lhs.leaf.value == rhs.leaf.value }
}

/// An object whose mirror has two children with the same label.
private final class DuplicateLabels {
  let first: Int
  let second: Int
  let third: Int
  init(_ value: Int) {
    first = value
    second = value
    third = value
  }
}

extension DuplicateLabels: CustomReflectable {
  var customMirror: Mirror {
    Mirror(self, children: [("x", first), ("x", second), ("y", third)], displayStyle: .class)
  }
}

/// A value whose mirror has the optional style and one child per element.
private struct OptionalStyled: Equatable, CustomReflectable {
  var values: [Int]
  var customMirror: Mirror {
    Mirror(self, unlabeledChildren: values, displayStyle: .optional)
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

/// Two objects that `==` tells apart by identity, whose stored properties
/// are equal and whose descriptions name the instance.
private final class Identified: Equatable, CustomStringConvertible {
  let label: String
  let serial: Int
  init(label: String, serial: Int) {
    self.label = label
    self.serial = serial
  }
  var description: String { "Identified#\(serial)" }
  // A class style, so the diff compares the children, finds them equal, and
  // falls back to the descriptions.
  var customMirror: Mirror { Mirror(self, children: ["label": label], displayStyle: .class) }
  static func == (lhs: Identified, rhs: Identified) -> Bool { lhs === rhs }
}

extension Identified: CustomReflectable {}

/// A bindable field of `Data`, as `@BindableField var blob: Data` stores it.
private struct BindableDiffState: Equatable {
  @BindableField var blob = Data()
  @BindableField var step = 1
}

/// Two values that `==` tells apart but that print the same.
private struct Opaque: Equatable, CustomStringConvertible {
  var hidden: Int
  var description: String { "opaque" }
  var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension Opaque: CustomReflectable {}

/// Elements that `==` and their hash tell apart by a field their description
/// hides, so a set or a dictionary of them holds the same descriptions as
/// another and iterates in a different order.
private struct Tagged: Hashable, CustomDebugStringConvertible {
  var name: String
  var weight: Int
  var debugDescription: String { name }
}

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

  @Test("a bindable field of Data reports its first differing byte too")
  func bindableDataReportsBytes() throws {
    var expected = BindableDiffState()
    var actual = BindableDiffState()
    expected.blob = Data(repeating: 7, count: 100)
    actual.blob = Data(repeating: 7, count: 99) + [8]
    #expect(
      try #require(renderStateDiff(expected: expected, actual: actual))
        == "_blob.storage: expected 100 bytes, actual 100 bytes (first difference at offset 99: expected 0x07, actual 0x08)"
    )

    // Equal bytes in separate storage add no line, as for a plain field.
    actual.blob = Data(Array(repeating: 7, count: 100))
    actual.step = 2
    #expect(
      try #require(renderStateDiff(expected: expected, actual: actual))
        == "_step.storage: expected 1, actual 2")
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

  @Test("a set whose elements differ only in what they hide prints both sides in one order")
  func setFallbackLineUsesOneOrder() throws {
    struct TagState: Equatable { var tags: Set<Tagged> }
    let names = (0..<16).map { "tag\($0)" }
    let diff = try #require(
      renderStateDiff(
        expected: TagState(tags: Set(names.map { Tagged(name: $0, weight: 1) })),
        actual: TagState(tags: Set(names.map { Tagged(name: $0, weight: 2) }))))
    let rendered = "Set([\(names.sorted().joined(separator: ", "))])"
    #expect(
      diff
        == "tags: expected \(rendered), actual \(rendered) (the values differ but render identically)"
    )
  }

  @Test("a dictionary whose keys differ only in what they hide prints both sides in one order")
  func dictionaryFallbackLineUsesOneOrder() throws {
    struct CountState: Equatable { var counts: [Tagged: Int] }
    let names = (0..<16).map { "tag\($0)" }
    func counts(weight: Int) -> [Tagged: Int] {
      Dictionary(
        uniqueKeysWithValues: names.enumerated().map {
          (Tagged(name: $0.element, weight: weight), $0.offset)
        })
    }
    let diff = try #require(
      renderStateDiff(
        expected: CountState(counts: counts(weight: 1)),
        actual: CountState(counts: counts(weight: 2))))
    // Entries are ordered by the description of their key.
    let entries = names.enumerated().sorted { $0.element < $1.element }
      .map { "\($0.element): \($0.offset)" }
    let rendered = "[\(entries.joined(separator: ", "))]"
    #expect(
      diff
        == "counts: expected \(rendered), actual \(rendered) (the values differ but render identically)"
    )
  }

  @Test("values that differ only by ==, and print differently, are not said to print the same")
  func differentRenderingIsNotCalledIdentical() throws {
    struct IdentifiedState: Equatable { var object: Identified }
    let diff = try #require(
      renderStateDiff(
        expected: IdentifiedState(object: Identified(label: "same", serial: 1)),
        actual: IdentifiedState(object: Identified(label: "same", serial: 2))))
    #expect(diff == "object: expected Identified#1, actual Identified#2")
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

  @Test("An optional back edge cannot hide the actual field at a one-line limit")
  func equatableReferenceCycleReportsTheChangedField() {
    final class Node: Equatable {
      weak var next: Node?
      let value: Int
      init(_ value: Int) { self.value = value }
      static func == (lhs: Node, rhs: Node) -> Bool { lhs.value == rhs.value }
    }
    let left = Node(1)
    let right = Node(2)
    left.next = left
    right.next = right
    #expect(
      renderStateDiff(expected: left, actual: right, lineLimit: 1) == "value: expected 1, actual 2")
  }

  @Test("A dictionary renders nested unordered values in a stable order")
  func nestedSetsAreSorted() {
    func tags(_ weight: Int) -> Set<Tagged> {
      [Tagged(name: "z", weight: weight), Tagged(name: "a", weight: weight)]
    }
    let rendered = "[\"f\": Set([a, z])]"
    #expect(
      renderStateDiff(expected: ["f": tags(1)], actual: ["f": tags(2)])
        == "state: expected \(rendered), actual \(rendered) (the values differ but render identically)"
    )
    let wrapped = "[\"f\": [Optional(Set([a, z])), nil]]"
    #expect(
      renderStateDiff(expected: ["f": [tags(1), nil]], actual: ["f": [tags(2), nil]])
        == "state: expected \(wrapped), actual \(wrapped) (the values differ but render identically)"
    )
  }

  @Test("An object on a cycle keeps its independent identity difference")
  func intermediateObjectOnCycleKeepsFallback() throws {
    final class Owner {
      let token = Token()
      init() { token.owner = self }
    }
    final class Token: Equatable {
      weak var owner: Owner?
      static func == (lhs: Token, rhs: Token) -> Bool { lhs === rhs }
    }
    struct Model: Equatable {
      let owner = Owner()
      let count: Int
      static func == (lhs: Model, rhs: Model) -> Bool {
        lhs.owner.token == rhs.owner.token && lhs.count == rhs.count
      }
    }
    let diff = try #require(renderStateDiff(expected: Model(count: 1), actual: Model(count: 2)))
    #expect(diff.contains("owner.token: expected "))
    #expect(diff.contains("count: expected 1, actual 2"))
    #expect(!diff.contains("owner.token.owner:"))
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

  @Test("a difference that a shared object's children showed adds no fallback line")
  func differenceShownFromSharedObjectAddsNoFallback() {
    // `==` of a `LeafBox` compares its leaf's value. `direct` reaches the
    // boxes again from a shorter path, where the leaves' line was shown
    // before: the boxes' difference is known, so no line names it again.
    struct BoxHolder { var box: LeafBox }
    struct BoxState {
      var wrapped: BoxHolder
      var direct: LeafBox
    }
    let expectedBox = LeafBox(leaf: Leaf(value: 1))
    let actualBox = LeafBox(leaf: Leaf(value: 2))
    let expected = BoxState(wrapped: BoxHolder(box: expectedBox), direct: expectedBox)
    let actual = BoxState(wrapped: BoxHolder(box: actualBox), direct: actualBox)
    #expect(
      renderStateDiff(expected: expected, actual: actual)
        == "wrapped.box.leaf.value: expected 1, actual 2")
    #expect(
      renderStateDiff(expected: expected, actual: actual, lineLimit: 1)
        == "wrapped.box.leaf.value: expected 1, actual 2")
  }

  @Test("children with the same label are separate differences")
  func childrenWithSameLabelAreSeparateDifferences() throws {
    struct LabelState { var object: DuplicateLabels }
    let expected = LabelState(object: DuplicateLabels(1))
    let actual = LabelState(object: DuplicateLabels(2))
    #expect(
      renderStateDiff(expected: expected, actual: actual)
        == """
        object.x: expected 1, actual 2
        object.x: expected 1, actual 2
        object.y: expected 1, actual 2
        """)
    let lines = try #require(renderStateDiff(expected: expected, actual: actual, lineLimit: 1))
      .split(separator: "\n").map(String.init)
    try #require(lines.count == 2)
    #expect(lines[0] == "object.x: expected 1, actual 2")
    #expect(lines[1].hasPrefix("… more differences not shown (limit 1;"))
  }

  @Test("an optional-style mirror compares the first child of each side")
  func optionalStyleMirrorComparesFirstChildren() {
    // Both sides wrap 1 first; `==` still says they differ.
    #expect(
      renderStateDiff(
        expected: OptionalStyled(values: [1, 2]), actual: OptionalStyled(values: [1]))
        == "state: expected 1, actual 1 (the values differ but render identically)")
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
