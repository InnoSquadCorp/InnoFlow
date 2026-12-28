# Getting Started

Create a feature with `@InnoFlow`, expose reducer composition from `body`, hold it in a
``/InnoFlowCore/Store``, and send actions from SwiftUI.

```swift
import InnoFlow
import InnoFlowSwiftUI
import SwiftUI

@InnoFlow
struct CounterFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    var count = 0
    @BindableField var step = 1
  }

  enum Action: Equatable, Sendable {
    case increment
    case decrement
    case setStep(Int)
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .increment:
        state.count += state.step
        return .none
      case .decrement:
        state.count -= state.step
        return .none
      case .setStep(let step):
        state.step = max(1, step)
        return .none
      }
    }
  }
}

struct CounterView: View {
  @State private var store = Store(reducer: CounterFeature())

  var body: some View {
    VStack {
      Text("Count: \(store.count)")
      Button("+") { store.send(.increment) }
      Button("−") { store.send(.decrement) }
      Stepper(
        "Step: \(store.step)",
        value: store.binding(\.$step, to: CounterFeature.Action.setStep)
      )
    }
  }
}
```

`send(_:)` returns a dispatch-scoped task. A view can ignore it, while a
coordinator or `.task` closure can wait for the complete descendant tree:

```swift
await store.send(.increment).finish()
```

For one-shot app-boundary intent, add a nested `Output`, return
`Self.output(...)` from the reducer, and subscribe before sending because the
output stream is live and non-replaying. Keep values needed for rendering or
restoration in `State`. Such a feature declares
`var body: some Reducer<State, Action, Output>`; a feature without output uses
`Never` as the third generic argument. The default stream buffer is unbounded
to preserve one-shot commands; choose a bounded policy only when dropping is
intentional.

SwiftUI app targets that use the `@InnoFlow` macro should depend on both
`InnoFlow` and `InnoFlowSwiftUI`. Runtime-only domain targets can depend on
`InnoFlowCore` alone. `InnoFlowSwiftUI` contains the SwiftUI-only helpers:
`Store.binding`, `ScopedStore.binding`, `Store.preview`, and
`EffectTask.animation(Animation?)`. Optional-state presentation adapters cover
sheet, full-screen cover, navigation destination, popover where SwiftUI supports it, alert, and
confirmation dialog; it reexports `InnoFlowCore` but not the
macro declarations, so macro users must import `InnoFlow` directly.

For labeled or multi-payload action cases outside the standard synthesis
patterns, declare a canonical static `<caseName>CasePath` inside `Action` when
routing is needed. Add `@InnoFlowCasePathIgnored` when no path is needed, or
when the manual path must live in an extension that the attached macro cannot
inspect. Typealiased and factory-built manual paths are recognized by their
canonical static variable name.

`binding(_:to:)` is an alias for `binding(_:send:)`. Prefer explicit labels in new code; existing trailing-closure calls such as `store.binding(\.$step) { .setStep($0) }` continue to resolve to `send:` for source compatibility.

For multi-part features, compose reducers with ``/InnoFlowCore/Reduce``,
``/InnoFlowCore/CombineReducers``, ``/InnoFlowCore/Scope``, ``/InnoFlowCore/IfLet``,
``/InnoFlowCore/IfCaseLet``, and ``/InnoFlowCore/ForEachReducer`` instead of adding more authoring modes.
Use `@BindableField` for reducer-facing value fields, and pass the projected key path (`\.$field`) into `Store.binding(_:to:)` or `Store.binding(_:send:)`.

- Use ``/InnoFlowCore/Scope`` when child state is always present.
- Use ``/InnoFlowCore/IfLet`` when child state is optional.
- Use ``/InnoFlowCore/IfCaseLet`` when child state lives behind an enum case.
- Use ``/InnoFlowCore/ForEachReducer`` when child state is a collection of `Identifiable` rows.
- Use ``/InnoFlowCore/SelectedStore`` when a view needs a read-only derived value that should refresh when the selected `Equatable` output changes rather than on every state change. While a key-path selection's value stays unchanged, its owner still notifies the selection's readers now and then, at growing intervals and without a value change, so it can release the selection once no reader reads it (*After 6.1.0*; 6.1.0 keeps a selection that was read and whose value never changes until its owner is released or deactivated). Use `select(dependingOn:)` when that value comes from a single explicit state slice and the variadic `select(dependingOnAll:)` for two or more slices. Keep plain `select { ... }` for always-refresh fallback cases where the dependency cannot be expressed as key paths. A view body that creates a closure-based selection reads the parent's state and is invalidated by any state change; create it once and read the handle you hold.

If a feature needs constructor-time services, define an explicit nested `Dependencies` bundle and
pass it from the app/coordinator layer instead of relying on reducer-side global lookup. That keeps
dependency ownership outside `InnoFlow` while making reducer dependencies explicit and testable.

For domain phases, prefer `PhaseMap` as the canonical phase-transition layer and keep graph
validation explicit through `phaseMap.derivedGraph`; see <doc:PhaseDrivenModeling>. Prefer
`CasePath`-based `On(...)` rules first, `Equatable` actions second, and reserve `On(where:)` for
escape-hatch cases where the trigger cannot be expressed more directly.
Use `requireComplete(...)` only for features that opt into explicit trigger
coverage, and use `mermaidDiagram()` / `dotGraph(name:)` when the declared
topology should also drive documentation.
When every declared case of the map's phase enum (*After 6.1.0*; in 6.1.0 the nested `Phase`)
must appear directly in the static map, use
`@InnoFlow(phaseManaged: true, strictPhaseTotality: true)`. Within 6.x it
checks an enum other than the nested `Phase` only when the nested `Phase` has a
case no rule references or the feature declares no `Phase`. This is a
compile-time declaration-coverage gate, not a replacement for trigger samples:
predicate evaluation, helper-built DSL fragments, dynamic target resolution,
and graph reachability remain test responsibilities.
When you want a full end-to-end sample that covers `Store`, row projections, and `TestStore`, continue with <doc:PhaseDrivenWalkthrough>.

For store-level debounce or throttle tests, inject `StoreClock.manual(...)` instead of relying on wall-clock delays. `StoreClock.manual(...)` lives in the `InnoFlowTesting` module, so test targets should `import InnoFlowTesting` before using it. New `.run` effects should prefer `EffectContext.sleep(for:)` and `EffectContext.checkCancellation()` over `Task.sleep(...)` plus ad-hoc cancellation checks so the same store clock controls both scheduling operators and effect delays. Cancellation remains cooperative: InnoFlow drops late emissions for cancelled or released stores immediately and delivers task cancellation synchronously; only the cooperative end of the operation itself remains. Long-running work should still probe `checkCancellation()` if it needs prompt shutdown.

For SwiftUI previews, use `Store.preview(...)` from `InnoFlowSwiftUI` so preview-only setup stays
explicit without changing production store semantics.

For accessibility, keep stable `accessibilityIdentifier(...)` values on tested controls, add
explicit VoiceOver labels or hints when dense layouts are not self-explanatory, and prefer system
controls with Dynamic Type-friendly sizing over fixed custom chrome.

visionOS follows the same state-ownership rules as the rest of InnoFlow: reducers own business
transitions, while scene, window, and immersive-space orchestration stays in the app layer. See
<doc:VisionOSIntegration>.
