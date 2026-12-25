// MARK: - TestStoreExhaustivityTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Synchronization
import Testing

@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowTesting

@Suite("TestStore Exhaustivity Tests", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct TestStoreExhaustivityTests {
  @Test("exhaustivity defaults to on and scoped stores forward it")
  func exhaustivityDefaultsToOnAndScopesForwardIt() {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    let child = store.scope(
      state: \ExhaustivityStateFeature.State.child,
      action: ExhaustivityStateFeature.Action.childCasePath
    )

    requireSendable(Exhaustivity.on)
    #expect(store.exhaustivity == .on)
    #expect(child.exhaustivity == .on)
    #expect(Exhaustivity.off == .off(showSkippedAssertions: false))

    child.exhaustivity = .off(showSkippedAssertions: true)

    #expect(store.exhaustivity == .off(showSkippedAssertions: true))
    #expect(child.exhaustivity == .off(showSkippedAssertions: true))
  }

  @Test("exhaustive send treats an omitted assertion as no state change")
  func exhaustiveSendWithoutAssertionReportsStateChange() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.mutateBoth)

    #expect(store.state.count == 1)
    #expect(store.state.note == "updated")
    #expect(failures.count == 1)
    #expect(failures[0].contains("State mismatch after action"))
  }

  @Test("exhaustive receive treats an omitted assertion as no state change")
  func exhaustiveReceiveWithoutAssertionReportsStateChange() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.mutateBoth, context: nil)

    await store.receive(.mutateBoth, timeout: .zero)

    #expect(store.state.count == 1)
    #expect(store.state.note == "updated")
    #expect(failures.count == 1)
    #expect(failures[0].contains("State mismatch after receiving action"))
  }

  @Test("exhaustive assertions must describe the complete transition")
  func exhaustiveAssertionRequiresWholeState() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.mutateBoth) {
      $0.count = 1
    }

    #expect(failures.count == 1)
    #expect(failures[0].contains("note"))
  }

  @Test("non-exhaustive assertions are partial and start from actual state")
  func nonExhaustiveAssertionsArePartial() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.mutateBoth) {
      $0.count = 1
    }

    #expect(failures.isEmpty)
    #expect(store.state == .init(count: 1, note: "updated"))

    await store.send(.mutateBoth)

    #expect(failures.isEmpty)
    #expect(store.state == .init(count: 2, note: "updated"))
  }

  @Test("non-exhaustive assertions still reject incorrect values")
  func nonExhaustiveIncorrectAssertionFails() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.mutateBoth) {
      $0.count = 999
    }

    #expect(failures.count == 1)
    #expect(failures[0].contains("expected 999"))
  }

  @Test("non-exhaustive warning mode reports omitted state assertions")
  func warningModeReportsSkippedStateAssertions() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    store.exhaustivity = .off(showSkippedAssertions: true)
    var warnings: [String] = []
    store.skippedAssertionReporter = { message, _, _ in warnings.append(message) }

    await store.send(.mutateBoth) {
      $0.count = 1
    }

    #expect(warnings.count == 1)
    #expect(warnings[0].contains("checked non-exhaustively"))
    #expect(warnings[0].contains("note"))
  }

  @Test("warning mode evaluates the assertion closure exactly once")
  func warningModeEvaluatesAssertionOnce() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    store.exhaustivity = .off(showSkippedAssertions: true)
    store.skippedAssertionReporter = { _, _, _ in }
    var assertionCount = 0

    await store.send(.mutateBoth) {
      assertionCount += 1
      $0.count = 1
    }

    #expect(assertionCount == 1)
  }

  @Test("scoped exhaustive assertions compare the full root state")
  func scopedExhaustiveAssertionComparesRootState() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    let child = store.scope(
      state: \ExhaustivityStateFeature.State.child,
      action: ExhaustivityStateFeature.Action.childCasePath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await child.send(.increment) {
      $0.count = 1
    }

    #expect(store.state.child.count == 1)
    #expect(store.state.parentCount == 1)
    #expect(failures.count == 1)
    #expect(failures[0].contains("parentCount"))
    #expect(failures[0].contains("parent TestStore"))
  }

  @Test("scoped non-exhaustive assertions remain partial")
  func scopedNonExhaustiveAssertionIsPartial() async {
    let store = TestStore(reducer: ExhaustivityStateFeature())
    let child = store.scope(
      state: \ExhaustivityStateFeature.State.child,
      action: ExhaustivityStateFeature.Action.childCasePath
    )
    child.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await child.send(.increment) {
      $0.count = 1
    }

    #expect(failures.isEmpty)
    #expect(store.state.child.count == 1)
    #expect(store.state.parentCount == 1)
  }

  @Test("non-exhaustive collection removal reports instead of trapping")
  func collectionRemovalReportsUnavailableScopedAssertion() async {
    let store = TestStore(reducer: ExhaustivityRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivityRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivityRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await row.send(.remove) {
      $0.value = 1
    }

    #expect(store.state.rows.isEmpty)
    #expect(failures.count == 1)
    #expect(failures[0].contains("no longer present"))
    #expect(failures[0].contains("parent TestStore"))
  }

  @Test("non-exhaustive receive reports a row that a skipped action removed")
  func skippedRemovalReportsUnavailableScopedAssertion() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.start)
    // `.delete(1)` is buffered ahead of the row's `.finished`. The receive
    // skips it, which removes the row before the received action is reduced:
    // the row was alive when the call began, so this is a failure of the
    // call's state assertion, not a stale handle.
    await row.receive(.finished) {
      $0.done = true
    }

    #expect(store.state.rows.map(\.id) == [2])
    #expect(failures.count == 1)
    #expect(failures.first?.contains("no longer present") == true)
    await store.finish()
  }

  @Test("non-exhaustive receive without an assertion accepts a row that a skipped action removed")
  func skippedRemovalWithoutAssertionIsPartial() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.start)
    await row.receive(.finished)

    #expect(store.state.rows.map(\.id) == [2])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive receive reports a removed row that the received action puts back")
  func skippedRemovalReportedWhenReceivedActionPutsRowBack() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.startRestoring)
    // The skipped `.delete(1)` removes the row the call began with, and the
    // received `.restore` adds a new row with its id. The assertion holds for
    // the new row, but that is not the row the call asserts on.
    await row.receive(.restore) {
      $0.done = true
    }

    #expect(store.state.rows.map(\.id) == [2, 1])
    #expect(failures.count == 1)
    #expect(failures.first?.contains("no longer present") == true)
    #expect(failures.first?.contains("put back with the same identity") == true)
    await store.finish()
  }

  @Test("non-exhaustive receive asserts on the row with its id that skipped actions put back")
  func skippedRemovalAndReinsertionIsTheRowAReceiveAssertsOn() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.startReadding)
    // The receive skips `.delete(1)` and `.add(1)`. The row is looked up by
    // id right before `.finished` is reduced, as in 6.1.0, so the assertion
    // applies to the row that is there then.
    await row.receive(.finished) {
      $0.done = true
    }

    #expect(store.state.rows.map(\.id) == [2, 1])
    #expect(store.state.rows.last?.done == true)
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive receive applies the assertion to a row its action replaces")
  func receivedReplacementUpdatesTheRow() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.startReplacing)
    // `.replace` removes the row and appends one with its id in a single
    // reduction. Rows are identified by id after each reduction, as a
    // collection scope of a Store identifies them, so this updates the row
    // the call began with.
    await row.receive(.replace) {
      $0.done = true
    }

    #expect(store.state.rows.map(\.id) == [2, 1])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive send reports a row that a drained action removed and does not send to it")
  func drainedRemovalReportsScopedSend() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.start)
    // The send reduces the buffered `.delete(1)` before its own action: the
    // row was alive when the call began, so this is a failure of the call,
    // not a stale handle. A removed row's `ScopedStore` drops the action, so
    // `.restore` does not put the row back.
    await row.send(.restore) {
      $0.done = true
    }

    #expect(store.state.rows.map(\.id) == [2])
    #expect(failures.count == 1)
    #expect(failures.first?.contains("removed the scoped value") == true)
    await store.finish()
  }

  @Test("non-exhaustive send applies to the row with its id that drained actions put back")
  func drainedRemovalAndReinsertionIsTheRowAScopedSendTargets() async {
    let store = TestStore(reducer: ExhaustivitySkippedRemovalFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivitySkippedRemovalFeature.State.rows,
      id: 1,
      action: ExhaustivitySkippedRemovalFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.startReadding)
    // The send reduces `.delete(1)`, `.add(1)` and `.row(id: 1, .finished)`
    // first. The row is looked up by id once they are reduced, as in 6.1.0,
    // so `.reset` is sent to the row that is there then.
    await row.send(.reset) {
      $0.done = false
    }

    #expect(store.state.rows.map(\.id) == [2, 1])
    #expect(store.state.rows.last?.done == false)
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive send applies to a row that a drained action creates")
  func drainedCreationIsTheRowAScopedSendTargets() async {
    let store = TestStore(reducer: ExhaustivityLateValueFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.load)
    // `.loaded`, which appends row 1, is still buffered: the row is missing
    // when the scope is made and when the send begins. The send reduces
    // `.loaded` before its own action, so its action reaches the new row.
    let row = store.scope(
      collection: \ExhaustivityLateValueFeature.State.rows,
      id: 1,
      action: ExhaustivityLateValueFeature.Action.rowActionPath
    )
    await row.send(.tap) {
      $0.taps = 1
    }

    #expect(store.state.rows == [.init(id: 1, taps: 1)])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive send applies to a row that drained actions create, remove and create again")
  func drainedRecreationIsTheRowAScopedSendTargets() async {
    let store = TestStore(reducer: ExhaustivityLateValueFeature())
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivityLateValueFeature.State.rows,
      id: 1,
      action: ExhaustivityLateValueFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.loadDiscardAndLoad)
    // The row is looked up once `.loaded`, `.discard` and `.loaded` are
    // reduced: `.tap` reaches the row that is there then.
    await row.send(.tap) {
      $0.taps = 1
    }

    #expect(store.state.rows == [.init(id: 1, taps: 1)])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive send applies to an optional child that a drained action opens")
  func drainedPresentationIsTheChildAScopedSendTargets() async {
    let store = TestStore(reducer: ExhaustivityLateValueFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.present)
    // The child is `nil` until the buffered `.presented` is reduced, so the
    // force-unwrapping key path must not be read before the send drains it.
    let child = store.scope(
      state: \ExhaustivityLateValueFeature.State.child!,
      action: ExhaustivityLateValueFeature.Action.childCasePath
    )
    await child.send(.tap) {
      $0.taps = 1
    }

    #expect(store.state.child == .init(taps: 1))
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive send reaches a row of an optional child that a drained action opens")
  func drainedPresentationIsTheChildOfTheRowAScopedSendTargets() async {
    let store = TestStore(reducer: ExhaustivityNestedRowFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.present)
    // `\.child!.rows` traps while the child is `nil`, so it must not be read
    // before the send has reduced the buffered `.presented`.
    let row = store.scope(
      collection: \ExhaustivityNestedRowFeature.State.child!.rows,
      id: 1,
      action: ExhaustivityNestedRowFeature.Action.rowActionPath
    )
    await row.send(.tap) {
      $0.taps = 1
    }

    #expect(store.state.child?.rows == [.init(id: 1, taps: 1)])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test(
    "non-exhaustive send reaches a row of an optional child that drained actions close and reopen")
  func drainedCloseAndReopenKeepsARowUnderAForceUnwrap() async {
    let store = TestStore(
      reducer: ExhaustivityNestedRowFeature(),
      initialState: .init(child: .init())
    )
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivityNestedRowFeature.State.child!.rows,
      id: 1,
      action: ExhaustivityNestedRowFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.closeAndReopen)
    // The child is `nil` between the buffered `.closed` and `.presented`,
    // where the key path cannot be read.
    await row.send(.tap) {
      $0.taps = 1
    }

    #expect(store.state.child?.rows == [.init(id: 1, taps: 1)])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test(
    "non-exhaustive receive reaches a row of an optional child that skipped actions close and reopen"
  )
  func skippedCloseAndReopenKeepsARowUnderAForceUnwrap() async {
    let store = TestStore(
      reducer: ExhaustivityNestedRowFeature(),
      initialState: .init(child: .init())
    )
    store.exhaustivity = .off
    let row = store.scope(
      collection: \ExhaustivityNestedRowFeature.State.child!.rows,
      id: 1,
      action: ExhaustivityNestedRowFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.closeReopenAndTap)
    await row.receive(.tap) {
      $0.taps = 1
    }

    #expect(store.state.child?.rows == [.init(id: 1, taps: 1)])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test(
    "a scoped send reads its key path only once its buffered actions are reduced",
    arguments: ExhaustivityReadLogFeature.Scope.allCases)
  fileprivate func scopedSendReadsItsKeyPathOnlyAfterItsBufferedActions(
    scope: ExhaustivityReadLogFeature.Scope
  ) async {
    let store = TestStore(reducer: ExhaustivityReadLogFeature())
    store.exhaustivity = .off
    let log = store.state.log
    let scoped = scope.testStore(of: store)
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.start)
    let begin = log.entries.count
    await scoped.send(.tap) {
      $0.taps = 1
    }

    // No read on the state the send begins with or between the two buffered
    // actions: the key path is user code that may trap there.
    #expect(
      log.untilOwnAction(from: begin) == [
        "reduce advance at 0", "reduce advance at 1", "read at 2", "reduce own at 2",
      ])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test(
    "a scoped receive reads its key path only when it begins and right before its action",
    arguments: ExhaustivityReadLogFeature.Scope.allCases)
  fileprivate func scopedReceiveReadsItsKeyPathOnlyAtBeginAndBeforeItsAction(
    scope: ExhaustivityReadLogFeature.Scope
  ) async {
    let store = TestStore(reducer: ExhaustivityReadLogFeature())
    store.exhaustivity = .off
    let log = store.state.log
    let scoped = scope.testStore(of: store)
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(scope.startAndTap)
    let begin = log.entries.count
    await scoped.receive(.tap) {
      $0.taps = 1
    }

    // No read between the two skipped actions, and the read on the state the
    // received action is reduced from comes before that reduction.
    #expect(
      log.untilOwnAction(from: begin) == [
        "read at 0", "reduce advance at 0", "reduce advance at 1", "read at 2", "reduce own at 2",
      ])
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("non-exhaustive receive accepts an optional child that skipped actions close and reopen")
  func skippedCloseAndReopenKeepsAForceUnwrappedScope() async {
    let store = TestStore(
      reducer: ExhaustivityLateValueFeature(),
      initialState: .init(child: .init(taps: 5))
    )
    store.exhaustivity = .off
    let child = store.scope(
      state: \ExhaustivityLateValueFeature.State.child!,
      action: ExhaustivityLateValueFeature.Action.childCasePath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.reopen)
    // The receive skips `.closed` and `.presented`: the child is `nil`
    // between them, where the key path cannot be read, and it is there
    // again when `.child(.tap)` is reduced.
    await child.receive(.tap) {
      $0.taps = 1
    }

    #expect(store.state.child == .init(taps: 1))
    #expect(failures.isEmpty)
    await store.finish()
  }

  @Test("exhaustive send reports and reduces every pending effect action")
  func exhaustiveSendReportsAndReducesPendingActions() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.beginPending)
    await store.send(.manual) {
      $0.events.append("manual")
    }

    #expect(store.state.events == ["unexpected", "followUp", "manual"])
    #expect(failures.count == 1)
    #expect(failures[0].contains("2 effect action(s)"))
    #expect(failures[0].contains("unexpectedWithFollowUp"))
    #expect(failures[0].contains("followUp"))
  }

  @Test("non-exhaustive send drains pending actions without failing")
  func nonExhaustiveSendDrainsPendingActions() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.beginPending)
    await store.send(.manual)

    #expect(store.state.events == ["unexpected", "followUp", "manual"])
    #expect(failures.isEmpty)
  }

  @Test("send bounds a recursively emitted pending action")
  func sendBoundsRecursivePendingAction() async {
    let store = TestStore(
      reducer: ExhaustivityActionFeature(),
      effectTimeout: .milliseconds(5)
    )
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.loop, context: nil)

    await store.send(.manual) {
      $0.events = ["manual"]
    }

    #expect(store.state.events == ["manual"])
    #expect(failures.count == 1)
    #expect(failures[0].contains("Timed out draining effect actions"))
    #expect(failures[0].contains("Remaining effect work was cancelled"))
  }

  @Test("warning mode reports pending actions without failing")
  func warningModeReportsPendingActions() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off(showSkippedAssertions: true)
    var failures: [String] = []
    var warnings: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.skippedAssertionReporter = { message, _, _ in warnings.append(message) }

    await store.send(.beginPending)
    await store.send(.manual)

    let actionWarnings = warnings.filter { $0.contains("before sending a new action") }
    #expect(actionWarnings.count == 1)
    #expect(actionWarnings[0].contains("2 effect action(s)"))
    #expect(failures.isEmpty)
  }

  @Test("exhaustive receive applies a mismatch and preserves the target")
  func exhaustiveReceiveAppliesMismatchAndPreservesTarget() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.unexpectedWithFollowUp, context: nil)
    store.deliverAction(.target, context: nil)

    await store.receive(.target, timeout: .zero)

    #expect(store.state.events == ["unexpected"])
    #expect(failures.count == 1)
    #expect(failures[0].contains("Received unexpected action"))

    // A Store reduces the mismatch's plain follow-up right after it, before
    // the target was even delivered.
    await store.receive(.followUp, timeout: .zero) {
      $0.events.append("followUp")
    }
    await store.receive(.target, timeout: .zero) {
      $0.events.append("target")
    }

    #expect(store.state.events == ["unexpected", "followUp", "target"])
    #expect(failures.count == 1)
  }

  @Test("non-exhaustive receive walks effects from skipped actions")
  func nonExhaustiveReceiveWalksSkippedEffects() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.unexpectedWithFollowUp, context: nil)

    await store.receive(.followUp, timeout: scaledTestDeadline(.seconds(1))) {
      $0.events = ["unexpected", "followUp"]
    }

    #expect(store.state.events == ["unexpected", "followUp"])
    #expect(failures.isEmpty)
  }

  @Test("non-exhaustive receive keeps one total deadline and preserves the target")
  func nonExhaustiveReceivePreservesTargetAfterDeadline() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.unexpected, context: nil)
    store.deliverAction(.target, context: nil)

    await store.receive(.target, timeout: .zero)

    #expect(store.state.events == ["unexpected"])
    #expect(failures.count == 1)
    #expect(failures[0].contains("timed out"))

    await store.receive(.target, timeout: .zero) {
      $0.events = ["unexpected", "target"]
    }

    #expect(store.state.events == ["unexpected", "target"])
    #expect(failures.count == 1)
  }

  @Test("scoped non-exhaustive receive skips parent and child mismatches")
  func scopedNonExhaustiveReceiveSkipsMismatches() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off
    let child = store.scope(
      state: \ExhaustivityActionFeature.State.child,
      action: ExhaustivityActionFeature.Action.childCasePath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.parentNoise, context: nil)
    store.deliverAction(.child(.noise), context: nil)
    store.deliverAction(.child(.target), context: nil)

    await child.receive(.target, timeout: scaledTestDeadline(.seconds(1))) {
      $0.events = ["noise", "target"]
    }

    #expect(store.state.events == ["parentNoise"])
    #expect(store.state.child.events == ["noise", "target"])
    #expect(failures.isEmpty)
  }

  @Test("scoped exhaustive receive applies a parent mismatch and preserves the target")
  func scopedExhaustiveReceiveAppliesParentMismatch() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    let child = store.scope(
      state: \ExhaustivityActionFeature.State.child,
      action: ExhaustivityActionFeature.Action.childCasePath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.parentNoise, context: nil)
    store.deliverAction(.child(.target), context: nil)

    await child.receive(.target, timeout: .zero)

    #expect(store.state.events == ["parentNoise"])
    #expect(store.state.child.events.isEmpty)
    #expect(failures.count == 1)
    #expect(failures[0].contains("unexpected parent action"))

    await child.receive(.target, timeout: .zero) {
      $0.events.append("target")
    }

    #expect(store.state.child.events == ["target"])
    #expect(failures.count == 1)
  }

  @Test("scoped send applies the parent exhaustivity policy")
  func scopedSendAppliesParentExhaustivityPolicy() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    let child = store.scope(
      state: \ExhaustivityActionFeature.State.child,
      action: ExhaustivityActionFeature.Action.childCasePath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.beginPending)
    await child.send(.target) {
      $0.events.append("target")
    }

    #expect(store.state.events == ["unexpected", "followUp"])
    #expect(store.state.child.events == ["target"])
    #expect(failures.count == 1)
    #expect(failures[0].contains("2 effect action(s)"))
  }

  @Test("collection scope skips actions for sibling IDs in non-exhaustive mode")
  func collectionScopeSkipsSiblingActions() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off
    let firstRow = store.scope(
      collection: \ExhaustivityActionFeature.State.rows,
      id: 1,
      action: ExhaustivityActionFeature.Action.rowActionPath
    )
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.row(id: 2, action: .noise), context: nil)
    store.deliverAction(.row(id: 1, action: .target), context: nil)

    await firstRow.receive(.target, timeout: scaledTestDeadline(.seconds(1))) {
      $0.events = ["target"]
    }

    #expect(store.state.rows[0].events == ["target"])
    #expect(store.state.rows[1].events == ["noise"])
    #expect(failures.isEmpty)
  }

  @Test("non-exhaustive finish drains actions and their follow-up effects")
  func nonExhaustiveFinishDrainsActionsAndEffects() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off

    await store.send(.beginPending)

    #expect(await store.finishResult(timeout: scaledTestDeadline(.seconds(1))) == .success)
    #expect(store.state.events == ["unexpected", "followUp"])
  }

  @Test("warning mode reports skipped receive and finish actions")
  func warningModeReportsReceiveAndFinishActions() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = .off(showSkippedAssertions: true)
    var warnings: [String] = []
    store.skippedAssertionReporter = { message, _, _ in warnings.append(message) }
    store.deliverAction(.unexpected, context: nil)
    store.deliverAction(.target, context: nil)

    await store.receive(.target, timeout: scaledTestDeadline(.seconds(1))) {
      $0.events = ["unexpected", "target"]
    }

    store.deliverAction(.unexpected, context: nil)
    #expect(await store.finishResult(timeout: .zero) == .success)

    #expect(warnings.filter { $0.contains("receiving another action") }.count == 1)
    #expect(warnings.filter { $0.contains("finishing") }.count == 1)
  }

  @Test(
    "a failed buffered-action checkpoint reduces the action it reports",
    arguments: [true, false])
  func failedCheckpointReducesReportedAction(exhaustive: Bool) async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    store.exhaustivity = exhaustive ? .on : .off
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }

    await store.send(.beginPending)
    await store.assertNoBufferedActions()

    // A Store reduced `unexpectedWithFollowUp` when it was delivered. The
    // checkpoint reports it and reduces it, so the assertions after it see
    // the state a Store reaches, and its follow-up comes next.
    #expect(failures.count == 1)
    #expect(failures.first?.contains("Unhandled buffered action") == true)
    #expect(failures.first?.contains("unexpectedWithFollowUp") == true)
    #expect(store.state.events == ["unexpected"])
    await store.receive(.followUp) {
      $0.events = ["unexpected", "followUp"]
    }
    await store.send(.manual) {
      $0.events = ["unexpected", "followUp", "manual"]
    }
    await store.finish()
    #expect(failures.count == 1)
  }

  @Test("a failed buffered-action checkpoint leaves later buffered actions buffered")
  func failedCheckpointKeepsLaterActionsBuffered() async {
    let store = TestStore(reducer: ExhaustivityActionFeature())
    var failures: [String] = []
    store.assertionFailureReporter = { message, _, _ in failures.append(message) }
    store.deliverAction(.unexpected, context: nil)
    store.deliverAction(.target, context: nil)

    await store.assertNoBufferedActions()

    #expect(failures.count == 1)
    #expect(store.state.events == ["unexpected"])
    await store.receive(.target, timeout: .zero) {
      $0.events = ["unexpected", "target"]
    }
    await store.finish()
    #expect(failures.count == 1)
  }
}

