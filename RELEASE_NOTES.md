# InnoFlow Release Notes

## 6.2.0 Release

Release candidate prepared on **2026-12-30**. It is not tagged or published:
6.1.0 remains the published stable release until this candidate's main CI,
28-check Release Preflight, evidence producer and verify-only Release Gate
succeed and its publication is separately approved.

This minor release lowers the minimum compiler to Swift 6.2, adds
`IdentifiedArray.modify(id:_:)` and changes documented runtime and testing
behavior. Against 6.1.0 the API digester reports no public breakage; its
package-access diagnostics are listed one by one in
`docs/contracts/api-breakage-allowlist.json`.

- The package and the canonical sample build with Swift 6.2 (Xcode 26.3) as
  well as Swift 6.3 and later; 6.1.0 requires Swift 6.3. Required CI covers
  Swift 6.3 and 6.4, and an advisory lane covers 6.2. On Swift 6.2 generated
  code spells `InnoFlowCore.CasePath` instead of `InnoFlowCore::CasePath`.
- `IdentifiedArray.modify(id:_:)` mutates a stored element in place.
- `PhaseMap` is `Sendable`, so a feature stores its map in a plain
  `static let phaseMap`. The workarounds a stored map needed in 6.1.0
  (`nonisolated(unsafe)`, your own `@unchecked Sendable` conformance) now get
  a compiler warning, which stops a build that treats warnings as errors.
- A binding InnoFlow hands to SwiftUI sends its action inside the binding's
  transaction, so `binding.animation(_:)` and `binding.transaction(_:)` apply
  to the state change when the store reduces the action at once.
- A removed collection row that a view read before the removal answers `state`
  and dynamic-member reads with its last snapshot instead of stopping a debug
  build; reading a row that no view had read still stops one, and
  `requireAlive()` still traps on every removed row. A send through a removed
  row no longer stops a debug build: it returns a finished task and is reported
  through `StoreInstrumentation.didDropAction` with reason
  `.missingChildState`. A state read no longer observes whether its projection
  is alive; `isAlive`, `optionalState` and `optionalValue` do.
- A view body that calls `scope(collection:)` depends on the collection's
  structure, not on the whole parent state. A key-path selection that was
  read and whose value then stops changing is released after a bounded number
  of refresh passes, once its readers were notified and none read it again.
- A drop report from `IfLet`, `IfCaseLet`, `ForEachReducer` or
  `ForEachIdentifiedReducer` is recorded while the store handles the action,
  and an effect beside it is handled as if the report were `.none`.
- An effect ID cancellation changes only the throttle windows that carry the
  ID, and work after an awaited trailing throttle request waits until the
  window has ended and the work it fired has returned.
- `TestStore` reports every failure through the framework that created the
  store, also from a task that does not inherit the test's task-local values,
  and the `Diff:` section of a state mismatch prints the stored properties of
  class fields and the first differing byte of `Data`.
- The signpost adapters mark public the action payloads, cancellation
  identifiers and phase information you opt into; error descriptions stay
  private.

See the [changelog](CHANGELOG.md) for every change and read the
[migration notes](MIGRATION.md) before upgrading. Kotlin/Android and
TypeScript/React packages keep independent versions and release gates; they
are not part of this release.

## 6.1.0 Release

Published on **2026-12-24** from tag commit
`f887c27768d44be0adb2512899730dd74cf00a59` (candidate prepared 2026-12-16,
tagged 2026-12-17). The exact-SHA validation, evidence and publication
succeeded in [Release Gate run 51273972555](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/51273972555).
The development branch now records `STABLE_VERSION=6.1.0`; the immutable
release tag keeps its 6.0.2 candidate-freeze marker. Changes merged after the
tag are listed under 6.2.0 in the [changelog](CHANGELOG.md).

This minor release adds public testing API and changes documented runtime
behavior. Against 6.0.2 the API digester reports no public breakage; its
package-access diagnostics are listed one by one in the tag's
`docs/contracts/api-breakage-allowlist.json`.

- Cancellation a reducer returns (`.cancel`, `cancelInFlight: true`, a newer
  debounce or `latest` lane request) takes effect in the MainActor turn of
  that reduction for the work of every earlier effect, and `TestStore` applies
  the same rule. Cancellation is delivered synchronously, so a
  task-cancellation handler can run on the main thread.
- A `Store` starts an effect interpreter that waited for the one before it in
  the MainActor job queued when that one finishes, instead of where the
  global executor hands it back. It runs with the task-local values of the
  interpreter before it.
- Cancelling a dispatch whose effect still waits for its turn behind a
  suspended walk drops that effect and then ends the dispatch's hold on it
  before the cancellation returns, instead of keeping `FlowTask.finish()`, a
  captured output stream or a closing `FlowScope` waiting for that turn. The
  dropped effect, with everything it captures, is released on the thread
  that cancels.
- `StoreDiagnostics` and the `TestStore` dispatch ledger record a dispatch's
  cancellation before its termination, whichever thread cancels it.
- Key-path selections are released once no caller holds or reads them,
  instead of living as long as their owner.
- A throttle window fires the newest trailing request that can still proceed
  and ends when its timer fires, so a request after the deadline no longer
  discards the window's trailing request; each request's hold on its window
  ends when the window fires, and cancelling the fired request's dispatch
  stops the work fired for it. A collection scope refreshes only the rows a
  change can affect.
- `@InnoFlow` accepts a feature that states `Reducer` conformance and
  synthesizes case paths for `_ name: Payload` payloads and cases inside `#if`.
  A manual path declared in the enum body takes precedence; one declared in an
  extension for a newly synthesized shape now redeclares the generated member.
