# Architecture Contract

This document captures the stable framework guarantees that should not drift with scorecards or release notes.
It describes the 6.2.0 release candidate: 6.1.0 remains the published stable
release, and the guarantees that differ from it are marked *Since 6.2.0* with
what 6.1.0 does instead. The [changelog](CHANGELOG.md) lists those changes
under 6.2.0.

## Core ownership

- InnoFlow owns business and domain transitions only.
- The app layer owns window, scene, route, and spatial runtime concerns. On `visionOS`, immersive-space orchestration stays in the app layer.
- Transport, reconnect, and session lifecycle stay outside InnoFlow.
- Construction-time `Dependencies` bundles enter reducers explicitly. InnoFlow does not own the dependency graph. See [`docs/DEPENDENCY_PATTERNS.md`](docs/DEPENDENCY_PATTERNS.md) for the canonical single-service / composite-bundle / framework-provided-clock patterns, and [`docs/CROSS_FRAMEWORK.md`](docs/CROSS_FRAMEWORK.md) for the navigation / transport / DI ownership split.

## Official authoring surface

- Official feature authoring declares the reducer output generic explicitly:
  `var body: some Reducer<State, Action, Never>` without app-boundary output,
  or the feature's typed `Output` when it emits one.
- Composition happens through `Reduce`, `CombineReducers`, `Scope`, `IfLet`, `IfCaseLet`, and `ForEachReducer`.
- Binding remains explicit through `@BindableField`, and SwiftUI bindings use projected key paths such as `\.$field`.
- `Store.preview(...)` and `#Preview` are the canonical preview entry points.
- `@InnoFlow` synthesizes action paths only for unlabeled single payloads
  (including a payload written `_ name: Payload`) and `id:action:` collection
  routes. Unsupported labeled or multi-payload cases warn unless `Action`
  declares the canonical `<caseName>CasePath` itself or the case carries
  `@InnoFlowCasePathIgnored`. The explicit marker suppresses both synthesis
  and unsupported-payload diagnostics for that case. The canonical static
  variable name is the syntactic manual-path signal, including when its value
  is expressed through a typealias or factory. A canonical manual path
  declared in the enum body takes precedence over synthesis for every case
  shape of `Action` and `Output`; one declared in an extension is invisible
  to the macro and redeclares a synthesized member.

## Selection and derived state

- `SelectedStore` is the official derived-read model.
- Use `select(dependingOn:)` for a single explicit state slice; use the variadic `select(dependingOnAll:)` for two or more slices. Both forms keep selective invalidation regardless of arity for a reader of a handle it holds; obtaining a closure-based selection reads the parent's state, so a view body that creates one is invalidated by any state change.
- Closure-based `select { ... }` remains an always-refresh fallback when dependency reads cannot be declared soundly.
- `IdentifiedArray` equality and hashing include stored ID-to-position mappings
  and ordered values. Identity-only changes invalidate root/scoped selections;
  custom identity projections must remain stable for stored elements.

## Reducer output contract

- A reducer's associated `Output` is a typed, ephemeral event channel for
  one-shot app-boundary intent. Renderable, restorable, or queryable values
  remain in `State`.
- Reducers emit with `Self.output(_:)`. `mapOutput(_:)` explicitly lifts a
  child's output to a parent output type.
  `promoteOutput(to:)` adapts only `Output == Never` reducers or effects;
  it preserves effects and cannot discard an inhabited output type.
- `Store.outputs()` is live, broadcast, and non-replaying. Subscribers must be
  active before emission. Each subscriber chooses its own `AsyncStream`
  buffering policy. The lossless default is unbounded because one-shot
  coordinator commands must not be silently dropped; a bounded policy is an
  explicit opt-in to loss and its memory/ordering tradeoff belongs to the host.
- `Store.send(_:capturingOutputs:)` installs a single-consumer capture before
  enqueue and returns `OutputFlowTask<Output>`. It contains synchronous root
  output and descendant output from only that dispatch, preserves the caller's
  explicit buffering policy, and terminates when the action tree becomes idle.
  Cancellation of the task awaiting this capture cancels its dispatch, not
  unrelated work. Normal completion and broadcast subscriber cancellation do
  not cancel dispatches. A retained capture abandoned via `break` must be
  explicitly cancelled by its owner.
- Output is delivered after the reducer's synchronous state mutation and
  observer refresh. It does not re-enter the action queue.
  Queued descendant actions recheck dispatch cancellation before reduction;
  immediate output also observes cancellation accepted during state/observer
  execution. Cancellation does not roll back already-applied state changes.
- Output is intent, never authorization. A coordinator that handles buffered
  output after logout, account switching, or other session change must recheck
  current domain state before navigating or starting protected work.
- Every delivery attempt emits a payload-free instrumentation event containing
  store-wide subscriber enqueue/drop/termination counts, dispatch-capture
  disposition, sequence, and cancellation-suppression state.

## Effect runtime failure contract

- A non-cancellation error escaping an active `EffectTask.run` sequence is
  forwarded to the host failure channel exactly once per run.
- Cancellation and failure eligibility are arbitrated against the host's
  MainActor-isolated cancellation boundary. If cancellation is accepted first,
  a later domain error from uncooperative work is discarded instead of being
  reclassified as a run failure.
- `StoreInstrumentation.didFailRun` is invoked only after that arbitration.
  Instrumentation callbacks are synchronous observation hooks and should remain
  short and non-blocking.

## TestStore exhaustivity contract

- `TestStore.exhaustivity` defaults to `.on`. Every reducer state mutation must
  be described by the matching `send` or `receive` assertion closure, and every
  effect-emitted action must be consumed with `receive`.
- Omitting an assertion closure in exhaustive mode asserts that state does not
  change. Assertion closures describe the complete transition from the state
  before the action.
- Before sending a new user action, already-buffered effect actions are reduced
  to preserve runtime ordering. Exhaustive mode reports them as unreceived;
  non-exhaustive mode skips them silently or emits warnings according to the
  configured policy.
- A valid receive mismatch is reduced exactly once. Exhaustive mode reports it
  immediately. Non-exhaustive mode continues searching for the requested
  action, and mismatch recovery plus waiting share one total wall-clock
  deadline.
- `.off` enables partial state assertions. Its expected-state closure starts
  from the actual post-reducer state, and unexpected actions still run through
  the reducer and effect system. `.off(showSkippedAssertions: true)` emits
  non-failing warnings for skipped state or action assertions.
- Exhaustivity never hides runtime failures. A non-cancellation error escaping
  an active `EffectTask.run` sequence records one hard failure at the public
  action assertion that created the run, including through delayed and
  composed effects. Multiple reports from one run use a first-error-wins
  contract; cancellation accepted first discards a later error under the host
  arbitration contract above.
