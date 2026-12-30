# InnoFlow contributor recipes

Use the [repository contract](../CLAUDE.md) for release and verification boundaries.
The examples below are part of the checked Swift documentation inventory.

## Official authoring style

```swift
import InnoFlow

@InnoFlow
struct Feature {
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
```

## Composition primitives

### `Reduce`

Closure-backed reducer primitive.

### `CombineReducers`

Runs reducers in declaration order and merges returned effects.

### `Scope`

Lifts child state, child actions, and child effects into a parent reducer space.

### `IfLet`

Runs child reducer while optional state is `Some`. Used for `.sheet(item:)` and `.navigationDestination` patterns.

### `IfCaseLet`

Runs child reducer while enum case matches. Used for tab-based or enum-state driven composition.

### `EffectTask.map`

Used to lift child effect actions while preserving cancellation, debounce, throttle, and animation semantics.

### Dispatch lifetime and output

`Store.send(_:)` and `ScopedStore.send(_:)` return `FlowTask`. Its `finish()`
waits for descendant effects and emitted actions; `cancel()` affects only that
dispatch tree. Reducers declare one-shot coordinator events as nested `Output`,
emit them with `Self.output(_:)`, and lift child values with `mapOutput(_:)`.
Never use output as a replacement for restorable state.

Use `send(_:capturingOutputs:)` when a coordinator needs output correlated to
one dispatch. The resulting `OutputFlowTask` installs its stream before the
action is enqueued, so it buffers the synchronous output of the reduction
(before `send` returns, unless `send` was made during a drain; see contract
8), follows descendant effects, and finishes its single-consumer stream with
the dispatch tree.
Task cancellation while awaiting the capture cancels its dispatch. A plain
`break` while retaining the stream requires explicit `cancel()` to abandon work.
TestStore receives outputs by exact value, predicate, or case path. Each form
honors exhaustivity and one total deadline; cancellation is not a test timeout.

### CasePath auto-synthesis

Macro identifier comparison uses logical names, independent of optional backticks: type, case and member names, argument labels such as `` `phaseManaged`: ``, payload labels, availability domains and kinds such as `` `unavailable` ``, and compilation-condition identifiers. Generated members preserve raw identifier spelling (with source escaping), strip exactly one leading underscore, and never replace spaces or punctuation; `` `_` `` is a label, not the wildcard. Phase totality and collision/manual-path checks use the same logical identity. The `@BindableField` setter warning, the direct `BindableProperty` warning and the optional-payload warning keep matching the spellings 6.0.x matched, because another spelling would add a warning. Actual compiler consumers and negative diagnostics enforce this contract.

`@InnoFlow` auto-generates CasePath for standard patterns:
- `case child(ChildAction)` → `Action.childCasePath`
- `case todo(id: ID, action: ChildAction)` → `Action.todoActionPath`
- `case _loaded(Output)` → `Action.loadedCasePath`
- nested `Output` enum cases → `Output.<caseName>CasePath`

