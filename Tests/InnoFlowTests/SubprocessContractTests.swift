// MARK: - SubprocessContractTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing
import os

@testable import InnoFlowCore
@testable import InnoFlowTesting

@Suite(
  "Stale Scope Crash Contract Tests",
  .serialized,
  .enabled(if: hostProcessTestsSupported, "requires macOS subprocess support"),
  .timeLimit(.minutes(30))
)
struct StaleScopeCrashContractTests {
  @Test("Stale ScopedStore parent-release contract crashes in a subprocess")
  func staleScopedStoreParentReleaseContract() throws {
    let result = try runStaleScopedStoreHarness(scenario: .parentReleased)

    #expect(result.status != 0)
    #expect(
      result.normalizedOutput.contains("regenerate the scoped store from parent state") == true)
    #expect(result.normalizedOutput.contains("ParentReleasedFeature") == true)
  }

  @Test("A send through a parent-released scope asserts in a debug subprocess")
  func staleScopedStoreParentReleaseSendContract() throws {
    let result = try runStaleScopedStoreHarness(scenario: .parentReleasedSend)

    #expect(result.status != 0)
    #expect(
      result.normalizedOutput.contains("regenerate the scoped store from parent state") == true)
    #expect(result.normalizedOutput.contains("ParentReleasedFeature") == true)
  }

  @Test("A send through a removed collection row is dropped and reported in a debug subprocess")
  func removedCollectionRowSendContract() throws {
    let result = try runStaleScopedStoreHarness(scenario: .collectionEntryRemovedSend)

    #expect(result.status == 0)
    #expect(result.normalizedOutput == "ok")
  }

  @Test("A stale read of a removed collection row asserts in a debug subprocess")
  func staleCollectionRowReadContract() throws {
    let result = try runStaleScopedStoreHarness(scenario: .collectionEntryRemovedRead)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("source collection entry") == true)
    #expect(result.normalizedOutput.contains("CollectionRemovedFeature") == true)
  }

  @Test("A row that views read before its removal answers its last snapshot in debug")
  func collectionRowReadAfterViewReadContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .collectionEntryRemovedAfterReadValueChange)

    #expect(result.status == 0)
    #expect(result.normalizedOutput == "ok")
  }

  @Test("A row removed after an unread value change but never read still asserts in debug")
  func staleCollectionRowReadAfterUnreadValueChangeContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .collectionEntryRemovedAfterUnreadValueChange)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("source collection entry") == true)
  }

  @Test("A row read only through optionalState before its removal still asserts in debug")
  func staleCollectionRowReadAfterOptionalReadContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .collectionEntryRemovedAfterOptionalRead)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("source collection entry") == true)
  }

  @Test("requireAlive() of a removed row that views read still traps in debug")
  func viewedCollectionRowRequireAliveContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .collectionEntryRemovedAfterReadRequireAlive)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("source collection entry") == true)
  }

  @Test("Stale SelectedStore parent-release contract crashes in a subprocess")
  func staleSelectedStoreParentReleaseContract() throws {
    let result = try runStaleScopedStoreHarness(scenario: .selectedParentReleased)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("SelectedStore") == true)
    #expect(result.normalizedOutput.contains("parent store was released") == true)
  }

  @Test("Stale SelectedStore dynamic-member reads assert in a debug subprocess")
  func staleSelectedStoreDynamicMemberDebugContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberParentReleased
    )

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("SelectedStore") == true)
    #expect(result.normalizedOutput.contains("parent store was released") == true)
  }

  @Test("Inactive SelectedStore dynamic-member reads assert in a debug subprocess")
  func inactiveSelectedStoreDynamicMemberDebugContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberSourceInactive
    )

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("SelectedStore") == true)
    #expect(result.normalizedOutput.contains("source collection entry was removed") == true)
  }

  @Test("Selections of a removed row that views read answer their last value in debug")
  func viewedRowSelectionDynamicMemberContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberSourceRemovedAfterViewRead)

    #expect(result.status == 0)
    #expect(result.normalizedOutput == "ok")
  }

  @Test("A selection read only through liveness-aware reads still asserts after its row's removal")
  func staleRowSelectionDynamicMemberAfterOptionalReadContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberSourceRemovedAfterOptionalRead)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("SelectedStore") == true)
    #expect(result.normalizedOutput.contains("source collection entry was removed") == true)
  }

  @Test("requireAlive() of a selection of a removed row that views read still traps in debug")
  func viewedRowSelectionRequireAliveContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedRequireAliveSourceRemovedAfterViewRead)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("source collection entry was removed") == true)
  }

  @Test("A selection of a dropped row that views read answers its last value in debug")
  func viewedRowDroppedSelectionDynamicMemberContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberViewedRowDropped)

    #expect(result.status == 0)
    #expect(result.normalizedOutput == "ok")
  }

  @Test("A selection of a dropped row that no view read still asserts in debug")
  func unviewedRowDroppedSelectionDynamicMemberContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberUnviewedRowDropped)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("parent scoped store was released") == true)
  }

  @Test("A selection of a viewed row asserts in debug once the row and its store are released")
  func viewedRowReleasedSelectionDynamicMemberContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberViewedRowReleased)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("parent scoped store was released") == true)
  }

  @Test("A selection of a viewed removed row asserts in debug once its store is released")
  func viewedRowStoreReleasedSelectionDynamicMemberContract() throws {
    let result = try runStaleScopedStoreHarness(
      scenario: .selectedDynamicMemberViewedRowStoreReleased)

    #expect(result.status != 0)
    #expect(result.normalizedOutput.contains("SelectedStore") == true)
  }

  @Test("ScopedStore requireAlive traps after parent release in optimized execution")
  func staleScopedStoreRequireAliveReleaseContract() throws {
    let result = try runStaleScopedStoreReleaseHarness(
      scenario: .scopedRequireAliveParentReleased
    )

    // Optimized `preconditionFailure` preserves the trap but may strip its
    // diagnostic string, so exit status is the release contract here.
    #expect(result.status != 0)
  }

  @Test("ScopedStore requireAlive traps after source removal in optimized execution")
  func inactiveScopedStoreRequireAliveReleaseContract() throws {
    let result = try runStaleScopedStoreReleaseHarness(
      scenario: .scopedRequireAliveCollectionEntryRemoved
    )

    // Keep the inactive-source guard as strict as the parent-release guard in
    // optimized builds. Diagnostic text may be stripped, so assert the trap.
    #expect(result.status != 0)
  }
}