- Scoped test stores forward the parent exhaustivity policy. Exhaustive scoped
  assertions compare the complete root state; actions that intentionally
  change parent or sibling state should be asserted through the parent
  `TestStore`.
- `finish()` is the terminal assertion. `.on` reports unreceived actions and outputs from one bounded terminal snapshot;
  `.off` reduces buffered, late, and follow-up actions until the harness is
  idle and skips unreceived reducer outputs without failing;
  `.off(showSkippedAssertions: true)` reports each skipped action and output
  as a warning. `receiveOutput(_:)`
  consumes outputs explicitly. `assertNoBufferedActions()` is an immediate
  intermediate checkpoint; a failed one reports the first buffered action and
  reduces it, as a mismatched `receive` does. The ambiguous
  `assertNoMoreActions()` API was removed in 6.0.
- Output reception supports exact values, predicates, and case-path payload
  extraction without imposing `Equatable` on every output. It follows the same
  exhaustive/non-exhaustive policy and single total deadline as action matching,
  including invalidated buffered values. Caller cancellation is not a timeout.
- Deinitialization is a synchronous terminal safety net, not a second drain.
  If valid buffered actions or framework-owned run, composite, debounce, or
  throttle activity remains, `.on` records one failure,
  `.off(showSkippedAssertions: true)` records one warning, and `.off` remains
  silent. The snapshot is taken before remaining work is cancelled; stale
  actions are ignored, actions are never reduced, and a prior `finish()` result
  is not diagnosed again unless new work begins or arrives afterward.

## Projection lifecycle contract

`ScopedStore` and `SelectedStore` are projections of a parent `Store`. Their
lifetime is bounded by the parent. SwiftUI observers, however, can read a
projection on the same run-loop tick that its parent is being released — a
race that is internal to the integration, not a programming error.

The framework handles this race explicitly. `ScopedStore` and `SelectedStore`
expose the same tiered read contract:

- `ScopedStore.state` and `ScopedStore` dynamic-member reads return the **last
  valid cached snapshot** when the parent is gone or the projection has been
  marked inactive. This fallback exists only for SwiftUI's same-tick observer
  race; the API cannot bound how long an external handle is retained, so it is
  not a general lifecycle-aware read path.
- `ScopedStore.send(_:)` returns a completed `FlowTask` and is a **silent
  no-op** once the parent is gone or the projection is inactive. A send
  through a collection row whose element was removed — SwiftUI runs a removed
  row's `onDisappear` and a control's binding setter after the removal — is
  reported through `StoreInstrumentation.didDropAction` with reason
  `.missingChildState` and is never diagnosed (*Since 6.2.0*; such a send
  stops a debug build in 6.1.0); a send after the parent's
  release keeps its debug diagnostic.
- `ScopedStore.optionalState` returns `nil` for the same dead-projection cases
  where `ScopedStore.state` would use its cached snapshot fallback.
- `SelectedStore.optionalValue` returns `nil` when the parent is gone or the
  projection is inactive. Treat `nil` as "regenerate the projection."
- `SelectedStore` dynamic-member reads follow the same observer-facing policy
  as `ScopedStore`: they diagnose a dead projection in debug, except a
  selection of a removed collection row that had view readers (below,
  *Since 6.2.0*), and
  return the last valid cached snapshot in optimized builds.
- `ScopedStore.requireAlive()` and `SelectedStore.requireAlive()` trap with
  `preconditionFailure` when the projection is dead, including release builds.
  Use these explicit paths only when liveness is a caller-owned precondition.
- `SelectedStore.value` is removed from the 4.0.0 public surface; it is not a
  cached-fallback accessor.
- `ScopedStore.isAlive` and `SelectedStore.isAlive` report the same liveness
  signal as a `Bool` for sites that only need to gate work and do not read the
  projected value. Parent `Store` release invalidates tracked liveness and
  optional reads of live external projections on the MainActor before the
  store finishes deinitializing. When a collection element is removed, Observation invalidates
  tracked reads of these liveness values and of `optionalState` / `optionalValue`;
  removing a sibling element does not invalidate an unaffected projection.
  A first state read in the synchronous removal callback counts as a live
  read while the row still reports that it is alive.
  A state read (`state`, dynamic members, a SwiftUI binding's getter,
  `requireAlive()`) observes the value but not liveness, so deactivation
  alone never invalidates it: SwiftUI does not evaluate a removed row's body
  again only because its element was removed, and a binding's getter, which
  SwiftUI reads while it removes a control, returns the last snapshot without
  the debug diagnostic. A collection row that had view readers — a `state` or
  dynamic-member read, or a dynamic-member read of a selection created on
  it, while it was alive — when its element is removed answers `state` and
  dynamic-member reads with its last snapshot from then on, and every
  selection created on it, also one created after the removal, answers
  dynamic-member reads with its last value, without the debug diagnostic,
  because SwiftUI can evaluate a body that read the row after the list body
  drops the row, whatever invalidated that body: the row's own value,
  another selection, `@State` or the environment. A selection keeps
  answering so while the row's store is alive, also once the store dropped
  the row with its element, because a view can hold a selection without the
  row. A row without such a read before its removal keeps the diagnostic for
  itself and its selections, as does every other stale read, including one
  after the release of the parent store, or of a row released without such a
  removal; `optionalState` and `optionalValue` return `nil`, and
  `requireAlive()` still traps. Both rules are *Since 6.2.0*: in 6.1.0 a state
  read also records an Observation access on the projection's liveness, so
  removing a row invalidates a body that read it, and that body's next read
  of the row stops a debug build.
