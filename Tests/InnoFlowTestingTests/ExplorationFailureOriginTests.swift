// MARK: - ExplorationFailureOriginTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import InnoFlowTesting
import Testing

@testable import InnoFlowCoreTestSupport

// An exploration step has no call site of its own, so every step reports at
// one place: the latest assertion on the store, or the running test. That
// place cannot tell two steps apart. An exploration therefore recognizes the
// step a failure is attributed to by the step itself, which decides whether a
// shorter replay reproduced the same failure or merely the same message.

/// Lets an effect wait until another effect opens it. The wait ends when the
/// waiting task is cancelled, so a cancelled attempt leaves no work behind.
private final class ReportGate: Sendable {
  let opened: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  init() {
    (opened, continuation) = AsyncStream<Void>.makeStream()
  }

  func open() {
    continuation.yield()
  }
}

private struct OriginFailure: Error, CustomStringConvertible {
  var description: String { "reported once the store finishes" }
}

private struct OriginFeature: Reducer {
  struct State: Equatable, Sendable {
    var noted = false
  }

  enum Action: Equatable, Sendable {
    case arm
    case fail
    case waiting
    case note
  }

  let gate: ReportGate

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .arm:
      return .send(.fail)
    case .fail:
      // The effect belongs to the step that reduces `.fail`. It reports only
      // once `.waiting` was reduced, which nothing before `finish` does, so
      // the report never arrives while an earlier step is still running.
      return .run { [gate] send, context in
        await send(.waiting)
        for await _ in gate.opened { break }
        guard !Task.isCancelled else { return }
        await context.reportError(OriginFailure())
      }
    case .waiting:
      return .run { [gate] _ in gate.open() }
    case .note:
      state.noted = true
      return .none
    }
  }
}

@MainActor
private func makeOriginStore(effectTimeout: Duration) -> TestStore<OriginFeature> {
  TestStore(
    reducer: OriginFeature(gate: ReportGate()), initialState: .init(),
    effectTimeout: effectTimeout)
}

@MainActor
@Suite("Exploration failures keep the step they are attributed to", .timeLimit(.minutes(5)))
struct ExplorationFailureOriginTests {
  @Test("A failure of an effect carries the generated step that started it")
  func effectFailureCarriesItsGeneratedStep() async {
    let store = makeOriginStore(effectTimeout: scaledTestDeadline(.seconds(1)))
    store.exhaustivity = .off
    var reported: [Int?] = []
    store.issueReporter = { _, location in reported.append(location.generatedStep) }
    var sending = TestStoreSourceLocation()
    sending.generatedStep = 4
    var finishing = TestStoreSourceLocation()
    finishing.generatedStep = 9

    await store.send(.arm, location: sending)
    // `finish` reduces the buffered `.fail`, so the failing effect is its own.
    await store.finish(location: finishing)

    #expect(reported == [9])
    #expect(TestStoreSourceLocation().generatedStep == nil)
  }

  @Test("Minimization rejects a replay whose failure another kind of step caused")
  func minimizationKeepsTheStepKindOfTheFailure() async {
    let result = await TestStoreExplorer(
      seed: 1,
      makeStore: { makeOriginStore(effectTimeout: scaledTestDeadline(.seconds(1))) },
      generator: { context in
        // Every step stays available, so each shorter replay is a valid one;
        // the weights make the first run take the steps in this order.
        func weight(_ index: Int) -> UInt64 { index == context.stepIndex ? 1_000_000_000 : 1 }
        return [
          .send(.arm, source: ".arm", weight: weight(0)),
          .receive(.fail, source: ".fail", weight: weight(1)),
          .finish(weight: weight(2)),
        ]
      }
    ).run(maxSteps: 3)

    #expect(result.steps.map(\.source) == [".arm", ".fail", ""])
    #expect(result.failure?.kind == .diagnostic)
    #expect(result.failure?.message.contains("reported once the store finishes") == true)
    // Without the `receive` step, `finish` reduces `.fail` itself and the
    // same error is reported: the same message, but of an effect that
    // `finish` started. That replay is not a reproduction, so no step goes.
    #expect(result.minimizedSteps.map(\.source) == [".arm", ".fail", ""])
    #expect(result.replayValidated)
    #expect(result.cleanupCompleted)
  }

  @Test("A replay is validated although only the first store held an assertion")
  func replayIsValidatedAcrossReportingPlaces() async {
    let first = makeOriginStore(effectTimeout: .milliseconds(30))
    let assertionLine: UInt = #line + 1
    await first.send(.note) { $0.noted = true }
    var handedOut = false

    let result = await TestStoreExplorer<OriginFeature>(
      seed: 1,
      makeStore: {
        // The first attempt reports at the assertion above, every replay at
        // the running test. Both are the same step's failure.
        defer { handedOut = true }
        return handedOut ? makeOriginStore(effectTimeout: .milliseconds(30)) : first
      },
      choices: { _ in [.receive(.waiting, source: ".waiting")] }
    ).run(maxSteps: 1)

    #expect(result.failure?.message.contains("timed out") == true)
    #expect(result.failure?.sourceLocation?.fileID == #fileID)
    #expect(result.failure?.sourceLocation?.line == assertionLine)
    #expect(result.replayValidated)
    await first.finish()
  }
}