private func requireSendable<T: Sendable>(_ value: T) {}

private struct ExhaustivityStateFeature: Reducer {
  struct ChildState: Equatable, Sendable {
    var count = 0
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var count = 0
    var note = ""
    var child = ChildState()
    var parentCount = 0
  }

  enum ChildAction: Equatable, Sendable {
    case increment
  }

  enum Action: Equatable, Sendable {
    case mutateBoth
    case child(ChildAction)

    static let childCasePath = CasePath<Self, ChildAction>(
      embed: Self.child,
      extract: { action in
        guard case .child(let childAction) = action else { return nil }
        return childAction
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .mutateBoth:
      state.count += 1
      state.note = "updated"

    case .child(.increment):
      state.child.count += 1
      state.parentCount += 1
    }
    return .none
  }
}

private struct ExhaustivityRemovalFeature: Reducer {
  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var value = 0
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var rows = [Row(id: 1)]
  }

  enum RowAction: Equatable, Sendable {
    case remove
  }

  enum Action: Equatable, Sendable {
    case row(id: Int, action: RowAction)

    static let rowActionPath = CollectionActionPath<Self, Int, RowAction>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .row(let id, .remove):
      state.rows.removeAll { $0.id == id }
      return .none
    }
  }
}

private struct ExhaustivitySkippedRemovalFeature: Reducer {
  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var done = false
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var rows = [Row(id: 1), Row(id: 2)]
  }

  enum RowAction: Equatable, Sendable {
    case finished
    case restore
    case replace
    case reset
  }

  enum Action: Equatable, Sendable {
    case start
    case startRestoring
    case startReadding
    case startReplacing
    case delete(Int)
    case add(Int)
    case row(id: Int, action: RowAction)

    static let rowActionPath = CollectionActionPath<Self, Int, RowAction>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start:
      return .concatenate(.send(.delete(1)), .send(.row(id: 1, action: .finished)))
    case .startRestoring:
      return .concatenate(.send(.delete(1)), .send(.row(id: 1, action: .restore)))
    case .startReadding:
      return .concatenate(
        .send(.delete(1)), .send(.add(1)), .send(.row(id: 1, action: .finished)))
    case .startReplacing:
      return .send(.row(id: 1, action: .replace))
    case .delete(let id):
      state.rows.removeAll { $0.id == id }
      return .none
    case .add(let id):
      state.rows.append(Row(id: id))
      return .none
    case .row(let id, .finished):
      if let index = state.rows.firstIndex(where: { $0.id == id }) {
        state.rows[index].done = true
      }
      return .none
    case .row(let id, .restore):
      // Puts a finished row with this id back when it is missing.
      if let index = state.rows.firstIndex(where: { $0.id == id }) {
        state.rows[index].done = true
      } else {
        state.rows.append(Row(id: id, done: true))
      }
      return .none
    case .row(let id, .replace):
      // Replaces the row with a finished one of the same id in one reduction.
      state.rows.removeAll { $0.id == id }
      state.rows.append(Row(id: id, done: true))
      return .none
    case .row(let id, .reset):
      if let index = state.rows.firstIndex(where: { $0.id == id }) {
        state.rows[index].done = false
      }
      return .none
    }
  }
}

