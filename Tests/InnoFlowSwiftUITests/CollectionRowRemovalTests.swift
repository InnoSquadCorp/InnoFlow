// MARK: - CollectionRowRemovalTests.swift
// InnoFlow - SwiftUI integration
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Observation
import SwiftUI
import Testing
import os

@testable import InnoFlowCore
@testable import InnoFlowSwiftUI

#if canImport(AppKit)
  import AppKit
#endif

// Locks that SwiftUI can drop a collection row whose element was removed
// without reaching the stale-read diagnostic, which traps in a debug build:
// the row's state reads do not observe its liveness, so the removal does not
// evaluate the removed row's body again, and the getter of a binding made
// from the row, which a control reads while SwiftUI removes it, returns the
// last snapshot.

private struct RemovalRow: Equatable, Identifiable, Sendable {
  let id: Int
  var title: String
  @BindableField var isOn = false
}

private struct RemovalFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows = (0..<4).map { RemovalRow(id: $0, title: "t\($0)") }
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

private let removalRowPath = CollectionActionPath<
  RemovalFeature.Action, Int, RemovalFeature.RowAction
>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private typealias RemovalRowStore = ScopedStore<
  RemovalFeature, RemovalRow, RemovalFeature.RowAction
>

@Suite("Collection rows survive the removal of their element", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct CollectionRowRemovalTests {
  private func track(_ read: () -> Void) -> OSAllocatedUnfairLock<Int> {
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking(read) {
      notifications.withLock { $0 += 1 }
    }
    return notifications
  }

  @Test("A row binding's getter returns the last snapshot once the row's element is removed")
  func rowBindingGetterReturnsTheLastSnapshotAfterRemoval() {
    let store = Store(reducer: RemovalFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: removalRowPath)[1]
    let isOn = row.binding(\.$isOn, to: RemovalFeature.RowAction.setIsOn)
    isOn.wrappedValue = true
    let notifications = track { _ = isOn.wrappedValue }

    store.send(.remove(1))

    #expect(row.isAlive == false)
    #expect(notifications.withLock { $0 } == 0)
    #expect(isOn.wrappedValue == true)
  }

  @Test("Control: a row binding's reader is notified when the bound value changes")
  func rowBindingReaderIsNotifiedByAValueChange() {
    let store = Store(reducer: RemovalFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: removalRowPath)[1]
    let isOn = row.binding(\.$isOn, to: RemovalFeature.RowAction.setIsOn)
    let notifications = track { _ = isOn.wrappedValue }

    store.send(.row(id: 1, action: .setIsOn(true)))

    #expect(notifications.withLock { $0 } == 1)
    #expect(isOn.wrappedValue == true)
  }

  #if canImport(AppKit)
    enum Container: String, CaseIterable, Sendable {
      case vStack, list, lazyVStack
    }

    enum RowContent: String, CaseIterable, Sendable {
      /// A dynamic-member read of the row's state.
      case text
      /// The same read and a control bound through the row's binding.
      case toggle
    }

    @Test(
      "A hosted row that shows its state survives the removal of its element",
      arguments: Container.allCases, RowContent.allCases
    )
    func hostedRowSurvivesRemoval(container: Container, content: RowContent) {
      let store = Store(reducer: RemovalFeature(), initialState: .init())
      let log = RenderLog()
      let host = NSHostingView(
        rootView: RemovalListView(store: store, container: container, content: content, log: log)
      )
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.contentView = nil }

      pump(host) { log.entries.contains("row 1: t1") }
      #expect(log.entries.contains("row 1: t1"))

      // Control: a live row is evaluated again when its value changes.
      log.entries.removeAll()
      store.send(.row(id: 1, action: .rename("renamed")))
      pump(host) { log.entries.contains("row 1: renamed") }
      #expect(log.entries.contains("row 1: renamed"))

      log.entries.removeAll()
      store.send(.remove(1))
      pump(host) { log.entries.contains("list: [0, 2, 3]") }
      #expect(log.entries.contains("list: [0, 2, 3]"))
      #expect(!log.entries.contains { $0.hasPrefix("row 1:") })
      #expect(store.state.rows.map(\.id) == [0, 2, 3])
    }
  #endif
}

#if canImport(AppKit)
  @MainActor
  private final class RenderLog {
    var entries: [String] = []
  }

  private struct RemovalRowView: View {
    let row: RemovalRowStore
    let content: CollectionRowRemovalTests.RowContent
    let log: RenderLog

    var body: some View {
      let title = row.title
      let _ = log.entries.append("row \(row.id): \(title)")
      switch content {
      case .text:
        Text(title)
      case .toggle:
        Toggle(title, isOn: row.binding(\.$isOn, to: RemovalFeature.RowAction.setIsOn))
      }
    }
  }

  private struct RemovalRows: View {
    let rows: [RemovalRowStore]
    let content: CollectionRowRemovalTests.RowContent
    let log: RenderLog

    var body: some View {
      ForEach(rows) { row in
        RemovalRowView(row: row, content: content, log: log)
      }
    }
  }

  private struct RemovalListView: View {
    let store: Store<RemovalFeature>
    let container: CollectionRowRemovalTests.Container
    let content: CollectionRowRemovalTests.RowContent
    let log: RenderLog

    var body: some View {
      let rows = store.scope(collection: \.rows, action: removalRowPath)
      let _ = log.entries.append("list: \(rows.map(\.id))")
      switch container {
      case .vStack:
        VStack { RemovalRows(rows: rows, content: content, log: log) }
      case .list:
        List { RemovalRows(rows: rows, content: content, log: log) }
      case .lazyVStack:
        ScrollView { LazyVStack { RemovalRows(rows: rows, content: content, log: log) } }
      }
    }
  }

  /// Lets SwiftUI apply pending updates without waiting: layout runs the
  /// view graph update an invalidation scheduled, and a run-loop turn that
  /// never blocks delivers work queued on the main run loop. Both are bounded.
  /// A few turns follow the awaited render, in which a removed row would be
  /// evaluated again.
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
