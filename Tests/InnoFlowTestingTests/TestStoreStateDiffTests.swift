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