- `TestStore` keeps buffered actions and outputs in the order a `Store`
  handles them, also for the tasks of unawaited `concatenate` and `merge`
  effects, and a value a `Store` already handled survives a later
  cancellation of its effect unless the test itself cancels that effect. Two
  limits remain. Values from work an effect awaits or leaves to another task
  (a run, a timer, the children of an awaited `merge`) are placed when they
  are delivered, as in 6.0.x: a `Store` can handle them earlier, and one
  delivered after a `send` began is behind the sent action, whose reduction
  can cancel it. Positions more than sixteen interpreter jobs behind a
  delivery or send share the sixteenth job's position. A test written
  against the 6.0.x order may need to receive values in another order or
  receive more of them.
- `ManualTestClock` waits are bounded (`ManualTestClock(waitTimeout:)`,
  `ManualTestClock.WaitTimeout`), `advance(by:inStepsOf:onceSleepersReach:)`
  drives periodic work, `INNOFLOW_TESTSTORE_EFFECT_TIMEOUT` raises the
  `TestStore` deadline, and a scenario clock step reports an unmet sleeper
  threshold as a failure.

See the [changelog](CHANGELOG.md) for every change and read the
[migration notes](MIGRATION.md) before upgrading. Kotlin/Android and
TypeScript/React packages keep independent versions and release gates; they
are not part of this release.

## 6.0.2 Release

Published on **2026-10-08** from tag commit
`1176de1e4783b638c03a9334f43cc49378957148` (candidate prepared 2026-10-07).
This patch fixes test-fixture environment isolation; it does not change
framework runtime code or public APIs.

- Synthetic tag/date/API-baseline fixtures no longer inherit the workflow's real
  tag or enforcement overrides. Explicit wrong-tag, missing-tag, moved-SHA,
  invalid-date and premature-stable controls still fail as required.
- Lifecycle fixtures follow the candidate version without treating the source
  repository's publication state as their synthetic starting state.
- CI exercises hostile release environments before tagging, as well as normal
  branch context. All 28 required final-SHA preflight checks and the subsequent
  producer, verify-only and publication gates remain mandatory.

The immutable 6.0.0 and 6.0.1 tags are retained. 6.0.1's main CI and preflight
passed, but its tag Release Gate exposed this fixture bug, so its GitHub Release
was not published. The 6.0.2 exact-SHA validation, evidence and publication
succeeded in [Release Gate run 37826649872](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37826649872).
The development branch now records `STABLE_VERSION=6.0.2`; the immutable release
tag keeps its historical 5.1.1 candidate-freeze marker.

## 6.0.1 Release

Historical candidate attempt: its tag exists at `70fb831b2481ee9fe4b92d3087cc467baeaded80`,
but the tag-environment selftest failure stopped GitHub Release publication.
The corrected candidate is 6.0.2; earlier validation is retained as historical evidence.


Candidate prepared on **2026-10-07**. Its main CI, required preflight and
producer succeeded, but the tag-triggered selftest failure stopped publication.
The following records describe that historical attempt, not 6.0.2 evidence.

- Adds the library-owned 6.0.x AI skill; its exact tested consumer baseline remains
  the existing 6.0.0 tag, not an unverified 6.0.1 consumer.
- Corrects release date/version metadata and checks the dated candidate before CI
  preflight, while preserving strict tag/SHA validation.
- Preserves the existing 6.0.0 tag at `188c2732d26350cf01afadade3dac89a2b73b68f`.
  That tagged source failed the `Unreleased` date gate; it has no GitHub Release
  at this check. The 6.0.1 source does not reuse its earlier release evidence.
- No framework runtime or public API change is introduced by this patch.

For the underlying 6.0 API additions and migration, see the historical candidate
notes below and [MIGRATION.md](MIGRATION.md). `STABLE_VERSION` remains 5.1.1
until successful publication, then changes in a separate development commit.

## 6.0.0 Release

This section describes the 6.0.0 target changes; its presence does not mean
the tag or GitHub Release has been published. Check the public release state
separately.

InnoFlow 6.0.0 adds caller-owned action lifetimes and a typed reducer output
channel while keeping the core boundary focused on domain state transitions.
It also rounds out common effect, state-observation, presentation, and phase
validation workflows that previously required application-level adapters.

### Added

1. `FlowTask` from `Store.send(_:)` / `ScopedStore.send(_:)`, with scoped
   `finish()` and `cancel()` over the complete descendant effect tree.
2. Reducer `Output`, `Self.output(_:)`, `mapOutput(_:)`, live
   `Store.outputs()`, and exhaustive `TestStore.receiveOutput(_:)` support.
3. Atomic dispatch-scoped output through
   `Store.send(_:capturingOutputs:)` and `OutputFlowTask`.
4. Payload-free output delivery instrumentation and metrics for missing
   subscribers, buffer drops, termination, dispatch capture, and suppression.
5. `EffectTask.perform(operation:success:failure:)` and
   `Reducer.onChange(of:perform:)`.
6. Optional-state popover (on supported platforms), alert, and confirmation-dialog SwiftUI adapters,
   plus public `Store.presentationBinding(state:onDismiss:)`.
7. Strict compile-time phase declaration coverage, throwing
   `PhaseMap.requireComplete(...)` trigger validation, and deterministic
   Mermaid / Graphviz DOT graph export.
8. Safe `Never` output promotion for reusable children/effect helpers and
   predicate/case-path output assertions for non-equatable payloads.
9. Store-local execution admission with latest, busy rejection, and bounded
   FIFO serial policies for independent async runs.
