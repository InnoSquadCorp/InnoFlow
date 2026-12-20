// MARK: - CollectionRowRemovedSendTests.swift
// InnoFlow - SwiftUI integration
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftUI
import Testing
import os

@testable import InnoFlowCore
@testable import InnoFlowSwiftUI

#if canImport(AppKit)
  import AppKit
#endif

// Locks that a send through a collection row whose element was removed is
// dropped without the stale-send diagnostic, which traps in a debug build:
// SwiftUI runs a removed row's `.onDisappear` and a control's binding setter
// after the removal. The drop is reported through
// `StoreInstrumentation.didDropAction` with reason `.missingChildState`, the
// returned task is already finished, and the parent reduces nothing. A send
// through a projection whose parent store was released keeps its diagnostic;
// the subprocess contract tests lock that control, because it traps.

private struct SendRow: Equatable, Identifiable, Sendable {
  let id: Int
  var title: String
  @BindableField var isOn = false
}

private struct SendFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows = (0..<4).map { SendRow(id: $0, title: "t\($0)") }
    var reducedRowActions = 0
  }

  enum RowAction: Equatable, Sendable {
    case rename(String)
    case setIsOn(Bool)
  }

  enum Action: Equatable, Sendable {
    case remove(Int)
    case row(id: Int, action: RowAction)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .remove(let id):
      state.rows.removeAll { $0.id == id }
    case .row(let id, let rowAction):
      state.reducedRowActions += 1
      guard let index = state.rows.firstIndex(where: { $0.id == id }) else { return .none }
      switch rowAction {
      case .rename(let title):
        state.rows[index].title = title
      case .setIsOn(let isOn):
        state.rows[index].isOn = isOn
      }
    }
    return .none
  }
}

private let sendRowPath = CollectionActionPath<SendFeature.Action, Int, SendFeature.RowAction>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private typealias SendRowStore = ScopedStore<SendFeature, SendRow, SendFeature.RowAction>

private struct Drop: Equatable, Sendable {
  let action: SendFeature.Action?
  let reason: ActionDropReason
}

/// A store whose instrumentation records every dropped action.
@MainActor
private func instrumentedStore() -> (Store<SendFeature>, OSAllocatedUnfairLock<[Drop]>) {
  let drops = OSAllocatedUnfairLock<[Drop]>(initialState: [])
  let store = Store(
    reducer: SendFeature(),
    initialState: .init(),
    instrumentation: StoreInstrumentation(didDropAction: { event in
      drops.withLock { $0.append(Drop(action: event.action, reason: event.reason)) }
    })
  )
  return (store, drops)
}

private struct SendRowFeature: Reducer {
  func reduce(into state: inout SendRow, action: SendFeature.RowAction) -> EffectTask<
    SendFeature.RowAction
  > {
    switch action {
    case .rename(let title):
      state.title = title
    case .setIsOn(let isOn):
      state.isOn = isOn
    }
    return .none
  }
}

/// `SendFeature` whose rows a `ForEachReducer` reduces, so a row action whose
/// row is gone is also reported by the reducer (a drop report, contract 23).
private struct ForEachSendFeature: Reducer {
  typealias State = SendFeature.State
  typealias Action = SendFeature.Action

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    let rows = ForEachReducer(state: \State.rows, action: sendRowPath, reducer: SendRowFeature())
      .reduce(into: &state, action: action)
    switch action {
    case .remove(let id):
      state.rows.removeAll { $0.id == id }
    case .row:
      state.reducedRowActions += 1
    }
    return rows
  }
}

@Suite(
  "A send through a removed collection row is dropped and reported", .serialized,
  .timeLimit(.minutes(5)))
