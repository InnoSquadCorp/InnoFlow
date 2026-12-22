// MARK: - IdentifiedArrayModifyContractTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

// `IdentifiedArray.modify(id:_:)` keeps contract 17's stable identity with a
// `precondition`: a body that changes the element's id stops the program in
// every build, because the element can no longer be found by either id. The
// probe is optimized, where an assertion would no longer stop it.

@Suite(
  "IdentifiedArray modify contract",
  .serialized,
  .enabled(if: hostProcessTestsSupported, "requires macOS subprocess support"),
  .timeLimit(.minutes(30))
)
struct IdentifiedArrayModifyContractTests {
  @Test("Control: a modification that keeps the id completes in an optimized subprocess")
  func modificationKeepingTheIDCompletes() throws {
    let result = try runIdentifiedArrayModifyHarness(scenario: .keepsID)

    #expect(result.status == 0)
    #expect(result.normalizedOutput == "ok")
  }

  @Test("A modification that changes the id stops an optimized subprocess")
  func modificationChangingTheIDStops() throws {
    let result = try runIdentifiedArrayModifyHarness(scenario: .changesID)

    #expect(result.status != 0)
    #expect(!result.normalizedOutput.contains("survived"))
  }
}