- Closure-based selections are independent by default, including declared-
  dependency and memoized forms. An explicit semantic `id` opts into live-
  handle reuse at a matching call site, selector signature and value type;
  the ID must include captured inputs that affect the result. The ID cache
  holds handles weakly and compacts dead entries. Key-path-only selections
  keep one identity per owner, call site and key path while that selection is
  alive. Their cache entry is weak too; in addition the owner retains a
  key-path selection from a tracked read until the notification that consumes
  it, so a transient view-body read is still invalidated, and for one further
  notification so a reader that reads again keeps the same handle. A read
  inside the notification callback renews retention immediately. A key-path
  selection that is never read, or that passes two notifications unread, is
  released. *Since 6.2.0*, every 64 refresh passes the owner sweeps the selections it
  retains: one read and then neither read nor changed for a bounded number
  of sweeps (one at first, doubled after each read that answers, at most
  1,024) is sent one notification without a value change — a live reader
  reads it again and keeps it — and one notified before the previous sweep
  and not read since is released. A read whose value never changes therefore
  keeps its key path evaluated for a bounded number of passes, not for the
  owner's life, and every reader is notified before a release (6.1.0 keeps
  it, with its key path evaluated, until its owner is released or
  deactivated). A released projection — a selection or a scope — retires in its
  deinitializer, which runs on the thread that released its last reference,
  right after that release, and a deactivated one retires too. No refresh
  pass that begins after a projection retired evaluates its key path on its
  behalf: after a release on the MainActor no later pass does, while a
  release on another thread whose deinitializer has not yet run can let the
  passes that run meanwhile evaluate it, also for states reached after the
  release. The
  owner prunes a retired projection's entry when a pass finds no live
  observer left in its bucket, when a pass would refresh the projection
  (its dependency changed or, for a row, the collection change reaches its
  row), or at the next compaction (once the registrations since the last
  compaction reach the number of entries it left, and at least 64, at every
  64th refresh pass, and at the end of a pass once passes have pruned 16
  stale entries since the last one); an owner that runs no pass, such as a
  scope whose state does not change, keeps the entry until a compaction on
  registration, its deactivation or its release. The registration threshold
  is *Since 6.2.0*; 6.1.0 compacts at every 64th registration. Releasing a single scope
  notifies no one; the
  selections it retained after a read are released with it. A liveness read (`isAlive`)
  records its Observation access on the owner's liveness — the parent
  `Store`'s release or the `ScopedStore`'s deactivation — instead of on the
  selection, so it never retains the selection, and its reader is notified
  when the owner is deactivated, even after the selection was released. A
  `ScopedStore` that is released without being deactivated (a single scope
  dropped before its store, or a row of a superseded family) notifies no
  one: its selections turn dead without a notification, so a reader that
  needs one holds the scope. The
  selection cannot tell a tracked value read from an untracked one: any value
  read starts the retention above.
  Key paths must therefore be valid for every state reachable until the
  selection retires: while a reader holds it or the owner still retains it,
  and after a release on another thread until its deinitializer has run.
  The same holds for a single scope's key path from the state the scope was
  created from until the scope retires, and for a collection key path while
  a row scoped from it has not retired — a row retires when its
  deinitializer runs or the removal of its element deactivates it — from
  the state that row was scoped from; the store retains the rows of the
  active family until their elements are removed or the signature changes,
  so that key path is read for as long. A refresh pass compares the states
  before and after an action only under the dependency keys and collections
  registered when it began: a projection an observer callback creates during
  the pass under a new key is first compared by the next pass, and one under
  a key registered before can be refreshed in that pass with the projections
  the key already had. A positional subscript of an element the reducer can
  remove (`\.items[2]`, `\.sections[2].rows`) traps once the element is
  removed while its key path is read; resolve such elements by identity.
- A dependency bucket's change predicate is determined by its key. Key-path
  selections and single scopes compare values; collection scopes compare
  element identity in storage of their own, so neither can replace the
  other's comparison on the same key path.
- A collection scope refreshes the rows a state change can affect. A value
  change refreshes that element's row; a structural change (ids, order or
  count) lets the rows resolve their new positions once, together, and then
  refreshes only the rows whose element changed or was removed; an action
  that leaves the collection's storage untouched refreshes no row. Elements
  whose stored bytes are identical are treated as unchanged without calling
  `==`, so an element that did not change is not reported as changed even if
  its `==` is irreflexive (for example a `Double` NaN). The byte comparison
  is a shortcut, not a guarantee of speed: copies of an element type with
  padding and a non-trivial member can differ in padding bytes, and such
  elements fall back to `==`. A collection that exposes no contiguous
  storage is compared element by element and refreshes every row on a
  structural change. A removed row is deactivated by the pass that
  classifies the removal, also when an observation callback scopes the
  collection again in the middle of that pass, through the same or another
  action path. Rows of a row family that a later scope over the same key path
  superseded stay correct but resolve their element by scanning; the family
  that replaces them reports their vanished elements at the next structural
  change. A row whose id occurs more than once resolves its first occurrence.
  A scope in the middle of the pass, before or after the pass classifies the
  change, changes none of these rules: every row still compares its element
  with that element's previous value, so in a collection with contiguous
  storage a row that only moved is not refreshed and a removed row of the
  active family does not scan, and a row whose id occurs more than once
  follows its first occurrence. *Since 6.2.0*, each row reports its own element's value, so
  a body that calls `scope(collection:)` depends on the collection's
  structure (its ids, their order and their number) and on the parent state
  only while the collection is empty or its key path is shared, and for the
  evaluation that creates the rows (creating a row reads the parent state, so
  the next action evaluates that body once more); repeating
  the call without a structural change returns the same rows without reading
  the collection. In 6.1.0 the call reads the whole parent state, so such a
  body is evaluated again by every action. A key path is shared from the
  first scope through another signature (action path identity or child type)
  that replaces its row family until the store retains no row of it: the
  replaced rows that no caller kept are released without a notification, so
  a body whose rows were replaced is evaluated again after the next action, once,
  and every body that scopes the key path meanwhile depends on the parent
  state, as in 6.1.0. A later replacement notifies no one, so two bodies
  with different paths never invalidate each other without an action.
- Creating a key-path selection seeds its snapshot without recording an
  Observation access on the parent, so a view that selects one value does
  not depend on the whole parent state; the owner retains the selection for
  its reader instead. A closure-based selection (`dependingOn:`,
  `dependingOnAll:`, a selector, with or without `id:`) has no such
  retention, so creating one during a tracked read records a read of the
  parent's state, as in 6.0.x, and so does getting another holder's live
  selection from the `id:` cache (a cache hit records that Observation access
  without reading the state, so a reducer can do it while its own store
  reduces). A `dependingOnAll:` selection with no dependency reads no state,
  so neither creating it nor a cache hit records a read. A view that obtains
  a closure-based selection in its body is therefore invalidated by any
  parent change until it holds the selection and reads that handle instead
  of obtaining it again.
