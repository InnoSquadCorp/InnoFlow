# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
adapted for the release workflow in [RELEASING.md](RELEASING.md).

## [Unreleased]

Kotlin/Android and TypeScript/React packages. They have their own versions and
`kotlin/v*` / `npm/v*` release gates and are not part of a Swift package tag.

### Added

- Kotlin/Android `1.0.0` packages for the core runtime, KSP `@InnoFlow`
  generation, testing, ViewModel lifecycle ownership, and Compose lifecycle
  collection, plus a real sample APK and published-artifact consumer fixture.
- TypeScript/React `1.0.0` ESM packages for the framework-neutral runtime,
  React hooks/provider, and testing helpers, plus React DOM/StrictMode coverage
  and a Vite production consumer.
- Independent `kotlin/v*` and `npm/v*` release gates so the existing Swift
  package and release tags remain unchanged.
- Shared runtime conformance fixtures, KSP compile/diagnostic consumers,
  actual release-AAR API baselines, packed React 18/19 SSR/hydration/browser
  consumers, and Android lifecycle/recreation/process-restoration gates.

### Fixed

- Validate Kotlin store capacity before attaching its owned Job, so rejected
  construction leaves the parent and existing siblings unchanged.
- Preserve generic owner/inner type arguments in KSP factories, including
  multiple inner levels, nullable types, projections and aliased state.
- Require exact packed-consumer SSR and browser counter values; exercise
  independent SSR-only and live-browser value mutants in local/CI/release gates.
- Verify stopped/saved Activity state before process-restoration probes and
  support API26's protected background process with a guarded same-UID PID kill,
  without force-stopping the app or targeting another process.
- Bound Kotlin/TypeScript action admission with explicit overload failures,
  preserve accepted FIFO actions, isolate dispatch failure/cancellation,
  suppress late emissions, and cancel every active effect sharing an ID.
- Preserve KSP feature visibility and escaped/default-package names and
  diagnose unsupported declarations before generating invalid code.
- Use structural assertions in TypeScript TestStore, including explicit
  undefined state, and keep React selector memoization render-local with
  stable SSR hydration snapshots.
- Notify every TypeScript state listener of a committed state when an earlier
  listener cancels the dispatch; later `subscribe` and `useSyncExternalStore`
  readers kept the previous snapshot. Observing a closed TypeScript store is
  allowed and never notifies instead of throwing; `send` still rejects it.
- Read the latest Compose output handler after recomposition; complete live
  Kotlin output collectors on store close. Retain Node 20.19-compatible test
  tooling and include valid sources/declaration maps in npm tarballs.

### Changed

- A separate Multiplatform CI workflow gates Kotlin ABI and Maven artifacts,
  Android lint/APK assembly, npm package/type manifests, and platform-specific
  consumer builds alongside the existing Swift workflow.

## [6.2.0] - 2026-12-30

### Added

- The package builds with Swift 6.2 (Xcode 26.3); 6.1.0 requires
  Swift 6.3. Nothing changes on Swift 6.3 and later. Swift 6.2 cannot parse the
  module selector `InnoFlowCore::`, so there `@InnoFlow` generates
  `InnoFlowCore.CasePath` and the like, which a visible declaration named
  `InnoFlowCore` captures. It also gives macros no build configuration, so a
  phase enum or `phaseMap` with `#if` cases or rules gets the "cannot validate
  conditional" diagnostic (an error under `strictPhaseTotality: true`), and its
  Swift Testing has no issue severity, so `TestStore` prints the warnings of
  `.off(showSkippedAssertions: true)` instead of recording them. An advisory CI
  lane builds and tests the package and the canonical sample package with Swift
  6.2; the `Tools`, benchmark and consumer fixture packages still require Swift
  6.3 (`Benchmarks/Comparison`: Swift 6.4).
- Sample: the canonical sample app builds and runs with Xcode 26.3
  (Swift 6.2). Its package declared `swift-tools-version: 6.3`, so Xcode 26.3
  stopped at package resolution. It now declares 6.2, as the core package does.
- `IdentifiedArray.modify(id:_:)` mutates a stored element in place
  and returns the closure's result, or `nil` for a missing id. A write through
  `subscript(id:)` copies the element's arrays and strings on every write.
  `modify(id:_:)` copies them only while another value shares them, as the state
  a store keeps from before each action does for the first change in that
  action. A closure that changes the id stops the program. (A public addition,
  which makes 6.2.0 a minor release.)

### Fixed

- `TestStore` reports every failure through the framework that
  created it. A failed assertion made from a task that does not inherit the
  test's task-local values (a detached task, or a task created in a callback)
  went to XCTest and was dropped under Swift Testing, so the test passed. It is
  now recorded as a Swift Testing issue without a test, and the run fails.
- A scoped call no longer traps when a buffered action it reduces
  first removes the row it targets: one a non-exhaustive `receive` skips, or
  one a `send` reduces before its own action. The row was alive when the call
  began, so the call fails with a recorded issue, as a `send` whose action
  removes its own row already did: the `receive`'s state assertion fails ("no
  longer present"; a `receive` without one asserts nothing), and the `send`
  does not send its action, as a removed row's `ScopedStore` drops it. A call
  that finds no row and began without one still traps. Before its own action
  is reduced, a call reads the scope's key path only where 6.1.0 read it:
  when a `receive` begins, and on the state right before that action is
  reduced. Only a `send` that finds its row missing there, where 6.1.0
  trapped, also reads the state it began with. The row is the one with the
  scope's id on that state, as in 6.1.0: a `send` applies to a row that a
  buffered action added, a row that buffered or skipped actions removed and
  put back with the same id is the row the call applies to, and a key path
  that cannot be read on every state, such as `\.child!` or `\.child!.rows`,
  need not be readable in between, so buffered actions may open the child, or
  close and reopen it, before the call's own action.
- The state `Diff:` section points at the field that differs. Two
  unequal `Data` values printed only their storage addresses (`blob.pointer`),
  and equal ones in separate storage added that line too; `Data` now reports
  its first differing byte, also in a `@BindableField`, which reflects the
  value it stores. A class field produced no Diff section at all; it
  is now compared by its stored properties. An object both states share is not
  walked, and a pair of objects is compared again only from a shorter path,
  which reaches further before the depth limit, so shared or cyclic object
  graphs stay cheap and a difference that several paths reach is listed once;
  children with the same label stay separate differences. The walk keeps its
  own stack, so a deep state does not overflow the thread's stack.
  Like the full dumps after it, the diff prints state values, now with
  class fields and `Data` bytes: keep secrets out of test state, or pass
  `diffLineLimit: 0` to drop the diff. `Duration` and other values whose
  stored properties are private encodings show their description. Values equal
  by `==` add no line, values that differ but print the same still get one,
  which says that they render identically only where their descriptions are
  equal, and a diff cut at the line limit ends with a line that says so.
- A phase-managed feature no longer has to rebuild its `PhaseMap`
  for every action. `@InnoFlow(phaseManaged: true)` applies `Self.phaseMap` per
  action, and every guide declared it as a computed `static var`, which builds
  a new map each time: about 45 µs per action for a 4-phase map and 2 ms for a
  64-phase map in a release build, against under 1 µs to apply an existing one.
  `PhaseMap` is now `Sendable`, so `static let phaseMap = ...` compiles in the
  Swift 6 language mode, and the guides and samples use it. The skill consumer
  keeps the computed `static var`: it builds against the published 6.0.2, whose
  `PhaseMap` is not `Sendable`.
  The `PhaseMap` documentation, which sat on `PhaseMapViolation` and cited a
  test that does not exist, is moved to `PhaseMap` and states the cost.
- Reading `id` of a single-scope `ScopedStore` whose child state is
  `Identifiable` (for example one presented with `.sheet(item:)`) trapped,
  because only collection rows store an ID. It now returns the child state's
  current `id`; a collection row scoped with an ID of another type still traps.
- Docs: the user guide said a `SelectedStore` refreshes a view only
  when the selected value changes, and showed closure-based selections created
  in a view body. Creating one there reads the parent's state, so that body is
  invalidated by any change (contract 16). The guide now says so and tells the
  reader to hold the selection; key-path selections are unaffected.
- `PhaseMap.validationReport(expectedTriggersByPhase:)` lists
  missing triggers in a stable order. It followed the dictionary's iteration
  order, so `missingTriggers` and the `PhaseMapValidationError` message
  differed from one process to the next. Source phases are now ordered by their
  description (ties by their reflection), and the triggers of a phase keep the
  order given. Phases that print alike both ways, such as a case whose payload
  hides its value in its description, are ordered by their stored values as
  `dump` prints them; phases that read the same there too, or whose stored
  values print in hash order, keep no particular order among themselves.
- The signpost adapters of `StoreInstrumentation`,
  `PhaseMapDiagnostics` and `PhaseValidationDiagnostics` mark the payloads you
  opt into public: action payloads (`includeActions`, `includeActionPayload`),
  cancellation identifiers (`includeCancellationIDs`) and phase information
  (`includePhaseInfo`). They interpolated without a privacy argument, so
  OSLog's default hid them, and an opted-in payload appeared as `<private>` in
  captured traces. Every other value keeps its 6.1.0 privacy: counters and
  flags stay public, while tokens, error types, drop reasons, sequence numbers
  rendered as text, error descriptions (also with `includeErrorPayload`, as in
  the `osLog` adapter) and the phase values of
  `PhaseMapDiagnostics.signpost(...)`, which can carry associated values, stay
  private. Values not opted into still render as `<redacted>`. A test checks
  that every logger and signposter interpolation in the adapter sources
  declares its privacy and that a signpost publishes nothing else.
- Docs: the `onChange(of:)` and `phaseMap(_:)` documentation says
  that `onChange` compares only the reducer it wraps, so it does not see the
  transitions of a phase map applied outside it, or outside `body` under
  `phaseManaged: true`; a test locks this. The `ForEachIdentifiedReducer`
  comment said that a row action changing its element's id could move the
  element; in fact `IdentifiedArray[id:]` ignores that write, so the action's
  state change is lost and only its effects run.
- The phase totality check of `@InnoFlow` reads every spelling of
  `From` and `On`. A rule written `From<…>(…)`, `From.init(…)` or
  `InnoFlowCore.From(…)` was not read, so a phase referenced only by such a
  rule was reported as never referenced, a warning that is an error under
  `strictPhaseTotality: true`. The macro now reads these calls as it reads
  `Scope`; a phase that no rule references is still reported.
- The `@InnoFlow` phase totality check now checks the enum the static
  `phaseMap` is typed over. A map typed `PhaseMap<State, Action, State.Sync>`
  next to an unrelated nested `Phase` reported every `Phase` case as never
  referenced (an error under `strictPhaseTotality: true`). The macro reads the
  phase type from the map's annotation (also behind a typealias the feature
  declares) or from its initializer's generic arguments or key path, and checks
  that enum when the feature declares it. When the type cannot be resolved, the
  warning reports nothing and strict mode checks the nested `Phase` as before.
  Within 6.x, no declaration 6.0.x accepted gains a diagnostic (contract 11).
