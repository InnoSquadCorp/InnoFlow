// MARK: - IdentifiedArrayModifyTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Testing

// Locks every result of `IdentifiedArray.modify(id:_:)` that a test process
// can observe: the body's result for a stored element, `nil` for a missing
// one, a rethrown error with the mutations made before it, and a mutation
// that leaves the storage the element holds where it was. A body that
// changes the element's id stops the program; the optimized subprocess in
// `IdentifiedArrayModifyContractTests` locks that.

@Suite("IdentifiedArray in-place modification", .timeLimit(.minutes(1)))
struct IdentifiedArrayModifyTests {
  private struct Row: Identifiable, Hashable, Sendable {
    let id: Int
    var title: String
    var payload: [Int] = []
  }

  private struct Failure: Error {}

  private func makeRows() -> IdentifiedArrayOf<Row> {
    IdentifiedArrayOf(
      uniqueElements: [Row(id: 1, title: "a"), Row(id: 2, title: "b"), Row(id: 3, title: "c")]
    )
  }

  @Test("modify(id:_:) mutates the stored element and returns the body's result")
  func modifyMutatesTheStoredElement() {
    var rows = makeRows()

    let length = rows.modify(id: 2) { row -> Int in
      row.title += "!"
      return row.title.count
    }

    #expect(length == 2)
    #expect(rows.ids == [1, 2, 3])
    #expect(rows[id: 2]?.title == "b!")
    #expect(
      rows
        == IdentifiedArrayOf(
          uniqueElements: [Row(id: 1, title: "a"), Row(id: 2, title: "b!"), Row(id: 3, title: "c")]
        )
    )
  }

  @Test("modify(id:_:) of an id the array does not hold returns nil without calling the body")
  func modifyOfAMissingIDReturnsNil() {
    var rows = makeRows()
    let original = rows
    var calls = 0

    let result = rows.modify(id: 4) { row -> Int in
      calls += 1
      row.title = "unexpected"
      return 0
    }

    #expect(result == nil)
    #expect(calls == 0)
    #expect(rows == original)
  }

  @Test("A body without a result still reports whether the element was found")
  func modifyWithoutAResultReportsTheElement() {
    var rows = makeRows()

    let found: Void? = rows.modify(id: 1) { $0.title = "z" }
    let missing: Void? = rows.modify(id: 9) { $0.title = "z" }

    #expect(found != nil)
    #expect(missing == nil)
    #expect(rows.values.map(\.title) == ["z", "b", "c"])
  }

  @Test("A body that throws rethrows its error and keeps the mutations it made before")
  func modifyRethrowsAndKeepsEarlierMutations() {
    var rows = makeRows()

    #expect(throws: Failure.self) {
      try rows.modify(id: 3) { row in
        row.title = "partial"
        throw Failure()
      }
    }
    #expect(rows[id: 3]?.title == "partial")
    #expect(rows.ids == [1, 2, 3])
  }

  @Test("modify(id:_:) mutates the storage the element holds where it is")
  func modifyDoesNotCopyTheElementStorage() {
    var payload = [7, 8]
    payload.reserveCapacity(8)
    var rows = IdentifiedArrayOf(uniqueElements: [Row(id: 1, title: "a", payload: payload)])
    payload = []
    let address = rows[id: 1]?.payload.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }

    rows.modify(id: 1) { $0.payload.append(9) }

    #expect(address != nil)
    #expect(
      rows[id: 1]?.payload.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) } == address)
    #expect(rows[id: 1]?.payload == [7, 8, 9])
  }

  @Test("Lookups by id and positional changes keep working after modifications")
  func modificationsKeepTheIndexConsistent() {
    var rows = makeRows()
    for id in [3, 1, 2] {
      rows.modify(id: id) { $0.title += "\(id)" }
    }

    let inserted = rows.insert(Row(id: 4, title: "d"), after: 1)
    let removed = rows.remove(id: 3)
    let title = rows.modify(id: 2) { $0.title }

    #expect(inserted)
    #expect(removed?.title == "c3")
    #expect(title == "b2")
    #expect(rows.ids == [1, 4, 2])
    #expect(rows.values.map(\.title) == ["a1", "d", "b2"])
    #expect(rows.contains(id: 4))
    #expect(!rows.contains(id: 3))
  }
}