@Suite(
  "Stale Scope Release Contract Tests",
  .serialized,
  .enabled(if: hostProcessTestsSupported, "requires macOS subprocess support"),
  .timeLimit(.minutes(30))
)
struct StaleScopeReleaseContractTests {
  @Test("Stale ScopedStore returns cached state after parent release in release-like execution")
  func staleScopedStoreReleaseNoCrash() throws {
    let result = try runStaleScopedStoreReleaseHarness(scenario: .parentReleased)

    #expect(result.status == 0)
  }

  @Test("Stale collection-scoped ScopedStore tolerates removed entry in release-like execution")
  func staleCollectionScopeReleaseNoCrash() throws {
    let result = try runStaleScopedStoreReleaseHarness(scenario: .collectionEntryRemoved)

    #expect(result.status == 0)
  }

  @Test(
    "Stale SelectedStore exposes nil optionalValue and cached dynamic members in release-like execution"
  )
  func staleSelectedStoreReleaseNoCrash() throws {
    let result = try runStaleScopedStoreReleaseHarness(scenario: .selectedParentReleased)

    #expect(result.status == 0)
  }
}

@Suite(
  "PhaseMap Crash Contract Tests",
  .serialized,
  .enabled(if: hostProcessTestsSupported, "requires macOS subprocess support"),
  .timeLimit(.minutes(30))
)
struct PhaseMapCrashContractTests {
  @Test("PhaseMap direct phase mutations crash in a subprocess with contextual diagnostics")
  func phaseMapDirectMutationCrashContract() throws {
    let result = try runPhaseMapCrashHarness(scenario: .directMutationCrash)

    #expect(result.status != 0)
    #expect(
      result.normalizedOutput.contains(
        "Base reducer must not mutate phase directly when PhaseMap is active.") == true)
    #expect(result.normalizedOutput.contains("action:") == true)
    #expect(result.normalizedOutput.contains("previousPhase:") == true)
    #expect(result.normalizedOutput.contains("postReducePhase:") == true)
    #expect(result.normalizedOutput.contains("phaseKeyPath:") == true)
  }

  @Test("PhaseMap undeclared dynamic targets crash in a subprocess with contextual diagnostics")
  func phaseMapUndeclaredTargetCrashContract() throws {
    let result = try runPhaseMapCrashHarness(scenario: .undeclaredTargetCrash)

    #expect(result.status != 0)
    #expect(
      result.normalizedOutput.contains("PhaseMap resolved a target outside the declared targets.")
        == true)
    #expect(result.normalizedOutput.contains("action:") == true)
    #expect(result.normalizedOutput.contains("sourcePhase:") == true)
    #expect(result.normalizedOutput.contains("target:") == true)
    #expect(result.normalizedOutput.contains("declaredTargets:") == true)
  }

  @Test(
    "PhaseMap restores the previous phase before applying declared transitions in release-like execution"
  )
  func phaseMapRestoresDirectMutationInReleaseLikeExecution() throws {
    let result = try runPhaseMapReleaseHarness(scenario: .directMutationRestore)

    #expect(result.status == 0)
  }

  @Test(
    "PhaseMap ignores undeclared dynamic targets while preserving non-phase reducer work in release-like execution"
  )
  func phaseMapRejectsUndeclaredDynamicTargetsInReleaseLikeExecution() throws {
    let result = try runPhaseMapReleaseHarness(scenario: .undeclaredTargetNoOp)

    #expect(result.status == 0)
  }
}

@Suite(
  "Conditional Reducer Release Contract Tests",
  .serialized,
  .enabled(if: hostProcessTestsSupported, "requires macOS subprocess support"),
  .timeLimit(.minutes(30))
)
struct ConditionalReducerReleaseContractTests {
  @Test("IfLet drops child actions as a release-safe no-op when optional state is nil")
  func ifLetReleaseNoOpWhenStateAbsent() throws {
    let result = try runConditionalReducerReleaseHarness(scenario: .ifLetAbsentState)

    #expect(result.status == 0)
  }

  @Test("IfCaseLet drops child actions as a release-safe no-op when the case does not match")
  func ifCaseLetReleaseNoOpWhenCaseMismatches() throws {
    let result = try runConditionalReducerReleaseHarness(scenario: .ifCaseLetMismatchedState)

    #expect(result.status == 0)
  }
}