`Action` and `Output` helper declarations share one traversal: both copy the
case's availability attributes (on one line, without comments or `renamed:`,
with every string literal kept exactly), skip a case that is unavailable everywhere, and are emitted inside the same
recursively mirrored `#if` / `#elseif` / `#else` structure. Every condition the
macro generates, a mirrored directive or an exclusion, is built from the
condition's syntax on one line without comments; comments, whitespace and
optional backticks never change a condition. A canonical static path declared in the enum body, whatever pattern binds
its name, takes precedence over synthesis for every shape of both enums; in
a narrower condition than its case it leaves the helper synthesized under
the complement. Generated code names the runtime types it uses through the
module selector `InnoFlowCore::` (`InnoFlowCore::CasePath`,
`InnoFlowCore::CollectionActionPath`, `InnoFlowCore::EffectTask`,
`InnoFlowCore::ReducerEffect`), so no declaration visible from the feature
captures it: neither a type of the same name nor a declaration named
`InnoFlowCore`. The package's minimum compiler, Swift 6.2, cannot parse the
selector, so there `runtimeTypeSource(_:)` emits `InnoFlowCore.CasePath`, which
a visible declaration named `InnoFlowCore` captures; macro test expectations
are written with the selector and pass through `generatedSource(_:)`. The
conformance the macro adds keeps the compiler's spelling
`Reducer`: a feature whose module sees another top-level `Reducer` states
`: InnoFlow.Reducer` itself, because Swift 6.3 accepts a generated
`InnoFlowCore::Reducer` as the macro's conformance without making the
feature conform to the runtime protocol. Helpers with one name diagnose when
their cases can be active together, and a helper diagnoses a case, static
member, nested type or type alias of the enum that takes its name (an
instance member neither collides nor replaces it), with two exceptions that
keep 6.0.x behavior: the helper of an `Action` shape 6.0.x synthesized counts only
members declared directly in the enum body (a member inside `#if` that really
conflicts is reported by the compiler in that configuration), and a helper
6.0.x did not synthesize, an `Action` case inside `#if` or written
`(_ name: Payload)`, is left out where its name is taken by such a member, by
a helper of a shape 6.0.x synthesized, or by a helper emitted before it. Cases
that redeclare each other (same name and argument labels, or a payload-free
case of that name) never can, so each keeps its helper inside its own clause.
A payload written `_ name: Payload` has no argument label and synthesizes like
an unlabeled payload in both enums. A helper 6.0.x did not synthesize (the two
`Action` shapes above, an `Output` case with a `_ name:` payload) is also
skipped when its case carries language-mode availability (`swift`,
`_PackageDescription` with `introduced:`, a version or `unavailable`) or
`obsoleted:`, or an `@autoclosure` payload. For the shapes 6.0.x synthesized,
a case such availability makes unavailable needs `@InnoFlowCasePathIgnored`.
The condition model treats `os(xrOS)`/`os(visionOS)`,
`targetEnvironment(macabi)`/`targetEnvironment(macCatalyst)`, and spellings
that differ only in backticks or comments as one value each. Within 6.x the
macro emits no warning for a declaration that 6.0.x accepted without one, and
adds no error to a declaration 6.0.x compiled in every configuration: an
unsupported `Action` shape inside `#if` is skipped silently, a `_ name: T?`
payload is synthesized without the optional-payload warning, and the rules
above keep helpers where 6.0.x had them and leave out those it did not have.
Two exceptions: a static property, a static function without parameters, a
nested type or a type alias with a generated path's name declared in an
extension, which the attached macro cannot see (a static function with
parameters or an instance member there keeps compiling); and a backticked
`phaseManaged:`/`strictPhaseTotality:` label, which the compiler already
warned about and which now takes effect.

`@InnoFlow` adds `Reducer` conformance only when the feature does not state
it; `struct Feature: Reducer` is accepted. Under `phaseManaged: true`, a
`.phaseMap(...)` in the child part of a composing call belongs to that child:
every argument of `Scope`, `IfLet`, `IfCaseLet`, `ForEachReducer`,
`ForEachIdentifiedReducer` and `optionalChild`, and the arguments of
`OptionalChildLifetime(parent:…reducer:)` other than `parent:`, in the
`Name(...)`, `Name<...>(...)` and `Name.init(...)` spellings. The rule is
syntactic: a child hoisted into a local constant or a combinator behind a
typealias is still read as the feature's own phase map.

Collection `id/action` routing remains special-cased as `CollectionActionPath`, while single
unlabeled payload cases synthesize plain `CasePath`.

Labeled or multi-payload cases outside those standard patterns emit an unsupported-shape warning.
Declare the canonical `static let <caseName>CasePath` inside `Action` when a custom path is needed;
the macro recognizes that declaration and does not warn. Add `@InnoFlowCasePathIgnored` to the enum
case when no path is needed, or when the manual path lives in an extension that the attached macro
cannot inspect. The marker skips both synthesis and unsupported-payload diagnostics for that case.
The canonical static variable name is the syntactic manual-path signal, so typealiases and factories
are supported without requiring the macro to resolve their semantic result type. `Output` cases never
synthesize collection-action paths; labeled multi-payload output uses a labeled tuple payload.
For a shape the macro synthesizes, a manual path in an extension redeclares the generated member;
move it into the enum body, delete it, or mark the case.

## Phase-driven modeling

Use `PhaseMap` when a feature has meaningful domain phases and the phase transitions themselves
should be declared as part of the reducer contract.

```swift
@InnoFlow
struct LoadingFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
      case loaded
      case failed
    }

    var phase: Phase = .idle
    var output: String?
    var errorMessage: String?
  }

  enum Action: Equatable, Sendable {
    case load
    case _loaded(String)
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
  }

  static var phaseGraph: PhaseTransitionGraph<State.Phase> {
    phaseMap.derivedGraph
  }

  var body: some Reducer<State, Action, Never> {
    let phaseMap: PhaseMap<State, Action, State.Phase> = Self.phaseMap

    return Reduce { state, action in
      switch action {
      case .load:
        return .send(._loaded("fixture"))
      case ._loaded(let output):
        state.output = output
        return .none
      case ._failed(let message):
        state.errorMessage = message
        return .none
      }
    }
    .phaseMap(phaseMap)
  }
}
```

