// MARK: - CollectionRowUnreadValueRemovalTests.swift
// InnoFlow - SwiftUI integration
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftUI
import Testing

@testable import InnoFlowCore
@testable import InnoFlowSwiftUI

#if canImport(AppKit)
  import AppKit
#endif

// Locks that a collection row whose value changes and whose element is then
// removed before SwiftUI's next update survives that update. The value change
// notifies the row's body, the removal deactivates the row, and SwiftUI
// evaluates the notified body after the list body has dropped the row. The
// row had view readers, so that read gets the row's last snapshot instead of
// the stale-read diagnostic, which traps in a debug build.
// `CollectionRowViewedRemovalTests` covers the bodies that something else
// invalidates; a stale read of a row that was not read before its removal
// keeps the diagnostic, and the subprocess contract tests lock that control,
// because it traps.

private struct UnreadRow: Equatable, Identifiable, Sendable {
  let id: Int
  var title: String
  @BindableField var isOn = false
}

private struct UnreadFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows = (0..<4).map { UnreadRow(id: $0, title: "t\($0)") }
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

private let unreadRowPath = CollectionActionPath<
  UnreadFeature.Action, Int, UnreadFeature.RowAction
>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private typealias UnreadRowStore = ScopedStore<UnreadFeature, UnreadRow, UnreadFeature.RowAction>

@Suite(
  "A row removed after an unread value change answers its last snapshot", .serialized,
  .timeLimit(.minutes(5)))
@MainActor
struct CollectionRowUnreadValueRemovalTests {
  @Test("A state read of a row removed after an unread value change returns the last snapshot")
  func stateReadAfterUnreadValueChangeAndRemoval() {
    let store = Store(reducer: UnreadFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: unreadRowPath)[1]
    // The row's view reads it, as a row body does.
    #expect(row.title == "t1")

    store.send(.row(id: 1, action: .rename("renamed")))
    store.send(.remove(1))

    #expect(row.isAlive == false)
    #expect(row.optionalState == nil)
    #expect(row.title == "renamed")
    #expect(row.state.title == "renamed")
    #expect(row.isOn == false)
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
      "A hosted row changed and removed before the next update shows its last snapshot",
      arguments: Container.allCases, RowContent.allCases
    )
    func hostedRowChangedThenRemoved(container: Container, content: RowContent) {
      let store = Store(reducer: UnreadFeature(), initialState: .init())
      let log = UnreadRenderLog()
      let host = NSHostingView(
        rootView: UnreadListView(store: store, container: container, content: content, log: log)
      )
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.contentView = nil }

      pump(host) { log.entries.contains("row 1: t1") }
      #expect(log.entries.contains("row 1: t1"))

      // Both changes land before SwiftUI updates: the rename notifies the
      // row's body, and the removal drops the row from the list.
      log.entries.removeAll()
      store.send(.row(id: 1, action: .rename("renamed")))
      store.send(.remove(1))
      pump(host) { log.entries.contains("list: [0, 2, 3]") }

      #expect(log.entries.contains("list: [0, 2, 3]"))
      // SwiftUI evaluates the notified row after dropping it; the row shows
      // the value it was notified of.
      #expect(log.entries.contains("row 1: renamed"))
      #expect(log.entries.filter { $0.hasPrefix("row 1:") }.allSatisfy { $0 == "row 1: renamed" })
      #expect(store.state.rows.map(\.id) == [0, 2, 3])
    }
  #endif
}

#if canImport(AppKit)
  @MainActor
  private final class UnreadRenderLog {
    var entries: [String] = []
  }

  private struct UnreadRowView: View {
    let row: UnreadRowStore
    let content: CollectionRowUnreadValueRemovalTests.RowContent
    let log: UnreadRenderLog

    var body: some View {
      let title = row.title
      let _ = log.entries.append("row \(row.id): \(title)")
      switch content {
      case .text:
        Text(title)
      case .toggle:
        Toggle(title, isOn: row.binding(\.$isOn, to: UnreadFeature.RowAction.setIsOn))
      }
    }
  }

  private struct UnreadListView: View {
    let store: Store<UnreadFeature>
    let container: CollectionRowUnreadValueRemovalTests.Container
    let content: CollectionRowUnreadValueRemovalTests.RowContent
    let log: UnreadRenderLog

    var body: some View {
      let rows = store.scope(collection: \.rows, action: unreadRowPath)
      let _ = log.entries.append("list: \(rows.map(\.id))")
      switch container {
      case .vStack:
        VStack { rowViews(rows) }
      case .list:
        List { rowViews(rows) }
      case .lazyVStack:
        ScrollView { LazyVStack { rowViews(rows) } }
      }
    }

    private func rowViews(_ rows: [UnreadRowStore]) -> some View {
      ForEach(rows) { row in
        UnreadRowView(row: row, content: content, log: log)
      }
    }
  }

  /// Lets SwiftUI apply pending updates without waiting: layout runs the
  /// view graph update an invalidation scheduled, and a run-loop turn that
  /// never blocks delivers work queued on the main run loop. Both are
  /// bounded. A few turns follow the awaited render, in which a removed row
  /// is evaluated again.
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