@MainActor
struct CollectionRowRemovedSendTests {
  @Test("A send through a removed row is dropped, reported and returns a finished task")
  func sendThroughRemovedRowIsDropped() {
    let (store, drops) = instrumentedStore()
    let row = store.scope(collection: \.rows, action: sendRowPath)[1]
    store.send(.remove(1))

    let task = row.send(.rename("late"))
    let captured = row.send(.setIsOn(true), capturingOutputs: .unbounded)

    #expect(task.isFinished)
    #expect(captured.isFinished)
    #expect(store.state.reducedRowActions == 0)
    #expect(store.state.rows.map(\.id) == [0, 2, 3])
    #expect(
      drops.withLock { $0 } == [
        Drop(action: .row(id: 1, action: .rename("late")), reason: .missingChildState),
        Drop(action: .row(id: 1, action: .setIsOn(true)), reason: .missingChildState),
      ])
  }

  @Test("Control: a send through a live row reaches the parent and reports no drop")
  func sendThroughLiveRowIsReduced() async {
    let (store, drops) = instrumentedStore()
    let row = store.scope(collection: \.rows, action: sendRowPath)[1]

    await row.send(.rename("live")).finish()

    #expect(store.state.reducedRowActions == 1)
    #expect(store.state.rows[1].title == "live")
    #expect(drops.withLock { $0 }.isEmpty)
  }

  @Test("Under ForEachReducer, a removed row's send and a row action for it are each reported once")
  func removedRowSendUnderForEachIsReportedOnce() async {
    let drops = OSAllocatedUnfairLock<[Drop]>(initialState: [])
    let store = Store(
      reducer: ForEachSendFeature(),
      initialState: .init(),
      instrumentation: StoreInstrumentation(didDropAction: { event in
        drops.withLock { $0.append(Drop(action: event.action, reason: event.reason)) }
      })
    )
    let row = store.scope(collection: \.rows, action: sendRowPath)[1]
    store.send(.remove(1))

    // The send through the removed row reaches no reducer, so the
    // `ForEachReducer` drop report cannot add a second event for it.
    let task = row.send(.rename("late"))
    #expect(task.isFinished)
    #expect(store.state.reducedRowActions == 0)

    // Control: the same row action sent to the store reaches the reducer,
    // whose drop report the store records once.
    await store.send(.row(id: 1, action: .rename("direct"))).finish()

    #expect(store.state.reducedRowActions == 1)
    #expect(store.state.rows.map(\.id) == [0, 2, 3])
    #expect(
      drops.withLock { $0 } == [
        Drop(action: .row(id: 1, action: .rename("late")), reason: .missingChildState),
        Drop(action: .row(id: 1, action: .rename("direct")), reason: .missingChildState),
      ])
  }

  #if canImport(AppKit)
    enum Container: String, CaseIterable, Sendable {
      case vStack, list, lazyVStack
    }

    @Test(
      "A removed hosted row that sends from onDisappear has the action dropped",
      arguments: Container.allCases
    )
    func onDisappearSendOfRemovedRow(container: Container) {
      let (store, drops) = instrumentedStore()
      let probe = SendProbe()
      let window = host(store: store, container: container, probe: probe)
      defer { window.contentView = nil }
      guard let host = window.contentView else { return }

      pump(host) { probe.renderedRowIDs.contains(1) }
      #expect(probe.renderedRowIDs.contains(1))

      store.send(.remove(1))
      pump(host) { probe.disappearedRowIDs.contains(1) }

      #expect(probe.disappearedRowIDs.contains(1))
      #expect(store.state.reducedRowActions == 0)
      #expect(
        drops.withLock { $0 }.contains(
          Drop(action: .row(id: 1, action: .rename("disappeared")), reason: .missingChildState)))
    }

    @Test(
      "A control bound through a removed hosted row has its edit dropped",
      arguments: Container.allCases
    )
    func bindingSetterOfRemovedRow(container: Container) {
      let (store, drops) = instrumentedStore()
      let probe = SendProbe()
      let window = host(store: store, container: container, probe: probe)
      defer { window.contentView = nil }
      guard let host = window.contentView else { return }

      pump(host) { probe.bindings[1] != nil }
      let isOn = probe.bindings[1]
      #expect(isOn != nil)

      store.send(.remove(1))
      pump(host) { probe.disappearedRowIDs.contains(1) }
      // The control's binding setter, as it runs for an edit that lands
      // after SwiftUI removed the row.
      isOn?.wrappedValue = true

      #expect(isOn?.wrappedValue == false)
      #expect(store.state.reducedRowActions == 0)
      #expect(
        drops.withLock { $0 }.contains(
          Drop(action: .row(id: 1, action: .setIsOn(true)), reason: .missingChildState)))
    }

    private func host(store: Store<SendFeature>, container: Container, probe: SendProbe)
      -> NSWindow
    {
      let host = NSHostingView(
        rootView: SendListView(store: store, container: container, probe: probe))
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = host
      return window
    }
  #endif
}

#if canImport(AppKit)
  @MainActor
  private final class SendProbe {
    var renderedRowIDs: Set<Int> = []
    var disappearedRowIDs: Set<Int> = []
    var bindings: [Int: Binding<Bool>] = [:]

    func rendered(_ id: Int, isOn: Binding<Bool>) {
      renderedRowIDs.insert(id)
      bindings[id] = isOn
    }
  }

  private struct SendRowView: View {
    let row: SendRowStore
    let probe: SendProbe

    var body: some View {
      let isOn = row.binding(\.$isOn, to: SendFeature.RowAction.setIsOn)
      let _ = probe.rendered(row.id, isOn: isOn)
      Toggle(row.title, isOn: isOn)
        .onDisappear {
          probe.disappearedRowIDs.insert(row.id)
          row.send(.rename("disappeared"))
        }
    }
  }

  private struct SendListView: View {
    let store: Store<SendFeature>
    let container: CollectionRowRemovedSendTests.Container
    let probe: SendProbe

    var body: some View {
      let rows = store.scope(collection: \.rows, action: sendRowPath)
      switch container {
      case .vStack:
        VStack { rowViews(rows) }
      case .list:
        List { rowViews(rows) }
      case .lazyVStack:
        ScrollView { LazyVStack { rowViews(rows) } }
      }
    }

    private func rowViews(_ rows: [SendRowStore]) -> some View {
      ForEach(rows) { row in
        SendRowView(row: row, probe: probe)
      }
    }
  }

  /// Lets SwiftUI apply pending updates without waiting, as in
  /// `CollectionRowRemovalTests`: bounded layout passes and run-loop turns
  /// that never block, and a few more after the awaited condition.
  @MainActor
  private func pump(_ host: NSView, until isDone: () -> Bool) {
    for _ in 0..<50 {
      host.layoutSubtreeIfNeeded()
      if isDone() { break }
      _ = RunLoop.main.run(mode: .default, before: .distantPast)
    }
    for _ in 0..<5 {
      host.layoutSubtreeIfNeeded()
      _ = RunLoop.main.run(mode: .default, before: .distantPast)
    }
  }
#endif