Rules:

- `PhaseMap` is post-reduce and owns the declared phase key path.
- Declare the map `static let`: a computed `static var phaseMap` is built again
  for every action that `phaseManaged: true` reduces (`PhaseMapConstructionTests`).
- Base reducers must not mutate that phase directly once `PhaseMap` is active.
  A base reducer that returns with another phase than it started with is
  reported as `directPhaseMutation`; a write that leaves the phase equal is
  not detected. In a debug build an assertion then stops the program, except
  while a `TestStore` reduces the action, which records a test failure
  instead. Wherever the reduction continues, the phase layer restores the
  pre-reduce state, drops what the base reducer returned (its effect and any
  output) and applies the declared transition. The restore copies the
  `State` value back: changes made inside objects it references remain.
- A resolution to the source phase follows the rule's `selfTransitionPolicy`
  (`.ignore`, the default, leaves the phase unchanged), whether or not the
  rule's targets list that phase; only a resolution to another phase outside
  the declared targets is an `undeclaredTarget`.
- Illegal transitions assert in debug builds, with the same `TestStore`
  exception.
- Store runtime remains phase-agnostic.
- `PhaseTransitionGraph` remains topology-only. Guard-bearing graph metadata is still out of scope.
- Use `requireComplete(...)` only when a feature opts into explicit trigger
  completeness. Runtime PhaseMap matching remains partial by default.
- Use `@InnoFlow(phaseManaged: true, strictPhaseTotality: true)` when every
  directly declared case of the phase enum the map is typed over must be
  referenced as a source or target at compile time. It does not prove
  predicate or payload-domain exhaustiveness.
- Mermaid and DOT exports must stay deterministic for documentation diffs:
  phases sort by `String(reflecting:)`, then `String(describing:)`, then the
  bytes of the two; phases that share both descriptions by the phases they
  come from and lead to; and phases that the transitions cannot tell apart
  either group by group (a group being the ones that transitions among them
  connect), each group by the numbering, of those tried for it, whose edges
  sort first. Numbering the phases that share both descriptions stops after
  a fixed amount of work (`DiagramNumbering.workLimit`), counted in those
  phases and the transitions among them, and at a fixed nesting depth
  (`DiagramNumbering.nestingLimit`). While no transition leads from one of
  those phases to another, the work grows only in proportion to them; where
  transitions connect them (a ring of a hundred, a chain of a thousand,
  twenty that all lead to one another) it can run out, and their order can
  then follow hash order.
- Generated action path members strip one leading underscore, so `_loadedCasePath` becomes `loadedCasePath`.

## Testing

Use `TestStore` for deterministic reducer tests.

```swift
import InnoFlowTesting
import Testing

@Test
@MainActor
func loadingFlow() async {
  let store = TestStore(reducer: LoadingFeature())
  let phaseMap: PhaseMap<LoadingFeature.State, LoadingFeature.Action, LoadingFeature.State.Phase> =
    LoadingFeature.phaseMap

  await store.send(.load, through: phaseMap) {
    $0.phase = .loading
  }

  await store.receive(._loaded("fixture"), through: phaseMap) {
    $0.phase = .loaded
    $0.output = "fixture"
  }

  await store.finish()
}
```

`TestStore.exhaustivity` defaults to `.on`. Every state mutation must be
described in the matching `send` or `receive` assertion closure, and every
effect action must be consumed with `receive`; omitting a closure asserts that
state does not change. Use `.off` only for intentionally partial tests. In that
mode, expected-state closures start from the actual post-reducer state,
unexpected actions are reduced, and `.off(showSkippedAssertions: true)` emits
non-failing warnings.