- `@InnoFlow` no longer rejects every helper named
  `reduce(into:action:)` as an explicit reducer. It looked only at the name and
  argument labels, so a static helper or an overload taking other types was
  rejected too. Only an instance method that takes the feature's own `inout
  State` and `Action` is an explicit reducer (contract 2), and it is still
  rejected; next to any other such function the macro adds its synthesized
  witness. An instance method over the feature's `inout State` and `Action`,
  also when they are spelled through typealiases the feature declares, is still
  rejected with the explicit-reduce error and its Fix-It. So is one that
  writes a type in parentheses (`inout (State)`), or, where the feature
  declares `State` or `Action` itself as a typealias, as a feature over
  shared types does (`typealias State = Model`), as the type the typealias
  stands for (`inout Model`). A method whose state or action is a generic
  parameter of its own (`func reduce<Model>(into state: inout Model, …)`) is a
  helper whatever the parameter is called. A typealias declared outside the
  feature is invisible to the macro, so the compiler reports the redeclaration
  of the synthesized witness instead.
- The optional-payload warning of `@InnoFlow` is decided from the
  syntax tree. It matched the end of the payload's spelling, so it also warned
  for a closure that returns an optional, a container of `.Optional<…>` and
  another module's type named `Optional`. It now warns only when the payload
  itself is optional, in the spellings 6.0.x warned for, so no declaration
  gains a warning (`(Int?)` stays silent in 6.x).
- The `@InnoFlow` Fix-Its keep what precedes the declaration they
  rewrite. The `BindableProperty` Fix-It removed the line break, indentation
  and doc comment before the property and joined it to the previous line, and
  the explicit-`reduce` Fix-It dropped access levels such as `public` and
  attributes. The access level now moves to `body`, and, as `innoflow-migrate`
  does, no Fix-It is offered for a method with attributes or other modifiers
  (the error stays). Both Fix-Its dropped more, in 6.1.0 as well, and now
  keep it: the `BindableProperty` Fix-It keeps the property's observers (a
  `didSet` behind `= BindableProperty(1)` was rewritten away), and the
  explicit-`reduce` Fix-It keeps a comment behind the opening brace of the
  method body or in front of its closing one.
  Where the `BindableProperty` rewrite would still lose a comment, inside the
  `BindableProperty(…)` call it unwraps or in the type annotation, and for a
  computed property, the warning stays without a Fix-It. It also stays without
  one where an observer reads the property or the value it is handed
  (`oldValue.value`): the rewrite turns both into the wrapped value and leaves
  the observer's code as it is.
- A synthesized `Output` case path compiles when a payload label is
  `self`, `` `inout` `` or a declaration keyword such as `init`, `class` or
  `func`, and when `Output` declares its own `Void` type. A `self` label read
  the whole tuple instead of its element, a keyword label did not parse in the
  generated value type, `inout`, the one label that generated code has to
  escape, lost its backticks, and a nested `Void` replaced the value type of
  payload-free cases.
  Elements are now read by position, keyword labels are escaped in the value
  type and a payload-free case's value type is written `()`; the paths' types
  are unchanged. `MacroAcceptedShapeTests` compiles these declarations and the
  phase rule and `reduce` helper shapes above. The macro target now also uses
  swift-syntax's `SwiftParser`, which every supported swift-syntax version
  provides.
- An effect ID cancellation (such as `.cancel`, `cancelInFlight:
  true` or a newer debounce request) no longer visits every effect, pending
  debounce and throttle window alive in the store. The cancellation registry,
  pending debounces and throttle windows are indexed by the IDs their work
  carries, so a cancellation no longer costs more as work under other IDs grows.
  Results, order and the throttle fallback rules are unchanged. A throttle
  window that carries none of the cancelled IDs is left as it is, including the
  trailing requests it retains that can no longer proceed (for example because
  their dispatch was cancelled). The window never fires or falls back to those
  requests, and drops them when a cancellation of an ID it carries reaches it,
  when it takes a new trailing request, or when it ends. Before, every ID
  cancellation also dropped them from every window, so a window's behavior
  depended on cancellations of IDs it does not carry. For example, a request
  joining later could lose the awaited completion it inherits from them. Closing
  an optional child lifetime that contains another one cancelled the inner
  lifetime's ID first. That dropped the outer lifetime's superseded throttle
  requests before the outer lifetime's own cancellation could release them.
  Their `FlowTask`s then waited for the window to end instead of finishing at
  once. `TestStore` applies ID cancellations to windows the same way.
- Work after an awaited trailing throttle request (such as the next
  step of a `concatenate`) could continue before the work its window fired had
  returned. A window keeps a bounded number of trailing requests. Once it pushed
  an awaited request out, only the requests that followed carried that request's
  wait. When all of them had left the window (removed by an ID cancellation, or
  dropped because their dispatch was cancelled), the window ran a later
  request's work without awaiting it. A window now keeps the wait for every
  awaiting frame it still holds, whichever requests carry it. 6.1.0 had this
  defect; `TestStore` had it too and is fixed the same way.
- Registering an effect with its dispatch no longer prunes the
  dispatch's earlier effects on every registration. Released entries are pruned
  once the list has doubled, so a dispatch that starts many effects no longer
  takes quadratic time.
- Removing an element of a collection no longer traps a debug build
  whose row view shows the row's state. A state read of a projection —
  `ScopedStore.state`, a dynamic member, `requireAlive()`, a `SelectedStore`
  dynamic member or `requireAlive()` — recorded an Observation access on the
  projection's liveness, so the removal invalidated the removed row's body,
  SwiftUI evaluated it once more after the list body had dropped the row, and
  that read reached the stale-read `assertionFailure`. A state read now
  observes only the value; the removal notifies liveness readers (`isAlive`,
  `optionalState`, `optionalValue`) as before. A SwiftUI binding made from a
  `ScopedStore`, which a control reads while SwiftUI removes it, returns the
  last snapshot instead of asserting. Releasing the store likewise no longer
  notifies a reader of a single scope's or a selection's state.
- A collection row whose element is removed no longer traps a debug
  build when SwiftUI evaluates the row's body after dropping the row and that
  body reads the row through `state`, a dynamic member, or a dynamic member of
  a selection created on the row, whatever invalidated the body: the row's own
  value, another selection, `@State` or the environment. A row that was read
  in one of these ways while it was alive answers `state` and dynamic-member
  reads with its last snapshot from then on, and every selection created on
  it, also one the body creates after the removal, answers dynamic-member
  reads with its last value. A row without such a read before its removal (one
  read only through `optionalState`, `optionalValue`, `isAlive` or
  `requireAlive()`, or not at all) keeps the stale-read diagnostic for itself
  and its selections. `optionalState` and `optionalValue` return `nil`, and
  `requireAlive()` of the row or of a selection still traps.
- A row view that holds a selection created on its row, and not the
  row, no longer stops a debug build when SwiftUI evaluates its body after the
  row's removal. The store drops a row with its element, so the row object was
  gone while the view still held the selection, the rule above had no row left
  to ask, and the read reached the parent-released `assertionFailure`. A
  selection now keeps what its row said about stale reads and answers
  dynamic-member reads with its last value while the row's store is alive. A
  selection of a row that no view read keeps the diagnostic, and so does
  every selection once the store is released. 6.1.0 stopped a debug build in
  both shapes.
- A send through a removed collection row, from its `onDisappear` or
  a control's binding setter, no longer traps a debug build. It returns a
  finished task, reaches no reducer, and is reported through `didDropAction`
  with `.missingChildState`.
- A key-path selection that was read once and whose value never
  changes no longer keeps its key path evaluated for the life of its owner. The
  owner asks its readers once, at growing intervals, with a notification that
  carries no value change, and releases the selection unless a reader reads it
  again.
- The first `scope(collection:)` of a large collection, and creating
  many selections at once, no longer take quadratic time. The projection
  registry compacted every entry at each 64th registration; it now waits for as
  many registrations as the last compaction left entries (at least 64), so
  registering n projections costs O(n) in total, while the entries of released
  projections stay bounded.
- A view body that calls `scope(collection:)` is no longer evaluated
  again by every action. The call read the whole parent state; it now depends
  only on the collection's structure (ids, their order and their number) — each
  row already reports its own element's value — and on the parent state only
  while the collection is empty. The evaluation that creates the rows still
  reads the parent state, so the next action evaluates that body once more.
  Repeating the call without a structural change
  returns the same rows without reading the collection, instead of costing
  O(n). A collection that is scoped through more than one action path or child
  type keeps the 6.1.0 behavior: the store retains one row family per key
  path, a scope through another signature replaces it, and the replaced rows
  that no caller kept are released without a notification. A body whose rows
  were replaced is therefore evaluated again after the next action, and from
  the first replacement until the store retains no row of the key path every
  body that scopes it is evaluated again by every action.
- A store that scopes collections at ever new key paths, such as one
  per section through an identity subscript, no longer keeps a row family and a
  structure signal for each of them; a key path keeps them only while it has
  rows.
- Lifting, rebuilding and releasing a deeply nested effect no longer
  overflows the stack. An effect folded in one child at a time
  (`effects.reduce(.none) { .merge($0, $1) }`) nests a level per child, and
  `map` (which every `Scope`, `IfLet`, `IfCaseLet` and `ForEach` lift calls),
  `mapOutput` and the release of the tree each took a native stack frame per
  level: a fold of about 1,800 `.send` effects lifted through `Scope` crashed a
  debug build on the main thread (about 10,000 in a release build), and
  releasing a fold of about 30,000 crashed any build. A deeply nested tree is
  now rebuilt and released with a worklist on the heap, into the same tree as
  before, node for node, with its values transformed in the same order; shallow
  trees keep the recursive paths. The pass that accepts the cancellation a
  reducer requests in the reduction turn, and the preparation of optional-child
  lifetimes, walk a tree nested 32 or more levels deep with an explicit stack
  too: in Store and TestStore both accept the same cancellations in the same
  order, leave the same work to admission and prepare the same tree.
- A deeply nested effect whose cancellation ID is cancelled before
  the interpreter reaches it no longer overflows the stack. The interpreter
  skips such an effect — `fold.cancellable(id)`, `fold.debounce(id, for:)` or
  `fold.throttle(id, for:)` whose ID a later action of the same turn cancels,
  a second `cancelInFlight: true` request, or
  `.concatenate(.cancel(id), fold.cancellable(id))` — and searched the skipped
  tree for work a cancellation would stop with a call per level: a fold of
  about 8,000 effects crashed a debug build and one of about 20,000 a release
  build. The search now keeps its worklist on the heap. 6.1.0 had this defect.
- Folding in, one at a time, effects that carry distinct
  cancellation identifiers no longer takes time quadratic in their number:
  every step copied the identifiers of all the effects folded before it (about
  two seconds for 4,000 effects in a release build, 13 ms now). The identifiers
  are collected once, when the runtime reads them at dispatch, and building or
  lifting an effect allocates no identifier set.
- Accepting, in the reduction turn, the cancellation that a deep
  `merge` fold requests no longer walks everything below each level again.
  Wherever the fold nests its earlier effects, and however many cancellation
  identifiers it holds, the time is proportional to the depth instead of its
  square. A fold nesting them in a later branch with new identifiers at every
  level took 12.6 s at 4,000 levels in a release build and now takes 0.1 s. The
  pass keeps no copy of the identifiers per level. Which cancellations are
  accepted, their order, and what is left to admission are unchanged.
- A `.cancel` that a `TestStore` runs deep inside a `merge` fold now
  checks whether it covers a buffered value before comparing delivery order. A
  deep fold that sends and cancels no longer takes time cubic in its depth; it
  took 122 s at 3,200 levels. The values withdrawn are unchanged.
- `TestStore` now buffers and reduces the actions of a deep effect in
  time linear in their number. A chain of 4,000 concatenated sends took 12.4 s
  in a debug build, 12.1 s of it in one MainActor job; it now takes about 0.2 s,
  with no MainActor job longer than about 0.1 s. A deep `merge` fold no longer
  pays, at every level, time in proportion to its depth (1,000 levels: 1.4 s,
  now 0.27 s). Which values a test store buffers, and their order, are
  unchanged.
- `merge` and `concatenate` recommend passing many effects in one
  call instead of folding them, and the leading-only `throttle(_:for:)` says
  that the request opening a window keeps its dispatch's `FlowTask` open until
  the window ends, as the leading/trailing overload already did.
- Sample: opening "List + Detail + Pagination" from the sample hub
  works. The demo wrapped itself in a second `NavigationStack`: a tap did not
  open it, and no other hub link opened until the app was relaunched. The demo
  now uses the hub's stack, and a UI test opens it from the hub. 6.0.2 and 6.1.0
  have the same sample code.
- Sample: the Authentication Flow demo accepts corrected credentials
  after a failed sign-in. "Sign In" stayed enabled in the `failed` phase, but the
  phase map declared only `retry` and `dismissError` from it, so a successful
  sign-in cleared the error and left the phase at `failed` without showing the
  session. The map now declares `submitCredentials` from `failed`, and the button
  is disabled once the user is signed in. 6.0.2 and 6.1.0 have the same sample
  code.
- Sample: the agent instructions of the sample folder (`CLAUDE.md`
  and the Copilot file) describe the sample and point to the repository's
  authoring rules. They were a generic app template that told an agent to write
  features without reducers.
- `binding.animation(_:)` and `binding.transaction(_:)` take effect
  on the bindings of `Store.binding`, `ScopedStore.binding` and
  `Store.presentationBinding`. Their setters took only the new value and so
  dropped the binding's transaction: a write through
  `store.binding(\.$step, to: Feature.Action.setStep).animation(.default)`
  changed the state without an animation. The setters now send their action
  inside the binding's transaction. A write made while the store drains its
  action queue is queued and reduced after that transaction has ended, so the
  binding's transaction does not apply to it: it is reduced inside the
  transaction of the send that started the drain, and is animated only when
  that one is. A write inside `withAnimation` was
  animated before and still is; a write without a transaction is unchanged.
  6.1.0 had this defect.
- Sample: the offline-first demo runs one save at a time. A save
  cancelled the one in flight and so dropped its answer, although the server
  may already have applied it: typing the saved title back during a save was
  never saved, and a rejected save that had superseded another rolled back to
  a title the server no longer held. A save requested during another now
  starts when that one is confirmed or rejected, and a rollback restores the
  title the server holds.
- Sample: the websocket demo keeps text typed during a send, even if the
  user restores the same text or changes only its surrounding spaces, sends
  a message once when Send is tapped twice, and drops a pending send when its
  connection ends or the adapter replaces it, so a late answer no longer
  changes the transcript after Disconnect.
- Sample: the orchestration demo's button always says "Start
  Sync"; it said "Restart Sync" during a sync, although the lane ignores a
  request made while one runs. The form validation demo submits the trimmed
  values it validated. The list-detail demo no longer names a `Store`
  `scope(collection:id:action:)`, which does not exist, and the sample's
  guides state its deployment target, iOS 18.4, where they said iOS 18.
- Docs: `MIGRATION.md` lists the changes since 6.1.0 that were
  only in this file: the stored `static let phaseMap` and the warnings the
  6.1.0 workarounds now get, state reads that no longer observe liveness, a
  send through a removed row, what a body that scopes a collection depends
  on, the throttle window rules and the fields a state diff prints. The DocC
  overview, getting-started and visionOS articles and the architecture
  contract promised selective invalidation for `select(dependingOn:)` and
  `select(dependingOnAll:)` without saying that it needs a held handle; a
  view body that creates the selection is invalidated by any state change,
  as the user guide says.
- Docs: two limits of `InnoFlowTesting`, which 6.1.0 has too, are
  stated in the architecture contract and the sources. A `TestStore` follows
  an effect's walk past the actions it buffers, so a step of the walk that
  requests a cancellation runs although a `Store`, which reduces a delivered
  action before the walk goes on, skips the step when that action's reducer
  cancels an ID the step is under: in
  `.concatenate(.send(.stop), .cancel(b).cancellable(a), .send(.next).cancellable(b))`
  with `.stop` returning `.cancel(a)`, a `Store` reduces `.next` and a test
  never receives it. The assertion helpers that take no store
  (`assertCasePathExtracts`, `assertPhaseMapCovers`, `assertValidGraph`,
  `assertPhaseCoverage`) report through Swift Testing only from a task that
  inherits the test's task-local values; from a detached task their failure
  goes to XCTest, which a Swift Testing run does not count as one.
- A `TestStore` failure that no call site led to names the test that
  created the store when it is reported from a task that does not inherit the
  test's task-local values. A scenario or exploration step without call-site
  parameters, run in a detached task before any assertion on its store, was
  recorded at a line of `InnoFlowTesting`: the running test cannot be observed
  there, and the store had recorded only which framework owns it. The store
  now also records where its test is declared. 6.1.0 sent such a failure to
  XCTest, where a Swift Testing run dropped it.
- The `Diff:` line of a set or a dictionary whose elements differ only
  in what their descriptions hide prints both sides in one order and says
  that they render identically. Each side was printed in its own iteration
  order, so the line read as a difference of order between two unordered
  collections. The ordering also applies to sets and dictionaries nested
  in one another, in arrays or in optionals. 6.1.0 printed no line for such a pair.
- A key-path selection read again inside its change callback stays observed
  through quiet refreshes. A row first read during its removal callback while
  still alive also keeps its last snapshot for subsequent view reads.
- A variadic action parameter makes a method a helper, including when its
  element type is a feature-local alias. The explicit reducer Fix-It keeps
  leading comments once, including block comments and CRLF doc comments.
- TestStore prints the same failure location as Swift Testing in the debug
  console and remembers a successful empty-buffer assertion for later replay
  diagnostics. A reference cycle no longer crowds the changed field out of
  a one-line state diff.
- The Fix-It of the explicit `reduce(into:action:)` error is no longer
  offered for a method with generic parameters or a `where` clause of its own,
  or with a parameter that has a default value or an attribute. `body` has no
  place for them, so the repair dropped them and the statements it moved could
  stop compiling. `innoflow-migrate` already left such a method to its author.
  The error is unchanged; 6.1.0 offered the same repair.

### Changed

- A drop report (from `IfLet`/`IfCaseLet`, and now
  `ForEachReducer`/`ForEachIdentifiedReducer`) is recorded with `didDropAction`
  while the store handles the action, before any work of its effect, and leaves
  the effect before the store classifies it. An effect beside it, as in
  `.merge(.send(x), report)`, is handled as if the report were `.none`: `x` is
  reduced with the action, where 6.1.0 reduced it in a later MainActor job. The
  report is now recorded before a sibling `.send` declared ahead of it is
  emitted. A report inside a `debounce` or `throttle`, behind a `.run` in a
  `concatenate`, or in a dispatch cancelled before its walk is recorded at once;
  6.1.0 recorded such a report later or not at all. The event keeps the
  cancellation ID 6.1.0 recorded: that of the innermost `cancellable`,
  `debounce` or `throttle` around the report, or of the optional-child lifetime
  that owns it. `TestStore` delivers in the same order. `ForEachReducer` and
  `ForEachIdentifiedReducer` report a row action whose row is gone with reason
  `.missingChildState`, without an assertion, instead of dropping it silently:
  their `reduce` returns the report, an effect whose `isNone` is `false`, where
  6.1.0 returned `.none`.
- The documentation of `FlowTask.finish()` and
  `OutputFlowTask.finish()` states that cancelling the task that awaits
  `finish()` cancels the dispatch.
- Docs: the user guide covers more of the runtime's behavior.
  Cancelling the task that awaits `finish()` cancels the dispatch (the seven
  READMEs say so too), and a task that is already cancelled cancels it when it
  calls `finish()`. A throttle window keeps the `FlowTask` of every request it
  holds open until the window ends, with the leading-only `throttle(_:for:)` as
  well. Many effects go to `.merge` or `.concatenate` as one array instead of a
  pairwise fold. Inside `CombineReducers`, `IfLet` comes before a parent
  `Reduce` that sets the child to `nil`; the guide also describes the
  `onMissing:` policy and the report of a `ForEach` row action whose row
  is gone. An `onChange(of:)` inside a `phaseManaged: true` body does not see
  phase-map transitions (also in `PHASE_DRIVEN_MODELING.md` and the DocC
  catalog).
- Docs: the user guide and the seven READMEs say how to declare a
  feature in a target built in the Swift 6 language mode with
  `.defaultIsolation(MainActor.self)`: as `@InnoFlow nonisolated struct
  Feature`, since otherwise the nested `State`, `Action` and `Phase` are main
  actor-isolated and `Scope`, `IfLet`, `onChange(of:)` and `static let
  phaseMap` do not compile. The `DefaultIsolationConsumer` fixture builds that
  shape with warnings as errors, with default isolation alone and with the
  approachable concurrency upcoming feature, and checks that an unmarked
  feature is rejected; Principle Gates builds it as an independent consumer.
- Docs: the READMEs, the user guide, DocC, the architecture
  contract, the phase modeling guide, the release notes, the release process
  and the migration notes name 6.1.0 as the release tagged at `f887c27`,
  instead of calling it an untagged candidate. The hosted documentation
  follows main, so each behavior merged after the tag is marked *Since 6.2.0*
  together with what 6.1.0 does instead: the stored `static let phaseMap` of
  the examples, which 6.1.0 rejects in the Swift 6 language mode because its
  `PhaseMap` is not `Sendable`, `IdentifiedArray.modify(id:_:)`, removed
  collection rows, selection notifications without a value change, the phase
  enum the totality check reads, `ForEachReducer` drop reports, the `TestStore`
  diff and failure channel, and signpost privacy. The migration notes move the
  selection notifications out of the 6.1.0 section into the 6.2.0 section
  with the other changes that can need test or source updates.
- Docs: 6.1.0 was published on 2026-12-24, so `STABLE_VERSION`,
  the README provenance and the release, migration, user and contributor
  documents name it as the published stable release. The API compatibility
  gate compares
  with 6.1.0: `docs/contracts/api-breakage-allowlist.json` lists the six
  package-access diagnostics of changes merged after the tag instead of those
  against 6.0.2.
- Every wall-clock deadline that a package test states as a failure backstop
  now follows `INNOFLOW_TEST_WAIT_SCALE`. 46 deadlines bypassed it, among them
  the one-second `receive` in `RuntimeConsistencyTests` that failed the
  documented `--parallel` run under load. Two effect-timing wait helpers also
  computed their own deadlines. All of these now go through
  `scaledTestDeadline(_:)`, or through `consistencyWaitScale` in the suite that
  also compiles without the support module. What the tests assert is unchanged.
  `scripts/check-testing-contracts.py` rejects a duration literal
  (`.seconds(1)`, `.milliseconds(50)` and the like, or `.now() + 10`) in a
  `timeout:`, `effectTimeout:` or `waitTimeout:` argument or parameter default,
  in a declaration whose name contains `deadline` or `timeout`, and in an
  instant computed from `now`, unless the expression scales it through
  `scaledTestDeadline(_:)`, `testWaitScale` or `consistencyWaitScale`. It also
  accepts a value passed as the `timeout:` of a repository wait helper that
  scales it (the script checks every definition of those helpers), and a value
  a reviewed list names as one the test depends on (31 sites, each with its
  reason). A deadline written in another form is not checked. Its selftest adds
  13 rejected and 7 accepted controls.
- CI runs the documentation link check and the seven-language parity check
  for every pull request, in the always-run policy job. A pull request that
  changed only prose skipped Principle Gates, the only job that ran them, so a
  dead relative link or a parity contract change was evaluated green and broke
  main's Principle Gates after the merge.
- The advisory Swift 6.2 lane also runs the canonical sample package's tests and
  starts for a change to the sample. `check-ci-efficiency.rb` pins both. The
  script that compiled the Swift examples of the sample's former agent
  instructions is removed with them.

## [6.1.0] - 2026-12-16

### Added

- `ManualTestClock` waits are bounded and throw `ManualTestClock.WaitTimeout`
  naming what was awaited and what the clock observed, instead of suspending
  a test whose effect never sleeps. A call without `timeout:` uses the
  clock's own `waitTimeout`: `ManualTestClock.defaultWaitTimeout` (ten
  seconds), or the value given to the new `ManualTestClock(waitTimeout:)`.
  Each wait has an overload with an explicit `timeout:`. A deadline above one
  day is clamped to one day, and `waitTimeout` and `WaitTimeout.timeout`
  report the clamped deadline.
- `ManualTestClock.advance(by:inStepsOf:onceSleepersReach:)` (and its
  `timeout:` overload) drives periodic effects deterministically. The count
  is a threshold for the whole clock: pass the total number of sleepers that
  must be parked before time may move. A zero duration still waits for the
  threshold once. `advance(by:)` keeps its single-jump behavior.
- `TestStoreDefaults.effectTimeout` is the default `TestStore` deadline. It
  stays one second and can be raised for a whole process with
  `INNOFLOW_TESTSTORE_EFFECT_TIMEOUT=<seconds>`, so a saturated machine or a
  parallel run does not fail correct tests on a one-second backstop.
  Whitespace around the value is ignored and an empty value counts as unset.
  A value above one day is clamped to one day, and a value that is not a
  positive number keeps the one-second default; either way the process says
  so once on standard error instead of trapping or silently using another
  deadline. `TestStoreDefaults.effectTimeoutEnvironmentKey` names the
  variable. An explicit `TestStore(effectTimeout:)` above one day is clamped
  the same way; in 6.0.x an extreme value such as `.seconds(Int64.max)`
  trapped at the first wait.
- `@InnoFlow` accepts a feature that states `Reducer` conformance itself. A
  feature whose module sees another top-level `Reducer`, which 6.0.x could
  not compile, declares `struct Feature: InnoFlow.Reducer`.
- `Action` path synthesis follows the declaration site like `Output`: cases
  inside `#if`, cases carrying `@available`, and payloads written
  `_ name: Payload` synthesize paths; a case that is unavailable everywhere
  synthesizes none. Cases that redeclare each other in separate `#if`
  clauses each keep their helper inside their own clause. A copied
  `@available` drops `renamed:`, which names the case's constructor, and keeps
  every string literal exactly, including a multi-line `message:`.
  `os(xrOS)` and `os(visionOS)`, and `targetEnvironment(macabi)` and
  `targetEnvironment(macCatalyst)`, are the same condition. The macro adds no
  warning for a declaration 6.0.x accepted without one: an unsupported case
  shape inside `#if` is still skipped silently, and a `_ name: T?` payload is
  synthesized without the optional-payload warning.