- A reducer-returned `.cancel`, a `cancelInFlight: true` replacement, a
  newer debounce request and a `latest` lane request are accepted in the
  MainActor turn of the reduction that returned them, whenever the
  interpreter would reach them without awaiting asynchronous work. From that
  turn on work of every earlier effect that they cancel or replace cannot
  have an action reduced, pending scheduled requests for the identifier are
  released, and only delivery of task cancellation to running operations
  remains outstanding. The effect that issued the request is interpreted in
  declaration order: an earlier `concatenate` sibling of a `.cancel` still
  runs, and the cancel covers its own effect when the interpreter reaches it
  (`merge` children run concurrently and have no order among themselves). A
  cancellation placed after asynchronous work in a `concatenate` is accepted
  when that work completes. A `latest` request that its lane will admit is
  accepted completely in the turn, like `cancelInFlight: true`: the lane's
  earlier request is displaced and reported as superseded, and every other
  earlier effect under the identifier is released and recorded, even when
  the replacing dispatch is then cancelled before its effect runs. A
  `latest` request that a lane with another policy will reject changes
  nothing. The turn decides every lane request it reaches against the lane
  state of that turn, with the rule admission applies, and the interpreter
  later reports exactly that decision: a request the lane rejects, or whose
  own tree already cancelled its lane identifier, completes without awaiting,
  so a cancellation after it in a `concatenate` is still accepted in the
  turn; a request the lane admits awaits its run. A lane request whose
  outcome depends on the order in which the interpreter runs `merge`
  children is not decided in the turn: one that shares its lane with a lane
  request in another branch of an enclosing `merge`, whose identifiers
  another branch cancels, or that its lane admits or rejects differently
  once another branch has requested the cancellation of an identifier
  carried by a request holding the lane (a `latest` lane's running request
  or the request it is held for, or a serial lane's pending request),
  wherever that work lies in its branch. The turn then accepts no `latest`
  replacement for such a request
  and nothing behind it in its branch, and its admission decides it; work
  whose context another branch's `.cancel` covers is treated the same way,
  even when the work's own path cancelled that identifier first. The
  identifier cancellation of a request that cancels in flight
  (`cancelInFlight: true`, a debounce, a `latest` lane request) covers only
  sequences issued before its own, so in another branch such a request counts
  against the requests holding a lane, not against a lane request's own
  identifiers. Within one sequence a debounce still replaces a pending
  debounce under its identifier and a `latest` request displaces its own
  lane's requests, but the turn decides no work inside a debounce and no
  request whose lane another branch requests; a throttle requests no
  cancellation.
  A `latest` request merged only with work that touches neither its lane nor
  its identifiers, such as `.merge(.send(.loading), latestRun)`, is still
  accepted in the turn. A `latest` request accepted in a reduction turn
  holds its lane, one it displaced or one that was closed, as the open
  `latest` lane under its identifier until the request is admitted or can no
  longer proceed, so a request with another policy meets a conflicting lane.
  A throttled subtree is the exception: whether it runs depends on its window,
  so cancellation inside it is accepted when the interpreter admits it.
  `Store` and `TestStore` share this acceptance, so a test receives the
  actions a production store reduces (see TestStore delivery below for the
  order, its known limits, and cancellations a test issues). A dispatch whose declared work
  an identifier cancellation releases before that work is registered records
  the cancellation in diagnostics when the interpreter skips the work.
- A run's task-cancellation handlers (`withTaskCancellationHandler`,
  `AsyncStream` termination) execute where cancellation is delivered, which
  can be the main thread inside `send`, `cancelEffects` or `Store.deinit`.
  They must not block on work the main thread is waiting to do.
- Store effect bookkeeping is MainActor-isolated end to end. Run tasks are
  registered in the turn that creates them, the emission decision and the
  delivery it authorizes share one MainActor turn, and cancellation marks
  tokens, cancels tasks and returns lane capacity in one synchronous step.
  `cancelEffects(identifiedBy:)` and `cancelAllEffects()` keep their `async`
  signatures and do not suspend. A run reads its own cancellation state
  without leaving its task.
- Repeated `Store.scope(state:action:)` calls reuse a live `ScopedStore` only
  when source location, state key path, child types, and the opaque `CasePath`
  identity token all match. The parent cache holds the projection weakly, so
  cache reuse never extends its lifetime. A newly constructed `CasePath` is a
  safe cache miss and cannot inherit an older action transform.
- Macro-generated computed action paths use the specialized root action type
  and a private per-member marker as their opaque identity. Generic and
  extension accessors therefore preserve cache identity across repeated reads,
  while application-constructed paths retain reference identity.
- `Store.scope(collection:action:)` retains one active row family per
  collection key path. Matching child types and opaque `CollectionActionPath`
  identity reuse the ID-keyed rows across source locations. A signature change
  replaces the complete cached family; existing external row handles keep
  their original action transform, while the parent never pins multiple path
  families for one collection. When an ID leaves the source collection, the
  parent refresh immediately evicts that inactive row and its cached offset;
  releasing the final external handle therefore needs no later scope pass.
- Programming errors that are **not** lifecycle races still trap — in
  particular, constructing a `ScopedStore` whose state resolver returns `nil`
  at init time, and reading `ScopedStore.id` of a collection row whose stable
  identifier type does not match the child state's `Identifiable.ID`. A single
  scope has no stable identifier and reports its child state's current `id`
  (*Since 6.2.0*; reading it traps in 6.1.0). `ScopedStore` and its
  `Identifiable` conformance are MainActor-isolated; read collection projection
  IDs on that actor rather than moving their type-erased storage across
  executors.

**Recommended for new code:** use `optionalState` / `optionalValue` or
`isAlive` for release-tolerant non-UI handling. Reserve `ScopedStore.state` and
both stores' dynamic-member reads for SwiftUI view bodies and similar
tick-bounded observers that must always return a snapshot. The API cannot
enforce that short lifetime, so long-lived handles must use the optional or
`requireAlive()` accessors instead. Use `requireAlive()` for ownership paths
where a dead projection is a programming error.

This contract applies to single-child `Scope`, collection `ForEachReducer`
children, and derived `SelectedStore` projections.

## Phase-driven modeling

- `PhaseMap` is the canonical runtime phase ownership layer for phase-heavy features.
- `PhaseMap` is a post-reduce decorator and owns the declared phase key path.
- `phaseGraph = phaseMap.derivedGraph` remains the canonical pattern when a feature needs static topology checks and runtime phase ownership together.
- `PhaseTransitionGraph` stays topology-only and `validationReport(...)` remains the graph-level validation surface.
- `PhaseMap.requireComplete(...)` is an opt-in throwing gate over explicitly
  declared trigger expectations. It does not change partial runtime semantics.
- `@InnoFlow(phaseManaged: true, strictPhaseTotality: true)` upgrades missing
  direct source/target references from warnings to compile-time errors. They
  are checked for the enum the static `phaseMap` is typed over when the macro
  finds it in the feature (directly, in a nested type or through a typealias
  declared there); otherwise strict mode checks the nested `Phase` and the
  warning reports nothing. Reading that enum is *Since 6.2.0*; 6.1.0 checks
  the nested `Phase` in both modes. Within 6.x a declaration 6.0.x accepted gains no
  diagnostic: an enum other than the nested `Phase` is checked only where the
  check of `Phase` reports, when `Phase` has a case no rule references, or, in
  strict mode, where the feature declares no `Phase`. A feature whose `Phase`
  is fully referenced therefore gets no diagnostic for the map's enum. The
  syntax-only macro does not claim arbitrary predicate,
  helper-built DSL, or payload-domain exhaustiveness; those remain
  `requireComplete(...)` tests.