`TestStore` deadlines default to `TestStoreDefaults.effectTimeout` (one
second). They are failure backstops, never pacing: raise them for a saturated
or parallel run with `INNOFLOW_TESTSTORE_EFFECT_TIMEOUT=<seconds>` instead of
editing tests. An override that is not used as written (clamped above one
day, or not a positive number) is reported once on standard error. Repository
test helpers scale their own deadlines with `INNOFLOW_TEST_WAIT_SCALE`; every
other deadline a package test states goes through `scaledTestDeadline(_:)`,
except a value the test depends on, which the reviewed list in
`scripts/check-testing-contracts.py` names with its reason. Every suite in the
package's test targets declares a `.timeLimit`. The script checks both rules
in the source text: it rejects an `@Suite` attribute without a `.timeLimit`
trait, and a duration literal (`.seconds(1)`, `.milliseconds(50)` and the
like, or `.now() + 10`) in a `timeout:`, `effectTimeout:` or `waitTimeout:`
argument or parameter default, in a declaration whose name contains
`deadline` or `timeout`, or in an instant computed from `now`. It accepts
such a literal in an expression scaled through `scaledTestDeadline(_:)`,
`testWaitScale` or `consistencyWaitScale`, as the `timeout:` argument of a
repository wait helper that scales it (the script checks every definition of
those helpers), and at a site the reviewed list names; a deadline written in
another form is not checked.

Use `finish()` as the terminal assertion. Exhaustive stores fail on unreceived
actions; non-exhaustive stores drain them and their follow-up effects until
idle. Use `assertNoBufferedActions()` only for an intermediate queue
checkpoint. A failed checkpoint reports the first buffered action and reduces
it, as a mismatched `receive` does, so later assertions see the state a Store
reaches. `assertNoMoreActions()` was removed in 6.0.0.

State mismatches include a `Diff:` section before the full expected/actual dump. It shows only values that differ by `==`; `Data` reports its first differing byte, a class field its stored properties (a difference that several paths reach once; an object both states share is skipped), and a value whose own description is its readable form (`Duration`) that description. Like the full dumps, it prints state values, so keep secrets out of test state; `diffLineLimit: 0` drops the diff. The renderer defaults to 12 lines and ends a cut diff with a line that says so, can be overridden with `TestStore(..., diffLineLimit: 24)`, and also reads `INNOFLOW_TESTSTORE_DIFF_LINE_LIMIT`.

For child reducer assertions, project the parent harness instead of building a second store:

```swift
let store = TestStore(reducer: ParentFeature())
let child = store.scope(state: \.child, action: ParentFeature.Action.childCasePath)

await child.send(.start) {
  $0.phase = .loading
}

await child.receive(.finished) {
  $0.phase = .loaded
}

await child.finish()
```

Scoped child state must conform to `Equatable`. `ScopedStore` keeps a cached child snapshot, refreshes that projection during the parent store's action drain, and only invalidates observers when that snapshot actually changes.

When `ParentFeature.Action` declares `case child(ChildFeature.Action)`, `@InnoFlow` synthesizes
`ParentFeature.Action.childCasePath` automatically. Reuse that generated path across both
`Scope` and `TestStore.scope`:

```swift
@InnoFlow
struct ChildFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Equatable, Sendable { case idle, loading, loaded }
    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable { case start, finished }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .start:
        state.phase = .loading
        return .send(.finished)
      case .finished:
        state.phase = .loaded
        return .none
      }
    }
  }
}

@InnoFlow
struct ParentFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    var child = ChildFeature.State()
  }

  enum Action: Equatable, Sendable {
    case child(ChildFeature.Action)
  }

  var body: some Reducer<State, Action, Never> {
    Scope(state: \.child, action: Action.childCasePath, reducer: ChildFeature())
  }
}
```

Use `scope(collection:id:action:)` with a `CollectionActionPath` when you need to target a single identifiable child inside a collection. Public scoping stays on `CasePath` / `CollectionActionPath` so the authoring story matches `@InnoFlow` synthesis. Removal assertions stay on the parent `TestStore`.
Collection-scoped projections also preserve per-element `ScopedStore` identity by `id`, so sibling updates do not invalidate unrelated row observers.

Before its own action is reduced, a scoped `TestStore` call reads its scope's key path only when a `receive` begins and on the state right before that action is reduced, as 6.1.0 did; a `send` that finds its row missing there, where 6.1.0 trapped, also reads the state it began with, to tell a row a buffered action removed (reported, and the action is not sent) from a stale handle (trap). Never add a read on the states in between, such as after each buffered action a non-exhaustive `send` reduces or each action a `receive` skips: the key path is user code that may trap there (`\.child!`, `\.child!.rows`, a positional subscript, a computed property), and a row or child that those actions create, or remove and put back, is the value the call applies to (`TestStoreExhaustivityTests`).
