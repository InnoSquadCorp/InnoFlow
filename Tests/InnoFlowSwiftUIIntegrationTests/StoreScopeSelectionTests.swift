import Foundation
import InnoFlowSwiftUI
import Testing
import os

@testable import InnoFlowAuthoringTestSupport
@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowSwiftUITestSupport
@testable import InnoFlowTesting

// MARK: - StoreScopeSelectionTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

// MARK: - Store Scope and Selection Tests

@Suite("Store Scope and Selection Tests", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct StoreScopeSelectionTests {
  @Test("Store initializes with explicit state")
  func storeInitialization() {
    let store = Store(reducer: CounterFeature(), initialState: .init(count: 10))
    #expect(store.count == 10)
  }

  @Test("Store processes synchronous actions")
  func storeSyncActions() {
    let store = Store(reducer: CounterFeature(), initialState: .init(count: 0))

    store.send(.increment)
    store.send(.increment)
    store.send(.decrement)

    #expect(store.count == 1)
  }

  @Test("ScopedStore reflects child state and forwards actions")
  func scopedStoreProjectionAndForwarding() {
    let store = Store(reducer: ScopedCounterFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: ScopedCounterFeature.Action.selfCasePath
    )

    #expect(scoped.count == 0)
    scoped.send(.childIncrement)
    #expect(scoped.count == 1)
    #expect(store.state.child.count == 1)
  }

  @Test("Store.binding reads and writes bindable field")
  func bindingPositivePath() {
    let store = Store(reducer: BindingFeature(), initialState: .init())
    let binding = store.binding(\.$step, send: { .setStep($0) })

    #expect(binding.wrappedValue == 1)
    binding.wrappedValue = 5
    #expect(store.step == 5)
  }

  @Test("ScopedStore.binding reads and writes bindable child field")
  func scopedBindingPositivePath() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: ScopedBindableChildFeature.Action.childCasePath
    )
    let binding = scoped.binding(\.$step, send: { .setStep($0) })

    #expect(scoped.step == 1)
    #expect(binding.wrappedValue == 1)

    binding.wrappedValue = 4

    #expect(scoped.step == 4)
    #expect(store.state.child.step == 4)
  }

  @Test("Plain dependency bundles inject reducer-side services without a bridge target")
  @MainActor
  func dependencyBundleFeatureLoadsService() async {
    let store = TestStore(
      reducer: DependencyBundleFeature(service: DependencyBundleService(value: "from-bundle"))
    )

    await store.send(.load)
    await store.receive(._loaded("from-bundle")) {
      $0.output = "from-bundle"
      $0.log = ["loaded from-bundle"]
    }
    await store.finish()
  }

  @Test("Store.preview creates preview stores with explicit and default state")
  @MainActor
  func storePreviewHelpers() {
    let explicit: Store<CounterFeature> = .preview(
      reducer: CounterFeature(),
      initialState: .init(count: 42)
    )
    let defaulted: Store<CounterFeature> = .preview(reducer: CounterFeature())

    #expect(explicit.count == 42)
    #expect(defaulted.count == 0)
  }

  @Test("Store collection scoping preserves order and routes child actions by id")
  func collectionScopingPreservesOrderAndRoutesActions() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )

    #expect(scopedTodos.map(\.title) == ["One", "Two", "Three"])
    #expect(scopedTodos.map(\.id) == store.state.todos.map(\.id))
    #expect(scopedTodos[1].isDone == false)

    let binding = scopedTodos[1].binding(\.$isDone, send: { .setDone($0) })
    binding.wrappedValue = true

    #expect(scopedTodos[1].isDone == true)
    #expect(store.state.todos[0].isDone == false)
    #expect(store.state.todos[1].isDone == true)
    #expect(store.state.todos[2].isDone == false)
  }

  @Test("Store scope(state:action:) accepts CasePath overload")
  func scopeStateCasePathOverload() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)

    #expect(scoped.step == 1)
    scoped.send(.setStep(6))
    #expect(store.state.child.step == 6)
  }

  @Test("ScopedStore ignores unrelated parent mutations when observing child state")
  func scopedStoreIgnoresUnrelatedParentMutations() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = scoped.step
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.setUnrelated(1)).finish()

    #expect(probe.count == 0)
    #expect(scoped.step == 1)
  }

  @Test("ScopedStore ignores repeated unrelated parent mutations when observing child state")
  func scopedStoreIgnoresRepeatedUnrelatedParentMutations() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = scoped.step
      },
      onChange: {
        probe.recordChange()
      })

    store.send(.setUnrelated(1))
    store.send(.setUnrelated(2))
    await store.send(.setUnrelated(3)).finish()

    #expect(probe.count == 0)
    #expect(scoped.step == 1)
  }

  @Test("ScopedStore invalidates when child snapshot changes")
  func scopedStoreInvalidatesOnChildMutation() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = scoped.step
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setStep(7))).finish()

    #expect(probe.count == 1)
    #expect(scoped.step == 7)
  }

  @Test("Animated dispatch refreshes projections inside the animation boundary")
  func animatedDispatchRefreshesProjectionsInsideAnimationBoundary() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: ScopedBindableChildFeature.Action.childCasePath
    )
    let selected = scoped.select(\.step)
    let probe = InstrumentationProbe()
    let animation = EffectAnimation(description: "projection-boundary") { updates in
      probe.record("before:\(scoped.step):\(selected.requireAlive())")
      updates()
      probe.record("after:\(scoped.step):\(selected.requireAlive())")
    }

    store.enqueue(.child(.setStep(7)), animation: animation)

    #expect(probe.events == ["before:1:1", "after:7:7"])
    #expect(scoped.step == 7)
    #expect(selected.requireAlive() == 7)
  }

  @Test("ScopedStore.isAlive and optionalState are true/non-nil while parent is alive")
  func scopedStoreLifecycleAccessorsWhileAlive() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)

    #expect(scoped.isAlive == true)
    #expect(scoped.optionalState != nil)
    #expect(scoped.optionalState?.step == 1)
  }

  @Test("ScopedStore.optionalState surfaces released parent as nil without asserting")
  func scopedStoreOptionalStateAfterParentRelease() {
    let scoped:
      ScopedStore<
        ScopedBindableChildFeature,
        ScopedBindableChildFeature.Child,
        ScopedBindableChildFeature.ChildAction
      > = {
        let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
        return store.scope(
          state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
      }()

    #expect(scoped.isAlive == false)
    #expect(scoped.optionalState == nil)
  }

  @Test("ScopedStore does not retain its parent Store")
  func scopedStoreDoesNotRetainParentStore() async {
    typealias ChildStore =
      ScopedStore<
        ScopedBindableChildFeature,
        ScopedBindableChildFeature.Child,
        ScopedBindableChildFeature.ChildAction
      >

    var scoped: ChildStore?
    weak var weakScoped: ChildStore?
    weak var weakStore: Store<ScopedBindableChildFeature>?

    do {
      var store: Store<ScopedBindableChildFeature>? = Store(
        reducer: ScopedBindableChildFeature(),
        initialState: .init()
      )
      weakStore = store
      scoped = store?.scope(
        state: \.child,
        action: ScopedBindableChildFeature.Action.childCasePath
      )
      weakScoped = scoped
      store = nil
    }

    await waitUntil {
      weakStore == nil
    }

    #expect(weakStore == nil)
    #expect(scoped?.optionalState == nil)

    scoped = nil
    await waitUntil {
      weakScoped == nil
    }

    #expect(weakScoped == nil)
  }

  @Test("SelectedStore.isAlive and optionalValue are true/non-nil while parent is alive")
  func selectedStoreLifecycleAccessorsWhileAlive() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(\.child.step)

    #expect(selected.isAlive == true)
    #expect(selected.optionalValue == 1)
  }

  @Test("ScopedStore requireAlive returns the live child state")
  func scopedStoreRequireAliveWhileAlive() {
    let store = Store(reducer: ScopedCounterFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: ScopedCounterFeature.Action.selfCasePath
    )

    #expect(scoped.requireAlive().count == 0)
    scoped.send(.childIncrement)
    #expect(scoped.requireAlive().count == 1)
  }

  @Test("SelectedStore.optionalValue surfaces released parent as nil without asserting")
  func selectedStoreOptionalValueAfterParentRelease() {
    let selected: SelectedStore<Int> = {
      let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
      return store.select(\.child.step)
    }()

    #expect(selected.isAlive == false)
    #expect(selected.optionalValue == nil)
  }

  @Test("ScopedStore-derived SelectedStore reflects root Store release")
  func scopedSelectedStoreReflectsRootStoreRelease() async {
    var store: Store<ScopedBindableChildFeature>? = Store(
      reducer: ScopedBindableChildFeature(),
      initialState: .init()
    )
    weak var weakStore: Store<ScopedBindableChildFeature>?
    weakStore = store
    let scoped = store!.scope(
      state: \.child,
      action: ScopedBindableChildFeature.Action.childCasePath
    )
    let selected = scoped.select(\.step)

    #expect(scoped.isAlive == true)
    #expect(selected.isAlive == true)
    #expect(selected.optionalValue == 1)

    store = nil
    await waitUntil {
      weakStore == nil
    }

    #expect(weakStore == nil)
    #expect(scoped.isAlive == false)
    #expect(selected.isAlive == false)
    #expect(selected.optionalValue == nil)
  }

  @Test("SelectedStore does not retain its parent Store")
  func selectedStoreDoesNotRetainParentStore() async {
    var selected: SelectedStore<Int>?
    weak var weakSelected: SelectedStore<Int>?
    weak var weakStore: Store<ScopedBindableChildFeature>?

    do {
      var store: Store<ScopedBindableChildFeature>? = Store(
        reducer: ScopedBindableChildFeature(),
        initialState: .init()
      )
      weakStore = store
      selected = store?.select(\.child.step)
      weakSelected = selected
      store = nil
    }

    await waitUntil {
      weakStore == nil
    }

    #expect(weakStore == nil)
    #expect(selected?.optionalValue == nil)

    selected = nil
    await waitUntil {
      weakSelected == nil
    }

    #expect(weakSelected == nil)
  }

  @Test("A released root notifies live projection liveness observers exactly once")
  func parentReleaseInvalidatesProjectionObservers() {
    var store: Store<ScopedBindableChildFeature>? = Store(
      reducer: ScopedBindableChildFeature(), initialState: .init()
    )
    let scoped = store!.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath
    )
    let rootSelection = store!.select(\.child.step)
    let childSelection = scoped.select(\.step)
    let rootProbe = ObservationProbe()
    let scopedProbe = ObservationProbe()
    let childProbe = ObservationProbe()

    withObservationTracking(
      { _ = rootSelection.optionalValue },
      onChange: { [weak rootSelection] in
        rootProbe.recordChange()
        MainActor.assumeIsolated {
          #expect(rootSelection?.optionalValue == nil)
        }
      }
    )
    withObservationTracking(
      { _ = scoped.optionalState },
      onChange: { scopedProbe.recordChange() }
    )
    withObservationTracking(
      { _ = childSelection.optionalValue },
      onChange: { childProbe.recordChange() }
    )

    store = nil

    #expect(rootProbe.count == 1)
    #expect(scopedProbe.count == 1)
    #expect(childProbe.count == 1)
    #expect(rootSelection.optionalValue == nil)
    #expect(scoped.optionalState == nil)
    #expect(childSelection.optionalValue == nil)
  }

  @Test("Keyless closure selections keep captures isolated across the same call site")
  func keylessClosureSelectionsDoNotAliasCapturedInput() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath
    )

    func root(_ offset: Int) -> SelectedStore<Int> {
      store.select(dependingOn: \.child.step) { $0 + offset }
    }
    func child(_ offset: Int) -> SelectedStore<Int> {
      scoped.select(dependingOn: \.step) { $0 + offset }
    }
    func memoized(_ offset: Int) -> SelectedStore<Int> {
      store.select(memoize: true) { $0.child.step + offset }
    }
    func variadic(_ offset: Int) -> SelectedStore<Int> {
      store.select(dependingOnAll: \.child.step, \.unrelated) { $0 + $1 + offset }
    }
    func opaque(_ multiplier: Int, _ bias: Int) -> SelectedStore<Int> {
      store.select { $0.child.step * multiplier + bias }
    }
    func scopedOpaque(_ multiplier: Int, _ bias: Int) -> SelectedStore<Int> {
      scoped.select { $0.step * multiplier + bias }
    }
    func scopedMemoized(_ offset: Int) -> SelectedStore<Int> {
      scoped.select(memoize: true) { $0.step + offset }
    }
    func scopedVariadic(_ offset: Int) -> SelectedStore<Int> {
      scoped.select(dependingOnAll: \.step, \.priority) { $0 + $1 + offset }
    }

    let rootA = root(0)
    let rootB = root(10)
    let childA = child(0)
    let childB = child(10)
    let memoA = memoized(0)
    let memoB = memoized(10)
    let variadicA = variadic(0)
    let variadicB = variadic(10)
    let opaqueA = opaque(1, 0)
    let opaqueB = opaque(2, -1)
    let scopedOpaqueA = scopedOpaque(1, 0)
    let scopedOpaqueB = scopedOpaque(2, -1)
    let scopedMemoA = scopedMemoized(0)
    let scopedMemoB = scopedMemoized(10)
    let scopedVariadicA = scopedVariadic(0)
    let scopedVariadicB = scopedVariadic(10)
    #expect(rootA !== rootB)
    #expect(childA !== childB)
    #expect(memoA !== memoB)
    #expect(variadicA !== variadicB)
    #expect(opaqueA !== opaqueB)
    #expect(scopedOpaqueA !== scopedOpaqueB)
    #expect(scopedMemoA !== scopedMemoB)
    #expect(scopedVariadicA !== scopedVariadicB)
    #expect([rootA, childA, memoA, variadicA].map { $0.requireAlive() } == [1, 1, 1, 1])
    #expect([rootB, childB, memoB, variadicB].map { $0.requireAlive() } == [11, 11, 11, 11])
    #expect(opaqueA.requireAlive() == opaqueB.requireAlive())
    #expect(scopedOpaqueA.requireAlive() == scopedOpaqueB.requireAlive())
    #expect([scopedMemoA, scopedVariadicA].map { $0.requireAlive() } == [1, 1])
    #expect([scopedMemoB, scopedVariadicB].map { $0.requireAlive() } == [11, 11])

    store.send(.child(.setStep(5)))
    #expect([rootA, childA, memoA, variadicA].map { $0.requireAlive() } == [5, 5, 5, 5])
    #expect([rootB, childB, memoB, variadicB].map { $0.requireAlive() } == [15, 15, 15, 15])
    #expect([opaqueA, scopedOpaqueA].map { $0.requireAlive() } == [5, 5])
    #expect([opaqueB, scopedOpaqueB].map { $0.requireAlive() } == [9, 9])
    #expect([scopedMemoA, scopedVariadicA].map { $0.requireAlive() } == [5, 5])
    #expect([scopedMemoB, scopedVariadicB].map { $0.requireAlive() } == [15, 15])
    #expect(store.selectionCache.entryCount == 0)
    #expect(scoped.selectionCache.entryCount == 0)
  }

  @Test("Explicit semantic IDs reuse live closure selections and release dead entries")
  func explicitSelectionIDsReuseOnlyLiveHandles() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    func selected(_ offset: Int) -> SelectedStore<Int> {
      store.select(
        dependingOn: \.child.step,
        id: "offset-\(offset)",
        fileID: #fileID,
        line: callsiteLine,
        column: 0
      ) { $0 + offset }
    }

    let zero = selected(0)
    let same = selected(0)
    let ten = selected(10)
    #expect(zero === same)
    #expect(zero !== ten)
    #expect(ten.requireAlive() == 11)
    let variadicShape = store.select(
      dependingOnAll: \.child.step,
      id: "offset-0",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step in step + 100 }
    #expect(variadicShape !== zero)
    #expect(variadicShape.requireAlive() == 101)
    let differentValueType = store.select(
      dependingOn: \.child.step,
      id: "offset-0",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { String($0) }
    #expect(differentValueType.requireAlive() == "1")

    for offset in 20..<148 {
      _ = selected(offset)
    }
    #expect(store.selectionCache.entryCount < 64)
    #expect(store.projectionObserverStats.registeredObservers < 64)
    #expect(selected(0) === zero)

    for offset in 0..<128 {
      _ = store.select(dependingOn: \.child.step) { $0 + offset }
    }
    #expect(store.projectionObserverStats.registeredObservers < 64)
  }

  @Test("Store.select(dependingOnAll:) tracks an arbitrary number of explicit dependency slices")
  func selectedStoreDependingOnAllVariadic() {
    struct VariadicState: Equatable, Sendable, DefaultInitializable {
      var a: Int = 1
      var b: Int = 2
      var c: Int = 3
      var d: Int = 4
      var e: Int = 5
      var f: Int = 6
      var g: Int = 7
      var h: Int = 8
      var untracked: Int = 0
    }

    enum VariadicAction: Equatable, Sendable {
      case bumpG
      case bumpUntracked
    }

    struct VariadicReducer: Reducer {
      typealias State = VariadicState
      typealias Action = VariadicAction

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        switch action {
        case .bumpG:
          state.g &+= 1
          return .none
        case .bumpUntracked:
          state.untracked &+= 1
          return .none
        }
      }
    }

    let store = Store(reducer: VariadicReducer(), initialState: .init())
    let selected = store.select(
      dependingOnAll:
        \VariadicState.a,
      \VariadicState.b,
      \VariadicState.c,
      \VariadicState.d,
      \VariadicState.e,
      \VariadicState.f,
      \VariadicState.g,
      \VariadicState.h
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int, h: Int) -> Int in
      a + b + c + d + e + f + g + h
    }

    let baselineSum = 36
    #expect(selected.requireAlive() == baselineSum)

    let initialStats = store.projectionObserverStats

    store.send(.bumpUntracked)
    let afterUntrackedStats = store.projectionObserverStats

    #expect(afterUntrackedStats.refreshedObservers == initialStats.refreshedObservers)
    #expect(afterUntrackedStats.evaluatedObservers == initialStats.evaluatedObservers)
    #expect(selected.requireAlive() == baselineSum)

    store.send(.bumpG)
    #expect(selected.requireAlive() == baselineSum + 1)
  }

  @Test("Store.select(dependingOnAll:) preserves cached identity without eager recomputation")
  func selectedStoreDependingOnAllPreservesIdentityWithoutEagerInitialValue() {
    struct VariadicState: Equatable, Sendable, DefaultInitializable {
      var a: Int = 1
      var b: Int = 2
      var c: Int = 3
      var d: Int = 4
      var e: Int = 5
      var f: Int = 6
      var g: Int = 7
    }

    enum VariadicAction: Equatable, Sendable {
      case noop
    }

    struct VariadicReducer: Reducer {
      typealias State = VariadicState
      typealias Action = VariadicAction

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        .none
      }
    }

    let store = Store(reducer: VariadicReducer(), initialState: .init())
    let probe = SelectionTransformProbe()
    let callsiteLine: UInt = #line
    let first = store.select(
      dependingOnAll:
        \VariadicState.a,
      \VariadicState.b,
      \VariadicState.c,
      \VariadicState.d,
      \VariadicState.e,
      \VariadicState.f,
      \VariadicState.g,
      id: "sum",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) -> Int in
      probe.record()
      return a + b + c + d + e + f + g
    }
    let second = store.select(
      dependingOnAll:
        \VariadicState.a,
      \VariadicState.b,
      \VariadicState.c,
      \VariadicState.d,
      \VariadicState.e,
      \VariadicState.f,
      \VariadicState.g,
      id: "sum",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) -> Int in
      probe.record()
      return a + b + c + d + e + f + g
    }

    #expect(first === second)
    #expect(first.requireAlive() == 28)
    #expect(probe.count == 1)
  }

  @Test(
    "Store.select(memoize: true) skips selector invocation when parent state is unchanged"
  )
  func selectedStoreClosureMemoizeSkipsSelectorOnUnchangedState() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let probe = SelectionTransformProbe()

    let memoized = store.select(memoize: true) { state -> Int in
      probe.record()
      return state.child.step + state.unrelated
    }

    #expect(memoized.requireAlive() == 1)
    let baseline = probe.count

    store.send(.setUnrelated(0))
    #expect(probe.count == baseline)

    store.send(.setUnrelated(7))
    #expect(probe.count > baseline)
    #expect(memoized.requireAlive() == 8)
  }

  @Test(
    "Store.select(memoize: false) preserves always-refresh selector semantics"
  )
  func selectedStoreClosureMemoizeFalseAlwaysRefreshes() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let alwaysProbe = SelectionTransformProbe()
    let memoProbe = SelectionTransformProbe()

    func make(_ memoize: Bool, probe: SelectionTransformProbe) -> SelectedStore<Int> {
      store.select(memoize: memoize) { state -> Int in
        probe.record()
        return state.child.step
      }
    }
    let alwaysRefresh = make(false, probe: alwaysProbe)
    let memoized = make(true, probe: memoProbe)

    #expect(alwaysRefresh.requireAlive() == 1)
    #expect(memoized.requireAlive() == 1)
    let alwaysBaseline = alwaysProbe.count
    let memoBaseline = memoProbe.count

    store.send(.setUnrelated(0))
    #expect(alwaysProbe.count > alwaysBaseline)
    #expect(memoProbe.count == memoBaseline)
  }

  @Test("Store.select preserves SelectedStore identity across repeated calls")
  func selectedStoreCachingPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(\.child, fileID: #fileID, line: callsiteLine, column: 0)
    let second = store.select(\.child, fileID: #fileID, line: callsiteLine, column: 0)

    #expect(first === second)
    #expect(first.step == 1)
  }

  @Test("Store.select cache identity includes the selected key path")
  func selectedStoreCacheIdentityIncludesSelectedKeyPath() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      \.child.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    )
    let second = store.select(
      \.unrelated,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    )

    #expect(first.requireAlive() == 1)
    #expect(second.requireAlive() == 0)
  }

  @Test("Store.select cache identity includes the callsite column")
  func selectedStoreCacheIdentityIncludesColumn() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      \.child.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    )
    let second = store.select(
      \.child.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 2
    )

    #expect(first !== second)
    #expect(first.requireAlive() == second.requireAlive())
  }

  @Test("Store.select(dependingOn:) preserves SelectedStore identity across repeated calls")
  func selectedStoreDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      dependingOn: \.child.title,
      id: "uppercase-title",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { title in
      title.uppercased()
    }
    let second = store.select(
      dependingOn: \.child.title,
      id: "uppercase-title",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { title in
      title.uppercased()
    }

    #expect(first === second)
    #expect(first.requireAlive() == "CHILD")
  }

  @Test("Store.select(dependingOn:) cache identity includes dependency key paths")
  func selectedStoreDependingOnCacheIdentityIncludesDependencies() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      dependingOn: \.child.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    ) { $0 }
    let second = store.select(
      dependingOn: \.unrelated,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    ) { $0 }

    #expect(first.requireAlive() == 1)
    #expect(second.requireAlive() == 0)
  }

  @Test(
    "Store.select(dependingOnAll: ..., ...) preserves SelectedStore identity across repeated calls")
  func selectedStoreTwoFieldDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      dependingOnAll: \.child.step, \.child.title,
      id: "title-step",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title in
      "\(title)-\(step)"
    }
    let second = store.select(
      dependingOnAll: \.child.step, \.child.title,
      id: "title-step",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title in
      "\(title)-\(step)"
    }

    #expect(first === second)
    #expect(first.requireAlive() == "Child-1")
  }

  @Test("Store.select(dependingOnAll: ..., ...) invalidates when either dependency changes")
  func selectedStoreTwoFieldDependingOnInvalidatesForAnyDependencyMutation() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(dependingOnAll: \.child.step, \.child.title) { step, title in
      "\(title)-\(step)"
    }
    let initial = store.projectionObserverStats

    await store.send(.setUnrelated(1)).finish()
    let afterUnrelated = store.projectionObserverStats
    #expect(afterUnrelated.evaluatedObservers == initial.evaluatedObservers)
    #expect(afterUnrelated.refreshedObservers == initial.refreshedObservers)
    #expect(selected.requireAlive() == "Child-1")

    await store.send(.child(.setStep(4))).finish()
    let afterStep = store.projectionObserverStats
    #expect(afterStep.evaluatedObservers == afterUnrelated.evaluatedObservers + 1)
    #expect(afterStep.refreshedObservers == afterUnrelated.refreshedObservers + 1)
    #expect(selected.requireAlive() == "Child-4")

    await store.send(.child(.setTitle("Updated"))).finish()
    let afterTitle = store.projectionObserverStats
    #expect(afterTitle.evaluatedObservers == afterStep.evaluatedObservers + 1)
    #expect(afterTitle.refreshedObservers == afterStep.refreshedObservers + 1)
    #expect(selected.requireAlive() == "Updated-4")
  }

  @Test("Store.select(dependingOnAll: ..., ..., ...) tracks three explicit dependency slices")
  func selectedStoreThreeFieldDependingOnTracksExplicitSlices() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(
      dependingOnAll: \.child.step, \.child.title, \.unrelated
    ) { step, title, unrelated in
      "\(title)-\(step)-\(unrelated)"
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setNote("Still ignored"))).finish()
    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "Child-1-0")

    await store.send(.setUnrelated(2)).finish()
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "Child-1-2")
  }

  @Test(
    "Store.select(dependingOnAll: ..., ..., ..., ...) preserves SelectedStore identity across repeated calls"
  )
  func selectedStoreFourFieldDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.select(
      dependingOnAll: \.child.step, \.child.title, \.child.note, \.child.priority,
      id: "four-fields",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title, note, priority in
      "\(title)-\(step)-\(note)-\(priority)"
    }
    let second = store.select(
      dependingOnAll: \.child.step, \.child.title, \.child.note, \.child.priority,
      id: "four-fields",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title, note, priority in
      "\(title)-\(step)-\(note)-\(priority)"
    }

    #expect(first === second)
    #expect(first.requireAlive() == "Child-1-Ready-0")
  }

  @Test(
    "Store.select(dependingOnAll: ..., ..., ..., ..., ...) invalidates only for tracked mutations"
  )
  func selectedStoreFiveFieldDependingOnInvalidatesForTrackedMutations() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(
      dependingOnAll: \.child.step, \.child.title, \.child.note, \.child.priority, \.child.isEnabled
    ) { step, title, note, priority, isEnabled in
      "\(title)-\(step)-\(note)-\(priority)-\(isEnabled)"
    }
    let initial = store.projectionObserverStats

    store.send(.setUnrelated(1))
    await waitForProjectionRefreshPass(store, after: initial)
    let afterUnrelated = store.projectionObserverStats
    #expect(afterUnrelated.evaluatedObservers == initial.evaluatedObservers)
    #expect(afterUnrelated.refreshedObservers == initial.refreshedObservers)
    #expect(selected.requireAlive() == "Child-1-Ready-0-true")

    store.send(.child(.setPriority(2)))
    await waitForProjectionObserverStats(store) { stats in
      stats.refreshPassCount > afterUnrelated.refreshPassCount
        && stats.evaluatedObservers >= afterUnrelated.evaluatedObservers + 1
        && stats.refreshedObservers >= afterUnrelated.refreshedObservers + 1
    }
    let afterPriority = store.projectionObserverStats
    #expect(afterPriority.evaluatedObservers == afterUnrelated.evaluatedObservers + 1)
    #expect(afterPriority.refreshedObservers == afterUnrelated.refreshedObservers + 1)
    #expect(selected.requireAlive() == "Child-1-Ready-2-true")

    store.send(.child(.setEnabled(false)))
    await waitForProjectionObserverStats(store) { stats in
      stats.refreshPassCount > afterPriority.refreshPassCount
        && stats.evaluatedObservers >= afterPriority.evaluatedObservers + 1
        && stats.refreshedObservers >= afterPriority.refreshedObservers + 1
    }
    let afterEnabled = store.projectionObserverStats
    #expect(afterEnabled.evaluatedObservers == afterPriority.evaluatedObservers + 1)
    #expect(afterEnabled.refreshedObservers == afterPriority.refreshedObservers + 1)
    #expect(selected.requireAlive() == "Child-1-Ready-2-false")
  }

  @Test("Store.select(dependingOnAll: ..., ..., ..., ..., ..., ...) tracks six explicit slices")
  func selectedStoreSixFieldDependingOnTracksExplicitSlices() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(
      dependingOnAll:
        \.child.step,
      \.child.title,
      \.child.note,
      \.child.priority,
      \.child.isEnabled,
      \.child.version

    ) { step, title, note, priority, isEnabled, version in
      "\(title)-\(step)-\(note)-\(priority)-\(isEnabled)-\(version)"
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    let initial = store.projectionObserverStats
    store.send(.setUnrelated(2))
    await waitForProjectionRefreshPass(store, after: initial)
    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "Child-1-Ready-0-true-1")

    store.send(.child(.setVersion(5)))
    await waitUntil {
      probe.count == 1 && selected.requireAlive() == "Child-1-Ready-0-true-5"
    }
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "Child-1-Ready-0-true-5")
  }

  @Test("Store.select ignores parent mutations when the selected value is unchanged")
  func selectedStoreIgnoresUnchangedParentSelection() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(\.child)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.step
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.setUnrelated(1)).finish()

    #expect(probe.count == 0)
    #expect(selected.step == 1)
  }

  @Test("Store.select invalidates when the selected value changes")
  func selectedStoreInvalidatesOnSelectedMutation() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(\.child)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.step
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setStep(9))).finish()

    #expect(probe.count == 1)
    #expect(selected.step == 9)
  }

  @Test("Store.select(dependingOn:) ignores mutations outside the dependency slice")
  func selectedStoreDependingOnIgnoresMutationsOutsideDependency() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(dependingOn: \.child.title) { title in
      title.uppercased()
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.setUnrelated(1)).finish()
    await store.send(.child(.setStep(8))).finish()

    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "CHILD")
  }

  @Test("Store.select(dependingOn:) invalidates when the dependency slice changes")
  func selectedStoreDependingOnInvalidatesOnDependencyMutation() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let selected = store.select(dependingOn: \.child.title) { title in
      title.uppercased()
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setTitle("Updated"))).finish()

    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "UPDATED")
  }

  @Test("ScopedStore.select preserves SelectedStore identity across repeated calls")
  func scopedSelectedStoreCachingPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(\.title, fileID: #fileID, line: callsiteLine, column: 0)
    let second = scoped.select(\.title, fileID: #fileID, line: callsiteLine, column: 0)

    #expect(first === second)
    #expect(first.requireAlive() == "Child")
  }

  @Test("ScopedStore.select cache identity includes the selected key path")
  func scopedSelectedStoreCacheIdentityIncludesSelectedKeyPath() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(
      \.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    )
    let second = scoped.select(
      \.priority,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    )

    #expect(first.requireAlive() == 1)
    #expect(second.requireAlive() == 0)
  }

  @Test("ScopedStore.select(dependingOn:) preserves SelectedStore identity across repeated calls")
  func scopedSelectedStoreDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(
      dependingOn: \.title,
      id: "uppercase-title",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { title in
      title.uppercased()
    }
    let second = scoped.select(
      dependingOn: \.title,
      id: "uppercase-title",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { title in
      title.uppercased()
    }

    #expect(first === second)
    #expect(first.requireAlive() == "CHILD")
  }

  @Test("ScopedStore.select(dependingOn:) cache identity includes dependency key paths")
  func scopedSelectedStoreDependingOnCacheIdentityIncludesDependencies() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(
      dependingOn: \.step,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    ) { $0 }
    let second = scoped.select(
      dependingOn: \.priority,
      fileID: #fileID,
      line: callsiteLine,
      column: 1
    ) { $0 }

    #expect(first.requireAlive() == 1)
    #expect(second.requireAlive() == 0)
  }

  @Test(
    "ScopedStore.select(dependingOnAll: ..., ...) preserves SelectedStore identity across repeated calls"
  )
  func scopedSelectedStoreTwoFieldDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(
      dependingOnAll: \.step, \.title,
      id: "title-step",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title in
      "\(title)-\(step)"
    }
    let second = scoped.select(
      dependingOnAll: \.step, \.title,
      id: "title-step",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title in
      "\(title)-\(step)"
    }

    #expect(first === second)
    #expect(first.requireAlive() == "Child-1")
  }

  @Test("ScopedStore.select ignores child mutations when the derived value is unchanged")
  func scopedSelectedStoreIgnoresUnchangedDerivedValue() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(\.title)
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setStep(6))).finish()

    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "Child")
  }

  @Test("ScopedStore.select(dependingOn:) ignores mutations outside the dependency slice")
  func scopedSelectedStoreDependingOnIgnoresMutationsOutsideDependency() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(dependingOn: \.title) { title in
      title.uppercased()
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.setUnrelated(1)).finish()
    await store.send(.child(.setStep(6))).finish()

    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "CHILD")
  }

  @Test("ScopedStore.select(dependingOn:) invalidates when the dependency slice changes")
  func scopedSelectedStoreDependingOnInvalidatesOnDependencyMutation() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(dependingOn: \.title) { title in
      title.uppercased()
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.child(.setTitle("Ready"))).finish()

    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "READY")
  }

  @Test("ScopedStore.select(dependingOnAll: ..., ..., ...) tracks three explicit dependency slices")
  func scopedSelectedStoreThreeFieldDependingOnTracksExplicitSlices() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(dependingOnAll: \.step, \.title, \.note) { step, title, note in
      "\(title)-\(step)-\(note)"
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.setUnrelated(1)).finish()
    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "Child-1-Ready")

    await store.send(.child(.setNote("Updated"))).finish()
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "Child-1-Updated")
  }

  @Test(
    "ScopedStore.select(dependingOnAll: ..., ..., ..., ...) preserves SelectedStore identity across repeated calls"
  )
  func scopedSelectedStoreFourFieldDependingOnPreservesIdentity() {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let callsiteLine: UInt = #line
    let first = scoped.select(
      dependingOnAll: \.step, \.title, \.note, \.priority,
      id: "four-fields",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title, note, priority in
      "\(title)-\(step)-\(note)-\(priority)"
    }
    let second = scoped.select(
      dependingOnAll: \.step, \.title, \.note, \.priority,
      id: "four-fields",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { step, title, note, priority in
      "\(title)-\(step)-\(note)-\(priority)"
    }

    #expect(first === second)
    #expect(first.requireAlive() == "Child-1-Ready-0")
  }

  @Test(
    "ScopedStore.select(dependingOnAll: ..., ..., ..., ..., ...) ignores parent mutations outside tracked slices"
  )
  func scopedSelectedStoreFiveFieldDependingOnIgnoresNonDependencies() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(
      dependingOnAll: \.step, \.title, \.note, \.priority, \.isEnabled
    ) { step, title, note, priority, isEnabled in
      "\(title)-\(step)-\(note)-\(priority)-\(isEnabled)"
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    let initial = store.projectionObserverStats
    store.send(.setUnrelated(1))
    await waitForProjectionRefreshPass(store, after: initial)
    #expect(probe.count == 0)
    #expect(selected.requireAlive() == "Child-1-Ready-0-true")

    store.send(.child(.setEnabled(false)))
    await waitUntil {
      probe.count == 1 && selected.requireAlive() == "Child-1-Ready-0-false"
    }
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "Child-1-Ready-0-false")
  }

  @Test(
    "ScopedStore.select(dependingOnAll: ..., ..., ..., ..., ..., ...) tracks six explicit slices"
  )
  func scopedSelectedStoreSixFieldDependingOnTracksExplicitSlices() async {
    let store = Store(reducer: ScopedBindableChildFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child, action: ScopedBindableChildFeature.Action.childCasePath)
    let selected = scoped.select(
      dependingOnAll: \.step, \.title, \.note, \.priority, \.isEnabled, \.version
    ) { step, title, note, priority, isEnabled, version in
      "\(title)-\(step)-\(note)-\(priority)-\(isEnabled)-\(version)"
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    store.send(.child(.setNote("Updated")))
    await waitUntil {
      probe.count == 1 && selected.requireAlive() == "Child-1-Updated-0-true-1"
    }
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == "Child-1-Updated-0-true-1")

    let afterTrackedMutation = store.projectionObserverStats
    store.send(.setUnrelated(9))
    await waitForProjectionRefreshPass(store, after: afterTrackedMutation)
    #expect(probe.count == 1)
  }

  @Test("ScopedStore.select(dependingOnAll:) tracks an arbitrary number of child slices")
  func scopedSelectedStoreDependingOnAllVariadic() async {
    struct VariadicParentFeature: Reducer {
      struct Child: Equatable, Sendable {
        var a = 1
        var b = 2
        var c = 3
        var d = 4
        var e = 5
        var f = 6
        var g = 7
        var h = 8
      }

      struct State: Equatable, Sendable, DefaultInitializable {
        var child = Child()
        var unrelated = 0
      }

      enum Action: Equatable, Sendable {
        case child(ChildAction)
        case bumpUnrelated

        static let childCasePath = CasePath<Self, ChildAction>(
          embed: { .child($0) },
          extract: {
            guard case .child(let action) = $0 else { return nil }
            return action
          }
        )
      }

      enum ChildAction: Equatable, Sendable {
        case bumpG
      }

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        switch action {
        case .child(.bumpG):
          state.child.g &+= 1
          return .none
        case .bumpUnrelated:
          state.unrelated &+= 1
          return .none
        }
      }
    }

    let store = Store(reducer: VariadicParentFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: VariadicParentFeature.Action.childCasePath
    )
    let selected = scoped.select(
      dependingOnAll:
        \VariadicParentFeature.Child.a,
      \VariadicParentFeature.Child.b,
      \VariadicParentFeature.Child.c,
      \VariadicParentFeature.Child.d,
      \VariadicParentFeature.Child.e,
      \VariadicParentFeature.Child.f,
      \VariadicParentFeature.Child.g,
      \VariadicParentFeature.Child.h
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int, h: Int) -> Int in
      a + b + c + d + e + f + g + h
    }
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = selected.requireAlive()
      },
      onChange: {
        probe.recordChange()
      })

    let baselineSum = 36
    #expect(selected.requireAlive() == baselineSum)

    let initialStats = store.projectionObserverStats
    store.send(.bumpUnrelated)
    await waitForProjectionRefreshPass(store, after: initialStats)
    #expect(probe.count == 0)
    #expect(selected.requireAlive() == baselineSum)

    scoped.send(.bumpG)
    await waitUntil {
      probe.count == 1 && selected.requireAlive() == baselineSum + 1
    }
    #expect(probe.count == 1)
    #expect(selected.requireAlive() == baselineSum + 1)
  }

  @Test("ScopedStore.select(dependingOnAll:) preserves cached identity without eager recomputation")
  func scopedSelectedStoreDependingOnAllPreservesIdentityWithoutEagerInitialValue() {
    struct VariadicParentFeature: Reducer {
      struct Child: Equatable, Sendable {
        var a = 1
        var b = 2
        var c = 3
        var d = 4
        var e = 5
        var f = 6
        var g = 7
      }

      struct State: Equatable, Sendable, DefaultInitializable {
        var child = Child()
      }

      enum Action: Equatable, Sendable {
        case child(ChildAction)

        static let childCasePath = CasePath<Self, ChildAction>(
          embed: { .child($0) },
          extract: {
            guard case .child(let action) = $0 else { return nil }
            return action
          }
        )
      }

      enum ChildAction: Equatable, Sendable {
        case noop
      }

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        .none
      }
    }

    let store = Store(reducer: VariadicParentFeature(), initialState: .init())
    let scoped = store.scope(
      state: \.child,
      action: VariadicParentFeature.Action.childCasePath
    )
    let probe = SelectionTransformProbe()
    let callsiteLine: UInt = #line
    let first = scoped.select(
      dependingOnAll:
        \VariadicParentFeature.Child.a,
      \VariadicParentFeature.Child.b,
      \VariadicParentFeature.Child.c,
      \VariadicParentFeature.Child.d,
      \VariadicParentFeature.Child.e,
      \VariadicParentFeature.Child.f,
      \VariadicParentFeature.Child.g,
      id: "sum",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) -> Int in
      probe.record()
      return a + b + c + d + e + f + g
    }
    let second = scoped.select(
      dependingOnAll:
        \VariadicParentFeature.Child.a,
      \VariadicParentFeature.Child.b,
      \VariadicParentFeature.Child.c,
      \VariadicParentFeature.Child.d,
      \VariadicParentFeature.Child.e,
      \VariadicParentFeature.Child.f,
      \VariadicParentFeature.Child.g,
      id: "sum",
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    ) { (a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) -> Int in
      probe.record()
      return a + b + c + d + e + f + g
    }

    #expect(first === second)
    #expect(first.requireAlive() == 28)
    #expect(probe.count == 1)
  }

  @Test("Collection-scoped stores preserve identity across repeated calls")
  func collectionScopeCachingPreservesIdentity() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let first = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )
    let second = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )

    #expect(first.count == second.count)
    for index in first.indices {
      #expect(first[index] === second[index])
    }
  }

  @Test("Collection-scoped stores do not retain their parent Store")
  func collectionScopeCachingDoesNotRetainParentStore() async {
    typealias RowStore =
      ScopedStore<
        ScopedCollectionFeature,
        ScopedCollectionFeature.Todo,
        ScopedCollectionFeature.TodoAction
      >

    var row: RowStore?
    weak var weakRow: RowStore?
    weak var weakStore: Store<ScopedCollectionFeature>?

    do {
      var store: Store<ScopedCollectionFeature>? = Store(
        reducer: ScopedCollectionFeature(),
        initialState: .init()
      )
      weakStore = store
      row =
        store?.scope(
          collection: \.todos,
          action: ScopedCollectionFeature.Action.todoActionPath
        )[0]
      weakRow = row
      store = nil
    }

    await waitUntil {
      weakStore == nil
    }

    #expect(weakStore == nil)
    #expect(row?.optionalState == nil)

    row = nil
    await waitUntil {
      weakRow == nil
    }

    #expect(weakRow == nil)
  }

  @Test("Collection-scoped stores preserve identity across reorder and prune removed ids")
  func collectionScopeCachingTracksElementsByID() throws {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let initial = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )
    let initialByID = Dictionary(uniqueKeysWithValues: initial.map { ($0.id, $0) })

    store.send(.moveLastToFront)
    let reordered = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )

    #expect(reordered.map(\.id) == store.state.todos.map(\.id))
    for scoped in reordered {
      #expect(scoped === initialByID[scoped.id])
    }

    let newID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    store.send(.appendTodo(.init(id: newID, title: "Four")))
    let appended = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )
    let appendedNewStore = try #require(appended.first(where: { $0.id == newID }))
    for scoped in appended where scoped.id != newID {
      #expect(scoped === initialByID[scoped.id])
    }
    #expect(!initial.contains(where: { $0 === appendedNewStore }))

    let removedID = reordered[0].id
    store.send(.removeTodo(removedID))
    let removed = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine,
      column: 0
    )

    #expect(removed.contains(where: { $0.id == removedID }) == false)
    for scoped in removed where scoped.id != newID {
      #expect(scoped === initialByID[scoped.id])
    }
    #expect(removed.first(where: { $0.id == newID }) === appendedNewStore)
  }

  @Test("Store scope(collection:action:) accepts CollectionActionPath overload")
  func scopeCollectionActionPathOverload() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )

    scopedTodos[1].send(.setDone(true))

    #expect(store.state.todos[0].isDone == false)
    #expect(store.state.todos[1].isDone == true)
    #expect(store.state.todos[2].isDone == false)
  }

  @Test("ForEachReducer ignores unknown collection ids")
  func forEachReducerIgnoresUnknownIDs() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let missingID = UUID(uuidString: "00000000-0000-0000-0000-000000000099")!

    store.send(.todo(id: missingID, action: .setDone(true)))

    #expect(store.state.todos.map(\.isDone) == [false, false, false])
  }

  @Test("IfLet lifts child actions and effects while optional state is present")
  func ifLetScopesOptionalChildState() {
    let store = Store(reducer: IfLetFeature(), initialState: .init())

    store.send(.child(.increment))

    #expect(store.state.child?.count == 1)
    #expect(store.state.log == ["optional-finished"])

    store.send(.dismiss)
    #expect(store.state.child == nil)

    store.send(.present)
    #expect(store.state.child == .init())
  }

  @Test("IfCaseLet lifts child actions and effects while the parent enum case matches")
  func ifCaseLetScopesEnumChildState() {
    let store = Store(reducer: IfCaseLetFeature(), initialState: .init())

    store.send(.activate)
    store.send(.child(.increment))

    #expect(store.state == .child(.init(count: 1, completions: 1)))

    store.send(.deactivate)
    #expect(store.state == .idle)
  }

  @Test("IfLet with onMissing: .ignore drops child actions silently without firing assertion")
  func ifLetIgnorePolicyDropsActionWithoutAssertion() {
    let store = Store(reducer: IfLetIgnoreFeature(), initialState: .init(child: nil))

    store.send(.child(.increment))

    #expect(store.state.child == nil)
    #expect(store.state.untouched == 7)
  }

  @Test("IfCaseLet with onMissing: .ignore drops child actions silently without firing assertion")
  func ifCaseLetIgnorePolicyDropsActionWithoutAssertion() {
    let store = Store(reducer: IfCaseLetIgnoreFeature(), initialState: .idle)

    store.send(.child(.increment))

    #expect(store.state == .idle)
  }

  @Test("Collection-scoped stores ignore sibling element mutations when observing a row")
  func collectionScopedStoreIgnoresSiblingMutation() async {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine
    )
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = scopedTodos[0].isDone
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.todo(id: scopedTodos[1].id, action: .setDone(true))).finish()

    #expect(probe.count == 0)
    #expect(scopedTodos[0].isDone == false)
    #expect(scopedTodos[1].isDone == true)
  }

  @Test("Collection-scoped stores invalidate when their own element changes")
  func collectionScopedStoreInvalidatesOnOwnMutation() async {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let callsiteLine: UInt = #line
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath,
      fileID: #fileID,
      line: callsiteLine
    )
    let probe = ObservationProbe()

    withObservationTracking(
      {
        _ = scopedTodos[0].isDone
      },
      onChange: {
        probe.recordChange()
      })

    await store.send(.todo(id: scopedTodos[0].id, action: .setDone(true))).finish()

    #expect(probe.count == 1)
    #expect(scopedTodos[0].isDone == true)
  }

  @Test("Collection-scoped liveness notifies when its source element is removed")
  func collectionScopedLivenessInvalidatesOnRemoval() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )
    let removedRow = scopedTodos[0]
    let selectedTitle = removedRow.select(\.title)
    let rowLivenessProbe = ObservationProbe()
    let rowOptionalStateProbe = ObservationProbe()
    let selectionLivenessProbe = ObservationProbe()
    let selectionOptionalValueProbe = ObservationProbe()

    withObservationTracking(
      { _ = removedRow.isAlive },
      onChange: { rowLivenessProbe.recordChange() }
    )
    withObservationTracking(
      { _ = removedRow.optionalState },
      onChange: { rowOptionalStateProbe.recordChange() }
    )
    withObservationTracking(
      { _ = selectedTitle.isAlive },
      onChange: { selectionLivenessProbe.recordChange() }
    )
    withObservationTracking(
      { _ = selectedTitle.optionalValue },
      onChange: { selectionOptionalValueProbe.recordChange() }
    )

    store.send(.removeTodo(removedRow.id))

    #expect(rowLivenessProbe.count == 1)
    #expect(rowOptionalStateProbe.count == 1)
    #expect(selectionLivenessProbe.count == 1)
    #expect(selectionOptionalValueProbe.count == 1)
    #expect(removedRow.isAlive == false)
    #expect(removedRow.optionalState == nil)
    #expect(selectedTitle.isAlive == false)
    #expect(selectedTitle.optionalValue == nil)

    let repeatedRemovalProbe = ObservationProbe()
    withObservationTracking(
      { _ = removedRow.isAlive },
      onChange: { repeatedRemovalProbe.recordChange() }
    )
    store.send(.removeTodo(removedRow.id))
    #expect(repeatedRemovalProbe.count == 0)
  }

  @Test("Removing a sibling does not invalidate collection-scoped liveness")
  func collectionScopedLivenessIgnoresSiblingRemoval() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )
    let survivingRow = scopedTodos[0]
    let removedSibling = scopedTodos[1]
    let selectedTitle = survivingRow.select(\.title)
    let rowProbe = ObservationProbe()
    let selectionProbe = ObservationProbe()

    withObservationTracking(
      { _ = survivingRow.isAlive },
      onChange: { rowProbe.recordChange() }
    )
    withObservationTracking(
      { _ = selectedTitle.optionalValue },
      onChange: { selectionProbe.recordChange() }
    )

    store.send(.removeTodo(removedSibling.id))

    #expect(rowProbe.count == 0)
    #expect(selectionProbe.count == 0)
    #expect(survivingRow.isAlive)
    #expect(selectedTitle.optionalValue == "One")
  }

  @Test("ScopedStore stale message formatter includes types, ids, and remediation")
  func scopedStoreFailureMessageFormatter() {
    let elementID = AnyHashable(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)

    let parentReleased = scopedStoreFailureMessage(
      parentType: ScopedBindableChildFeature.self,
      childType: ScopedBindableChildFeature.Child.self,
      stableID: nil,
      kind: .parentReleased
    )
    #expect(parentReleased.contains("ScopedStore<"))
    #expect(parentReleased.contains("ScopedBindableChildFeature"))
    #expect(parentReleased.contains("Child"))
    #expect(parentReleased.contains("regenerate the scoped store from parent state") == true)

    let collectionRemoved = scopedStoreFailureMessage(
      parentType: ScopedCollectionFeature.self,
      childType: ScopedCollectionFeature.Todo.self,
      stableID: elementID,
      kind: .collectionEntryRemoved
    )
    #expect(collectionRemoved.contains("ScopedCollectionFeature"))
    #expect(collectionRemoved.contains("Todo"))
    #expect(collectionRemoved.contains(String(describing: elementID)) == true)
    #expect(collectionRemoved.contains("source collection entry") == true)

    let identityRequired = scopedStoreFailureMessage(
      parentType: ScopedCollectionFeature.self,
      childType: ScopedCollectionFeature.Todo.self,
      stableID: nil,
      kind: .collectionIdentityRequired
    )
    #expect(identityRequired.contains("Identifiable.ID") == true)
    #expect(identityRequired.contains("scope the collection by the element's own id") == true)
  }

  @Test("A single scope of an Identifiable child reports the child's current id")
  func singleScopeReportsChildID() {
    struct Detail: Equatable, Identifiable, Sendable {
      var id: Int
      var title = ""
    }
    struct DetailFeature: Reducer {
      struct State: Equatable, Sendable {
        var detail = Detail(id: 1)
      }
      enum DetailAction: Equatable, Sendable {
        case retitle(String)
      }
      enum Action: Equatable, Sendable {
        case detail(DetailAction)
        case replace(Int)

        static var detailCasePath: CasePath<Self, DetailAction> {
          CasePath(
            embed: Self.detail,
            extract: { action in
              guard case .detail(let detailAction) = action else { return nil }
              return detailAction
            }
          )
        }
      }

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        switch action {
        case .detail(.retitle(let title)):
          state.detail.title = title
        case .replace(let id):
          state.detail = Detail(id: id)
        }
        return .none
      }
    }

    let store = Store(reducer: DetailFeature(), initialState: .init())
    let detail = store.scope(state: \.detail, action: DetailFeature.Action.detailCasePath)
    // Reading the id of a single scope trapped: only collection rows store one.
    #expect(detail.id == 1)
    detail.send(.retitle("renamed"))
    #expect(detail.id == 1)
    store.send(.replace(2))
    #expect(detail.id == 2)
  }

  @Test("ScopedTestStore collection failure helpers include stable ids")
  func scopedTestStoreFailureHelpers() {
    let stableID = AnyHashable(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
    #expect(scopedTestStoreFailureContext(stableID: nil) == nil)
    #expect(scopedTestStoreStateMismatchLabel(stableID: nil) == "Scoped state")

    let failureContext = scopedTestStoreFailureContext(stableID: stableID)
    #expect(failureContext?.contains(String(describing: stableID)) == true)
    #expect(
      scopedTestStoreStateMismatchLabel(stableID: stableID).contains("state mismatch") != true)
    #expect(
      scopedTestStoreStateMismatchLabel(stableID: stableID).contains(String(describing: stableID))
        == true)
  }

  @Test("ScopedStore debugDescription reports actor-independent identity context")
  func scopedStoreDebugDescription() {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )
    let description = scopedTodos[0].debugDescription

    #expect(description.contains("ScopedStore(") == true)
    #expect(description.contains(String(reflecting: ScopedCollectionFeature.self)) == true)
    #expect(description.contains(String(reflecting: ScopedCollectionFeature.Todo.self)) == true)
    #expect(description.contains(String(describing: scopedTodos[0].id)) == true)
    #expect(description.contains("lifecycle: inspect isAlive on MainActor") == true)
  }

  @Test("ScopedStore debugDescription is safe outside the main actor")
  func scopedStoreDebugDescriptionOutsideMainActor() async {
    let store = Store(reducer: ScopedCollectionFeature(), initialState: .init())
    let scopedTodos = store.scope(
      collection: \.todos,
      action: ScopedCollectionFeature.Action.todoActionPath
    )
    let scopedTodo = scopedTodos[0]

    let description = await Task.detached {
      scopedTodo.debugDescription
    }.value

    #expect(description.contains("ScopedStore(") == true)
    #expect(description.contains(String(reflecting: ScopedCollectionFeature.self)) == true)
    #expect(description.contains(String(reflecting: ScopedCollectionFeature.Todo.self)) == true)
    #expect(description.contains(String(describing: scopedTodo.id)) == true)
  }
}
