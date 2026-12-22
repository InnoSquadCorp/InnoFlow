# Phase-Driven Modeling

Use phase-driven modeling when a feature has a small set of meaningful domain phases and the allowed transitions must stay documented.

InnoFlow keeps this opt-in. It does **not** turn the framework into a generic state-machine runtime.

For a full sample-backed implementation, see <doc:PhaseDrivenWalkthrough>.

## Declare the phase map

```swift
import InnoFlow
```

## Model the phase in state

```swift
@InnoFlow(phaseManaged: true)
struct ItemsFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
      case loaded
      case failed
    }

    var phase: Phase = .idle
    var items: [Item] = []
    var errorMessage: String?
  }

  enum Action: Equatable, Sendable {
    case load
    case _loaded([Item])
    case _failed(String)
  }

  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase) {
    From(.idle) {
      On(.load, to: .loading)
    }
    From(.loading) {
      On(Action.loadedCasePath, to: .loaded)
      On(Action.failedCasePath, to: .failed)
    }
    From(.loaded) {
      On(.load, to: .loading)
    }
    From(.failed) {
      On(.load, to: .loading)
    }
  }

  static var phaseGraph: PhaseTransitionGraph<State.Phase> {
    phaseMap.derivedGraph
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .load:
        state.errorMessage = nil
        return .none
      case ._loaded(let items):
        state.items = items
        return .none
      case ._failed(let message):
        state.errorMessage = message
        return .none
      }
    }
  }
}
```

The map is a stored `static let` (*After 6.1.0*). 6.1.0's `PhaseMap` is not `Sendable`, so
with 6.1.0 declare it as a computed `static var phaseMap` in Swift 6 language mode.

## Validate transitions in tests

```swift
import InnoFlowTesting
import Testing

@Test @MainActor
func validatesItemsPhaseTransitions() async {
  let store = TestStore(reducer: ItemsFeature())
  let items = [Item()]
  let phaseMap: PhaseMap<ItemsFeature.State, ItemsFeature.Action, ItemsFeature.State.Phase> =
    ItemsFeature.phaseMap

  await store.send(.load, through: phaseMap) {
    $0.phase = .loading
  }

  // The reducer's `.load` branch returns `.none`; send the result explicitly.
  await store.send(._loaded(items), through: phaseMap) {
    $0.phase = .loaded
    $0.items = items
  }

  await store.finish()
}
```

Rules:

- `PhaseMap` runs after the base reducer and owns the declared phase key path.
- Base reducers should not mutate that phase directly once `PhaseMap` is active. A base reducer
  that returns with another phase than it started with is reported as `directPhaseMutation`; a
  write that leaves the phase equal is not detected. In a debug build an assertion then stops
  the program, except while a `TestStore` reduces the action, which records a test failure
  instead. Wherever the reduction continues, the phase layer restores the pre-reduce state,
  drops what the base reducer returned (its effect and any output) and applies the declared
  transition. The restore copies the `State` value back: changes made inside objects it
  references remain.
- A resolution to the source phase follows the rule's `selfTransitionPolicy`, whether or not the
  rule's targets list that phase: `.ignore` (the default) leaves the phase unchanged, `.forbid`
  reports `illegalSelfTransition`, and `.allow` rewrites the phase.
- `PhaseMap` remains partial by default. Unmatched phase/action pairs are legal no-ops unless tests opt into stricter validation.
- A forbidden self-transition and a dynamic target outside the declared targets are reported
  like a direct phase mutation: an assertion in a debug build, a test failure while a `TestStore`
  reduces the action. A resolution to the source phase is never an undeclared target.
- `@InnoFlow(phaseManaged: true)` applies `Self.phaseMap` automatically and warns for cases of the map's phase enum, the enum the static phase map is typed over, never referenced by name from it (*After 6.1.0*; 6.1.0 checks the feature's nested `Phase`). Within 6.x it warns for an enum other than the nested `Phase` only when the nested `Phase` has a case never referenced.
- `@InnoFlow(phaseManaged: true, strictPhaseTotality: true)` promotes that direct declaration-coverage diagnostic to an error. It does not evaluate predicates, helper-built DSL fragments, dynamic targets, or graph reachability.
- `PhaseTransitionGraph` is a topology validation tool, not a general state-machine runtime.
- Prefer `On(CasePath, ...)` when payload drives the phase decision, `On(.equatableAction, ...)`
  for simple phase events, and keep `On(where:)` as an escape hatch.
- Guard-bearing graph metadata remains intentionally out of scope; see `docs/adr/ADR-phase-transition-guards.md`.
- Conditional phase resolution lives in `PhaseMap`; see `docs/adr/ADR-declarative-phase-map.md`.
- Stronger trigger coverage is opt-in; see `docs/adr/ADR-phase-map-totality-validation.md`.
- Tests should prefer `through: phaseMap` when a feature adopts `PhaseMap`.
- Adopt `PhaseMap` once a feature already has a phase enum, legal transitions matter to the business
  contract, and imperative `state.phase = ...` updates are spreading across reducer branches.

If the graph itself is part of the contract, validate it statically as well:

```swift
let report = ItemsFeature.phaseGraph.validationReport(
  allPhases: [.idle, .loading, .loaded, .failed],
  root: .idle,
  terminalPhases: []
)

precondition(report.issues.isEmpty)

assertValidGraph(
  ItemsFeature.phaseGraph,
  allPhases: [.idle, .loading, .loaded, .failed],
  root: .idle,
  terminalPhases: []
)
```

Use `PhaseMap` for runtime phase ownership, `assertValidGraph(...)` for static graph topology
checks, and `assertPhaseMapCovers(...)` for explicit trigger coverage. Use
`try phaseMap.requireComplete(...)` when missing coverage should fail a release
gate, and `phaseMap.derivedGraph.mermaidDiagram()` or `.dotGraph()` when the
declared topology should feed documentation. `validatePhaseTransitions(...)`
remains available for backwards compatibility.

`loaded` is not terminal in this example: a new `load` returns it to `loading`.
Declare terminal phases only when they have no outgoing transitions.

If you want stronger trigger coverage without changing runtime behavior, validate explicit expected
triggers in tests:

```swift
let totalityReport = assertPhaseMapCovers(
  ItemsFeature.phaseMap,
  expectedTriggersByPhase: [
    .idle: [.action(.load)],
    .loading: [
      .casePath(ItemsFeature.Action.loadedCasePath, label: "loaded", sample: items),
      .casePath(ItemsFeature.Action.failedCasePath, label: "failed", sample: "boom")
    ]
  ]
)

precondition(totalityReport.isEmpty)
```

The default phase-managed compile-time warning is intentionally name-based.
Add `strictPhaseTotality: true` to promote missing direct source/target
coverage of the map's phase enum (*After 6.1.0*; 6.1.0 checks the nested `Phase`) to an error.
Within 6.x an enum other than the nested `Phase` is checked only when the nested `Phase` has a
case no rule references or the feature declares no `Phase`.
Both modes are syntax-level only: graph reachability,
arbitrary predicate exhaustiveness, payload domains, and helper-built DSL
remain runtime/test responsibilities.

## When to use it

- `idle -> loading -> loaded`
- `draft -> validating -> submitting -> submitted`
- `signedOut -> authenticating -> signedIn`

Do not use it to duplicate route stacks, transport retries, reconnect windows, or session lifecycle.
Do not use it to model collection row ownership, effect bookkeeping, or dependency/container wiring either.
