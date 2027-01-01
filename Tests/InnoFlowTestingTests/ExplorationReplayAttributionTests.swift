// MARK: - ExplorationReplayAttributionTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import InnoFlowTesting
import Testing

// An exploration step, and a step of a scenario replayed from an exploration,
// has no call site of its own. A failure it reports names the user's code —
// the latest assertion the test made on the store, or the running Swift
// Testing test before the first one — and never a line inside InnoFlowTesting.
// A task that does not inherit the test's task-local values cannot observe
// the running test: there the step names the test that created the store.

private struct ReplayFeature: Reducer {
  struct State: Equatable, Sendable {
    var noted = false
  }

  enum Action: Equatable, Sendable {
    case note
    case never
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    if action == .note { state.noted = true }
    return .none
  }
}

@MainActor
private func makeStore() -> TestStore<ReplayFeature> {
  TestStore(reducer: ReplayFeature(), initialState: .init(), effectTimeout: .milliseconds(30))
}

/// An exploration whose only step waits for an action that never arrives.
@MainActor
private func timedOutExploration() async -> TestStoreExplorationResult<ReplayFeature> {
  await TestStoreExplorer(
    seed: 1,
    makeStore: { makeStore() },
    choices: { _ in [.receive(.never, source: ".never")] }
  ).run(maxSteps: 1)
}

@MainActor
@Suite("Exploration steps report at a user location", .timeLimit(.minutes(5)))
struct ExplorationReplayAttributionTests {
  @Test("An exploration failure names the running test")
  func explorationFailureNamesRunningTest() async {
    let result = await timedOutExploration()

    let runningTest = Test.current?.sourceLocation
    #expect(result.failure?.message.contains("timed out") == true)
    #expect(result.failure?.sourceLocation?.fileID == #fileID)
    #expect(result.failure?.sourceLocation?.fileID == runningTest?.fileID)
    #expect(result.failure?.sourceLocation?.line == runningTest.map { UInt($0.line) })
  }

  @Test("A replay that starts before any assertion on its store reports at the running test")
  func replayBeforeAnyAssertionNamesRunningTest() async {
    let result = await timedOutExploration()
    let store = makeStore()
    var locations: [(fileID: String, line: Int)] = []
    store.issueReporter = { _, location in locations.append(location.testingFileIDAndLine) }

    _ = await result.scenario.run(on: store)

    let runningTest = Test.current?.sourceLocation
    #expect(locations.count == 1)
    #expect(locations.first?.fileID == #fileID)
    #expect(locations.first?.fileID == runningTest?.fileID)
    #expect(locations.first?.line == runningTest?.line)
    await store.finish()
  }

  @Test("A successful empty-buffer checkpoint is the next replay's source location")
  func replayAfterEmptyBufferCheckpoint() async {
    let result = await timedOutExploration()
    let store = makeStore()
    var lines: [UInt] = []
    store.issueReporter = { _, location in lines.append(location.reportedCoordinates.line) }
    let checkpoint: UInt = #line + 1
    await store.assertNoBufferedActions()
    await Task.detached { _ = await result.scenario.run(on: store) }.value
    #expect(lines == [checkpoint])
    await store.finish()
  }

  @Test("A replay after an assertion on its store reports at that assertion")
  func replayAfterAssertionNamesIt() async {
    let result = await timedOutExploration()
    let store = makeStore()
    var locations: [(fileID: String, line: Int)] = []
    store.issueReporter = { _, location in locations.append(location.testingFileIDAndLine) }
    let assertionLine = #line + 1
    await store.send(.note) { $0.noted = true }

    _ = await result.scenario.run(on: store)

    #expect(locations.count == 1)
    #expect(locations.first?.fileID == #fileID)
    #expect(locations.first?.line == assertionLine)
    await store.finish()
  }

  @Test(
    "A replay from a task without the test's task-local values reports at the test that created the store"
  )
  func detachedReplayBeforeAnyAssertionNamesOwningTest() async {
    let result = await timedOutExploration()
    let store = makeStore()
    var locations: [(fileID: String, line: Int)] = []
    store.issueReporter = { _, location in locations.append(location.testingFileIDAndLine) }

    // `Test.current` is nil in the detached task.
    await Task.detached { _ = await result.scenario.run(on: store) }.value

    let runningTest = Test.current?.sourceLocation
    #expect(locations.count == 1)
    #expect(locations.first?.fileID == #fileID)
    #expect(locations.first?.line == runningTest?.line)
    await store.finish()
  }
}