- `PhaseTransitionGraph.mermaidDiagram()` and `dotGraph(name:)` export stable,
  deterministic documentation source from the same declared topology. Phases
  are numbered in `String(reflecting:)` order, phases that share that
  description by `String(describing:)` and then by the bytes of the two;
  phases that share both descriptions are numbered by the phases they come
  from and lead to, and phases that the transitions cannot tell apart either
  group by group (a group being the ones that transitions among them
  connect), each group by the numbering, of those tried for it, whose edges
  sort first, so the output depends only on the descriptions and the
  transitions. Numbering the phases that share both descriptions stops after
  a fixed amount of work, counted in those phases and the transitions among
  them, and at a fixed nesting depth. While no transition leads from one of
  those phases to another, the work grows only in proportion to them. Where
  transitions connect them, as in a ring of a hundred, a chain of a thousand
  or twenty that all lead to one another, it can run out: the graph still
  exports every phase and transition, but the order of the phases that share
  both descriptions can then follow hash order.
- `validatePhaseTransitions(...)` still exists for backward compatibility.
- Guard-bearing transitions remain intentionally out of scope for `PhaseTransitionGraph`; see [ADR-phase-transition-guards](docs/adr/ADR-phase-transition-guards.md).
- Conditional phase resolution lives in `PhaseMap`; see [ADR-declarative-phase-map](docs/adr/ADR-declarative-phase-map.md).

## Effects and runtime

- `EffectContext` is the canonical effect helper surface. Prefer `context.sleep(for:)` over raw `Task.sleep(...)` inside `.run`.
- Scheduled `.run(id:policy:onAdmission:)` lanes are Store-local. Admission
  order follows reducer effect reception; serial lanes advance only after the
  active run closure physically returns. Rejection is data, not a trap.
- Execution admission does not replace domain revisions, transactions, retry,
  rollback, or exactly-once persistence. Cancellation remains cooperative.
- `FlowScope` owns only explicitly tracked dispatch handles and must never use
  Store-wide cancellation to close a lexical scope. Closing joins only the
  work those dispatches started, not the walks a waiting effect is queued
  behind. Core remains SwiftUI-free.
- Prefer `EffectTask.perform(operation:success:failure:)` for one throwing
  request that maps to exactly one success or failure action. Accepted
  cancellation emits neither terminal action.
- `Reducer.onChange(of:perform:)` observes one narrow equatable state slice
  after the base reducer. It merges the returned effect only on a value change.
- Cancellation is cooperative. The runtime delivers task cancellation synchronously, including on Store teardown; only the cooperative end of user operations remains outstanding.
- `EffectTask.concatenate` rechecks both task cancellation and the effect-sequence boundary before every child, including inside nested concatenations. Once cancellation is accepted, no remaining child starts.
- A `Store` walks the effects it interprets one at a time, in the order it
  created their root interpreter tasks. An interpreter whose task runs while
  an earlier walk has not finished — that walk suspended, as a throttle
  reading its clock or a scheduled run waiting for admission does — starts in
  a MainActor task the `Store` creates at the end of the job in which the
  walk before it finishes: behind every job queued before that point,
  everything that job created among them, and ahead of every job queued
  after it. The handoff never resumes a suspended task, which would re-enter
  the MainActor through the global executor at a load-dependent point. The
  task that walks a waiting effect carries the priority of the task created
  with the effect and the task-local values of the interpreter that started
  it, which the code that sent an earlier action set, so an effect must not
  depend on the task-local values of the code that sent its action; the task
  created with the effect keeps awaiting the tasks of the turn before it,
  also once that turn's walk was handed off, so priority escalation still
  reaches a suspended walk. A turn
  whose dispatch was cancelled, or whose `Store` is gone, still waits for
  the turns before it, takes a job of its own and walks nothing. Its
  dispatch does not wait with it: cancelling a dispatch whose walk has not
  started drops that walk's effect and context and then ends the
  dispatch's hold on it before the cancellation returns, from whichever
  thread cancels. A turn that comes meanwhile leaves that hold to the
  cancellation, so the dispatch does not finish before the drop. A
  walk that starts first is cancelled as running work. Where a
  suspended walk resumes still depends on how soon the global executor hands
  it back to the MainActor.