/// A row and an optional child that effects create after the action that
/// starts them, so a test can scope and use them while that is still buffered.
private struct ExhaustivityLateValueFeature: Reducer {
  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var taps = 0
  }

  struct Child: Equatable, Sendable {
    var taps = 0
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var rows: [Row] = []
    var child: Child?
  }

  enum ValueAction: Equatable, Sendable {
    case tap
  }

  enum Action: Equatable, Sendable {
    case load
    case loadDiscardAndLoad
    case loaded
    case discard
    case present
    case presented
    case closed
    case reopen
    case row(id: Int, action: ValueAction)
    case child(ValueAction)

    static let rowActionPath = CollectionActionPath<Self, Int, ValueAction>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )

    static let childCasePath = CasePath<Self, ValueAction>(
      embed: Self.child,
      extract: { action in
        guard case .child(let childAction) = action else { return nil }
        return childAction
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .load:
      return .send(.loaded)
    case .loadDiscardAndLoad:
      return .concatenate(.send(.loaded), .send(.discard), .send(.loaded))
    case .loaded:
      state.rows.append(Row(id: 1))
      return .none
    case .discard:
      state.rows.removeAll()
      return .none
    case .present:
      return .send(.presented)
    case .presented:
      state.child = Child()
      return .none
    case .closed:
      state.child = nil
      return .none
    case .reopen:
      return .concatenate(.send(.closed), .send(.presented), .send(.child(.tap)))
    case .row(let id, .tap):
      if let index = state.rows.firstIndex(where: { $0.id == id }) {
        state.rows[index].taps += 1
      }
      return .none
    case .child(.tap):
      state.child?.taps += 1
      return .none
    }
  }
}