- `Output` payloads written `_ name: Payload` synthesize like unlabeled
  payloads, alone and inside a multi-payload tuple. They previously warned
  (`OutputPathUnsupportedLocalBinding`) and produced no path.

### Changed

- Effect bookkeeping for run tasks moved from a separate actor onto the
  MainActor, next to the rest of the Store's effect state. Cancellation is
  now one synchronous step, an emission needs one MainActor hop instead of an
  actor hop plus a MainActor hop, `checkCancellation()` and
  `isCancellationRequested()` no longer leave the run's task, and
  `Store.deinit` cancels in-flight tasks synchronously. On the local
  benchmark a run effect that emits one action dropped from 143 µs to 117 µs
  and a `cancelInFlight` replacement from 199 µs to 162 µs.
- Removed the start gates in front of `Store` run and composite tasks, the
  unused deferred-mapping effect operation, and the driver branches for
  awaited composition that the interpreter never selected. `TestStore` keeps
  its own start gate in front of run tasks.
- A canonical `static let`/`static var` `<name>CasePath` (or `<name>ActionPath`
  for an `id:action:` case) declared in the `Action` body now takes precedence
  over synthesis for every case shape, as it already did for `Output`. 6.0.x
  rejected such a path next to a synthesizable case as a collision with the
  generated one. A manual path in a narrower `#if` than its case leaves the
  helper synthesized under the complementary condition.
- A throttle window fires the newest trailing request that can still proceed.
  When the newest request is cancelled — through its dispatch or through an
  ID only it carries — the window falls back to the newest request it
  retains that can still proceed (the window keeps the newest request and up
  to seven it replaced) instead of firing nothing, and keeps its timer. A
  request an ID cancellation removed
  no longer holds its dispatch, which finishes once its own work is done; a
  leading opener another request superseded as owner, and a request past the
  bound, still hold their dispatches until the window ends, as in 6.0.x, and
  a window now ends when its timer fires (see Fixed). Before, an ID
  cancellation always reset the window, and the outcome of a dispatch cancellation depended on
  whether the cancelled dispatch's effect had been interpreted yet. In a
  `TestStore`, as in a `Store`, only the IDs of the request the window fires
  can stop the work it fires; cancelling an ID that only a cancelled newer
  request carried does not stop it.
- A `Store` starts an interpreter that waited for the one before it in the
  MainActor job queued when that one finishes. A `Store` walks the effects
  it interprets one at a time, in the order it created their interpreter
  tasks. An interpreter whose task ran while an earlier walk was suspended —
  a throttle reading its clock, a scheduled run waiting for admission —
  awaited the earlier task and came back to the MainActor through the
  global executor, so jobs queued after the earlier walk finished could run
  before it, depending on load. The `Store` now creates the task that walks
  the waiting effect at the end of the job in which the earlier walk
  finishes: the walk starts behind every job queued before that point and
  ahead of every job queued after it. That task carries the priority of the
  interpreter task created with the effect, and the task-local values of
  the interpreter that started it, which the code that sent an earlier
  action set, instead of those of the code that sent this action. An
  interpreter that does not have to wait is unchanged, and where a
  suspended walk resumes still depends on the executor.
- `TestStore` keeps buffered actions and outputs in the order a `Store`
  handles them. A plain `.send` or `.output` follow-up of a received action
  is queued right behind it, at every depth: a follow-up chain and a Scope
  delegate chain are received before the actions delivered after the
  chain's first action, and such an output before the outputs published
  after the action. A wrapped follow-up (`.cancellable`, `.animation`, …),
  which a `Store` interprets in a MainActor task it creates while it handles
  the action, is queued where that task runs: `TestStore` queues a marker
  task at the same point and starts the effect once the marker has run. The
  follow-up of an action received or sent while a run's emission was
  already on its way to the MainActor is therefore received after that
  emission, and a follow-up of a run's emission before the run's next
  emission or a `concatenate` step after a run. `send` and `receive` of an
  action whose effect a `Store` interprets let the MainActor jobs queued
  before that task run before they return. A `send` that first reduces
  buffered actions reduces the sent action before it starts the wrapped
  follow-ups of those whose interpreter task had not run when the send
  began, as a `Store` does, also when that drain suspends; before, such a
  follow-up was reduced ahead of the sent action. A value delivered while
  that drain suspends — a scheduled run waiting for admission or a throttle
  reading its clock lets queued jobs run — stays buffered behind the sent
  action, and the sent action's cancellation removes it when it covers it,
  as a `Store` drops it. `TestStore` also follows what a `Store` does when
  an interpreter walk suspends: it walks interpreted effects in the order a
  `Store` creates their tasks, starts a walk that waits for the walk before
  it in the job queued when that walk finished, where a `Store` starts it,
  and keys what a walk delivers after each suspension where a `Store`
  resumes it at the earliest, behind the MainActor jobs queued before it
  suspended, one level deeper per suspension — nested throttles, a throttle
  around a scheduled run. A send's drain defers every
  interpreted walk behind one it defers, and a throttle on the default clock
  suspends to read it, as in a `Store`. What a walk delivers after a
  suspension is reduced before a later send when its resumption point came
  before the send began, and otherwise comes behind it, as in a `Store`
  whose send comes right after the walk started. The tasks in which a
  `Store` walks the children of a `concatenate` or `merge` are followed
  too: a `concatenate`'s children are keyed where its task runs, the next
  level after the walk that starts it, and a `merge`'s children two levels
  deeper, in declaration order: the earliest point, where an optimized
  `Store` walks them (a debug build a job later) and the children race.
  Until such a task awaits other work, what it delivers comes before the
  jobs a `Store` runs after it — the leading sends of a `concatenate`, and
  a run emission's composite follow-up ahead of a later `merge` step of the
  emitting `concatenate` — and a test store takes no buffered value such a
  task can still precede while it is pending: a send's drain waits for it, and
  `receive`, `receiveOutput` and `finish()` wait within their timeout or until
  the calling task is cancelled. Before, the order, and with a cancellation
  the set of received actions and outputs, depended on when the test received
  the first action. Where the `Store` order is itself a race, such as a
  wrapped follow-up of a wrapped follow-up of a run's emission against the
  run's next emission, a test can receive either order. A `Store` hands a
  resumed walk back to the MainActor from another executor, so where it
  continues, and where a walk that waited for it then starts, depends on how
  soon that happens relative to the MainActor's other jobs; the test store
  takes the earliest point. Two exceptions can place a value before jobs a
  `Store` runs first: positions more than sixteen interpreter jobs behind a
  delivery or send — a follow-up that deep, a composite task, or a walk that
  starts or resumes there — share the sixteenth job's position; and work a
  walk awaits or leaves to another task (a run, a timer, the children of an
  awaited `merge`), and what a composite task delivers once it awaited such
  work, delivers at its delivery, as in 6.0.x. An action the test never
  receives queues sixteen anchor markers, each a MainActor task of about 5 µs
  on the local benchmark; an action the test receives as it arrives queues
  one.
- In a non-exhaustive `TestStore`, `receiveOutput` no longer skips a
  buffered output that a `Store` publishes after the expected one: before it
  skips a buffered output that does not match, it reduces the buffered
  actions a `Store` reduced before that output; with no time left, as with a
  zero timeout, it reduces none of them and keeps that output. Before, a
  test that received outputs in the order a `Store` publishes them could
  lose the later one.
- A collection scope now refreshes only the rows a change can affect instead
  of every row on any change, and rows resolve their positions once per
  structural change instead of each scanning the collection, also when an
  observation callback scopes the collection again during the refresh pass.
  A pass classifies only the collections that had rows when it began: a
  collection that a callback scopes for the first time during the pass is
  first compared by the next pass, so its key path is never evaluated for a
  state from before it was scoped. On the local
  benchmark with 1,000 retained rows, one row update dropped from 4.0 ms to
  0.06 ms and a structural change from 297 ms to about 1 ms. Elements whose
  stored bytes are identical are treated as unchanged without calling `==`.
  The measurement uses a padding-free element; an element type with padding
  and a non-trivial member usually falls back to `==` for every element and
  gains less.
- `IdentifiedArray` implements `withContiguousStorageIfAvailable`.
- Locks use `Synchronization.Mutex` instead of `OSAllocatedUnfairLock`. The
  mutex is stored inline, so a dispatch no longer allocates a lock, and the
  runtime no longer depends on the `os` module for synchronization.
- The `OSLog` and signpost adapters of `StoreInstrumentation`,
  `PhaseMapDiagnostics` and `PhaseValidationDiagnostics` are compiled only
  where `OSLog` can be imported. Nothing changes on Apple platforms; the rest
  of `InnoFlowCore` no longer references Apple-only modules. A build on a
  non-Apple platform has not been run yet.

- Every test suite carries a `.timeLimit`, so a test that waits on an event
  that never happens fails instead of occupying its job until it is killed.
  The shared test wait helpers scale their deadlines with
  `INNOFLOW_TEST_WAIT_SCALE`. The scale ignores surrounding whitespace and is
  clamped to 1000. `scripts/check-testing-contracts.py` enforces the time
  limit for every `@Suite` in the package's test targets.
- The focused platform runtime inventory also runs
  `ProjectionLifetimeConsistencyTests` (16 deterministic selection-lifetime
  tests) on every simulator runtime; it now holds 363 test identifiers. The
  check that releasing selections of one dependency stays linear moved to
  the host-only `ProjectionReleaseScalingTests`. It measures the CPU time of
  the releasing thread instead of wall-clock time, and a second test checks
  the same for removing observers that share one dependency.
- `scripts/check-api-compatibility.sh` accepts a reviewed allowlist
  (`docs/contracts/api-breakage-allowlist.json`) for diagnostics about
  package-access declarations, which the API digester reports although no
  consumer can reach them. The validator binds each message's kind,
  qualified name and argument labels to the cited baseline `package`
  declaration or a type enclosing it, so neither a `public` declaration nor
  an unrelated `package` one can be listed, and the list is bound to one
  baseline.