10. `FlowScope` for lexical ownership of multiple `FlowTask` and
    `OutputFlowTask` dispatch trees.
11. Public `DispatchID` plus opt-in, bounded, payload-free
    `StoreDiagnostics` snapshots and correlated timing records.
12. `TestStoreInvariant` and `TestStoreScenario` for uniform post-reduction
    checks and deterministic reusable scenarios.
13. Macro-synthesized `Output` case paths and scoped root-output matching.

### Additional 6.0 candidate work

Testing sends now return `TestStoreDispatch`, with
non-consuming dispatch verification and bounded typed effect ledgers. Optional
children can opt into instance-scoped lifetimes that suppress stale responses
without cancelling siblings or parent work. Test tooling adds four-coordinate
failure reporting, scoped output parity, structural diffs, observed PhaseMap
coverage and reproducible seeded exploration.

Macro diagnostics normalize escaped identifiers and offer output-aware Fix-Its.
The standalone `innoflow-migrate` AST tool supplies reviewed dry-run patches,
backed-up writes and explicit unsupported-case reports. The SwiftUI candidate
adds localized/title-value overloads, view-owned dispatch tasks, a separate
`InnoFlowInspector` product, and layered learning examples.

Operation closures explicitly preserve concurrent execution under future
isolation defaults. Run lanes expose anonymous bounded snapshots, serial
capacity is unsigned, and dispatch/timing identities migrate to process-local
UInt64. These are pre-release source contracts: consult MIGRATION and the
candidate validation ledger. Source presence is not Apple, performance, or
28-check required release certification; the tag remains unpublished by this task.

### Runtime verification coverage

The 2026-10-06 policy supersedes the earlier 32-check release requirement.
iOS 18.5, tvOS 18.5, watchOS 11.5 and visionOS 2.5 runtime checks are optional
and omitted from the required gate, with no automatic advisory run.
[Preflight 37475277403](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37475277403)
could not download those four exact runtimes from Apple in either arm64 or
universal format before tests ran. Final-candidate legacy runtime coverage
remains unverified; historical failures are not relabeled PASS.

The remaining 28 required checks retain all four OS 27 runtimes, five SDKs,
three sample SDKs, toolchains, source test inventories, receipt/raw-artifact validators and
exact-SHA/raw-artifact verification. Minimum deployment support remains
iOS 18 / macOS 15 / tvOS 18 / watchOS 11 / visionOS 2. A new candidate needs
a new successful CI preflight; the earlier failed run is not release evidence.

### Release hardening

Dependency integration keeps Swift 6.3 and Xcode 26.6 while moving the root,
sample and DocC SwiftSyntax locks together to 604.0.0. The reviewed range is
`"603.0.0"..<"605.0.0"`; additional mandatory CI tests its 603.0.0 floor and the
604 line on Swift 6.4. Existing release/runtime budgets stay unchanged. See
[dependency validation evidence](docs/DEPENDENCY_INTEGRATION_2026_09_30.md).

`IdentifiedArray` equality and hashing include stored identities and their
positions, not just element values. Identity-only replacement now refreshes
root and scoped selections. Custom identity projections must stay stable for
stored elements. `ManualTestClock.sleep(for:)` also honors pre-existing task
cancellation for zero and negative durations, matching the continuous clock;
uncancelled nonpositive sleeps still return without registering a sleeper.

The tag workflow now makes package builds for macOS, iOS, tvOS, watchOS, and
visionOS plus thread/address sanitizer suites independent prerequisites of
release publication. Macro expansion assertions also fail through Swift
Testing's native issue channel, preventing diagnostic drift from being reported
as a non-failing XCTest warning. Built-in Console and Instruments adapters now
redact dynamic cancellation-ID descriptions by default; exposing them requires
the explicit `includeCancellationIDs: true` opt-in.

`FlowTask` cancellation isolation is enforced through runtime-owned shared
throttle timers, and completed descendant cancellation scopes are released
while unrelated long-running work remains active. `TestStore` also applies its
total finish deadline to output draining. The sample router demonstrates that
buffered output is not authorization by rechecking current login state. Finally,
`STABLE_VERSION` makes the post-release API baseline fail closed when its tag is
missing.

Captured-output consumers now propagate task cancellation to their own dispatch
tree without affecting unrelated dispatches or store-wide subscribers. Output
assertions consistently enforce exhaustivity and a total timeout, including
invalidated buffers, and do not mistake caller cancellation for a timeout.
Queued descendants now recheck dispatch cancellation before mutating state;
immediate outputs also honor cancellation accepted during state observation.
Cancellation suppresses subsequent work without rolling back applied state.
Scheduled serial lanes advance only after the current run closure physically
returns; cancellation is cooperative and cannot promise rollback or stop an
uncooperative external operation. Negative capacities, full queues, busy
lanes, and live-policy conflicts are explicit admission rejections.

The final release-candidate hardening also closes same-dispatch scheduling and
teardown races. A `.latest` replacement now cancels the physical run as well as
its admission owner, and a request-local boundary suppresses late emissions
from cancellation-insensitive operations. Concurrent `FlowScope` close callers
join the same cleanup. Effect-ID diagnostics identify only dispatches actually
affected by cancellation, while the first `.latest` request is no longer
misclassified. Cancelled `TestStoreScenario` runs stop at the interrupted step,
clean up owned effects, and report cancellation separately from completion.
Macro-generated Action and Output paths also normalize escaped keyword case
names while retaining the escaped spelling in embed/extract code.

### Removed

1. `assertNoMoreActions()` after its 5.x deprecation window. Use `finish()` or
   `assertNoBufferedActions()` according to lifecycle intent.