/// What a scoped call does, in order: each evaluation of the scope's key path,
/// with the step of the state it is evaluated on, and each reduction.
private final class ExhaustivityReadLog: Sendable, Equatable {
  private let storage = Mutex<[String]>([])

  var entries: [String] { storage.withLock { $0 } }

  func record(_ entry: String) {
    storage.withLock { $0.append(entry) }
  }

  /// The entries from `begin` up to the reduction of the call's own action,
  /// with repeated entries collapsed: how often a state is read is not part
  /// of the rule, which states are read and when is.
  func untilOwnAction(from begin: Int) -> [String] {
    var result: [String] = []
    for entry in entries.dropFirst(begin) {
      if result.last != entry { result.append(entry) }
      if entry.hasPrefix("reduce own") { break }
    }
    return result
  }

  static func == (lhs: ExhaustivityReadLog, rhs: ExhaustivityReadLog) -> Bool { lhs === rhs }
}

/// A row and a child behind computed properties that record every read, so a
/// test sees on which states a scoped call evaluates its key path.
private struct ExhaustivityReadLogFeature: Reducer {
  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var taps = 0
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var step = 0
    var storedRows = [Row(id: 1)]
    var storedChild = Row(id: 1)
    var log = ExhaustivityReadLog()

    var rows: [Row] {
      get {
        log.record("read at \(step)")
        return storedRows
      }
      set { storedRows = newValue }
    }