- README parity requires every `from:` and `exact:` pin in the seven READMEs
  to name the release target, and the documented install manifest check
  compares the dependency's lower bound exactly.
- The release preflight's focused sanitizer checks (`tsan-focused`,
  `asan-focused`) expect 63 tests in five suites. `swift test --filter` also
  selects by source file name, so `EffectRunAdmissionCancellationTests`,
  declared in `EffectRunSchedulerTests.swift`, runs under both sanitizers.
  `scripts/check-release-evidence-policy.rb` resolves that selection and the
  Swift 6.4 run counts from the source test inventory instead of pinning
  numbers, so a suite or a test target that joins them fails the static gate
  before a release preflight.
- The release evidence output parser counts the started cases of each
  parameterized test on its own and requires them to equal the count its
  terminal event reports, and it reads a `Test case … started.` event whose
  argument holds a line break as one event. Before, a test that shares its
  display name with a parameterized test in the same run, and a parameterized
  test with a newline in an argument, failed the release preflight although
  they passed; carried-over cases could also hide a real difference. A case
  start that an event, a signal diagnostic or an event-like line interrupts
  is rejected. Required suite and test names in the evidence policy must be
  ASCII, because a receipt reads the output as bytes.
- The Debug CI job applies that parser and the `swift-6.3-toolchain` policy
  entry to the output of the host suite it has just run
  (`scripts/check-swift-test-evidence-output.rb`). A suite the release
  preflight would reject for its events, test count, run count or required
  suites now fails in the pull request. A run of selected test targets is
  checked for its events only and reported as not evaluated. The step records
  nothing and is not release evidence.
- A release preflight runtime check that fails `simctl boot` or
  `simctl bootstatus -b` deletes that simulator and creates the next one from
  the next reviewed device type, wrapping around, for at most three boots ten
  seconds apart, and reports the cause of every failed boot. It never changes
  the runtime or its OS version. A check whose command exits with a failure
  prints the end of that command's output in the job log, at most 40 lines
  of at most 500 bytes each, with workflow commands stopped meanwhile, and
  the runner carries that tail into the failure message even when a line was
  cut inside a multibyte character. The failed attempt is recorded before
  the tail is printed, and printing is best effort: a closed or unread
  standard error changes neither the record nor the exit status.
- On the `xcode-27` runner image (20261123.0387.2), the tvOS 27.0 and
  watchOS 27.0 simulator runtimes are registered twice and run from a
  disk-image fallback mount. About every ten minutes `simdiskimaged`
  remounts them as a cryptex: the runtime disappears for up to a minute and
  booted simulators shut down (actions/runner-images#14946, Apple
  191574717). The 2026-12-15 release preflight failed `runtime-tvos-27.0`
  and `runtime-watchos-27.0` this way. Before a runtime check on macOS 27,
  `scripts/hosted-release-preflight.rb` now registers every runtime on such
  a mount once, as a plain disk image from its own DMG, as the image fix in
  actions/runner-images PR 15416 does, and fails the check unless each
  build is then registered once as a ready disk image and the check's own
  runtime is available. The runtime build never changes, every command goes
  to the provisioning log, and an image without fallback mounts is left as
  it is.
- The GitHub client that the Dependabot merge coordinator, Ready and rerun
  scripts share sends a `GET` that GitHub answers with 500, 502, 503 or 504
  again after 5 and then 15 seconds, at most four times in one run of a
  script, closing the failed response first. It never resends a mutation or a
  GraphQL request.
- A failed check in a workflow `run` block stops its step with an error
  message. GitHub runs a bash step with `-e`, but Bash 3.2, the only bash on
  the macOS runners, does not stop at a failed `[[ … ]]` or `(( … ))` that
  is not the last command, and no bash stops at a failed `!` command. Ten of
  the eleven checks written that way in the release evidence, release
  preflight and tag-push workflows therefore let their step continue: the
  release evidence producer went on past a malformed preflight run ID, a ref
  other than the tag, and an existing provenance file, which it then
  overwrote. `scripts/check-workflow-shell-checks.rb` reads every bash `run`
  block of every workflow and rejects a check whose status nothing consumes,
  also at the end of a block and in a Linux job; the CI policy job and the
  static principle gates run it.
- For the same reason, checks in the bash selftests of the release and CI
  tooling could not fail their selftest; each now reports what failed and
  exits. `scripts/check-testing-contracts.py` rejects a check in a
  `scripts/*-selftest.sh` whose status nothing consumes. It reads
  here-document stubs and quoted `bash -c` scripts as shell code, and a
  check that is the status of a script, function or subshell needs
  `|| exit 1` or `|| return 1` as well.

### Fixed

- Never release a scope or token reference inside a cancellation registry
  lock. A registry scan that raced a release on another thread could run the
  deinitializer inside the lock and abort with a recursive `os_unfair_lock`.
- Accept reducer-returned cancellation in the reduction turn. A `.cancel`,
  a `cancelInFlight: true` replacement, a newer debounce request or a
  `latest` lane request used to take effect only when the root interpreter
  task ran, so an action the cancelled or replaced work had already queued
  for the MainActor could still be reduced. The turn releases the work of
  earlier effects only; the effect that issued the request is still
  interpreted in declaration order, so an earlier `concatenate` sibling of a
  `.cancel` runs before that cancel covers its own effect. A cancel that follows a
  sibling its own effect already cancelled is accepted in the turn as well,
  unless another branch of an enclosing `merge` also cancels that sibling's
  ID; it is then accepted when the interpreter reaches it. A
  `latest` request that its lane will admit is accepted completely in the
  turn: the run it replaces is reported as superseded and released even when
  the replacing dispatch is cancelled before its effect runs. Until the lane
  admits the replacement, `runLaneSnapshots()` does not list it; the
  replacement keeps the lane's identity. A `latest` request that a lane with
  another policy rejects replaces nothing. The turn decides every lane
  request it reaches against the lane state of that turn: a request the lane
  rejects completes without awaiting, so a cancellation after it is accepted
  in the turn as well, and the request is reported with that rejection even
  if the lane changed before the interpreter reached it. The lane of a
  `latest` request accepted in the turn, one it displaced or one that was
  closed, stays the open `latest` lane until the request is admitted, so a
  request with another policy is rejected as conflicting instead of taking
  the lane over. A lane request whose outcome depends on the order of
  `merge` children — another branch requests the same lane, cancels one of
  its IDs, or requests the cancellation of an ID carried by a request that
  holds its lane, without which the lane admits or rejects it differently —
  is decided by its admission, and the
  turn accepts nothing behind it in its branch; a
  `latest` request merged only with unrelated work, such as
  `.merge(.send(.loading), latestRun)`, is still accepted in the turn.
  `TestStore` applies the same rules, so these cancellations remove the same
  actions in a test as in a production store.