### Migration

Feature bodies add a third reducer generic:
`some Reducer<State, Action, Never>` without outputs and
`some Reducer<State, Action, Output>` with them. Output-producing manual
reducers return `ReducerEffect<Action, Output>`; `EffectTask<Action>` remains
the no-output alias. Ordinary statement-style sends remain source-compatible.
Stored `Void`-returning `send` method values and the removed test API require
small call-site changes. Output subscribers must be active before emission
because the stream intentionally has no replay; default buffering is lossless
and unbounded. For one dispatch, `send(_:capturingOutputs:)` installs the
capture before enqueue and avoids that subscription race. See
[`MIGRATION.md`](MIGRATION.md).

## 5.1.1 Release

InnoFlow 5.1.1 is a focused macro-diagnostics patch for the 5.1 line. Action
cases with labeled or multiple payloads can now state their routing intent
without carrying an unavoidable warning.

### Added

1. `@InnoFlowCasePathIgnored` provides a per-case opt-out from action-path
   synthesis and unsupported-payload diagnostics when no path is needed or a
   custom path must live in an extension.

### Fixed

1. A canonical `<caseName>CasePath` static variable inside `Action` suppresses
   the unsupported-shape warning, including typealiased and factory-built
   `CasePath` values.
2. Module-qualified `@InnoFlow.InnoFlowCasePathIgnored` annotations are
   recognized by action-path synthesis.
3. Multi-payload diagnostics print the exact normalized path name, including
   the leading-underscore transformation such as `_loaded` to `loadedCasePath`.

No source migration is required for existing standard action shapes. See
[`MIGRATION.md`](MIGRATION.md) for the explicit warning-suppression options.

## 5.1.0 Release

InnoFlow 5.1.0 is a consumer-friendliness and hot-path release on the 5.x
contract. The swift-syntax dependency is now a single-toolchain-line range
instead of an exact pin, so InnoFlow resolves next to other macro packages;
the reducer composition dispatch path and `IdentifiedArray` accessors are
inlinable across module boundaries; and `ManualTestClock` gains deterministic
sleeper waits that replace yield-count and wall-clock polling in
time-sensitive tests. `@InnoFlow` now accepts Self- and module-qualified
signature spellings, and `PhaseMap.derivedGraph` carries a suggested root for
acyclic topologies.

### Changed

1. `swift-syntax` is constrained to `"603.0.0"..<"604.0.0"` (was
   `exact: "603.0.1"`); maintainer reproducibility stays on
   `Package.resolved`.
2. Composition primitives (`Reduce`, `Scope`, `IfLet`, `IfCaseLet`,
   `ForEachReducer`, `ForEachIdentifiedReducer`) and O(1) `IdentifiedArray`
   accessors are `@inlinable`; `EffectTask.isNone` is public.
3. `EffectTask.potentialCancellationIDs` is computed once at construction;
   `IdentifiedArray.remove(ids:)` is a single O(n + k) pass.

### Added

1. `ManualTestClock.waitForSleepers(atLeast:)`,
   `waitForSleepRegistrations(toReach:)`, and
   `advance(by:onceSleepersReach:)`; `sleepRegistrationCount` is public.
2. `PhaseMap.derivedGraph` root inference for acyclic topologies and the
   explicit `derivedGraph(root:)`.

### Deprecated

1. `PhaseMapExpectedTrigger.predicate(_:sampleAction:)` — use the identical
   `init(_:sampleAction:)`; the compiler fix-it applies the rename.

### Fixed

1. `@InnoFlow` accepts `some Reducer<Self.State, Self.Action>` and the
   module-qualified `InnoFlow.Reducer` / `InnoFlowCore.Reducer` constraint
   spellings.
2. `ManualTestClock` publishes a sleep registration only after the sleeper
   actually parks, closing a narrow cancellation window that could wake
   deterministic waiters early.

See [`MIGRATION.md`](MIGRATION.md) for the 5.1.0 migration notes and
[`CHANGELOG.md`](CHANGELOG.md) for the complete list including CI, test, and
documentation changes.

## 5.0.0 Release

InnoFlow 5.0.0 makes testing and store projections stricter by
default. `TestStore` now verifies complete state transitions and every
effect-emitted action, while live single-state and collection scopes have
explicit identity and lifecycle contracts. The package requires Swift 6.3 or
newer, and the READMEs install the stable 5.0.0 release.

### Changed

1. Requires a Swift 6.3 or newer toolchain while compiling package targets in
   Swift 6 language mode. Root and canonical sample package floors remain
   iOS 18, macOS 15, tvOS 18, watchOS 11, and visionOS 2.
2. Propagates `public` and `package` access from `@InnoFlow` features to
   synthesized reducer entry points and action paths, including qualified
   nested features and inherited extension access.
3. Adds opaque action-path identity and live scope caches. Repeated
   single-state scopes reuse a live projection only when source location,
   child types, state key path, and action-path identity match. Collection
   scopes retain one active row family per collection key path and replace the
   family when its child types or action-path identity changes. Removed IDs
   evict their inactive row and cached offset during the same parent refresh,
   without requiring another collection-scope call.
4. Unifies projection lifecycle reads around optional, cached view-facing,
   and strict `requireAlive()` paths. `ScopedStore.debugDescription` no longer
   crosses the main-actor boundary for state or liveness reads. Its
   `Identifiable` conformance and `id` access are MainActor-isolated, removing
   the previous unsafe type-erased identity escape.