    var child: Row {
      get {
        log.record("read at \(step)")
        return storedChild
      }
      set { storedChild = newValue }
    }
  }

  enum Tap: Equatable, Sendable {
    case tap
  }

  enum Action: Equatable, Sendable {
    case start
    case startAndTapRow
    case startAndTapChild
    case advance
    case row(id: Int, action: Tap)
    case child(Tap)

    static let rowActionPath = CollectionActionPath<Self, Int, Tap>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )

    static let childCasePath = CasePath<Self, Tap>(
      embed: Self.child,
      extract: { action in
        guard case .child(let childAction) = action else { return nil }
        return childAction
      }
    )
  }

  /// The two kinds of scope: one row of a collection, and a single value.
  enum Scope: CaseIterable, Sendable {
    case row
    case child

    var startAndTap: Action {
      switch self {
      case .row: .startAndTapRow
      case .child: .startAndTapChild
      }
    }

    @MainActor
    func testStore(
      of store: TestStore<ExhaustivityReadLogFeature>
    ) -> ScopedTestStore<ExhaustivityReadLogFeature, Row, Tap> {
      switch self {
      case .row:
        store.scope(collection: \State.rows, id: 1, action: Action.rowActionPath)
      case .child:
        store.scope(state: \State.child, action: Action.childCasePath)
      }
    }
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start:
      return .concatenate(.send(.advance), .send(.advance))
    case .startAndTapRow:
      return .concatenate(.send(.advance), .send(.advance), .send(.row(id: 1, action: .tap)))
    case .startAndTapChild:
      return .concatenate(.send(.advance), .send(.advance), .send(.child(.tap)))
    case .advance:
      state.log.record("reduce advance at \(state.step)")
      state.step += 1
      return .none
    case .row(let id, .tap):
      state.log.record("reduce own at \(state.step)")
      if let index = state.storedRows.firstIndex(where: { $0.id == id }) {
        state.storedRows[index].taps += 1
      }
      return .none
    case .child(.tap):
      state.log.record("reduce own at \(state.step)")
      state.storedChild.taps += 1
      return .none
    }
  }
}

