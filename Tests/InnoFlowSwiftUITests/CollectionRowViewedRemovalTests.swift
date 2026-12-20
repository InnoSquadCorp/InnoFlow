// MARK: - CollectionRowViewedRemovalTests.swift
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

// Locks that a collection row that view readers were reading survives the
// SwiftUI update in which its element is removed, whatever invalidated the
// row's body: a root selection, the list view's `@State` or an environment
// value the body reads can change with the removal, and SwiftUI can evaluate
// that body after the list body has dropped the row. From its deactivation
// on, such a row answers `state` and dynamic-member reads with its last
// snapshot instead of the stale-read diagnostic, which traps in a debug
// build. A row that was not read before the removal keeps the diagnostic;
// the subprocess contract tests lock that control, because it traps.

private struct ViewedRow: Equatable, Identifiable, Sendable {
  let id: Int
  var title: String
}

private struct ViewedFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows = (0..<4).map { ViewedRow(id: $0, title: "t\($0)") }
    var highlight = 0
  }

  enum RowAction: Equatable, Sendable {
    case rename(String)
  }

  enum Action: Equatable, Sendable {
    case remove(Int)
    case removeAndHighlight(remove: Int, highlight: Int)
    case row(id: Int, action: RowAction)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .remove(let id):
      state.rows.removeAll { $0.id == id }
    case .removeAndHighlight(let id, let highlight):
      state.rows.removeAll { $0.id == id }
      state.highlight = highlight
    case .row(let id, .rename(let title)):
      guard let index = state.rows.firstIndex(where: { $0.id == id }) else { return .none }
      state.rows[index].title = title
    }
    return .none
  }
}

private let viewedRowPath = CollectionActionPath<
  ViewedFeature.Action, Int, ViewedFeature.RowAction
>(
  embed: { .row(id: $0, action: $1) },
  extract: {
    guard case .row(let id, let action) = $0 else { return nil }
    return (id, action)
  }
)

private typealias ViewedRowStore = ScopedStore<ViewedFeature, ViewedRow, ViewedFeature.RowAction>

@Suite(
  "A removed row that views were reading answers its last snapshot", .serialized,
  .timeLimit(.minutes(5)))
@MainActor
struct CollectionRowViewedRemovalTests {
  @Test("State reads of a row removed after a state read return its last snapshot from then on")
  func stateReadsOfAViewedRemovedRow() {
    let store = Store(reducer: ViewedFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: viewedRowPath)[1]
    #expect(row.title == "t1")

    store.send(.removeAndHighlight(remove: 1, highlight: 7))

    #expect(row.isAlive == false)
    #expect(row.optionalState == nil)
    for _ in 0..<3 {
      #expect(row.title == "t1")
      #expect(row.state == ViewedRow(id: 1, title: "t1"))
    }
  }

  @Test("A row read before a value change and its removal answers the last value it had")
  func stateReadsOfARowChangedAndRemovedAfterARead() {
    let store = Store(reducer: ViewedFeature(), initialState: .init())
    let row = store.scope(collection: \.rows, action: viewedRowPath)[1]
    #expect(row.title == "t1")

    store.send(.row(id: 1, action: .rename("renamed")))
    store.send(.remove(1))

    #expect(row.title == "renamed")
    #expect(row.state.title == "renamed")
  }

  #if canImport(AppKit)
    enum Container: String, CaseIterable, Sendable {
      case vStack, list, lazyVStack
    }

    /// What invalidates the removed row's body together with the removal.
    enum Invalidation: String, CaseIterable, Sendable {
      /// A root key-path selection that the action changes.
      case rootSelection
      /// The list view's `@State`, read by the row through a binding.
      case state
      /// An environment value that the list view sets from its `@State`.
      case environment
    }

    @Test(
      "A hosted row removed while another value invalidates its body shows its last snapshot",
      arguments: Container.allCases, Invalidation.allCases
    )
    func hostedRowRemovedWhileAnotherValueInvalidatesIt(
      container: Container, invalidation: Invalidation
    ) {
      let store = Store(reducer: ViewedFeature(), initialState: .init())
      let log = ViewedRenderLog()
      let hooks = ViewedHooks()
      let host = NSHostingView(
        rootView: ViewedListView(
          store: store, container: container, invalidation: invalidation, hooks: hooks, log: log)
      )
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.contentView = nil }