5. Makes run, merge, concatenate, debounce, and throttle cancellation
   sequence-specific in both `Store` and `TestStore`. Delayed cancellation
   from older work no longer terminates a newer effect registered under the
   same identifier, and cancelled sequential effects finish their lifecycle
   accounting without hanging `finish()`. Nested concatenations recheck the
   cancellation boundary before every child, so accepted cancellation cannot
   start later child effects or contaminate unrelated cancellation IDs.
   Cancellation state is scoped to live effect sequences and exact running
   work, so request-scoped or UUID identifiers no longer accumulate as
   Store-lifetime history after their work completes.
6. Preserves awaited ordering through trailing throttles, including replacement
   and late trailing-enable cases, while keeping the original throttle window
   deadline. Reused TestStore drains adopt the latest pending sequence and
   cancellation IDs, so stale ID/global cancellation cannot discard newer
   trailing work and post-fire recursion remains visible to `finish()`. Every
   window, including leading-only windows, now owns a generation-scoped drain
   so per-ID state expires at the deadline without delaying leading delivery.
7. Adds public `Exhaustivity`. `TestStore.exhaustivity` defaults to `.on`, so
   every state transition and effect action must be asserted. `.off` supports
   partial state assertions and automatically reduces unexpected actions;
   `.off(showSkippedAssertions: true)` also emits non-failing warnings.
8. Expands `receive` with per-assertion timeouts, case-path and predicate
   matching, and one total wall-clock deadline. Exhaustive mismatches are
   reduced once and reported; non-exhaustive receives reduce mismatches and
   keep searching. `finish()` fails on unreceived actions in `.on` and drains
   buffered, late, and follow-up actions to idle in `.off`. Deinitialization
   now catches valid buffered actions or active effects when `finish()` is
   omitted, using the same failure/warning/silent exhaustivity policy without
   waiting or reducing actions. Non-cancellation errors escaping either
   `EffectTask.run(sequence:)` overload now record one hard failure at the
   originating action assertion; cancellation remains successful termination,
   and `.off` does not suppress runtime errors. Store and TestStore now
   arbitrate those failures against their MainActor cancellation boundary, so
   cancellation accepted first suppresses a later domain error from
   uncooperative sequence work.
9. Deprecates `assertNoMoreActions()` for the 5.x compatibility window. Use
    `finish()` for terminal verification or `assertNoBufferedActions()` for an
    intermediate queue checkpoint. Removal is planned for 6.0.
10. Extends compile contracts, the canonical sample suite, migration guidance,
    and localized README parity around the same 5.0 behavior. DocC now publishes
    warning-free combined `InnoFlowCore` / `InnoFlow` documentation plus a
    separate `InnoFlowTesting` API reference under the existing site and release
    archive roots.

### Known toolchain workarounds

