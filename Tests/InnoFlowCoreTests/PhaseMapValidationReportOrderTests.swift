// MARK: - PhaseMapValidationReportOrderTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Testing

@testable import InnoFlowCore

struct ValidationOrderState: Equatable, Sendable {
  enum Phase: Hashable, Sendable, CaseIterable {
    case alpha, bravo, charlie, delta, echo, foxtrot, golf, hotel
  }

  var phase: Phase = .alpha
}

enum ValidationOrderAction: Equatable, Sendable {
  case go
  case stop
}

/// A payload whose description hides its value: the phases that carry it
/// print alike, by `String(describing:)` and by `String(reflecting:)`.
struct ValidationOrderToken: Hashable, Sendable, CustomStringConvertible {
  let rawValue: Int

  var description: String { "<redacted>" }
}

struct ValidationOrderTokenState: Equatable, Sendable {
  enum Phase: Hashable, Sendable {
    case idle
    case loading(ValidationOrderToken)
  }

  var phase: Phase = .idle
}

@Suite("PhaseMap validation report order", .timeLimit(.minutes(1)))
struct PhaseMapValidationReportOrderTests {
  private typealias Phase = ValidationOrderState.Phase

  private static let map = PhaseMap<ValidationOrderState, ValidationOrderAction, Phase>(\.phase) {
    From(.alpha) {
      On(.go, to: .bravo)
    }
  }

  private static func expectations(
    inserting phases: [Phase],
    reservingCapacity capacity: Int = 0
  ) -> [Phase: [PhaseMapExpectedTrigger<ValidationOrderAction>]] {
    var expectations: [Phase: [PhaseMapExpectedTrigger<ValidationOrderAction>]] = [:]
    expectations.reserveCapacity(capacity)
    for phase in phases {
      expectations[phase] = [.init("go", sampleAction: .go), .init("stop", sampleAction: .stop)]
    }
    return expectations
  }

  /// `alpha` declares `go`, so it misses only `stop`; every other phase misses both.
  private static let expectedMissing: [(phase: Phase, trigger: String)] =
    [(.alpha, "stop")]
    + Phase.allCases.dropFirst().flatMap { [($0, "go"), ($0, "stop")] }

  @Test("missing triggers follow the source phase description, then the given trigger order")
  func missingTriggersAreOrdered() {
    // Eight phases inserted in reverse: a dictionary iterates them in this
    // sorted order by chance once in 8! layouts.
    let report = Self.map.validationReport(
      expectedTriggersByPhase: Self.expectations(inserting: Phase.allCases.reversed())
    )

    #expect(
      report.missingTriggers.map { "\($0.sourcePhase): \($0.trigger)" }
        == Self.expectedMissing.map { "\($0.phase): \($0.trigger)" }
    )
  }

  @Test("source phases that print alike are ordered by their stored values")
  func phasesThatPrintAlikeAreOrdered() {
    typealias TokenPhase = ValidationOrderTokenState.Phase
    let map = PhaseMap<ValidationOrderTokenState, ValidationOrderAction, TokenPhase>(\.phase) {
      From(.idle) {
        On(.go, to: .idle)
      }
    }
    let tokens = (1...8).map(ValidationOrderToken.init(rawValue:))
    #expect(
      Set(tokens.map { String(reflecting: TokenPhase.loading($0)) }).count == 1,
      "the phases print alike, so only their stored values tell them apart")

    // Two layouts of the same dictionary, which iterate in different orders:
    // without an order of their own, eight phases come out sorted by chance
    // once in 8! layouts.
    for (inserted, capacity) in [(tokens, 0), (Array(tokens.reversed()), 256)] {
      var expectations: [TokenPhase: [PhaseMapExpectedTrigger<ValidationOrderAction>]] = [:]
      expectations.reserveCapacity(capacity)
      for token in inserted {
        expectations[.loading(token)] = [.init("stop", sampleAction: .stop)]
      }

      let report = map.validationReport(expectedTriggersByPhase: expectations)

      #expect(report.missingTriggers.map(\.sourcePhase) == tokens.map(TokenPhase.loading))
    }
  }

  @Test("the error text does not depend on the dictionary layout")
  func errorTextIsReproducible() {
    let layouts = [
      Self.expectations(inserting: Phase.allCases),
      Self.expectations(inserting: Phase.allCases.reversed(), reservingCapacity: 256),
    ]
    let expected = Self.expectedMissing
      .map { "missing trigger \(String(reflecting: $0.phase)): \($0.trigger)" }
      .joined(separator: "; ")

    for expectations in layouts {
      do {
        try Self.map.requireComplete(expectedTriggersByPhase: expectations)
        Issue.record("requireComplete accepted an incomplete map")
      } catch let error as PhaseMapValidationError<Phase> {
        #expect(error.description == expected)
      } catch {
        Issue.record("unexpected error \(error)")
      }
    }
  }
}