      pump(host) { log.entries.contains("row 1: t1 h0") }
      #expect(log.entries.contains("row 1: t1 h0"))

      // The change that invalidates every row body and the removal land
      // before SwiftUI updates.
      log.entries.removeAll()
      switch invalidation {
      case .rootSelection:
        store.send(.removeAndHighlight(remove: 1, highlight: 7))
      case .state, .environment:
        hooks.highlight?.wrappedValue = 7
        store.send(.remove(1))
      }
      pump(host) { log.entries.contains("list: [0, 2, 3]") && log.entries.contains("row 0: t0 h7") }

      #expect(log.entries.contains("list: [0, 2, 3]"))
      // The surviving rows were invalidated and show the new value, so the
      // removed row's body was invalidated too.
      #expect(log.entries.contains("row 0: t0 h7"))
      // `VStack` and `LazyVStack` evaluate the removed row after dropping it,
      // which trapped before; `List` does not. Wherever it was evaluated, the
      // row showed its last snapshot.
      if container != .list {
        #expect(log.entries.contains("row 1: t1 h7"))
      }
      #expect(log.entries.filter { $0.hasPrefix("row 1:") }.allSatisfy { $0 == "row 1: t1 h7" })
      #expect(store.state.rows.map(\.id) == [0, 2, 3])
    }
  #endif
}

#if canImport(AppKit)
  @MainActor
  private final class ViewedRenderLog {
    var entries: [String] = []
  }

  /// Lets the test change the list view's `@State`.
  @MainActor
  private final class ViewedHooks {
    private(set) var highlight: Binding<Int>?

    func register(_ highlight: Binding<Int>) {
      self.highlight = highlight
    }
  }

  private struct ViewedHighlightKey: EnvironmentKey {
    static let defaultValue = 0
  }

  extension EnvironmentValues {
    fileprivate var viewedHighlight: Int {
      get { self[ViewedHighlightKey.self] }
      set { self[ViewedHighlightKey.self] = newValue }
    }
  }

  private struct ViewedRowView: View {
    let row: ViewedRowStore
    let store: Store<ViewedFeature>
    let invalidation: CollectionRowViewedRemovalTests.Invalidation
    @Binding var stateHighlight: Int
    @Environment(\.viewedHighlight) private var environmentHighlight
    let log: ViewedRenderLog

    var body: some View {
      let highlight =
        switch invalidation {
        case .rootSelection: store.select(\.highlight).requireAlive()
        case .state: stateHighlight
        case .environment: environmentHighlight
        }
      let title = row.title
      let _ = log.entries.append("row \(row.id): \(title) h\(highlight)")
      Text("\(title) \(highlight)")
    }
  }

  private struct ViewedListView: View {
    let store: Store<ViewedFeature>
    let container: CollectionRowViewedRemovalTests.Container
    let invalidation: CollectionRowViewedRemovalTests.Invalidation
    let hooks: ViewedHooks
    let log: ViewedRenderLog
    @State private var highlight = 0

    var body: some View {
      let rows = store.scope(collection: \.rows, action: viewedRowPath)
      let _ = log.entries.append("list: \(rows.map(\.id))")
      let _ = hooks.register($highlight)
      containerView(rows)
        .environment(\.viewedHighlight, highlight)
    }

    @ViewBuilder
    private func containerView(_ rows: [ViewedRowStore]) -> some View {
      switch container {
      case .vStack:
        VStack { rowViews(rows) }
      case .list:
        List { rowViews(rows) }
      case .lazyVStack:
        ScrollView { LazyVStack { rowViews(rows) } }
      }
    }

    private func rowViews(_ rows: [ViewedRowStore]) -> some View {
      ForEach(rows) { row in
        ViewedRowView(
          row: row, store: store, invalidation: invalidation, stateHighlight: $highlight, log: log)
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