/// Rows inside an optional child, reached through `\.child!.rows`: a key path
/// that traps on every state in which the child is `nil`.
private struct ExhaustivityNestedRowFeature: Reducer {
  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var taps = 0
  }

  struct Child: Equatable, Sendable {
    var rows = [Row(id: 1)]
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var child: Child?
  }

  enum RowAction: Equatable, Sendable {
    case tap
  }

  enum Action: Equatable, Sendable {
    case present
    case presented
    case closed
    case closeAndReopen
    case closeReopenAndTap
    case row(id: Int, action: RowAction)

    static let rowActionPath = CollectionActionPath<Self, Int, RowAction>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .present:
      return .send(.presented)
    case .presented:
      state.child = Child()
      return .none
    case .closed:
      state.child = nil
      return .none
    case .closeAndReopen:
      return .concatenate(.send(.closed), .send(.presented))
    case .closeReopenAndTap:
      return .concatenate(
        .send(.closed), .send(.presented), .send(.row(id: 1, action: .tap)))
    case .row(let id, .tap):
      if let index = state.child?.rows.firstIndex(where: { $0.id == id }) {
        state.child?.rows[index].taps += 1
      }
      return .none
    }
  }
}

private struct ExhaustivityActionFeature: Reducer {
  struct ChildState: Equatable, Sendable {
    var events: [String] = []
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    var events: [String] = []
    var child = ChildState()
    var rows = [Row(id: 1), Row(id: 2)]
  }