- *Since 6.2.0*, a drop report — the `.missingChildState` report that `IfLet` and
  `IfCaseLet` return in release builds, and that `ForEachReducer` and
  `ForEachIdentifiedReducer` return for a row action whose row is gone — is
  not interpreted work. A `Store` reports it to `didDropAction` while it
  handles the action, and classifies the rest of the effect as the tree its
  reducers return with `.none` in the report's place: `.merge(.send(x),
  report)` drains `x` with the reduction, as `.send(x)` does, and a report
  never creates a root interpreter task or takes a job level. A `TestStore`
  leaves the report out before it classifies the effect. The `Store` records
  every report of the effect, in the order the tree declares them, before it
  emits or starts any of the effect's work, wherever the tree declares it,
  with the cancellation ID an interpreter reports it with: that of the
  innermost `cancellable`, `debounce` or `throttle` around it, or of the
  optional-child lifetime that owns it. 6.1.0 and earlier interpreted the
  effect around an `IfLet`/`IfCaseLet` report, so its sends were reduced in
  a later job, and recorded the report when the walk reached it: after a
  sibling `.send` declared ahead of it was emitted, later for a report inside
  a debounce or throttle or behind a `.run` in a `concatenate`, and not at
  all where the walk did not reach it, as in a dispatch cancelled before its
  walk. 6.1.0's `ForEachReducer` and `ForEachIdentifiedReducer` drop a row
  action whose row is gone without a report.
- Every throttle window owns one generation-scoped drain through its original deadline, including leading-only windows with no pending value. This bounds per-ID scope/window state, lets a later trailing request reuse the same deadline, and makes the active window visible to TestStore terminal verification without delaying leading-only effect ordering. The window ends when its drain fires, in the MainActor turn in which the drain selects the request to fire or finds none. A request that reads the clock after the deadline but before a late drain has fired still belongs to the window while the window holds a trailing request that can still proceed — it becomes the window's newest trailing request, or is dropped when it is leading-only — so a late drain never loses that request to a new window. A window past its deadline that holds no such request has ended: the next request opens a new window and releases the old one, whose stopped drain records no `throttledOrDebouncedCancellation` drop.
- A reused trailing-throttle drain adopts the latest pending effect sequence
  and cancellation-ID ownership. Its timer is runtime-owned; each `FlowTask`
  observes completion without receiving authority to cancel another
  dispatch's pending work. Store and TestStore therefore apply stale ID/global
  cancellation to the same active throttle scope, while TestStore keeps one
  finish activity through post-fire recursion. A cancellation that removes
  the window's newest trailing request — through its dispatch or through an
  identifier only that request carries — removes only the retained requests
  it covers and hands the window, with its timer, to the newest remaining
  request that can still proceed (a window retains the newest request and up
  to seven it replaced); the window resets only when none remains.
- The hold of each request a throttle window holds keeps its `FlowTask`
  waiting until the window ends, and no longer: when the drain fires, every
  request's hold ends, in the order the window took the requests. From the
  fire on, and never before, the fired request's dispatch owns the drain's
  task, which walks that request's effect: the dispatch waits for the walk,
  and its cancellation cancels the task, so no single dispatch's cancellation
  stops the shared timer of a window that has not fired. The interpreter
  frame of an awaited trailing request (the next step of a `concatenate`, for
  example) keeps waiting until the fired work returns, also another
  request's, which preserves awaited ordering behind trailing work, and keeps
  its own dispatch waiting meanwhile. *Since 6.2.0*, a window owes this to every such frame
  it still holds, whichever of its requests carry the wait: it walks the
  work it fires awaited while it holds one, also when the frame's request
  was pushed past the retained bound and every request that inherited its
  wait has left the window; 6.1.0 then runs a later request's work without
  awaiting it. Apart from waits that do not come from
  a window, such as a scheduled run's admission behind work running in its
  lane, such frames are the only way a dispatch waits for work a window
  fired for another request: the step after one of
  its awaited trailing requests, and a throttle inside its own fired effect
  when the drain walks that effect awaited because a request in the window
  is awaited. Cancelling the dispatch releases such a frame at once, before
  or after the fire, by cancelling the frame's task — for a frame inside a
  fired walk, the drain's task, so that walk stops and the frames waiting on
  its window continue; a cancellation that stops the frame's composite
  releases it too. The frames one window releases together continue one at
  a time, in the order the window took their requests: each resumes the next
  once it runs on the MainActor, because continuations resumed together
  reach the MainActor in no particular order.
- A `FlowTask` retains cancellation scopes weakly. Live effect contexts keep
  their own scopes alive, while completed descendants do not accumulate behind
  one long-running sibling.
- The runtime is designed to be deadlock-resistant and avoids coupling reducer semantics to middleware-style interception.

### `Store.send(_:)` scheduling contract

`Store.send(_:)` synchronously accepts the action and returns a `FlowTask`.
When the store is not already reducing — no action drain is running on it —
`send` reduces the action itself and guarantees two things before returning:

1. The reducer has finished running against the current state and any
   `.send(...)` follow-up actions returned by the reducer have been drained.
2. Any `.run { ... }` / `.merge(...)` / `.concatenate(...)` / `.debounce(...)` /
   `.throttle(...)` effect returned by the reducer has been **scheduled** onto
   an unstructured `Task`, but the body of that task has not necessarily started
   yet.

A `send` made while the store is reducing — from an Observation `onChange`
callback that fires during a state mutation, an instrumentation hook, or other
code that runs synchronously inside the drain — is queued behind the actions
already pending and returns before its reducer runs, with its `FlowTask`
unfinished. The running drain reduces it, drains its follow-ups and schedules
its effects as above before the call that started that drain returns.

Lifetime ownership metadata does not introduce a scheduling boundary. A bare
child `.send` or output that the store would handle synchronously without
`optionalChild` stays synchronous through it: that is the case while the
parent returns no effect of its own for the action, since a child effect
merged with a parent effect is interpreted like any `merge`. Emitted
actions retain the captured owner until queue admission. Reentrant removal or
replacement can reject that queued action with the normal drop observation.
Once an action is admitted, the new reducer composition determines ownership:
parent effects outside the child wrapper remain independent. Explicit merge,
concatenate and run operations keep their asynchronous scheduling semantics.

`FlowTask.finish()` then waits until every effect and follow-up action descended
from that dispatch becomes idle. `FlowTask.cancel()` requests cancellation only
for that tree; it does not cancel work started by another send. Cancellation
remains cooperative inside user operations. A cancelled dispatch finishes once
the work it started returns: an effect whose walk is still waiting for its
turn behind another dispatch's walk is released by the cancellation itself,
and so is an effect frame that awaits a throttle window for work fired on
another request's behalf, also a frame inside the walk of the dispatch's own
fired request, whose drain task the cancellation stops.

Reaching the first `await` inside an effect's operation requires scheduler
turns — the root interpreter `Task`, the run `Task` it starts, and the hop
from the MainActor to the operation's concurrent executor. The number of
scheduler turns required is not stable across Swift optimization levels:
release-mode WMO eliminates some scheduling boundaries that debug keeps, but
the remaining hops still need turns.

**Tests must therefore poll for observable conditions, not fixed yield counts.**
A bounded poll like `for _ in 0..<200 { if condition { break }; await Task.yield() }`
is the idiomatic pattern and is used throughout `InnoFlowTests`.

`ManualTestClock` goes further for the clock-advance case: when a test needs
to confirm that a `.run` body or a `.debounce`/`.throttle` wrapper has reached
its `try await clock.sleep(...)` registration before the clock is advanced,
use the deterministic waits — `waitForSleepers(atLeast:)` /
`advance(by:onceSleepersReach:)`, or `waitForSleepRegistrations(toReach:)`
when a restart replaces a pending sleeper without changing `sleeperCount`.
They suspend on the registration event itself, so neither a poll interval nor
a yield count is involved. `sleeperCount` remains available as an observable
condition for bounded polls in scenarios the deterministic waits do not
cover.

`ManualTestClock.sleep(for:)` checks task cancellation before returning for a
zero or negative duration, matching `StoreClock.continuous`. Uncancelled
nonpositive waits do not park or advance time. Cancellation of a parked sleeper
removes that sleeper and leaves the clock reusable.

## Instrumentation

- `StoreInstrumentation.sink`, `.osLog`, `.signpost`, and `.combined` are the official instrumentation surfaces. `.signpost(signposter:name:)` brings the run lifecycle into Instruments without an external dependency. Action, error, and cancellation-ID payloads are redacted by default; exposing any of them requires its explicit opt-in. Reducer output payloads are never included: `outputDelivered` carries only delivery counts, dispatch-capture disposition, suppression state, and sequence. Pair `.signpost` with `.osLog(logger:)` through `.combined(...)` to keep both Console output and signpost-driven traces from the same store.
- External metrics backends such as `swift-metrics`, Datadog, or Prometheus should integrate through those sinks instead of changing reducer semantics.
- A root `DispatchID` is propagated through descendant actions, runs, outputs,
  and cancellation events. It is distinct from effect IDs, run tokens, and
  admission sequence numbers.
- `StoreDiagnostics` is opt-in, bounded, and payload-free. History truncation
  is explicit and active snapshots reflect live queued/running ownership.
  A cancelled dispatch records `cancellationRequested` before `terminated`,
  whichever thread cancels it: a dispatch does not finish while its
  cancellation is being published, and work that ends meanwhile leaves the
  completion to the cancellation, which finishes the dispatch right after.

## Testing-only contracts

- `TestStoreInvariant` runs exactly once after the fully composed reducer for
  every reduction entry path, before its returned effect is interpreted.
- `TestStoreScenario` is deterministic test input, not a production recording
  or state replay facility.
- Scoped output matching consumes the root output queue and preserves one
  ordering, exhaustivity, and deadline contract across root and child views.

## Accessibility and sample contract

- Canonical sample interactions keep stable `accessibilityIdentifier` values for hub rows, modal dismiss actions, destructive actions, and cancellation actions.
- Prefer explicit VoiceOver semantics over relying on button text alone.
- Prefer Dynamic Type-friendly system layout over fixed sizing.

## Macro identifier contract

Phase declarations and references compare the same logical Swift identifier, regardless of optional backticks. Action and Output path names preserve raw spelling and strip exactly one leading underscore. Code emission separately escapes generated members, case references, and payload labels. Missing cases remain errors. A generated path whose name a case, a static member, a nested type, a type alias or another path takes in a configuration where both exist is an error (an instance member takes no name), with the exceptions 6.0.x compatibility requires: an `Action` path of a shape 6.0.x synthesized counts only members declared directly in the enum body, and an `Action` path 6.0.x did not synthesize is left out instead. `Output` paths, including those of `_ name:` payloads, still report the collision, as in 6.0.x. Manual paths and ignored cases keep their existing meaning. All name comparisons, including argument labels, availability kinds and compilation conditions, use logical identifiers. Valid language spellings are tested through real consumers, including keywords, spaces, punctuation, numbers, and Unicode.

### TestStoreDispatch

TestStore delivery: a `Store` reduces an effect action, and publishes an output, when an effect delivers it; a `TestStore` buffers the value and reduces an action when the test receives it. Both buffers keep the order in which a `Store` handles the values in the schedule where every buffered value was handled at its delivery. When a received action's reduction returns a plain `.send` or `.output` (also mapped, lifted by `Scope`, under optional-child ownership, or, *Since 6.2.0*, beside a drop report, which leaves the effect before it is classified), a `Store` drains it with the reduction: the value is queued right behind the action, and an output ahead of every output published after the action, at every depth of a plain chain; this is the only order a `Store` has. A `Store` hands any other effect to a root interpreter task it creates while it handles the action, and MainActor tasks start in the order they are created. A test store queues a MainActor marker task, the action's anchor, at every effect-action delivery outside a walk it follows, and at every send (also scoped or phase) when it begins; a value a followed walk delivers takes the walk's next level instead, and a marker takes its position when it runs. The test store starts a received or sent action's interpreted effect only once its anchor has run, and queues the values that walk delivers before it first suspends at the anchor's position: behind everything delivered before the anchor ran, such as the later sends of the `concatenate` job that delivered the action or a run emission whose MainActor job was already queued when the action was delivered or sent, and ahead of everything delivered after it, such as the emitting run's next emission or a `concatenate` step after a run. A buffered value keeps that position however late the test receives. `send` and `receive` of such an action let the MainActor jobs queued before the anchor run before they start the effect, and the jobs a test queues after they return run after the anchors of the interpreter tasks that walk creates. The anchor of an interpreted value's own interpreter is queued when the anchor of the interpreter that delivered it runs, where a `Store` creates that task: each level of an anchor chain stands for the MainActor jobs a `Store` queues while a job of the level before runs, and among the values of one level the order of the jobs that deliver them decides, a job queued by an earlier job, or earlier by the same job, running first. A chain has sixteen levels; deeper positions — a deeper value's, a composite task's, or a walk's start or resumption there — share the sixteenth, and an anchor chain whose actions have all finished their walks or left the buffer, and whose composite tasks the test store no longer follows, queues no further marker, unless the last interpreted walk the test store followed finished on it: the next walk, when it waited for that one, starts at that chain's next level and resumes one level deeper after each suspension, however late the test receives its action. An action the test never receives queues sixteen markers. A send takes its place, and queues its anchor, when it begins: a `Store` reduces the sent action, and creates its interpreter task, in the MainActor job in which the send begins, before any job queued by then runs. The test store first reduces the buffered values a `Store` handled before the send (those delivered before it, their plain follow-ups, and the values of interpreter tasks that ran before the send began), then the sent action, whose plain follow-ups share the send's place, and only then starts, in order, the drained effects whose walks had not started when the send began and every interpreted one behind them; every value delivered from the send on stays buffered behind the sent action. This holds also when the drain suspends: the values other jobs deliver meanwhile come after the send's place, and the markers queued meanwhile run after the send's anchor. A `Store` starts a root interpreter walk only once the interpreter task it created before has finished, and a walk can suspend before it finishes: a throttle suspends to read its clock — the test store's default clock read suspends as a `Store`'s does — and a scheduled run (`.run(id:policy:)`) while it waits for admission. The test store follows every interpreted walk — received, drained, deferred or sent — until it returns, in the order a `Store` created their tasks, and records where each finished. A walk whose predecessor had not finished when the walk's anchor ran starts at the next anchor level after the point where the predecessor finished, behind every job queued before the predecessor finished and ahead of every job queued after it: the job in which a `Store` starts it when the predecessor finished there, because a `Store` creates the MainActor task that walks a waiting effect at the end of the job in which the walk before it finishes. That start has no race of its own. What a walk delivers after a suspension is keyed one level deeper than before it — after nested throttles, or a throttle around a scheduled run, one level per suspension — where a `Store` resumes it at the earliest, behind every MainActor job queued before it suspended; a `Store` resumes a suspended walk through the global executor, so jobs queued later race with that resumption, and with the start of the walk that waits for it, depending on how soon the global executor hands the walk back relative to the MainActor's other jobs, and the test store places the resumed values, and that start, before them. When such a level's marker runs only after a send began, the values it keys are behind the sent action, which can cancel them, the race a `Store` has when the send comes right after the walk started. A `Store` walks the children of an unawaited `concatenate` in a MainActor task it creates while the walk that starts it runs — the next level — and each child of an unawaited `merge` once a task group has handed it to the MainActor from another executor, two levels deeper at the earliest — an optimized build walks it there, a debug build hands it back to another executor first and walks it a job later — where the children race each other. The test store follows such a task's walk, the children of a `merge` in declaration order, until it returns or awaits other work, keys what it delivers as for any walk, and takes no buffered value — in a receive, a send's drain, `receiveOutput` or `finish()` — that a pending task it follows can still precede: such a task delivers nothing ahead of its next place, and nothing ahead of the values buffered before the marker of its level runs. A send's drain waits for such a task; `receive`, `receiveOutput` and `finish()` wait for it within their timeout and stop waiting when the calling task is cancelled. Work a walk awaits or leaves to another task — a run, a timer, the children of an awaited `merge` — and what a composite task delivers once it has awaited such work deliver at their delivery, a known limitation since 6.0.x: a `Store` can reduce those values before MainActor jobs that the test store places ahead of them, even when the test receives as early as it can; and what that work delivers from a send on is behind the sent action, which can cancel it, although a `Store` typically reduced those values before the send. A test that needs such values first receives them before sending. Where the `Store` order is a race, such as a run's next emission against the interpreter task created while the follow-up of its previous emission is reduced, the test store's own scheduling decides it, and a test can receive either order; for a suspended walk's resumption, and so for the start of the walk that waits for it, and for a composite's tasks, the test store takes the earliest point, as above, apart from positions past the sixteenth level. Positions past the sixteenth level collapse to the sixteenth, for interpreted follow-ups, composite tasks, and the start and resumption of walks alike, so what is placed there can come before jobs a `Store` runs first, a known limitation. The values of independent effects and of other dispatches stay in delivery order. These rules describe calls a test awaits one after another: a `send` or `receive` that begins in another task while an earlier call is still walking an effect does not wait for that walk, so what it delivers can come before values a `Store` handles first. A cancellation applied while the test reduces a received or sent action removes the covered actions and outputs a `Store` would have delivered after it — after the action for its reduction and reduction-turn acceptance (for a sent action, after the send's place, which includes what a suspended drain let through), after where a followed walk of its effect runs for that walk — except the values its own effect delivered. A cancellation the test issues — `cancelEffects(identifiedBy:)`, `cancelAllEffects()`, a `TestStoreDispatch.cancel()` or another dispatch cancellation, and the cancellation of remaining work when a drain times out or `finish()` fails — removes every covered buffered value: the test chooses the schedule in which it lands first. No other cancellation removes a delivered value: not the delivering effect's own continuation, another dispatch's effect, an asynchronous continuation, or a debounce, `latest` or throttle replacement outside such a reduction; a sent action's cancellation keeps every value delivered before the send began. A cancellation that a step of a followed walk requests (`.cancel`, `cancelInFlight: true`, a debounce, a `latest` lane request) is applied when the walk reaches the step, and the test store follows a walk past the actions it buffers. A `Store` reduces a delivered action before the walk goes on, so when that reduction cancels an ID the step is under, a `Store` skips the step and still delivers what the step would have cancelled, while the test store runs the step and does not deliver it, a known limitation since 6.0.x: in `.concatenate(.send(.stop), .cancel(b).cancellable(a), .send(.next).cancellable(b))` with `.stop` returning `.cancel(a)`, a `Store` reduces `.next` and a test never receives it.

Root, scoped, and phase helper sends return one discardable TestStoreDispatch. Queued actions keep their dispatch activity until the receive reduction has registered follow-up work. Runtime completion is separate from unverified delivered outputs. Dispatch finish never consumes either queue, regardless of exhaustivity, and can be retried after explicit receive. Timeout/caller cancellation cancels only that dispatch and does not mark uncooperative physical work finished. Handles weakly reference their store. Non-exhaustive receiveOutput takes a ready matching output; before it skips a ready output that does not match, it reduces the buffered actions a `Store` reduced before that output, so it never skips an output a `Store` publishes after the expected one; with no time left, as with a zero timeout, it reduces none of them and leaves that output buffered. A ready output that matches is taken even when a buffered action a `Store` reduced before it publishes an earlier one once the test reduces it, so a matcher that accepts both can receive the two in the other order. Otherwise it advances intermediate actions using a non-consuming shared queue revision, preserving per-queue FIFO and one total deadline; with no output buffered and no time left, as with a zero timeout, it advances none and times out. A phase helper — `send` or `receive` with `tracking:through:`, or with `through:` a `PhaseMap` — checks the transition its action makes, from the phase right before that action is reduced to the phase right after. The buffered actions a send reduces first, and the actions a non-exhaustive receive skips, are reduced before it and are not checked; no transition is checked when the expected action is not received.

Failure reporting: a `TestStore` records at initialization whether a Swift Testing test owns it and reports every failure through that framework, *Since 6.2.0* also from a task that does not inherit the test's task-local values (a detached task, a task created in a callback); 6.1.0 sends such a failure to XCTest, which a Swift Testing run does not count as one. A failure that no user call site led to, such as a scenario or exploration step without call-site parameters that runs before any assertion on its store, names the running Swift Testing test, or the test that created the store where the running one cannot be observed, and never a line of `InnoFlowTesting`. The assertion helpers that take no store (`assertCasePathExtracts`, `assertPhaseMapCovers`, `assertValidGraph`, `assertPhaseCoverage`) have no owner to record: they report through Swift Testing when a Swift Testing test is running in the calling task and through XCTest otherwise, so under Swift Testing they are called from a task that inherits the test's task-local values, a limit 6.1.0 has too.

### Optional-child lifetime boundary

OptionalChildLifetime is an opt-in composition wrapper around the complete parent reducer. It observes child instance identity before and after child-first/parent-second reduction, resolves all lifetime changes synchronously, and invalidates old owners before action/output admission. Stable business identity does not imply instance lifetime. Namespaced effect IDs and composition paths isolate siblings and nested scopes, including the same reusable reducer under different Scope locations. Parent/sibling work keeps its own lifetime. Owners are reclaimed after outstanding work releases them; no unbounded tombstone history is maintained. Existing IfLet semantics are unchanged.

While a child is open, reconciliation reads every enclosing composition state key path, case path and collection key path, the optionalChild state key path and the instance-ID projection against the final state of every action, so each must be evaluable on every state the parent reaches meanwhile. A positional subscript that went out of range cannot be detected without evaluating it, and neither closing nor keeping a child whose slot cannot be read would be sound.