`Store.deinit` and `TestStore.deinit` keep the `@_optimize(none)` attribute
that sidesteps the Swift 6.3 `EarlyPerfInliner` crash
([swiftlang/swift#88173](https://github.com/swiftlang/swift/issues/88173)). The
attribute affects the deinit path only — not effect execution or action
dispatch — and is tracked in
[`docs/SWIFT_TOOLCHAIN_TRACKING.md`](docs/SWIFT_TOOLCHAIN_TRACKING.md) along
with the retest steps and the gate that warns on Swift 6.4+.

## 5.0 Migration Note

### What changed

- The package now requires Swift 6.3 or newer.
- Repeated single-state and collection scopes use opaque action-path identity
  as part of their cache contract.
- Projection reads now distinguish optional absence, cached SwiftUI
  observer-race fallback, and strict `requireAlive()` access.
- `TestStore` now performs exhaustive state and effect-action assertions by
  default. An omitted assertion closure asserts that state does not change,
  leaving terminal work behind now fails when the store is deinitialized, and
  a thrown non-cancellation sequence error can no longer complete silently.
- Scoped exhaustive assertions compare the complete root state, even when the
  action is sent through a child projection.
- Active leading-only throttle windows are now framework-owned TestStore
  activity until their deadline or cancellation.

### What you may need to update

- Upgrade downstream builds to a Swift 6.3 or newer toolchain.
- If code stores `store.scope` as a two-argument method value, wrap it in a
  closure or include the defaulted source-location parameters in the function
  type. Reuse a stored action path when stable projection identity is needed.
- Use `optionalState` / `optionalValue` for release-tolerant non-UI reads and
  `requireAlive()` when a dead projection is a programming error. Resolve child
  properties named `requireAlive` through an explicit state access path.
- Read `ScopedStore.id` on the MainActor. SwiftUI view bodies already do this;
  non-UI async work can capture the domain ID with `await MainActor.run` before
  crossing executors.
- Add complete state assertions to every mutating `send` and `receive`, receive
  every effect action, and end tests with `finish()`. For intentionally partial
  tests, set `store.exhaustivity = .off` (or enable skipped-assertion warnings).
  Deinitialization cancels but never drains remaining actions or effects.
- Handle expected `AsyncSequence` errors inside `EffectTask.run` or convert
  them into actions. `.off` does not suppress errors that escape an active run;
  cancellation accepted before a late error keeps the run classified as
  cancelled.
- Replace terminal `assertNoMoreActions()` calls with `finish()` and
  intermediate uses with `assertNoBufferedActions()`.
- In manual-clock tests, advance through every active leading-only throttle
  deadline or cancel the window before calling terminal `finish()`.

## 4.0.0 Release

This release promotes the current InnoFlow implementation and documentation contract to 4.0.0
with the public API updates captured below.

### Changed

1. Rebaselined README, localized READMEs, architecture contract, migration notes, release notes,
   release checklist, and doc parity metadata around the current public contract.
2. Clarified `SelectedStore` guidance: `select(dependingOn:)` covers a single explicit state
   slice, the variadic `select(dependingOnAll:)` covers two or more explicit slices, and closure
   selection remains the always-refresh fallback.
3. Aligned the projection lifecycle docs with the 4.0.0 API: `ScopedStore.state` keeps its
   SwiftUI observer-race cached snapshot fallback, while `SelectedStore.value` is removed in favor
   of `optionalValue` (`nil` when dead) or `requireAlive()` (`preconditionFailure` when dead).
4. Fixed Markdown `.run` examples so throwing work is wrapped inside `do/catch` in non-throwing
   effect closures.
5. Strengthened local release-readiness gates for localized install snippets, release target docs,
   localized `SelectedStore` guidance, and bare throwing `.run` snippets.
6. Generalized `EffectID` to accept typed `Hashable & Sendable` raw values while keeping
   `StaticEffectID` as the string-literal convenience alias.
7. Added `EffectTask.run` overloads for consuming `AsyncSequence` streams directly or through an
   optional element-to-action transform.
8. Hardened store effect cancellation for non-awaited composite effects and
   nested `.cancellable` boundaries, and aligned production/test
   cancellation-boundary accounting.
9. Tightened phase-managed totality diagnostics to count only `PhaseMap` DSL
   graph declarations.
10. Reduced collection reducer and scoped-store cache overhead on repeated list
   refreshes.
11. Strengthened tag-driven release validation so 4.0.0 publication fails when
    release-target documentation and tags drift.

## Migration Note

### What changed

- The 4.0.0 surface includes the release hardening changes above plus the
  selection, effect ID, and instrumentation updates listed in this section.
- SwiftUI conveniences now live in `InnoFlowSwiftUI`, synchronous
  `EffectContext.isCancelled` is removed, and direct underscored reducer-builder
  wrapper references are no longer supported.

### What you may need to update

- Multi-slice `SelectedStore` call sites should migrate from tuple-packed
  `select(dependingOn: (\.a, \.b))` to `select(dependingOnAll: \.a, \.b)`.
- Direct `SelectedStore.value` reads should migrate to `optionalValue` when
  absence is acceptable, or `requireAlive()` when liveness is an ownership
  precondition.
- Explicit `EffectID` type annotations should use `StaticEffectID` for string identifiers or
  `EffectID<RawValue>` for typed dynamic identifiers.
- Instrumentation consumers should treat event cancellation identifiers as `AnyEffectID?`; typed
  `EffectID` values remain accepted by event initializers and `AnyEffectID.rawValue` exposes the
  erased raw value for logging.
- The runtime and diagnostic hardening in this pass does not require source
  migration.
- Consumers that pin exact tags can move to `4.0.0`.

## 3.0.3 Release

This patch release keeps InnoFlow compatible with tvOS toolchains while preserving the
runtime cleanup contract used by `Store` and `TestStore`.

### Changed

1. Avoided isolated-deinit toolchain failures on tvOS builds.
2. Preserved `Store` cleanup behavior and effect cancellation semantics.
3. Kept the public `InnoFlow` and `InnoFlowTesting` API surface unchanged.

## Migration Note

### What changed

- tvOS package consumers can build the 3.0 line without isolated-deinit toolchain failures.
- Runtime semantics, reducer authoring, and import paths are unchanged.

### What you may need to update

- Consumers that pin exact tags can move to `3.0.3`.

## 3.0.2 Release

This patch release aligns the macro target manifest with the `swift-syntax` modules already used during compilation so package consumers and maintainers get a quieter, explicit build graph.

### Changed

1. Declared the missing `swift-syntax` products required by `InnoFlowMacros`.
2. Removed Xcode and SwiftPM missing-dependency scan noise around the macro implementation target.
3. Kept the public `InnoFlow` and `InnoFlowTesting` API surface unchanged.

## Migration Note

### What changed

- `InnoFlowMacros` now explicitly declares the `swift-syntax` helper products it was already relying on indirectly.
- No reducer authoring, runtime semantics, or consumer import paths changed.

### What you may need to update

- No source update is required.
- Consumers that pin exact tags can move to `3.0.2` to pick up the macro dependency manifest fix.

## 3.0.1 Release

This patch release removes `swift-docc-plugin` from the consumer package graph while preserving DocC generation for maintainers through a docs-only flow.

### Changed

1. SwiftPM consumers now resolve only the dependencies required to build and test InnoFlow.
2. DocC generation now runs through `Tools/generate-docc.sh`, which injects the DocC plugin into a temporary package copy.
3. Release automation now publishes the matching changelog section as the GitHub Release body.

## Migration Note

### What changed

- `swift-docc-plugin` no longer ships in the main consumer package graph.
- DocC generation now runs through a docs-only maintainer flow that injects the plugin into a temporary package copy.
- `PhaseMap` is the canonical runtime phase-transition layer for phase-heavy features.
- Once `.phaseMap(...)` is active, the base reducer must stop mutating the owned phase directly.
- Generated action path names now strip one leading underscore.

### What you may need to update

- CI or local scripts that previously assumed `swift package generate-documentation` was available directly from the checked-in `Package.swift`.
- Features that still assign `state.phase = ...` inside a reducer branch after adopting `PhaseMap`.
- Sample or app code that still references underscored generated path members.
- Feature guides that present `On(where:)` as the default matching path instead of `CasePath` or equatable actions.

### Recommended search/replace

- `Action._loadedCasePath` → `Action.loadedCasePath`
- `Action._failedCasePath` → `Action.failedCasePath`
- `state.phase =` inside a `.phaseMap(...)` feature → move the transition into `PhaseMap`

## 3.0.0 Release

This release tightens the semantics around the new phase-ownership model, adds opt-in
`PhaseMap` validation coverage, and makes the breaking migration points explicit.

### Added

1. Additional `PhaseMap` coverage:
   - base reducer direct phase mutation restore semantics
   - undeclared dynamic target rejection while preserving non-phase reducer work
   - `On(where:)` fixed-target / nil-guard / same-phase guard paths
2. Opt-in phase trigger coverage validation:
   - `phaseMap.validationReport(expectedTriggersByPhase: ...)`
   - keeps `PhaseMap` partial-by-default at runtime while allowing stricter test-time contracts
3. Stronger assertion context in `PhaseMap` diagnostics:
   - current action
   - previous phase
   - post-reduce phase
   - declared targets

### Changed

1. `PhaseMap` is the canonical runtime phase-transition layer for phase-heavy features.
2. When `.phaseMap(...)` is active, base reducers must stop mutating the owned phase directly.
3. Generated action path names strip one leading underscore:
   - `Action._loadedCasePath` → `Action.loadedCasePath`
   - `Action._failedCasePath` → `Action.failedCasePath`
4. `PhaseMap` remains partial by default. Unmatched phase/action pairs stay legal no-ops unless
   tests opt into stricter validation.
5. `validatePhaseTransitions(...)` remains available for backward compatibility, but new runtime
   phase ownership should prefer `PhaseMap`.

## 2.5.0 Patch (Queued Dispatch + Ordering Contract)

This release clarifies runtime semantics by moving `Store` dispatch onto a single FIFO queue while
preserving cancellation, debounce, throttle, and animation contracts.

### Added

1. Ordering contract coverage:
   - `EffectTask.send` emits immediate follow-up actions through the queue
   - `EffectTask.run` re-enters the same queue after the async boundary
   - `EffectTask.concatenate` preserves declaration order
   - `EffectTask.merge` emits in child completion order
2. Additional `Store` runtime tests:
   - queue-based follow-up dispatch
   - reducer reentrancy prevention for immediate sends
   - async emission re-entry through the same queue
3. Documentation examples for direct `InnoFlow` + `InnoRouter` composition at the app/coordinator boundary

### Changed

1. `Store.send(_:)` no longer processes `.send` follow-up actions through reducer re-entry.
2. Effect-emitted actions now flow through the same FIFO dispatch queue as external store actions.
3. README and DocC now document queue-based action ordering and navigation ownership boundaries.

## 2.4.0 Patch (Throttle Full Control + Animation Modifier)

This release extends effect orchestration while preserving cancellation guarantees and existing store APIs.

### Added

1. Full-control throttle API:
   - `throttle(_ id:for:)` (existing leading-only shortcut)
   - `throttle(_ id:for:leading:trailing:)`
2. Animation modifier:
   - `animation(_ animation: Animation? = .default)`
   - Applies to actions emitted from nested effect paths (`.send` and `.run`).
3. Coverage expansion:
   - trailing-only throttle semantics
   - leading+trailing semantics (trailing only when an extra in-window event exists)
   - throttle cancellation integration (`cancelEffects`, `cancelAllEffects`)
   - animation composition tests

### Changed

1. `Store` and `TestStore` now track pending trailing throttle events per `EffectID`.
2. Trailing throttle state is cleaned up on ID cancellation and global cancellation.
3. Effect execution context now carries animation metadata through the shared runtime context.

## 2.3.0 Patch (Coverage + Combinators + Diagnostics)

This release focuses on runtime ergonomics and quality gates without changing `Store` public method signatures.

### Added

1. Built-in combinators on `EffectTask`:
   - `debounce(_ id:for:)`
   - `throttle(_ id:for:)` (leading-only)
2. Expanded test coverage:
   - `ScopedStore` projection and action forwarding
   - binding positive flow and compile contract rejection for non-bindable key paths
   - deinit cancellation edge case
   - CI-safe stress loops with heavy opt-in mode (`INNOFLOW_HEAVY_STRESS=1`)
3. Improved macro diagnostics:
   - exact expected reducer signature
   - concrete mismatch details
   - explicit remediation guidance

### Changed

1. Runtime semantics are now aligned for `merge` in awaited paths (concurrent execution + wait-for-all).
2. Documentation is updated with English-primary content and canonical entry-point guidance.

## 🚧 2.0.0 Preview (Breaking API Changes)

This section previews the intended API direction of **InnoFlow v2**.
v2 prioritizes ideal API design over backward compatibility, and allows breaking changes.

### Why v2?

1. Unify the effect model around a single compositional DSL
2. Tighten the consistency of the binding and reducer contracts
3. Improve async cancellation semantics and test determinism
4. Strengthen the concurrency runtime while keeping SwiftUI ergonomics intact

### Planned Breaking Changes (Preview)

1. `Reducer<State, Action, Mutation, Effect>` → `Reducer<State, Action>`
2. Remove `Reduce` and `EffectOutput`
3. Remove the `handle(effect:)` pipeline
4. Introduce `reduce(into:action:) -> EffectTask<Action>`
5. Restrict `Store.binding` to `@BindableField`-backed fields
6. Update the `@InnoFlow` macro contract to the v2 reducer form
7. Encapsulate `EffectTask.Operation` and remove it from the public surface
8. Redefine `EffectID` as a typed `Hashable & Sendable` identifier, with `StaticEffectID` as the
   string-literal convenience alias
9. Change `Store.cancelEffects` and `Store.cancelAllEffects` to `async`
10. Shift macro signature validation toward structural checks (`reduce` + `into`/`action` + `inout`)
11. Simplify cancellation-boundary runtime handling by removing `pendingCancellableRunsByID` and tightening the emission gate

### Quality Gates (SwiftUI + SOLID)

| Gate | Status | Notes |
|---|---|---|
| SwiftUI philosophy alignment | Conditional Pass | Single state path and explicit binding are satisfied; app-level navigation composition still requires discipline |
| SOLID alignment | Conditional Pass | Reducer/runtime/store boundaries are strong; DIP still depends on app-level conventions |

### Dependency Impact

| Module | Impact | Required Action |
|---|---|---|
| InnoFlow | High | Migrate all features to `EffectTask`-based reducer |
| InnoFlowTesting | High | Replace sleep-oriented async testing patterns with deterministic timeout/cancellation model |
| InnoRouterEffects | Medium | Update InnoFlow integration examples to v2 effect syntax |
| App Integrators | High | Run migration checklist and update feature templates/macros |

### InnoRouter Compatibility Note

InnoFlow and InnoRouter are highly compatible from a state-driven navigation perspective.
The supported v2 direction is direct composition at the app/coordinator boundary plus updated effect-integration examples.

### Migration Planning

See API_DESIGN_EVALUATION.md (unavailable historical artifact: `API_DESIGN_EVALUATION.md`) for full migration and evaluation details.

1. Weighted comparison against external frameworks (TCA, ReactorKit, ReSwift, SwiftRex)
2. v1 scorecard and API gap analysis
3. v2 public API proposal and migration checklist
4. InnoRouter integration strategy and regression scenarios

---

## InnoFlow 1.0.0 Release Notes (Legacy v1 API)

Historical archive only: the installation URL and Swift examples in this
section describe the 1.0.0 API. They are not copyable guidance for 6.0.0;
use the current README and [MIGRATION.md](MIGRATION.md) instead.

We're excited to announce the initial release of **InnoFlow** - a lightweight, hybrid architecture framework for SwiftUI that combines the best of Elm Architecture with SwiftUI's native `@Observable` pattern.

## 🎉 What is InnoFlow?

InnoFlow provides a clean, testable architecture for SwiftUI apps with:
- **Unidirectional Data Flow**: `Action → Reduce → Mutation → State → View`
- **SwiftUI-Native**: Built on `@Observable` for seamless integration
- **Type-Safe**: Leverages Swift's type system for compile-time safety
- **Testable**: First-class testing support with `TestStore`
- **Lightweight**: Minimal boilerplate compared to other architectures

## ✨ Key Features

### Core Architecture
- **Store**: Observable state container that automatically updates SwiftUI views
- **Reducer**: Protocol-based feature definition with clear separation of concerns
- **Action/Mutation/Effect**: Clean separation between user actions, state changes, and side effects

### Swift Macros
- **@InnoFlow**: Automatically generates boilerplate code and protocol conformance
- **@BindableField**: Type-safe two-way bindings for SwiftUI controls

### Effect System
- Support for async operations (API calls, database access, etc.)
- Multiple effect output types: `.none`, `.single`, `.stream`
- Automatic effect cancellation

### Testing
- **TestStore**: Comprehensive testing utilities
- Action and state assertion support
- Effect testing with action verification

## 📦 Installation

### Swift Package Manager

Add InnoFlow to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/innosquad-mdd/InnoFlow.git", from: "1.0.0")
]
```

Or add it in Xcode:
1. File → Add Package Dependencies
2. Enter: `https://github.com/innosquad-mdd/InnoFlow.git`
3. Select version: `1.0.0`

## 🚀 Quick Start

### 1. Define Your Feature

```swift
import InnoFlow

@InnoFlow
struct CounterFeature {
    struct State: Equatable {
        var count = 0
        @BindableField var step = 1
    }
    
    enum Action {
        case increment
        case decrement
        case setStep(Int)
    }
    
    enum Mutation {
        case setCount(Int)
        case setStep(Int)
    }
    
    func reduce(state: State, action: Action) -> Reduce<Mutation, Never> {
        switch action {
        case .increment:
            return .mutation(.setCount(state.count + state.step))
        case .decrement:
            return .mutation(.setCount(state.count - state.step))
        case .setStep(let step):
            return .mutation(.setStep(step))
        }
    }
    
    func mutate(state: inout State, mutation: Mutation) {
        switch mutation {
        case .setCount(let count):
            state.count = count
        case .setStep(let step):
            state.step = max(1, step)
        }
    }
}
```

### 2. Use in SwiftUI

```swift
struct CounterView: View {
    @State private var store = Store(CounterFeature())
    
    var body: some View {
        VStack(spacing: 20) {
            Text("Count: \(store.count)")
                .font(.largeTitle)
            
            HStack(spacing: 40) {
                Button("−") { store.send(.decrement) }
                Button("+") { store.send(.increment) }
            }
            
            Stepper("Step: \(store.step)", value: store.binding(
                \.step,
                send: { .setStep($0) }
            ))
        }
    }
}
```

## 📚 Documentation

- [README](README.md) - Complete guide and API reference
- [Examples](Examples/) - Sample apps demonstrating InnoFlow usage
- [Changelog](CHANGELOG.md) - Version history

## 🤝 Contributing

We welcome contributions! See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## 📄 License

MIT License - See [LICENSE](LICENSE) for details.

## 🙏 Acknowledgments

InnoFlow is inspired by:
- The Elm Architecture
- TCA (The Composable Architecture)
- SwiftUI's `@Observable` pattern

---

**Made with ❤️ by InnoSquad**

For questions, issues, or feature requests, please open an issue on GitHub.