  struct Row: Equatable, Identifiable, Sendable {
    let id: Int
    var events: [String] = []
  }

  enum ChildAction: Equatable, Sendable {
    case noise
    case target
  }

  enum RowAction: Equatable, Sendable {
    case noise
    case target
  }

  enum Action: Equatable, Sendable {
    case beginPending
    case unexpected
    case unexpectedWithFollowUp
    case followUp
    case manual
    case target
    case parentNoise
    case child(ChildAction)
    case row(id: Int, action: RowAction)
    case loop

    static let childCasePath = CasePath<Self, ChildAction>(
      embed: Self.child,
      extract: { action in
        guard case .child(let childAction) = action else { return nil }
        return childAction
      }
    )

    static let rowActionPath = CollectionActionPath<Self, Int, RowAction>(
      embed: Self.row,
      extract: { action in
        guard case .row(let id, let rowAction) = action else { return nil }
        return (id, rowAction)
      }
    )
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .beginPending:
      return .send(.unexpectedWithFollowUp)

    case .unexpected:
      state.events.append("unexpected")
      return .none

    case .unexpectedWithFollowUp:
      state.events.append("unexpected")
      return .send(.followUp)

    case .followUp:
      state.events.append("followUp")
      return .none

    case .manual:
      state.events.append("manual")
      return .none

    case .target:
      state.events.append("target")
      return .none

    case .parentNoise:
      state.events.append("parentNoise")
      return .none

    case .child(.noise):
      state.child.events.append("noise")
      return .none

    case .child(.target):
      state.child.events.append("target")
      return .none

    case .row(let id, let rowAction):
      guard let index = state.rows.firstIndex(where: { $0.id == id }) else {
        return .none
      }
      switch rowAction {
      case .noise:
        state.rows[index].events.append("noise")
      case .target:
        state.rows[index].events.append("target")
      }
      return .none

    case .loop:
      return .send(.loop)
    }
  }
}
