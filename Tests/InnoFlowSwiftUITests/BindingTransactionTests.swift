// MARK: - BindingTransactionTests.swift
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

// Locks that the bindings InnoFlow hands to SwiftUI keep the binding's
// transaction: `binding.animation(_:)` and `binding.transaction(_:)` return a
// binding whose setter receives that transaction, and a setter that takes
// only the value drops it, so the state change the action makes is not
// animated. `Store.binding`, `ScopedStore.binding` and
// `Store.presentationBinding` send their action inside the transaction.

private struct TransactionFeature: Reducer {
  struct Child: Equatable, Sendable {
    @BindableField var step = 1
  }

  struct State: Equatable, Sendable {
    @BindableField var step = 1
    var child = Child()
    var sheet: Int? = 1
  }

  enum ChildAction: Equatable, Sendable {
    case setStep(Int)
  }

  enum Action: Equatable, Sendable {
    case setStep(Int)
    case child(ChildAction)
    case dismissSheet

    static let childPath = CasePath<Action, ChildAction>(
      embed: { .child($0) },
      extract: { if case .child(let action) = $0 { action } else { nil } })
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .setStep(let step):
      state.step = step
    case .child(.setStep(let step)):
      state.child.step = step
    case .dismissSheet:
      state.sheet = nil
    }
    return .none
  }
}

private typealias TransactionChildStore = ScopedStore<
  TransactionFeature, TransactionFeature.Child, TransactionFeature.ChildAction
>

/// The binding a test writes through.
enum BindingTransactionTarget: String, CaseIterable, Sendable {
  case store, scopedStore, presentation
}

/// How the test writes.
enum BindingTransactionWrite: String, CaseIterable, Sendable {
  /// `binding.wrappedValue = value`.
  case plain
  /// `binding.animation(animation).wrappedValue = value`.
  case animationModifier
  /// `withAnimation(animation) { binding.wrappedValue = value }`.
  case insideWithAnimation

  var isAnimated: Bool { self != .plain }
}

/// Writes through the target's binding and returns the state the write left.
@MainActor
private func write(
  _ write: BindingTransactionWrite, through target: BindingTransactionTarget,
  store: Store<TransactionFeature>, child: TransactionChildStore
) -> TransactionFeature.State {
  let animation = Animation.linear(duration: 1)
  func set<Value>(_ binding: Binding<Value>, to value: Value) {
    switch write {
    case .plain:
      binding.wrappedValue = value
    case .animationModifier:
      binding.animation(animation).wrappedValue = value
    case .insideWithAnimation:
      withAnimation(animation) { binding.wrappedValue = value }
    }
  }
  switch target {
  case .store:
    set(store.binding(\.$step, to: TransactionFeature.Action.setStep), to: 5)
  case .scopedStore:
    set(child.binding(\.$step, to: TransactionFeature.ChildAction.setStep), to: 5)
  case .presentation:
    set(store.presentationBinding(state: \.sheet, onDismiss: { .dismissSheet }), to: false)
  }
  return store.state
}

@Suite("Binding transaction", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct BindingTransactionTests {
  @Test(
    "A write through a binding with a transaction still sends its action",
    arguments: BindingTransactionTarget.allCases, BindingTransactionWrite.allCases
  )
  func writeSendsItsAction(target: BindingTransactionTarget, write kind: BindingTransactionWrite) {
    let store = Store(reducer: TransactionFeature(), initialState: .init())
    let child = store.scope(state: \.child, action: TransactionFeature.Action.childPath)

    let state = write(kind, through: target, store: store, child: child)

    var expected = TransactionFeature.State()
    switch target {
    case .store: expected.step = 5
    case .scopedStore: expected.child.step = 5
    case .presentation: expected.sheet = nil
    }
    #expect(state == expected)
  }

  #if canImport(AppKit)
    @Test(
      "A hosted view is updated inside the transaction of the binding that was written",
      arguments: BindingTransactionTarget.allCases, BindingTransactionWrite.allCases
    )
    func hostedUpdateCarriesTheBindingTransaction(
      target: BindingTransactionTarget, write kind: BindingTransactionWrite
    ) {
      let store = Store(reducer: TransactionFeature(), initialState: .init())
      let child = store.scope(state: \.child, action: TransactionFeature.Action.childPath)
      let log = TransactionLog()
      let host = NSHostingView(rootView: TransactionView(store: store, log: log))
      host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.contentView = nil }

      pump(host)
      log.animated.removeAll()

      _ = write(kind, through: target, store: store, child: child)
      pump(host)

      // The write updated the view, inside the binding's transaction.
      #expect(log.animated.last == kind.isAnimated)
    }
  #endif
}

#if canImport(AppKit)
  @MainActor
  private final class TransactionLog {
    /// Whether each update of the view's value carried an animation.
    var animated: [Bool] = []
  }

  private struct TransactionView: View {
    let store: Store<TransactionFeature>
    let log: TransactionLog

    var body: some View {
      let state = store.state
      let shown = "\(state.step) \(state.child.step) \(state.sheet == nil ? "closed" : "open")"
      Text(shown).transaction(value: shown) { transaction in
        log.animated.append(transaction.animation != nil)
      }
    }
  }

  /// Lets SwiftUI apply pending updates without waiting: layout runs the view
  /// graph update an invalidation scheduled, and a run-loop turn that never
  /// blocks delivers work queued on the main run loop. Both are bounded.
  @MainActor
  private func pump(_ host: NSView) {
    for _ in 0..<12 {
      host.layoutSubtreeIfNeeded()
      _ = RunLoop.main.run(mode: .default, before: .distantPast)
    }
  }
#endif