- `TestStore` keeps a buffered effect action or output that a cancellation
  coming after its delivery covers, as a `Store` has already reduced or
  published it: the delivering effect's own `.cancel`
  (`.concatenate(.send(a).cancellable(id), .cancel(id))`, a run under `id`
  followed by `.cancel(id)`, the same inside a `merge`), another dispatch's
  effect, or a `send` whose reduction cancels the effect of an output
  buffered before the send. A cancellation applied while the test reduces a
  received or sent action still removes the covered values a `Store` would
  have delivered after it — for a sent action, every value delivered from
  the send on — and a cancellation the test issues (`cancelEffects`,
  `cancelAllEffects`, a dispatch's `cancel()`) still removes every covered
  value, as in 6.0.x.
- Cancelling a queued serial request through its dispatch returns its queue
  capacity at once: a pending request that can no longer proceed no longer
  counts toward `maxPending` or `pendingRequestCount`. Before, the next
  request could be rejected with `queueFull` until the cancellation reached
  the scheduler.
- `StoreDiagnostics` records `cancellationRequested` for a dispatch whose
  declared work an ID cancellation released before that work was registered:
  the issuing effect's own `.cancel` interpreted before a `merge` sibling
  registered its work, a cancellation that landed while an earlier
  `concatenate` sibling was still running, or one that landed while a
  throttle request read its clock. Before, the work was skipped without a
  record.
- Release pending scheduled requests in the same turn as cancellation
  acceptance. With `StoreDiagnostics` enabled, `cancelEffects(identifiedBy:)`
  and `cancelAllEffects()` suspended between marking cancellation and
  returning lane capacity.
- Give collection scopes their own dependency key. A key-path selection
  registered after `scope(collection:action:)` on the same key path inherited
  the collection's element-identity comparison and missed identity-only
  `IdentifiedArray` replacements.
- Stop retaining key-path selections for the owner's whole lifetime. The owner
  now keeps a key-path selection from a tracked read until its notification
  (plus one more), releases selections that are never read, and stops
  evaluating a released selection: the selection retires in its
  deinitializer, on the thread that releases it, and no refresh pass that
  begins afterwards evaluates it (passes that run between a release on
  another thread and that deinitializer still can). The owner prunes its
  entry later: in a pass that finds no live observer left in its bucket or
  in which that bucket's dependency changed, in a compaction, or when the
  owner deactivates or is released. A selection
  that was never read costs nothing after it is dropped; one that was read is
  released after two further value changes. Reading `isAlive` observes the
  owner's liveness and never keeps a selection alive; its reader is notified
  when its owner — the store, or a scope — is deactivated, even after the
  selection was released. A selection whose `ScopedStore` was released first
  turns dead without a notification, as in 6.0.x. Releasing many
  selections of one dependency stays linear.
- Selecting on a `ScopedStore` whose collection element was removed, or whose
  parent store was released, returns a selection that is not alive —
  `optionalValue` is `nil` and `requireAlive()` traps. A key-path selection,
  or one with an `id:`, returns its cached handle, deactivated, while that
  handle still exists, and a new selection otherwise; a closure-based
  selection without `id:` is always new. In 6.0.x, creating a closure-based
  selection or the first key-path selection on such a `ScopedStore` trapped
  in debug builds; it now succeeds and reports the absence through the
  selection.
- Creating a key-path selection no longer records a read of the whole parent
  state, so a view that creates one in its body depends only on that
  selection. A closure-based selection still records that read, as in 6.0.x
  (one declared with `dependingOnAll:` and no dependency reads no state and
  records none): nothing keeps it alive after the body returns, and the read
  is what notifies such a view. Getting another holder's live closure-based
  selection from `select(…, id:)` records that read too; before, such a
  reader stopped updating once the holder released the selection.
- Never access projection registry storage while an observer callback runs.
  An always-refresh observer that registered another observer during a pass
  trapped with an exclusivity violation. A pass compares only under the keys
  registered when it began, so a projection that such a callback creates is
  never compared with a state from before it was created: under a new key
  it is first compared by the next pass, and under a key registered before
  it can be refreshed with the projections the key already had.
- Report `TestStore` deinitialization diagnostics under Swift Testing. The
  isolated deinitializer cannot see `Test.current`, so an omitted `finish()`
  fell through to XCTest and was silently dropped.
- Do not treat a child reducer's `.phaseMap(...)` inside `Scope`, `IfLet`,
  `IfCaseLet`, `ForEachReducer`, `ForEachIdentifiedReducer`, `optionalChild`, or
  the non-`parent:` arguments of `OptionalChildLifetime(parent:state:action:instanceID:reducer:)`
  as the phase-managed feature's own phase map, including the `Name.init(...)`
  spelling. A child hoisted into a local constant or a combinator behind a
  typealias is still read as the feature's own.
- A `TestStoreScenario` `advance` step whose sleeper threshold is never met
  records a test failure after the store's effect timeout, like `receive` and
  `finish`, and leaves the clock untouched. In 6.0.x the step waited until the
  test was cancelled or hit its time limit. The failure is reported at the
  scenario's latest assertion on the store, or at the running Swift Testing
  test when the scenario starts with that step.
- `TestStore` phase helpers — `send` and `receive` with `tracking:through:`,
  or with `through:` a `PhaseMap` — check the transition their action makes:
  from the phase right before that action is reduced to the phase right
  after. In 6.0.x they compared the phase before the call with the phase
  after it, which also spans the buffered actions a `send` reduces first and
  the actions a non-exhaustive `receive` skips. Two allowed transitions were
  then reported as one illegal transition (`idle` to `loaded` for an action
  entering `loading` followed by one entering `loaded`), also for a phase a
  `PhaseMap` owns; a transition the graph does not allow went unreported
  when the combined one was allowed or ended in the phase the call began
  in; and an exhaustive `receive` that got another action checked that
  action's transition as the expected action's. The helpers do not check the
  transitions of the actions a call reduces on the way, and check none when
  the expected action is not received.
- A dispatch cancelled while its effect waits for its turn no longer waits
  for that turn. A `Store` walks the effects it interprets one at a time; an
  effect whose turn has not come — behind a walk suspended in a throttle's
  clock read or in a scheduled run's admission — kept its dispatch open
  until that turn came, so `FlowTask.isFinished`, `FlowTask.finish()`, a
  captured output stream and the closing of a `FlowScope` waited for
  unrelated work, without bound when a custom `StoreClock` read never
  returned, although the cancelled effect walked nothing once the turn came
  (since 6.0.0). Cancelling the dispatch now drops that effect, its
  cancellation scope and its interpreter lease, and then ends the
  dispatch's hold on it before the cancellation returns, the way a pending
  scheduled request or a shared throttle window already gave up a cancelled
  dispatch. The turn itself still waits in line and walks nothing, so the
  order of the walks behind it does not change. `Store.cancelAllEffects()`,
  an effect-ID cancellation and releasing the `Store` still end such a
  dispatch when its turn comes.
- `StoreDiagnostics` records a dispatch's `cancellationRequested` before its
  `terminated`, whichever thread cancels it. A dispatch cancelled from
  another thread just as its last work ended on the main actor could
  record its termination first and then lose the cancellation request,
  which arrived for a dispatch that was no longer active (since 6.0.0). A
  dispatch whose cancellation is recorded — a dispatch of a `Store` with
  diagnostics, or of a `TestStore`, whose dispatch ledger likewise records
  the cancellation before the completion — now does not finish while its
  cancellation is being recorded: when its last work ends meanwhile, it
  finishes right after, and `FlowTask.isFinished`, `FlowTask.finish()` and
  a captured output stream report the completion only then. A `Store`
  without diagnostics records no cancellation and is unchanged.
- A throttle window no longer discards its trailing request when a request
  reads the clock after the window's deadline but before the window's timer,
  which can wake late, has fired. The window ends when its timer fires: such
  a request joins the window — as its newest trailing request, or dropped as
  an in-window leading-only request — and the timer fires the newest trailing
  request that can still proceed. Before, the late request opened a new
  window, stopped the timer without firing the pending request, and recorded
  a `throttledOrDebouncedCancellation` drop against the window opener's
  dispatch (also in 6.0.x). A window past its deadline with nothing left to
  fire is still replaced by the next request, now without a drop record.
- A dispatch whose request a throttle window holds no longer waits for work
  the window fires on behalf of another request merely because the window
  held it: when the window fires, every request's hold ends, and the fired
  request's dispatch then waits for the walk of its own effect, which
  cancelling that dispatch now stops. Before, when any request in the window
  was awaited, every dispatch the window held — a leading opener, a
  superseded trailing request — waited until the fired work returned; and
  cancelling the fired request's dispatch did not stop that walk, so when it
  awaited a throttle inside the fired effect, the window and every frame
  awaiting it stayed open until that inner window's timer fired or the work
  it fired for another request returned (both also in 6.0.x). The fired
  request's `FlowTask` now finishes once that walk has returned, no longer
  within `cancel()`. Work after an
  awaited trailing request, such as the next step of a `concatenate`, still
  waits for the fired work, also another request's, and keeps its own
  dispatch waiting, but stops waiting when its dispatch is cancelled, so a
  cancelled dispatch finishes once its own work returns. Such steps of
  several requests now continue in the order the window took the requests,
  in a `Store` and a `TestStore` alike, instead of an arbitrary order.
- `@InnoFlow` compares names by meaning: a backticked `phaseManaged:` or
  `strictPhaseTotality:` label, a backticked `@BindableField` setter case or
  field, `` @available(*, `unavailable`) `` and backticked identifiers in
  `#if` conditions behave like their plain spellings; a payload label
  `` `_` `` is spelled in generated paths. Before, a backticked
  `phaseManaged: true` left the phase map unapplied without a macro
  diagnostic (also in 6.0.x); only the compiler warned that the label need
  not be escaped.
- A `//` comment inside a multi-line `#if` condition no longer makes a
  generated path condition unparsable (`Action` and `Output`).
- Paths 6.0.x did not synthesize are left out where they would break a
  declaration 6.0.x compiled: when the name is taken in the enum (`Action`),
  when the case carries language-mode availability or `obsoleted:`, or when
  a payload is `@autoclosure`. A static property, a static function without
  parameters, a nested type or a type alias with the path's name declared
  in an extension is invisible to the macro, so it conflicts with such a
  path (see Notes).
- A static property bound in a tuple pattern, `static let (childCasePath,
  other) = …`, counts as a manual path and as a declared member. 6.0.x did
  not read the pattern, so the path it synthesized redeclared such a
  property.
- Generated code names the runtime types it uses through the module
  selector `InnoFlowCore::` (`InnoFlowCore::CasePath`,
  `InnoFlowCore::CollectionActionPath`, `InnoFlowCore::EffectTask`,
  `InnoFlowCore::ReducerEffect`), so a type of the same name visible from
  the feature no longer captures it, and a declaration named `InnoFlowCore`
  does not affect it.
- The `@InnoFlow(phaseManaged:)` DocC example declares payloads so its
  `loadedCasePath`/`failedCasePath` exist.
- Stop evaluating the key path of a released projection. In 6.0.x a
  released scope or selection stayed registered until the store pruned
  its entry — in the first pass in which its value changed, after
  evaluating it, or in a compaction — and every refresh pass evaluated
  its key path until then, so an `Array` subscript whose element the
  reducer had removed trapped. A projection now retires from its
  deinitializer, on the thread that releases it, and when it deactivates,
  and a refresh pass evaluates a bucket only while one of its observers
  is not retired, so no pass that begins after a projection retired
  evaluates its key path; passes that run between a release on another
  thread and that deinitializer still can. A row a caller still holds
  after its element was removed therefore no longer keeps its
  collection's key path evaluated either.
- `PhaseTransitionGraph.mermaidDiagram()` and `dotGraph(name:)` no longer
  depend on hash order when phases share a `String(reflecting:)`
  description, through a custom `debugDescription` for example. Such phases
  are ordered by `String(describing:)`, then by the bytes of the two
  descriptions. Phases that share both are numbered by the phases they come
  from and lead to, and phases that the transitions cannot tell apart either
  group by group (a group being the ones that transitions among them
  connect), each group by the numbering, of those tried for it, whose edges
  sort first, so the output depends only on the descriptions and the
  transitions, and the diagram and the DOT graph of one graph number its
  phases alike. Numbering the phases that share both descriptions stops
  after a fixed amount of work, counted in those phases and the transitions
  among them, and at a fixed nesting depth. While no transition leads from
  one of those phases to another, the work grows only in proportion to
  them. Where transitions connect them, as in a ring of a hundred, a chain
  of a thousand or twenty that all lead to one another, it can run out:
  the graph still exports every phase and transition, but the order of the
  phases that share both descriptions can then follow hash order, as it did
  before. A graph whose phases have distinct descriptions exports exactly
  as before.
- A failure in a `TestStoreExplorer` exploration step, or in a step of a
  scenario replayed from an exploration, is reported at the latest assertion
  the test made on the store, or at the running Swift Testing test before the
  first one, instead of at a line inside `TestStoreExplorer.swift`; an
  exploration failure's `sourceLocation` names that place. XCTest exposes
  no running test location and still sees framework coordinates. A replay
  still reproduces a failure only when it is attributed to the same kind of
  step (a send, a receive or a finish), so minimization does not keep a
  shorter sequence in which another kind of step leads to the same message.
- A `timeout:` above one day given to `TestStore` `receive`, `receiveOutput`,
  `finish` or `TestStoreDispatch.finish(timeout:)` is clamped to one day like
  the store's effect timeout, instead of trapping with "Not enough bits to
  represent the passed value".
- A failed `assertNoBufferedActions()` checkpoint reduces the action it
  reports, effects included, as a mismatched `receive` does, instead of
  dropping it, so later assertions see the state a `Store` reaches.
- A non-exhaustive `receiveOutput` with no output buffered and no time left,
  as with a zero timeout, reduces no buffered action and times out. It used to
  reduce one and time out without examining the output that reduction
  published, which stayed buffered for a later call.

### Notes

- A collection scope's key path is read while a row scoped from it has
  not retired — a row retires when its deinitializer runs, on the thread
  that released it, or when the removal of its element deactivates it;
  the store retains the active family's rows until their elements are
  removed — and the key paths enclosing an open optional child are read
  after every action. Both must stay valid for every such state, starting
  with the one the projection was created from; a positional subscript of
  a removable element traps. See docs/OPTIONAL_CHILD_LIFETIME.md and
  docs/SWIFTUI_DX_6_0.md.
- Because cancellation is delivered synchronously, a task-cancellation
  handler inside an effect operation can now run on the main thread during
  `send`, `cancelEffects` or `Store.deinit`. A handler that blocks on work the
  main thread is waiting to do deadlocks.
- A manual case path, another static property, a static function without
  parameters, a nested type or a type alias declared in an *extension* with
  a generated path's name, next to a newly synthesized shape
  (`_ name: Payload`, or a case inside `#if`), redeclares the generated
  member. See `MIGRATION.md`.
- The documentation now states behavior it contradicted, which this release
  does not change: a `send` made while the store drains its action queue is
  queued and returns before it is reduced; a base reducer that returns with
  another `PhaseMap`-owned phase than it started with loses the state value
  it changed, its effect and its output, not only the phase write, wherever
  the reduction continues (in a release build, and under `TestStore`, which
  records a test failure instead of asserting), while changes it made inside
  objects the state references remain, and a write that leaves the phase
  equal is not detected;
  a resolution to the source phase follows the rule's
  `selfTransitionPolicy` whether or not its targets list that phase;
  `IfLet` and `IfCaseLet` report a missing child to `didDropAction` only
  under `.assertOnly`, and `ForEachReducer`, `ForEachIdentifiedReducer` and
  `optionalChild` never do; `outputWithoutSubscribers` also counts
  capture-only and cancellation-suppressed outputs; and `.off` `finish()`
  skips unreceived outputs without failing.

### Release status

Published on 2026-12-24 from tag commit
`f887c27768d44be0adb2512899730dd74cf00a59` (candidate prepared 2026-12-16,
tagged 2026-12-17). The exact-SHA validation, evidence and publication
succeeded in
[Release Gate run 51273972555](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/51273972555).
The development branch records `STABLE_VERSION=6.1.0`; the immutable 6.1.0
tag retains its 6.0.2 candidate-freeze marker.

## [6.0.2] - 2026-10-07

### Fixed

- Isolate release tag, date and API-baseline selftest fixtures from the real workflow's inherited release environment, while retaining exact tag/SHA checks and negative controls.
- Derive the disposable lifecycle fixture's candidate version from release notes and keep its stable baseline synthetic, so later patches and stable promotion do not invalidate the test itself.
- Exercise clean, real-tag-like and standalone trigger/date environments in CI before another public tag is created.

### Release status

Published on 2026-10-08 from tag commit
`1176de1e4783b638c03a9334f43cc49378957148` (candidate prepared 2026-10-07).
The exact-SHA validation, evidence and publication succeeded in
[Release Gate run 37826649872](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37826649872).
The existing 6.0.0 and 6.0.1 tags are preserved; their earlier candidate evidence
is not reused as 6.0.2 evidence. The development branch records
`STABLE_VERSION=6.0.2`; the immutable 6.0.2 tag retains its historical 5.1.1
candidate-freeze marker.

## [6.0.1] - 2026-10-07

### Added

- Library-owned InnoFlow 6.0.x AI skill and an independently validated exact-6.0.0 consumer fixture.

### Fixed

- Align the 6.0.1 candidate date, installation guidance, migration and release metadata. Check the candidate date before CI preflight, in addition to the unchanged tagged release gate.

### Release status

This is the candidate preparation date, not a claim of GitHub Release publication.
The existing 6.0.0 tag at `188c2732d26350cf01afadade3dac89a2b73b68f`
is preserved. Its source retained an `Unreleased` heading and failed the tagged
date gate; no 6.0.0 GitHub Release was published at this check. The 6.0.1 candidate
requires fresh exact-SHA CI preflight and producer/verification/publication evidence.
`STABLE_VERSION` remains 5.1.1 until publication succeeds.

## [6.0.0] - Unreleased

### Added

- Observed PhaseMap coverage, seeded exploration with bounded cleanup/replay diagnostics, a conservative AST migration CLI, anonymous run-lane snapshots, and separate opt-in Flow Inspector product.
- SwiftUI localized/StringProtocol/Text presentation titles and view-owned dispatch task modifiers; layered beginner-to-advanced examples and a search tutorial.
- Explicit concurrent operation contracts, unsigned admission capacity, and process-local UInt64 dispatch correlation with versioned timing JSONL migration support.

- Testing assertions preserve four-coordinate call sites across scoped and asynchronous work and route to the active testing framework. Dispatch handles expose bounded typed effect ledgers. Scoped output overloads, structural diffs and deterministic scenario waits improve test diagnostics; FlowScope construction is lexical.

- OptionalChildLifetime and the parent optionalChild modifier bind optional-child effects to explicit instance identity, synchronously block stale actions/outputs, and isolate child scheduler/cancellation IDs without cancelling parent or sibling work.

- TestStore sends return TestStoreDispatch (TestFlowTask alias), preserving descendant ownership and selective cancellation. Its finite finish verifies without consuming queues. Non-exhaustive output reception progresses intermediate actions, and exhaustive global finish reports actions and outputs together.

- `Store.send(_:)` and `ScopedStore.send(_:)` now return a `FlowTask`. Its
  `finish()` waits for the complete descendant action/effect tree, while
  `cancel()` cancels only work descended from that dispatch.
- `Store.send(_:capturingOutputs:)` and its scoped counterpart return an
  `OutputFlowTask` whose single-consumer stream is installed before enqueue,
  captures synchronous and descendant output from only that dispatch, and
  terminates with its action tree.
- Reducers can declare a typed, ephemeral `Output`, emit it with
  `Self.output(_:)`, transform child outputs with `mapOutput(_:)`, and expose
  live non-replaying streams through `Store.outputs()`. `TestStore` verifies
  outputs with `receiveOutput(_:)` and includes them in exhaustive finishing.
- `EffectTask.perform(operation:success:failure:)` provides structured
  success/failure mapping with cancellation-silent terminal behavior.
- `promoteOutput(to:)` safely reuses output-free child reducers and effect
  helpers inside typed-output parents without impossible `Never` closures.
- Predicate and case-path `TestStore.receiveOutput` overloads support
  non-equatable output payloads and optional payload extraction.
- `Reducer.onChange(of:perform:)` observes one equatable state slice after the
  base reducer and merges a follow-up effect only when that slice changes.
- SwiftUI presentation helpers now cover sheet, full-screen cover, navigation
  destination, platform-supported popover, alert, and confirmation dialog from optional state.
  `Store.presentationBinding(state:onDismiss:)` is public for custom adapters.
- `PhaseMap.requireComplete(expectedTriggersByPhase:)` turns opt-in trigger
  coverage into a throwing release gate. `PhaseTransitionGraph` can export
  deterministic Mermaid and Graphviz DOT source.
- `@InnoFlow(phaseManaged: true, strictPhaseTotality: true)` promotes missing
  direct `Phase` source/target coverage from a warning to a compile-time error.
- Payload-free output delivery instrumentation reports subscriber enqueue,
  drop, termination, dispatch capture, and cancellation-suppression results;
  the built-in metrics collector aggregates the corresponding counters.
- CI stages a 6.x public API compatibility job that becomes mandatory against
  the exact `6.0.0` baseline as soon as `STABLE_VERSION` is promoted.
- Store-local scheduled runs support `.latest`, `.dropWhileRunning`, and
  bounded `.serial(maxPending:)` admission with observable started, queued,
  and rejected results shared by `Store` and `TestStore`.
- `FlowScope` owns multiple dispatch handles lexically and cancels and joins
  only its unfinished work on normal, throwing, or cancelled scope exit.
- `DispatchID` and opt-in `StoreDiagnostics` correlate payload-free bounded
  admission, run, action, output, cancellation, and termination metadata.
- `TestStore` supports post-reduction invariants and reusable
  `TestStoreScenario` scripts without changing runtime reducer semantics.
- `@InnoFlow` synthesizes case paths for supported nested `Output` cases, and
  scoped test stores can match root output case paths without copying queues.

### Changed

- Dependency integration moves all live maintainer/sample/DocC SwiftSyntax
  locks to 604.0.0 within the reviewed `"603.0.0"..<"605.0.0"` range. Swift 6.3
  and Xcode 26.6 remain the minimum/primary toolchains. Mandatory CI additionally
  checks the 603.0.0 floor and 604 on Swift 6.4; existing macro, external-consumer,
  warnings-as-errors and performance gates remain blocking.
- GitHub Actions pins move to checkout 7.0.1 and action-gh-release 3.0.3.
  Pages retains PR 48's separated API-only publisher instead of reintroducing
  the retired deploy-pages action.

- Queued descendants recheck dispatch cancellation before reduction, and
  immediate outputs respect cancellation accepted during state observation.
- Captured-output consumer task cancellation now cancels only the associated
  dispatch tree. Normal completion and broadcast unsubscription do not.
- Output matching follows action matching's exhaustivity and total-deadline
  semantics, including invalidated buffers, and cancellation no longer reports
  a false receive timeout.

- Per-dispatch effect execution now carries action-tree lifetime ownership so
  follow-up sends, composite effects, debounce, and throttle work participate
  in the originating `FlowTask`.
- Reducer composition and phase wrappers preserve the reducer's declared
  `Output` type.
- `Reducer` now carries `Output` as a primary associated type. Feature bodies
  spell `some Reducer<State, Action, Never>` or
  `some Reducer<State, Action, Output>`, and output-producing manual reducers
  return `ReducerEffect<Action, Output>`. This makes incompatible child output
  composition a compile-time error.
- `Store.outputs()` uses lossless unbounded buffering by default; bounded
  policies remain explicit opt-ins for hosts that intentionally allow drops.

### Removed

- `TestStore.assertNoMoreActions()` and its scoped forwarding overload are
  removed after the 5.x deprecation window. Use `finish()` at terminal
  boundaries or `assertNoBufferedActions()` for immediate checkpoints.

### Fixed

- Scheduled admission rejects pre-cancelled contexts, protects newer latest sequences, and emits exactly one start after attachment. Serial pending cleanup retains physical running slots. Unsigned capacities and explicit cancelled-before-start/superseded admission states complete the 6.0 public contract.

- Authoring diagnostics provide typed third-generic and explicit-reduce Fix-Its, accept Swift.Never, normalize OS conditional aliases, and validate active conditional Phase coverage. Generated path availability no longer copies constructor-specific renamed metadata.

- Shared throttle completion now survives discarded handles and releases independent observers on cancellation. `perform` maps directly thrown CancellationError as failure when the host has not accepted cancellation.

- Phase totality compares logical keyword/raw identifiers; Action and Output path synthesis emits valid escaped Swift names without collapsing distinct spellings. Actual compiler consumers cover ordinary-name compatibility and collision/missing-case negative controls.

- `IdentifiedArray` equality and hashing now include the stored ID-to-position
  mapping, so replacing equal element values with different identities refreshes
  root/scoped selections and keeps distinct collection keys in sets and dictionaries.
- `ManualTestClock.sleep(for:)` now throws for pre-cancelled zero and negative
  durations, matching the continuous clock without registering a sleeper.
- Scheduled `.latest` replacement now owns and cancels the physical run task,
  and a request-local boundary drops late actions from an uncooperative
  displaced operation in both `Store` and `TestStore`.
- Concurrent `FlowScope.cancelAndFinish()` callers now all wait for the same
  physical cleanup instead of later callers returning while work is active.
- `StoreDiagnostics` cancellation records now target affected dispatches;
  issuing a first `.latest` request no longer marks that request cancelled.
- Cancelling a blocked `TestStoreScenario` step stops later steps, cancels
  remaining test effects, and returns explicit interrupted-step metadata.
- Action and Output CasePath synthesis accepts escaped keyword case names and
  produces legal unescaped member names.
- Output CasePath synthesis now distinguishes mutually exclusive architecture
  and Swift/compiler-version branches. Application-extension availability is
  copied to generated helpers so normal applications retain the API while
  extension consumers still receive the compiler's availability error.
- Cancellation-boundary diagnostics preserve the originating `DispatchID` when
  a queued descendant action is dropped, without reviving completed dispatches
  or affecting sibling work.
- Release publication is now gated by a candidate-bound, independently defined
  evidence policy. Receipts bind commands and artifacts to the exact candidate,
  parse xcresult summaries fail-closed, and separate manual observation from
  automated evidence.

- The checked-in Swift Format configuration now declares the current ordered-
  import grouping key, restoring the documented strict formatting gate with
  the Swift 6.4 toolchain.
- Macro expansion snapshots now report through Swift Testing's failure channel
  instead of an XCTest-only bridge, so expansion and diagnostic drift fails the
  suite. The explicit-reducer migration Fix-It also preserves valid indentation.
- Authoring rules and macro diagnostics now describe both valid third-generic
  forms (`Never` and a feature's typed `Output`) instead of incorrectly
  presenting the no-output form as the only supported contract.
- The SwiftUI animation modifier is defined on `ReducerEffect`, so typed-output
  effects preserve their `Output` while the `EffectTask` no-output alias keeps
  the same source spelling. Popover helpers are excluded from tvOS and watchOS,
  where the underlying presentation API is unavailable.
- Built-in Console and Instruments instrumentation now redacts dynamic
  cancellation-ID descriptions by default. Hosts must pass
  `includeCancellationIDs: true` when those values are intentionally safe to
  expose in logs or traces.
- The security policy now lists the 6.x development line and 5.x public line
  instead of incorrectly claiming that only 4.x is supported, and the major
  release checklist requires an explicit support-table review.
- Tag releases now require independent package builds for macOS, iOS, tvOS,
  watchOS, and visionOS plus independent thread/address sanitizer suites before
  the GitHub release can be published.
- DocC generation now binds the plugin, SymbolKit, and SwiftSyntax documentation
  tool graph to immutable commits with automatic resolution disabled,
  tag gates require the exact triggering tag to point at the release checkout,
  and the release checklist requires server-side protection against tag update
  or deletion. Every CI, documentation, and release job has an explicit
  execution timeout. Read-only CI checkouts no longer persist credentials.
- The 5.1.1-to-6.0.0 API digester result is classified in
  `docs/API_BREAKAGE_6_0.md`, separating the intentional typed-output,
  `FlowTask`, and TestStore migrations from package-internal or
  source-compatible diagnostics.
- Reused trailing throttles now keep their timer under runtime ownership, so
  cancelling an older `FlowTask` cannot discard a newer dispatch's pending
  action or output.
- Completed descendant cancellation scopes no longer accumulate for the full
  lifetime of an unrelated long-running sibling in the same dispatch tree.
- Non-exhaustive `TestStore.finish(timeout:)` applies one total deadline to
  buffered outputs as well as actions.
- The sample router rechecks current authentication before consuming a
  buffered login output, so logout cannot be undone by delayed navigation.
- API compatibility enforcement now derives staged versus mandatory behavior
  from machine-checked `STABLE_VERSION`; once 6.x is stable, a missing baseline
  tag fails closed.

### Notes

- The 2026-10-06 release policy makes iOS 18.5, tvOS 18.5, watchOS 11.5 and
  visionOS 2.5 runtime checks optional, leaving 28 required preflight checks
  including all four OS 27 runtimes. [Preflight 37475277403](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37475277403)
  could not obtain any of those legacy runtimes from Apple in either arm64 or
  universal format before tests ran, so final-candidate legacy runtime coverage
  remains unverified. Optional checks are not run automatically or relabeled PASS.
  Minimum deployment support is unchanged; a new candidate still requires a new
  successful exact-SHA preflight with original receipts and raw artifacts.
- Xcode 26.6 / Swift 6.3.3 Release builds require a narrowly scoped
  `@_optimize(none)` workaround on `StoreOutputHub.deinit` for an upstream SIL
  performance-inliner crash. The module remains optimized, and the workaround
  is tracked for removal in `docs/SWIFT_TOOLCHAIN_TRACKING.md`.

## [5.1.1] - 2026-08-26

### Added

- `@InnoFlowCasePathIgnored` provides a per-enum-case opt-out from action-path
  synthesis and unsupported-payload diagnostics, including when a custom path
  must be declared in an extension that the attached macro cannot inspect.

### Fixed

- `@InnoFlow` no longer warns for labeled or multi-payload action cases that
  already declare their canonical `<caseName>CasePath` inside `Action`, including
  typealiased and factory-built paths. Module-qualified opt-out annotations are
  recognized, and multi-payload diagnostics now print the exact normalized path
  name when the action case starts with an underscore.
- The canonical realtime-stream sample test now waits for the original loop's
  follow-up sleep registration before measuring its latest-wins replacement,
  preventing a loaded CI runner from advancing the cancelled sleeper early.

## [5.1.0] - 2026-07-18

### Added

- `ManualTestClock` gained deterministic wait primitives:
  `waitForSleepers(atLeast:)`, `waitForSleepRegistrations(toReach:)`, and the
  gated `advance(by:onceSleepersReach:)`. They suspend on the sleep
  registration event itself, replacing the yield-count and wall-clock
  polling that time-sensitive tests previously needed before advancing the
  clock. `sleepRegistrationCount` is now public to support the
  registration-count wait.
- `PhaseMap.derivedGraph` now carries a suggested root when exactly one
  declared source phase never appears as a transition target, so the
  root-inferring `validate` / `validationReport` overloads work directly on
  acyclic topologies instead of always reporting `.missingRoot`. Cyclic
  topologies can pass the entry phase explicitly through the new
  `PhaseMap.derivedGraph(root:)`.

### CI

- `actions/checkout` is now pinned to one SHA (v6.0.3) across every
  workflow; ci.yml and docs.yml had silently stayed on v6.0.2 while cd.yml
  moved ahead. The pin gate now also requires a human-readable release-tag
  comment next to each SHA and rejects the same action pinned to different
  SHAs in different workflows. Documentation builds now also run for pull
  requests targeting `develop`, so DocC regressions surface before the
  release branch.

### Tests

- The composition primitives gained dedicated behavioral coverage
  (`ReducerCompositionTests`): declaration-order cumulative mutation,
  builder branch/optional semantics, effect merging and lifting through
  `Scope`, the `IfLet`/`IfCaseLet` missing-child `.ignore` policy, and
  id-routing through `ForEachReducer`/`ForEachIdentifiedReducer`. These
  semantics were previously pinned only indirectly through feature
  fixtures and env-gated perf benchmarks.

### Documentation

- The consumer guides, canonical sample tests, and
  `ARCHITECTURE_CONTRACT.md` now teach the deterministic `ManualTestClock`
  waits instead of `sleeperCount` polling with yield counts or wall-clock
  sleeps; the sample's hand-rolled polling helper is removed.
- `RELEASING.md` reflects the published 5.0.0 state, binding documentation
  names `binding(_:to:)` as the canonical spelling across all READMEs, and
  deliberate runtime/diagnostic boundaries (SelectionCache retention,
  composite task priority, phase-totality scope) are recorded next to the
  code they describe.

### Deprecated

- `PhaseMapExpectedTrigger.predicate(_:sampleAction:)` is deprecated in
  favor of the identical `init(_:sampleAction:)`. The factory never took a
  predicate closure; coverage has always been decided by running the sample
  action through the declared transitions.

### Fixed

- `@InnoFlow` now accepts the Self-qualified body signature
  `var body: some Reducer<Self.State, Self.Action>` and the
  module-qualified constraint spellings `InnoFlow.Reducer` /
  `InnoFlowCore.Reducer`. All of these resolve to the same declarations, so
  the qualified forms were being rejected incorrectly. Qualification
  through any other base type is still refused, and the diagnostics name
  the accepted spellings.

### Changed

- `EffectTask.potentialCancellationIDs` is now computed once at effect
  construction (children carry their own cached sets, so composition costs
  O(children)) instead of re-walking the whole effect tree with fresh `Set`
  allocations on every execution. Subtrees containing a `.lazyMap` node
  keep the access-time walk so laziness is preserved.
- `IdentifiedArray.remove(ids:)` now removes the batch in a single filter
  pass with one index rebuild (O(n + k)) instead of paying an O(n) element
  shift plus an O(n) index rebuild per removed id (O(n·k)). Semantics are
  unchanged: missing ids are skipped, duplicates are tolerated, and
  insertion order is preserved.

- The per-action dispatch entry points of the composition primitives
  (`Reduce`, `Scope`, `IfLet`, `IfCaseLet`, `ForEachReducer`,
  `ForEachIdentifiedReducer`) and the O(1) `IdentifiedArray` accessors are
  now `@inlinable`, so feature modules that import `InnoFlowCore` get
  cross-module specialization on the reducer hot path instead of paying an
  unspecialized generic call per composition node per action.
  `EffectTask.isNone` is now `public` (previously `package`) because the
  inlined `Reduce.reduce` body needs it to skip `.none` children.

- `swift-syntax` is now constrained to the single toolchain line
  `"603.0.0"..<"604.0.0"` instead of an exact pin, so consumer graphs that
  carry other macro packages can resolve a shared 603.x patch. Maintainer
  reproducibility stays on `Package.resolved`, which keeps recording the
  verified 603.0.1; resolved-patch upgrades follow the release-hardening
  checklist in `RELEASING.md` because macro expansion snapshots track the
  SwiftSyntax test-support rendering.

## [5.0.0] - 2026-07-17

### Changed

- `StoreActionQueue` now compacts consumed prefixes during long drains and
  retains at most an estimated 64 KiB of reusable storage after a drain,
  without dropping or reordering actions. `StoreInstrumentation` and its
  metrics collector now expose per-drain processed counts, pending/storage
  high-water marks, retained bytes, and excess-capacity release counts.
- Macro-first operation now has a public consumer runbook covering the exact
  SwiftSyntax pin, compiler-plugin trust, source-built prebuilt fallback,
  sandbox policy, cache keys, and the intentional `InnoFlowCore` recovery
  boundary. CI, release gates, compile-contract tests, and principle gates now
  verify that recovery path instead of leaving it as prose.
- `InnoFlowTesting` now separates deterministic action delivery, run support,
  effect lifecycle bookkeeping, and the `EffectDriver` conformance into bounded
  source files. The authoring gate prevents those responsibilities from
  collapsing back into the previous monolithic driver file.
- `ScopedStore`'s `Identifiable` conformance and `id` access are now explicitly
  MainActor-isolated. This removes the final production `nonisolated(unsafe)`
  escape instead of carrying a non-Sendable `AnyHashable` across executors.
- `TestStore`'s deterministic action queue now returns exceptional burst
  storage above an estimated 64 KiB when it becomes empty, matching the
  production queue's lossless retained-memory policy.
- The repository now publishes explicit support and governance contracts,
  routes usage questions and private security reports through dedicated issue
  paths, disables unstructured blank issues, and schedules SwiftPM dependency
  updates alongside pinned GitHub Actions updates.
- InnoFlow 5.0.0 requires Swift 6.3 or newer. The core package,
  compile-contract clients, canonical sample package, Xcode sample targets,
  and DocC workflow all build in the same Swift 6 toolchain contract.
- `@InnoFlow` now propagates `public` and `package` access to its synthesized
  `reduce(into:action:)`, `CasePath`, and `CollectionActionPath` members, so
  macro-authored features work across module and package-target boundaries.
  Access inherited from `public extension` / `package extension` namespaces
  and qualified nested feature conformances are covered as well.
- `Store.scope(state:action:)` now weakly caches each live single-state
  `ScopedStore` by source location, state key path, child types, and opaque
  `CasePath` identity. Repeated calls reuse one projection and observer without
  extending its lifetime; independently reconstructed action paths safely
  create separate projections.
- `Store.scope(collection:action:)` now distinguishes opaque
  `CollectionActionPath` identities. Matching child types and path identity
  reuse the active ID-keyed row family across source locations; changing that
  signature replaces the whole family instead of silently retaining an
  outdated action transform. Previously returned row handles keep their
  original routing, and the parent retains at most one active family per
  collection key path. A row whose ID leaves the collection is now evicted
  during the same parent refresh. After the final external row handle is
  released, its state and selection cache can then deallocate without waiting
  for another `scope(collection:action:)` call.
- Macro-generated computed `CasePath` and `CollectionActionPath` accessors now
  recreate a stable identity from the specialized root action type and a
  private per-member marker. Generic and extension features therefore reuse
  live projections and row families without manually hoisting the generated
  path value; explicitly constructed paths remain independently identified.
- `ScopedStore.debugDescription` is now safe to evaluate from any executor. It
  reports immutable type and stable-identity context only; read `isAlive` on
  the main actor when current projection liveness is required.
- Projection lifecycle reads now use one tiered contract. `ScopedStore` adds
  strict `requireAlive()`, while `SelectedStore` dynamic-member reads diagnose
  stale ownership in debug and return the last cached snapshot in optimized
  SwiftUI observer races. Both stores keep optional accessors for explicit
  absence and `requireAlive()` for all-build strictness.
- Store and TestStore run cancellation now applies only through the requesting
  effect sequence. A delayed cancellation from an older sequence no longer
  terminates a newer run registered under the same cancellation ID.
- Store and TestStore cancellation bookkeeping now releases dynamic IDs with
  their effect sequence instead of retaining Store-lifetime tombstones. Active
  interpreters retain pending cancellation only for IDs their concrete effect
  tree may still discover, while running work keeps exact weakly registered
  tokens for late-emission suppression.
- Store merge and concatenate wrapper cancellation now follows the same effect
  sequence boundary. Stale ID or global cancellation keeps newer composite
  tasks and their cancellation indexes alive.
- Store and TestStore debounce/throttle state now retains its timing owner,
  inherited cancellation IDs, and effect sequence. Outer cancellation clears
  nested delayed work immediately, while stale ID/global cancellation preserves
  newer sleepers, throttle windows, and trailing drains. TestStore also
  reindexes a reused trailing drain to the latest pending sequence and
  cancellation-ID set without replacing its finish activity.
- Store and TestStore awaited trailing throttles now keep concatenate children
  sequential through the trailing run's completion, including when newer
  unawaited events replace the pending effect inside the active window.
- Store and TestStore active throttle windows now start a trailing drain when a
  later call enables trailing delivery, while preserving the original deadline.
- Every throttle window now owns a generation-scoped drain through its original
  deadline, so leading-only scope/window state expires without another call.
  TestStore treats that active window as framework-owned finish activity; tests
  using `ManualTestClock` must advance through the deadline or cancel it before
  terminal `finish()`.
- TestStore debounce now preserves the caller's awaited mode instead of always
  recursing as awaited work.
- `TestStore` now defaults to exhaustive state and effect-action assertions.
  A missing assertion closure means no state change; pending actions are
  reduced before a new send and reported in exhaustive mode; valid receive
  mismatches are reduced once before failure. Non-exhaustive receives reduce
  mismatches and continue under one total wall-clock deadline.
- Non-exhaustive `finish()` now reduces buffered, late, and follow-up actions
  until the harness becomes idle. Exhaustive `finish()` continues to fail on
  every unreceived action under the same total deadline.
- `TestStore` deinitialization now snapshots valid buffered actions and active
  framework-owned effects before cancellation. It reports one failure in
  exhaustive mode, one optional skipped-assertion warning in warning mode, or
  remains silent in `.off`; it never waits for effects or reduces actions and
  does not duplicate a completed `finish()` result.
- `TestStore` now surfaces non-cancellation errors from active runs in both
  `EffectTask.run(sequence:)` overloads as one hard failure per run. The
  diagnostic preserves the public action assertion that created the effect,
  even through debounce, throttle, cancellation, animation, or composition.
  Cancellation errors remain successful termination, cancellation accepted
  first discards a later domain error, and exhaustivity cannot suppress an
  active run failure.
- `Store` now arbitrates run failures against its MainActor cancellation
  boundary before claiming `didFailRun`. Once cancellation is accepted, a
  later domain error from uncooperative sequence work is discarded; an active
  run still reports its first error exactly once.
- Cancelled sequential effects now recheck task and effect-sequence boundaries
  before every child, including inside nested concatenations. Remaining child
  effects, including further cancellation effects, no longer start after an
  accepted cancellation, and finish activity closes without making `finish()`
  wait for a sequence that has already terminated.
- `assertNoMoreActions()` is deprecated for the 5.x compatibility window. Use
  `finish()` for terminal verification or `assertNoBufferedActions()` for an
  intermediate queue checkpoint; removal is planned for 6.0.
- The tag-driven release workflow now pins every third-party action to a full
  commit SHA, disables persisted checkout credentials, and grants repository
  write access only to the release-publishing job. Principle gates reject new
  moving action references before they can enter the release path.
- Maintainer DocC generation now resolves `swift-docc-plugin` at exact version
  1.5.0 inside its temporary package copy, keeping Pages and release archives
  reproducible without adding the plugin to the consumer dependency graph.
- Official main and release test commands now use the same `--jobs 1` and
  `--no-parallel` scheduling contract as CI and principle gates, preventing
  randomized effect suites from starving unrelated wall-clock assertions.
- The invalidated-action receive deadline regression now compares the wait
  budgets forwarded to the queue instead of enforcing a tight wall-clock
  completion ceiling, preserving deadline-reset coverage on shared runners.

### Added

- DocC generation now publishes the public `InnoFlowTesting` symbol graph at
  `testing/documentation/innoflowtesting/` alongside the existing `InnoFlow`
  site. The Pages root URL and release archive layout remain unchanged.
- The primary DocC site now combines `InnoFlowCore` with the `InnoFlow` facade,
  resolves cross-module symbol links, verifies both generated entries and
  hosting base paths, and treats documentation warnings as build failures.
- Public `Exhaustivity` and mutable `TestStore.exhaustivity` /
  `ScopedTestStore.exhaustivity` policies. The default `.on` verifies complete
  state transitions and effect actions. `.off(showSkippedAssertions:)` enables
  partial state assertions, automatic reduction of unexpected actions, and
  optional non-failing skipped-assertion warnings. Scoped stores forward the
  parent policy and continue to compare the complete root state.
- `TestStore.receive` and `ScopedTestStore.receive` now accept per-assertion
  timeouts. New case-path and predicate overloads support non-`Equatable`
  actions, return the matched payload/action, preserve matched optional `nil`
  payloads, and use one wall-clock deadline while filtering invalidated effect
  actions. Cancelling a receive removes its queue waiter without consuming a
  later action.
- `TestStore.finish(timeout:)` now waits for run, composite, debounce, and
  trailing-throttle work under one wall-clock deadline, then asserts that no
  effect-emitted actions remain. It requests cancellation and suppresses later
  emissions after a failure, never advances `ManualTestClock`, and is also
  available on `ScopedTestStore`.

### Changed (BREAKING)

- `TestStore.exhaustivity` defaults to `.on`. Tests that previously omitted a
  state assertion after a mutation, asserted only part of a transition, or
  left effect actions unreceived must become exhaustive or explicitly opt into
  `.off`. In `.on`, an omitted assertion closure asserts no state change.
- An exhaustive `TestStore` that leaves scope with valid buffered actions or
  active framework-owned effects now records a terminal-verification failure.
  End ordinary tests with `finish()`; lifecycle tests that intentionally
  release active work must opt out explicitly.
- Tests that previously allowed an `AsyncSequence` consumed by
  `EffectTask.run` to throw a non-cancellation error now fail instead of
  completing silently. Handle expected errors inside the effect or model them
  as actions; setting `exhaustivity = .off` does not suppress runtime failures.
- `Store.scope(state:action:)` now includes defaulted `fileID`, `line`, and
  `column` parameters so the runtime can preserve call-site identity. Ordinary
  two-argument calls remain source-compatible, but code that stores
  `store.scope` as a two-argument method value must wrap the call in a closure
  or update its function type to include the three source-location arguments.
  Repeated calls with the same full signature now return the same live
  `ScopedStore`; callers that require distinct projections must use a distinct
  source location or an independently constructed `CasePath`.

## [4.0.0] - 2026-04-29

This release rebaselines the current InnoFlow implementation, documentation, and release-readiness
gates as the 4.0.0 public contract. It does not require source migration from the current public
APIs.

### Release Readiness

- Updated README, localized README, architecture contract, migration notes, release notes, releasing
  checklist, and doc-parity metadata to describe the 4.0.0 contract surface.
- Clarified that fixed-arity `SelectedStore` selection covers one through six explicit state slices,
  `select(dependingOnAll:)` covers larger explicit sets, and closure selection remains the
  always-refresh fallback.
- Strengthened release-sync and principle gates so localized install snippets, release target docs,
  localized selection guidance, and throwing `.run` Markdown snippets cannot drift silently.

### Fixed

- The phase totality diagnostic no longer subclasses `SyntaxVisitor`. The diagnostic now walks
  `Syntax` recursively, avoiding a SwiftSyntax internal visitor symbol link failure that surfaced
  when the canonical sample package built the macro tool through the path dependency graph.
- Phase-managed totality diagnostics now count only the `PhaseMap` DSL locations that actually
  declare graph coverage (`From(...)`, `On(..., to:)`, and `On(..., targets:)`). Unrelated member
  accesses inside the phase-map body no longer hide a missing `Phase` case warning.
- Store effect cancellation now also tracks non-awaited `.merge` / `.concatenate` wrapper tasks.
  `cancelAllEffects()` and scoped cancellation can tear down composite wrappers even when the
  wrapper itself was not made explicitly `.cancellable(...)`, preventing child sends from escaping
  after the store boundary has been cancelled.
- Nested `.cancellable(...)` wrappers now preserve every active cancellation boundary internally.
  Cancelling an outer id reaches already-started inner run tasks in both `Store` and `TestStore`,
  rather than only checking the innermost id.
- `EffectRuntime.finish(token:)` is now idempotent for cancellation races. A token that is cancelled
  while in flight is still counted as finished once when its task unwinds, but duplicate finish
  calls no longer inflate runtime instrumentation counters.
- `swift build -c release` now succeeds on the current Swift 6.3 toolchain. The SIL `EarlyPerfInliner` previously segfaulted in `isCallerAndCalleeLayoutConstraintsCompatible` while scanning `Store.deinit` and `TestStore.deinit` for inlining candidates. Both deinits are now annotated with `@_optimize(none)`, which sidesteps the crash without changing `@MainActor isolated deinit` semantics or the public API. Deinit is not a hot path, so the localized optimization loss is negligible. Upstream tracker: [swiftlang/swift#88173](https://github.com/swiftlang/swift/issues/88173) (and adjacent #87077 / #87736 / #87462). A minimal in-tree reproducer lives at `Repro/SILCrashRepro/` with the full crash dump in `Repro/SILCrashRepro/CRASH.txt`; retest on toolchain bumps to retire the workaround.
- `swift test -c release` now passes the full InnoFlow test suite (212 tests). Five crash-contract subprocess tests (`StaleScope*CrashContractTests`, `PhaseMap*CrashContractTests`) previously failed in release because `runStaleScopedStoreHarness` and `runPhaseMapCrashHarness` linked against enumerated `.build/**/InnoFlow.build/*.o` object files — which pulls in whichever configuration happened to be in `.build/`. When the outer runner was invoked with `-c release`, the harness picked up release-optimized objects where `assertionFailure` had been elided, so the subprocess could not abort and the crash contract could not be verified. Both harnesses now inline-compile InnoFlow sources with `-Onone` + `-package-name InnoFlow` via the existing `innoFlowCoreSourcePaths` helper, matching the pattern already used by the release-harness counterparts and removing any dependency on the outer test-runner's build configuration.
- Five timing-sensitive tests (`effectContextUsesStoreClock`, `effectContextCheckCancellationPassesWhileActive`, `effectContextCheckCancellationThrowsAfterCancelEffects`, `storeCombinatorComposition`, and `manualTestClockResumesSameDeadlineSleepersInInsertionOrder`) previously asserted state after a fixed number of `await Task.yield()` calls. That count was sufficient in debug but not in release — release-mode WMO eliminates some scheduling boundaries, and the remaining actor hops inside `Store.executeEffect → Task { walker.walk → driver.startRun → inner Task { gate.wait }}` still need scheduler turns. The tests now poll for the observable outcome (e.g., `store.throttled == [1]`, `await probe.started == 1`, `await clock.sleeperCount == N`), which is the idiomatic pattern for async-effect tests and was already used for the `_completed` probe flows elsewhere in the suite. The `Store.send(_:)` scheduling contract is now documented in `ARCHITECTURE_CONTRACT.md` under "Store.send(_:) scheduling contract".

### Added

- `ScopedStore.select(dependingOnAll:)` now mirrors `Store.select(dependingOnAll:)` for child-state
  projections with more than six explicit dependencies. The overload preserves selective
  invalidation for large derived read models without falling back to always-refresh selection.
- `assertPhaseMapCovers(...)` in `InnoFlowTesting` records a test failure when an opt-in
  `PhaseMap.validationReport(expectedTriggersByPhase:)` has missing triggers, while still
  returning the structured report for additional assertions.
- `docs/MIGRATION_3_1.md`, `docs/INSTRUMENTATION_COOKBOOK.md`,
  `docs/PERFORMANCE_BASELINES.md`, and `docs/FRAMEWORK_COMPARISON.md` document the 3.1 adoption
  path, instrumentation adapters, maintainer baseline policy, and adjacent-library positioning.
- `ScopedStore.isAlive` / `ScopedStore.optionalState` and
  `SelectedStore.isAlive` / `SelectedStore.optionalValue` — explicit
  lifecycle accessors for the projection-lifecycle race documented in
  `ARCHITECTURE_CONTRACT.md`. `ScopedStore.state` keeps the cached snapshot
  fallback for SwiftUI observer reads, while `SelectedStore.value` is removed
  and `SelectedStore` live reads use `optionalValue` (`nil` when dead) or
  `requireAlive()` (release-mode `preconditionFailure` when dead). The
  accessors expose the same lifecycle signal in a release-tolerant form for
  call sites that prefer to branch on liveness. Backed by four new `@Test`
  cases verifying both the live-parent and released-parent paths.
- `CONTRIBUTING.md` now documents the intentional package layout: core lives in the root `Package.swift`, the canonical sample lives in `Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage`, and the SIL inliner reproducer lives in `Repro/SILCrashRepro`. Consumers depend only on the core package, so sample- or reproducer-only changes do not invalidate consumer build caches.
- `Tests/InnoFlowTests/PhaseMapPerfTests.swift` — opt-in (`INNOFLOW_PERF_BENCHMARKS=1`) dispatch benchmark for `PhaseMap` covering small (4 phases × 3 transitions), medium (16 × 5), large (64 × 5), and worst-case (last-of-5 match in a 64-phase ring) FSM fixtures. Establishes baseline numbers so a future per-phase transition index — which would require a `Hashable` constraint on `Action` and an opt-in `PhaseMap` shape — can be evaluated against measurement instead of intuition. The `PhaseMap` doc comment now records the per-action complexity (`O(1)` phase lookup + linear walk over the matched phase's transitions) and explains why the index work is intentionally deferred until real workloads demand it.
- `StoreInstrumentation.signpost(signposter:name:includeActions:)` — new instrumentation factory that bridges store run lifecycle to `OSSignposter`. Each `runStarted` event opens an Instruments interval signpost identified by the run's UUID token, the matching `runFinished` event closes it, and action emissions / drops / cancellations are surfaced as `emitEvent` signposts on the same name so they appear inline in Instruments' timeline. Token, sequence, and cancellation identifiers are included in signpost messages, while action payloads are redacted by default unless `includeActions: true` is passed. Pairs cleanly with `.osLog(logger:)` through `.combined(...)`. Backed by a new `@Test` case verifying that signpost-instrumented stores preserve runtime behavior on the canonical async load path. `ARCHITECTURE_CONTRACT.md` lists `.signpost` alongside `.sink` / `.osLog` / `.combined` as official instrumentation surfaces.
- `Store.select(dependingOnAll:)` — Swift parameter-pack-based selection that declares an arbitrary number of explicit dependency key paths and projects them into a derived value. Lifts the previous six-field ceiling on `select(dependingOn:)` for projections that legitimately depend on more state slices, without forcing the closure-only `select(_:)` form's `.alwaysRefresh` re-evaluation on every parent action. Uses a distinct `dependingOnAll:` argument label rather than overloading the existing `dependingOn:` so the fixed-arity tuple overloads remain unambiguous at call sites. Backed by a new `@Test` case driving an eight-field selection through tracked- and untracked-mutation paths and asserting that the projection only refreshes when a declared dependency changes.
- `@InnoFlow(phaseManaged: true)` — phase-managed variant of the macro that requires the type to provide a static `phaseMap` declaration and automatically wraps the synthesized `reduce(into:action:)` in `.phaseMap(Self.phaseMap)`. Authors no longer have to remember to call `.phaseMap(Self.phaseMap)` inside `body`; forgetting the static `phaseMap` becomes a compile-time error. A boolean marker (`phaseManaged: true`) is used instead of a `WritableKeyPath` argument because a keypath argument back into the same type would create a self-referential macro-attribute cycle; the actual phase key path lives inside the static `phaseMap` value where it belongs. Existing `@InnoFlow` (no-arg) features continue to work unchanged — they keep authoring `.phaseMap(map)` explicitly inside `body`. Backed by a new `@Test` case verifying both the auto-apply path and the no-op-on-undeclared-action contract through the synthesized reducer.
- Compile-time phase totality diagnostic for `@InnoFlow(phaseManaged: true)`. The macro now collects the case names of the nested `Phase` enum (top-level or inside `State`) and walks the static `phaseMap` getter body for `MemberAccessExprSyntax` references; any Phase case that never appears in the phaseMap surfaces a `warning` anchored on the enum case declaration. Catches the declared-but-unwired authoring hazard at compile time without changing the runtime partial-by-default contract documented in `ADR-phase-map-totality-validation.md`. The new `docs/adr/ADR-compile-time-phase-totality.md` records the analysis-vs-reachability trade-off and why graph-based reachability stays out of scope for this layer. Backed by a new `@Test` in `InnoFlowMacrosTests` that drives the diagnostic against a fixture with an `.orphan` Phase case and asserts both the warning surface and the synthesized reducer expansion.
- `docs/adr/ADR-no-builtin-di-container.md`, `docs/adr/ADR-post-reduce-vs-pre-reduce-phase.md`, `docs/adr/ADR-reducer-sendable-policy.md` — ADRs recording the trade-off analyses behind three previously-implicit framework decisions: why InnoFlow ships construction-time `Dependencies` bundles instead of a runtime resolver, why `PhaseMap` runs as a post-reduce decorator instead of a pre-reduce action filter, and why `State` / `Action` / effect payloads must be `Sendable` while the `Reducer` protocol itself does not.
- `EffectTimingRecorder` (`InnoFlowTesting`) — a test-only actor that captures `StoreInstrumentation` events (run lifecycle, action emission, cancellation) with monotonic nanosecond timestamps. Pass `recorder.instrumentation()` to `Store(reducer:..., instrumentation:)` to record a run; `recorder.entries()` returns the captured timeline and `recorder.dumpJSONL(to:)` serialises it as newline-delimited JSON for offline comparison. Timestamps are captured synchronously inside each instrumentation callback (not inside the async append hop) so measured run durations stay faithful to the `Store` event order even under scheduler contention.
- `scripts/compare-effect-timings.sh` — relative p95 / mean comparison between a baseline JSONL and a fresh recorder dump. Exit `1` means a real metric regression; exit `2` means malformed JSONL, incomplete capture, usage error, or missing dependency. Pure `bash` + `jq`.
- `scripts/report-effect-timing-trend.sh` — non-blocking trend reporter that captures a fresh JSONL (or consumes an existing capture) and prints both mean and p95 deltas against the committed baseline. Metric regressions stay non-blocking, but malformed data and capture failures now fail loudly instead of being reported as ordinary slowdowns.
- `Tests/InnoFlowTests/Fixtures/EffectTimings.baseline.jsonl` — committed baseline distribution (10 matched runs) that the new `EffectTimingBaselineGate` suite compares against under principle-gates' release-mode gate. The gate opts in via `INNOFLOW_CHECK_EFFECT_BASELINE=1` so local `swift test` runs remain silent while CI blocks malformed or incomplete timing captures and reports metric regressions as non-blocking trend output.
- `Tests/InnoFlowTests/Fixtures/EffectTimings.baseline.meta.json` — maintainer metadata that records the gate's fixed workload size, metric, tolerance, and refresh posture so baseline regeneration stays decision-complete when runners or toolchains change.
- `store.binding(_:to:)` — argument-label alias for `store.binding(_:send:)` that reads naturally when passing an enum case constructor, as in `store.binding(\.$step, to: Feature.Action.setStep)`. The two labeled spellings are semantically identical and both remain supported on `Store` and `ScopedStore`. New code should use an explicit `to:` or `send:` label; the older unlabeled closure spelling is retained only as a source-compatibility shim for already-written call sites, not as the documented authoring surface.
- `ManualTestClock.sleeperCount` — test-only observable for the number of sleepers currently suspended on the clock. Tests that need to confirm `.run` / `.debounce` / `.throttle` effects have reached their `try await clock.sleep(...)` registration before calling `advance(by:)` can poll this instead of relying on a fixed yield count.
- Four new canonical sample demos in `Examples/InnoFlowSampleApp` covering the domains flagged as missing by the competitive analysis:
  - `AuthenticationFlowDemo` — multi-step credentials + MFA flow modeled with `PhaseMap` (idle → credentials → submitting → mfaRequired → submittingMFA → authenticated / failed) plus a `.cancellable("auth-submit", cancelInFlight: true)` effect for cancel-and-retry.
  - `ListDetailPaginationDemo` — paginated list + per-row child reducer + detail scope. Uses `ForEachReducer(state:action:reducer:)` for row state, `scope(collection:action:)` for list rendering, and `Action.articleActionPath` for the generated collection action path. Intentionally phase-light to contrast `AuthenticationFlowDemo`.
  - `OfflineFirstDemo` — optimistic local update + debounced save + server-side rollback. Uses `.cancellable("offline-save-debounce", cancelInFlight: true)` to collapse consecutive edits and `_saveConfirmed` / `_saveRolledBack(previous:reason:)` actions to reconcile with repository truth.
  - `RealtimeStreamDemo` — looping `.run` subscription driven by the injected `tickInterval: Duration` dependency and `context.sleep`. Tests swap in `ManualTestClock` to advance time deterministically and poll `sleeperCount` instead of sleeping on wall clock.
- Ten new `@Test` cases in `InnoFlowSampleAppFeatureTests` that exercise each new sample through `TestStore` — happy paths, failure / retry paths, collection-scoped row actions, debounced-save confirmation vs. rollback, and clock-driven tick receipts.

### Changed

- The canonical `Phase-Driven FSM` sample now uses `@InnoFlow(phaseManaged: true)`, making the
  sample app demonstrate the preferred phase-managed authoring path instead of the legacy explicit
  `.phaseMap(Self.phaseMap)` wrapper.
- `Store` and `TestStore` now share a single cancellation-boundary implementation, keeping run
  sequencing, cancel-in-flight, and cancel-all semantics aligned between production and test
  runtimes.
- `ForEachReducer` now mutates the matched collection element in place instead of copying the whole
  collection before writing the result back.
- Collection-scoped store caching now prunes stale IDs by revision, avoiding the per-refresh live-ID
  set and dictionary filter pass while preserving stale-scope cleanup behavior.
- Tag-triggered release gates now run the principle gate with release-tag enforcement enabled, and
  successful multiline contract searches stay quiet so gate output stays focused on failures.
- `.github/workflows/ci.yml` now splits package tests into two parallel jobs — `Package Tests (Core)` and `Package Tests (Sample)`. Sample-only failures no longer hold up core test feedback, and platform builds depend on the core test job alone, while sample-package builds depend on the sample test job. The principle-gates job depends on both since it runs the full canonical suite.
- `scripts/principle-gates.sh` now excludes `Repro/` and any `.build-*` working directory when rsyncing the project into the canonical sample test root. The reproducer is not exercised by CI, and broader `.build-*` exclusion keeps stray release-build caches out of the staged copy used for sample-package tests.
- Sample app, DocC walkthrough, `.cursor` authoring rules, README, and `CLAUDE.md` now document the new `store.binding(_:to:)` alias when forwarding an enum case constructor. `store.binding(\.$step, to: Feature.Action.setStep)` is the recommended form, `send:` remains supported indefinitely as an explicit labeled alternative, and the old unlabeled closure spelling remains a compatibility shim only.
- `ScopedStore` now survives the SwiftUI observer / parent-store-release race without aborting release builds: stale `state` reads return the last valid cached snapshot and stale sends become silent no-ops. `SelectedStore` exposes the same liveness signal through `optionalValue` (`nil` when dead), while `requireAlive()` and dynamic-member reads trap with `preconditionFailure` when the projection is dead. Programming errors that are not lifecycle races — state resolver returning `nil` at init, or `Identifiable.id` type mismatch — still trap. The current contract is documented in `ARCHITECTURE_CONTRACT.md` under "Projection lifecycle contract".
- `ReducerBuilder` now preserves composed reducer structure through the full builder chain instead of collapsing every step into nested closure composition. Public authoring (`CombineReducers { … }` with `Reduce`, `Scope`, `IfLet`, `IfCaseLet`, `ForEachReducer`) is unchanged. Construction-side benchmarks (debug build) show −29%/−34%/−40% at N=2/8/32; dispatch-side benchmarks show modest −3 to −5% gains in debug and are expected to improve further in release builds where `@inlinable` unlocks specialization across the builder boundary.

### Internal

- `@InnoFlow` now emits a Fix-It-backed warning when a feature's `State` declares `@BindableField var <name>` but the associated `Action` enum has no matching `case set<Name>(Value)` (or any `set*` case whose suffix matches case-insensitively, so `mfaCode` ↔ `setMFACode` is accepted). The diagnostic is strictly opt-out-safe: it never fires when `State` or `Action` is a `typealias` (for example `SampleArticleRowFeature.Action = ...`), and `case _setX(Value)` serves as an explicit escape hatch for private setters. Payload type is inferred from the literal initialiser or the explicit type annotation; without that signal, the warning is emitted without a Fix-It. Backed by four new `InnoFlowMacrosTests` cases covering positive match, acronym casing tolerance, typealiased-Action skip, and multi-field partial coverage.
- `docs/DEPENDENCY_PATTERNS.md` is now the canonical authoring guide for how construction-time `Dependencies` bundles enter reducers. The document covers the three canonical patterns (single service / composite bundle / framework-provided clock), the three test-substitution scenarios, preview conventions, the list of anti-patterns InnoFlow explicitly rejects (singletons, property-wrapper resolvers, runtime service locators), and the charter rationale for not shipping a DI container. The English README, `README.kr.md`, `README.jp.md`, `README.cn.md`, and `ARCHITECTURE_CONTRACT.md` link to it from their dependency / quick-link sections. `scripts/principle-gates.sh` now enforces that the document exists and that every README and the architecture contract link to it.
- `scripts/principle-gates.sh` now opts the release-mode test run into the `EffectTimingBaselineGate` suite via `INNOFLOW_CHECK_EFFECT_BASELINE=1`. The gate drives a probe `Store` through a fixed workload, captures the recorder's JSONL output to a temp file, and invokes `scripts/compare-effect-timings.sh` to report mean regressions without blocking CI. Malformed or incomplete timing captures still fail loudly. Stricter timing observations belong to `scripts/report-effect-timing-trend.sh`, which preserves hard failures for malformed or incomplete data instead of flattening them into non-blocking regressions. Maintainers can regenerate `Tests/InnoFlowTests/Fixtures/EffectTimings.baseline.jsonl` deliberately with `INNOFLOW_WRITE_EFFECT_BASELINE=<path>`.
- Added a release-build regression guard to `scripts/principle-gates.sh`. The gate runs `swift build -c release` in an isolated build path so release object files cannot leak into `.build/` and pollute subprocess harness linking.
- Added a release-test regression gate to `scripts/principle-gates.sh`. The gate runs `swift test -c release` in an isolated build path so tests that pass under debug but regress under release optimization (flaky timing assumptions, harness configuration leakage, SIL inliner variants) surface in CI instead of only manual runs.
- Added release-mode subprocess tests that verify `ScopedStore.state`, `ScopedStore.send`, collection-scoped projections, and `SelectedStore.optionalValue` / `SelectedStore.requireAlive()` follow the current dead-projection contract after the parent store is released.
- Added `Repro/SILCrashRepro/` — a minimal, standalone SwiftPM package that reproduces the Swift 6.3 `EarlyPerfInliner` crash on a generic `@MainActor` class with an `isolated deinit` that stores result-builder-composed value types. Kept in-tree so toolchain bumps can retest whether the InnoFlow `@_optimize(none)` workaround is still required.

## [3.0.3] - 2026-04-13

### Fixed

- Avoided isolated-deinit toolchain failures on tvOS builds while preserving `Store` cleanup
  behavior and public API compatibility.

## [3.0.2] - 2026-03-21

### Changed

- Declared the full `swift-syntax` product set required by `InnoFlowMacros` so SwiftPM and Xcode package builds no longer emit missing macro dependency scan warnings.
- Kept the consumer-facing `InnoFlow` and `InnoFlowTesting` package surface unchanged while tightening the maintainer macro build graph.

## [3.0.1] - 2026-03-21

### Added

- `MIGRATION.md` guidance for the consumer dependency graph cleanup.

### Changed

- Removed `swift-docc-plugin` from the main consumer package graph so SwiftPM users only resolve dependencies required to build and test InnoFlow.
- Moved DocC generation to a docs-only flow that injects the DocC plugin into a temporary package during maintainer and CI documentation builds.
- Updated the release workflow to publish the matching changelog section as the GitHub Release body.
- Updated installation snippets and release governance docs for the `3.0.1` stable tag.

## [3.0.0] - 2026-03-18

### Added
- `PhaseMap` as the canonical post-reduce phase-transition layer for phase-heavy features
- `ActionMatcher` for payload-aware phase transition matching
- `PhaseMap` testing helpers that reuse `derivedGraph` with `TestStore.send/receive(..., through:)`
- `PhaseMap.validationReport(expectedTriggersByPhase:)` for opt-in trigger coverage validation in tests
- `PhaseTransition` and `PhaseTransitionGraph` for opt-in phase-driven FSM modeling
- `PhaseTransitionGraph.linear(...)` and dictionary-literal initialization for concise phase graph declarations
- `InnoFlowTesting` helpers to validate reducer actions against documented phase transitions
- `PHASE_DRIVEN_MODELING.md` as the official guide for feature-level FSM usage
- Queue-ordering contract tests for `EffectTask.send`, `EffectTask.run`, `merge`, and `concatenate`
- Direct-composition guidance for `InnoFlow` + `InnoRouter` at the app/coordinator boundary

### Changed
- `PhaseMap` now owns the declared phase key path in phase-heavy features; base reducers must stop mutating that phase directly once `.phaseMap(...)` is active
- `PhaseMap` remains partial by default at runtime; unmatched phase/action pairs stay legal no-ops and stricter coverage is opt-in
- Generated case path member names strip one leading underscore
  - `Action._loadedCasePath` → `Action.loadedCasePath`
  - `Action._failedCasePath` → `Action.failedCasePath`
- `validatePhaseTransitions(...)` remains available for backward compatibility, but `PhaseMap` is now the canonical authoring pattern for runtime phase movement
- `Store` now dispatches reducer input and effect-emitted follow-up actions through a single FIFO queue
- `EffectTask.send` follow-up actions are queued rather than reducer-reentrant
- Documentation now defines `concatenate` as declaration-ordered and `merge` as completion-ordered

### Migration Notes
- `PhaseMap` is the canonical path for phase-heavy features.
- Base reducers should stop mutating an owned phase directly once `.phaseMap(...)` is active.
- Generated case path names now strip one leading underscore.
- Prefer `CasePath`-based `On(...)` rules first, then equatable action matching, and keep `On(where:)` as an escape hatch.

## [1.0.0] - 2025-01-XX

### Added
- **Core Architecture**
  - `Store` - Observable state container with `@Observable` integration
  - `Reducer` protocol - Defines feature logic with unidirectional data flow
  - `Action`, `Mutation`, `Effect` - Core types for state management
  - `Reduce` - Result type for action processing
  
- **Swift Macros**
  - `@InnoFlow` macro - Automatically generates `Reducer` conformance and `Effect = Never` when needed
  - `@BindableField` macro - Type-safe two-way bindings for SwiftUI
  - Automatic boilerplate reduction
  
- **Binding Support**
  - `@BindableField` for marking bindable state properties
  - `BindableProperty` wrapper type for type-safe bindings
  - `store.binding(_:send:)` method for creating SwiftUI bindings
  
- **Effect System**
  - `EffectOutput` - Supports `.none`, `.single`, and `.stream` outputs
  - Async effect handling with automatic action dispatching
  - Effect cancellation support
  
- **Testing**
  - `TestStore` - Comprehensive testing utilities
  - Action and state assertion support
  - Effect testing with action verification
  
- **Documentation**
  - Comprehensive API documentation
  - Canonical sample app (`Examples/InnoFlowSampleApp`)
  - Architecture diagrams and guides

### Features
- Built on Swift's `@Observable` for seamless SwiftUI integration
- `@dynamicMemberLookup` for convenient state access
- Thread-safe with `@MainActor`
- Automatic effect handling and action dispatching
- Type-safe bindings with `@BindableField`
- Minimal boilerplate with Swift macros
