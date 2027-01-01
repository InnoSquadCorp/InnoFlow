# CLAUDE.md

This file explains the current InnoFlow authoring model and repository rules.

## Developer Guidelines

### Language policy

- Reply in Korean unless system-prompt handling requires English.
- PR descriptions should be written in Korean.

### Engineering expectations

- Solve root causes before proposing code changes.
- Do not optimize for passing tests with hard-coded behavior.
- Respect unidirectional flow and explicit side-effect boundaries.
- Prefer general-purpose architecture changes over case-specific patches.

### Comprehensive review protocol

For whole-repository, "anything else to improve/fix?", or "is this the best?"
requests, establish the revision and dirty-input snapshot, complete module and
product inventory, cross-feature matrix, exclusions, and exit criteria before
investigating. Do not wait for repeated user questions to expand coverage.

- Include source, tests, public contracts, independent consumers/examples,
  toolchains/platforms, and CI/release trust boundaries. Track normal, failure,
  cancellation, concurrency, retry/restoration, resource-limit, observability,
  and security paths where applicable; state why other paths are inapplicable.
- Reproduce suspected defects through the actual implementation with a passing
  control, then run relevant regressions/integration checks. Keep review-only
  probes outside production source/test trees. Separate product defects from
  fixture, build, toolchain, and environment failures; deduplicate root causes.
- Close every matrix row with exact evidence or a specific unverified boundary.
  Label fresh, reused, static-only, blocked, and out-of-scope evidence explicitly.
  Report confirmed defects, unresolved candidates, optional improvements, and
  unverified boundaries separately. Never turn a missing check into a PASS.
- Stop when the fixed review criteria are accounted for, not at a finding count.
  A green suite or completed review does not mean no defects, fixes complete,
  or release readiness. Reopen affected rows when candidate inputs change.
- Review authorization alone does not permit production fixes, commits, pushes,
  external messages, tags, or releases. Preserve existing work. User-approved
  scope restrictions continue to apply; Mulbyul-specific validation is excluded
  from the current InnoFlow 6.0 release review.

Use `docs/COMPREHENSIVE_REVIEW_6_0_2026_09_23.md` as the initial inventory and
evidence-ledger example, not as reusable proof for a later revision.

## InnoFlow 6.1.0 and development rules

6.1.0 was published on 2026-12-24. `STABLE_VERSION` records that release;
new commits are unreleased until separately tagged and published. Use
[the documentation index](docs/DOCUMENTATION.md) for current guides and
historical evidence boundaries.

### CI-only release validation

All 28 required release preflight checks run only in the `Release Preflight`
GitHub Actions workflow on `main`, including all four OS 27 runtimes.
Do not install matrix runtimes on the user's Mac or run release-preflight
`execute`/`resume` locally. Local `plan`/`report`, static validation, focused
diagnostics and isolated tooling selftests remain allowed, but do not replace
CI evidence. The serialized policy stage retains its historical name
`local-preflight`; it now describes CI-produced evidence, not a local task.

Use GitHub-hosted runners only: `macos-26` / Xcode 26.6 for Swift 6.3,
`xcode-27` / Xcode 27.0 for Swift 6.4 and the release evidence producer.
There is no self-hosted release runner requirement. Preflight enumerates every
required policy check into isolated jobs (at most six concurrent), provisions
only each job's exact runtime if missing, then verifies all 28 required receipts
against the same SHA before uploading a complete bundle. Do not replace a
missing pinned toolchain/runtime with an unverified newer version.
The package and canonical sample manifests accept Swift 6.2 (Xcode 26.3): keep
code that needs a newer compiler or Swift Testing behind `#if compiler(>=6.3)`,
inside the test body for a test. Only the advisory `swift-6-2.yml` workflow covers
Swift 6.2, on `macos-15`, with the core and sample package tests: after source
changes reach `main`, on `swift-6.2-*` branches and by manual dispatch. It is not part of `CI Required` or Release Preflight; do not add it to
either, or give it a `pull_request` trigger, without the owner's approval.

The 2026-10-06 policy supersedes the earlier 32-check requirement: only
`runtime-ios-18.5`, `runtime-tvos-18.5`, `runtime-watchos-11.5`, and
`runtime-visionos-2.5` are optional, omitted from the required gate without an
automatic advisory run. Their failed/unavailable evidence is not a PASS or
final-candidate runtime verification. The five SDK checks, three sample SDK
checks, toolchains, source test inventories and minimum deployment support
(iOS 18 / macOS 15 / tvOS 18 / watchOS 11 / visionOS 2) remain unchanged.

Keep all 28 required checks and exact-SHA/raw-artifact verification. Missing CI
runners, toolchains or required runtimes block the CI gate; never waive them or
fall back to local execution. The tag producer accepts only a successful main
CI preflight run for that exact SHA, not a manually preloaded local bundle.
A new candidate requires a new preflight; the failed earlier run cannot be
reused as release evidence. Tag and Release
publication still require separate user authorization. See RELEASING.md.

### Framework contracts

These rules are source-of-truth and are enforced by macro diagnostics, tests, and principle gates.

1. `@InnoFlow` features must declare the third reducer generic explicitly:
   `var body: some Reducer<State, Action, Never>` without app-boundary output,
   or the feature's typed `Output` when it emits one.
2. Public feature authoring must not directly implement `func reduce(into:action:)`.
3. Composition happens through `Reduce`, `CombineReducers`, and `Scope`.
4. `PhaseTransitionGraph` is an opt-in topology validator, and `PhaseMap` is the canonical post-reduce phase ownership layer.
5. Binding stays explicit through `@BindableField` (property wrapper) and `store.binding(\.$field, to:)`. The `to:` label is the canonical spelling; `send:` and unlabeled trailing-closure calls are semantically identical compatibility spellings that continue to resolve without deprecation. A binding InnoFlow hands to SwiftUI (`Store.binding`, `ScopedStore.binding`, `presentationBinding`) sends its action inside the binding's transaction, so `binding.animation(_:)` applies to the state change when the store reduces the action at once (`BindingTransactionTests`); a write made during a drain is queued (contract 8) and reduced outside that transaction.
6. `BindableProperty` is a low-level storage type — never authored directly in public features.
7. InnoFlow owns business/domain transitions only.
8. `Store.send(_:)` returns a `FlowTask`; action-tree waiting and cancellation
   must remain scoped to the originating dispatch. A `send` made while the
   store is draining its action queue (from an Observation callback during a
   reduction, for example) is queued and returns before it is reduced; that
   drain reduces it before the call that started the drain returns. A cancelled dispatch does
   not wait for the turn of a root interpreter walk that has not started:
   cancelling the dispatch, from whichever thread, drops that walk's effect
   and context and then ends its activity before `cancel()` returns. A turn
   that comes meanwhile leaves that activity to the cancellation, so the
   dispatch does not finish before the drop. A walk claims its activity as
   it starts, under the lock that marks the dispatch cancelled, so it either
   starts and is cancelled as running work or never starts.
   Optional-child ownership metadata must preserve bare send/output synchronous
   scheduling. A queued child action retains its owner through admission, while
   parent effects returned after admission remain independently owned.
   Recheck dispatch cancellation before reducing queued actions and delivering
   immediate outputs; already-applied state changes are not rolled back.
   Cancellation a reducer returns (`.cancel`, `cancelInFlight: true`, a newer
   debounce request, a `latest` lane request) is accepted in the MainActor
   turn of that reduction when the interpreter reaches it without awaiting
   asynchronous work in every order it may run `merge` children: tokens of every earlier effect are marked and their
   MainActor-owned work is released before the drain that ran the reduction
   returns (before `send` returns, for a `send` not made during a drain), so
   the cancelled work can no longer have an action reduced. The effect that issued the
   request keeps its declaration order: an earlier `concatenate` sibling of a
   `.cancel` still runs, and the cancel covers its own effect when the
   interpreter reaches it (`merge` children have no order). A `latest`
   request that its lane will admit is accepted completely in the turn: the
   lane's earlier request is displaced and reported as superseded, and every
   other earlier effect under its ID is released and recorded, so nothing is
   left half-cancelled when the replacing dispatch is cancelled before its
   effect is interpreted. A `latest` request that a lane with another policy
   will reject changes nothing. The turn decides every lane request it
   reaches against the lane state of that turn, with the rule admission
   applies, and the interpreter reports exactly that decision later: a
   request the lane rejects, or whose own tree cancelled its lane ID first,
   completes without awaiting, so a later sibling is still accepted in the
   turn. A lane request whose outcome depends on the order of `merge`
   children is not decided in the turn: one that shares its lane with a
   lane request in another branch of an enclosing `merge`, whose IDs
   another branch cancels, or that its lane admits or rejects differently
   once another branch has requested the cancellation of an ID carried by a
   request holding the lane (a `latest` lane's running request or the
   request it is held for, or a serial lane's pending request), wherever
   that work lies in its branch. The turn accepts no `latest` replacement
   for such a request and nothing behind it in its branch; its admission
   decides it. Work whose
   context another branch's `.cancel` covers is treated the same way, even
   when the work's own path cancelled that ID first, so a cancellation behind
   it is accepted when the interpreter reaches it. The ID cancellation of a
   request that cancels in flight (`cancelInFlight: true`, a debounce, a
   `latest` lane request) covers only sequences issued before its own, so in
   another branch such a request counts against the requests holding a
   lane, not against a lane request's own IDs. Within one sequence a
   debounce still replaces a pending debounce under its ID and a `latest`
   request displaces its own lane's requests, but the turn decides no work
   inside a debounce and no request whose lane another branch requests; a
   throttle requests no cancellation. A
   `latest` request merged only with work that touches neither its lane nor
   its IDs, such as `.merge(.send(.loading), latestRun)`, is still accepted
   in the turn. A `latest` request accepted in a reduction turn holds its
   lane, one it displaced or one that was closed, as the open `latest` lane
   under its ID until the request is admitted or can no longer proceed.
   A throttled subtree is accepted when its window admits it. `Store` and
   `TestStore` share this acceptance through
   `ReductionTurnCancellationAcceptor`; a test must receive the actions a
   production store reduces, under the TestStore delivery rules in "Testing
   dispatch ownership". A dispatch whose effect is cancelled before it was
   interpreted still records the cancellation in diagnostics, and so does a
   dispatch whose declared work an ID cancellation releases before that work
   is registered, when the interpreter skips the work, including a throttle
   request whose ID is cancelled while its clock is read. Cancelling a
   dispatch records its cancellation before its termination, from whichever
   thread it is cancelled: the dispatch does not finish while the
   cancellation is being published, and work that ends meanwhile leaves the
   completion to the cancellation.
   No suspension may separate cancellation acceptance from releasing that
   work, with or without diagnostics. All Store effect bookkeeping, including
   run tasks, is MainActor-isolated: `cancelEffects(identifiedBy:)` and
   `cancelAllEffects()` complete without suspending, and `Store.deinit`
   delivers task cancellation synchronously. Task-cancellation handlers of an
   effect operation therefore run where cancellation is delivered, which can
   be the main thread.
9. Reducer `Output` is typed and ephemeral. Persisted or renderable data stays
   in `State`, and parent output lifting is explicit through `mapOutput(_:)`.
   Output-free reducers and effects may use `promoteOutput(to:)`, available
   only for `Output == Never`; real output must never be silently discarded.
10. `send(_:capturingOutputs:)` installs a single-consumer dispatch output
    stream before enqueue. It captures only the root action and descendants;
    store-wide `outputs()` remains the live broadcast surface.
    Cancelling the captured stream's awaiting task cancels only its dispatch;
    normal completion and broadcast subscriber cancellation must not do so.
11. `strictPhaseTotality: true` is an opt-in compile-time declaration gate. It
    requires `phaseManaged: true` and direct source/target coverage of the
    enum the static `phaseMap` is typed over, when its declaration names an
    enum the feature declares, directly, in a nested type or through a
    typealias declared there. When the macro cannot resolve that type, strict
    mode checks the nested `Phase` and the default warning reports nothing.
    Within 6.x the check of another enum reports only on a declaration the
    check of `Phase` reports on, so a declaration 6.0.x accepted stays
    accepted. Dynamic trigger semantics remain verified through
    `requireComplete(...)`.
12. Scheduled run lanes are Store-local and bounded. Handle admission
    rejection explicitly; serial execution is not a persistence transaction,
    retry, rollback, or exactly-once guarantee. A `latest` replacement must
    publish its new lane generation before any suspension. Inherited effect
    cancellation IDs also own pending scheduled requests: cancelling one
    removes its pending request and returns queue capacity immediately. A
    pending request whose dispatch or ID was cancelled never counts toward
    capacity or `pendingRequestCount`, even before that cancellation reaches
    the scheduler. A running serial or drop lane keeps its physical slot
    until the operation actually returns.
13. `FlowScope` owns only explicitly tracked dispatches. Closing one scope must
    not cancel sibling scopes, untracked work, or an entire Store. Cancelling
    the caller starts owned cancellation even while the scope body is awaiting
    unrelated work; every normal, throwing, and cancelled return still joins
    the same close operation. Closing joins only work the tracked dispatches
    started: a tracked dispatch whose walk still waits for its turn finishes
    when the close cancels it (contract 8).
14. `StoreDiagnostics` remains opt-in, bounded, and payload-free. `DispatchID`
    is correlation metadata, not a domain identity or effect cancellation ID.
    Only a submitted dispatch can become active; late events may remain in
    bounded history but must never resurrect terminated work.
15. Test invariants run once after composed reduction. Scenarios and scoped
    output helpers remain testing-only and must preserve root queue semantics.
16. Closure-based `select` calls are independent by default, even at one
    call site. A stable semantic `id:` may reuse only a live handle with the
    same owner, call site, selector signature, and value type; it must cover
    captured inputs and is weakly cached. A key-path-only selection keeps one
    identity while it is referenced, and its owner retains it from a read
    until that read's notification plus one more. A synchronous read in
    the callback renews retention. A selection that is never
    read, or goes unread across two notifications, is released and, once it
    retires (contract 21), its key path is no longer evaluated. Every 64 of
    its refresh passes the owner sweeps the selections it retains: one read
    and then neither read nor changed for a bounded number of sweeps — one
    at first, twice as many after each read that answers, at most 1,024 — is
    sent one notification without a value change, which a live reader
    answers by reading it again, and one notified before the previous sweep
    and not read since is released. A read whose value never changes thus
    keeps its key path evaluated for a bounded number of passes, not for the
    owner's life, and every reader is notified before a release. A liveness
    read (`isAlive`) observes the
    owner's liveness — the parent `Store`'s release, or the `ScopedStore`'s
    deactivation — and does not retain the selection; its reader is notified
    when the owner is deactivated, even after the selection was released. A
    state read — `state`, a dynamic member, a binding's getter,
    `requireAlive()` — observes the value but not the projection's liveness,
    so deactivation notifies only liveness readers (`isAlive`,
    `optionalState`, `optionalValue`), and a binding's getter returns the
    last snapshot without the stale-read diagnostic. The first state read
    during a removal notification counts while the row is still live.
    A collection row that
    had view readers — a `state` or dynamic-member read, or a dynamic-member
    read of a selection created on it, while it was alive — when the removal
    of its element deactivated it answers `state` and dynamic-member reads
    with its last snapshot from then on, and every selection created on it,
    also one created after the removal, answers dynamic-member reads with its
    last value, without the diagnostic, since SwiftUI can evaluate a body
    that read the row after dropping the row, whatever invalidated that body
    (the row's own value, another selection, `@State`, the environment). A
    selection keeps answering so while the row's store is alive, also once
    the store dropped the row with its element: a view can hold a selection
    without the row. A row without such a read before its deactivation keeps
    the diagnostic for itself and its selections, as does every other stale
    read, including one after the release of the parent store, or of a row
    released without such a deactivation; `optionalState` and
    `optionalValue` return `nil`, and `requireAlive()` still traps. A
    `ScopedStore` that is released without being deactivated notifies no
    one, so a reader that needs that notification holds the scope.
    Creating a key-path selection never records an Observation access on the
    parent. Nothing retains a closure-based selection (`dependingOn:`,
    `dependingOnAll:`, a selector, with or without `id:`) after the reading
    body returns, so obtaining one — created, or returned from the `id:`
    cache — records the read of the parent's state that creating it records,
    as in 6.0.x; a cache hit records that Observation access without reading
    the state, so a reducer can obtain a cached selection of its own store
    while the store reduces. A reader that reads a handle it holds, instead
    of obtaining the selection again, is notified through the selection
    alone. Selection creation never traps: a selection
    created on a projection that is no longer alive reports that through its
    own accessors. Parent
    release invalidates tracked projection liveness and optional reads on
    MainActor before Store deinitialization finishes.
17. `IdentifiedArray` equality and hashing include stored ID-to-position mappings
    as well as ordered element values. Identity-only replacement must refresh
    root/scoped key-path, dependency, and memoized selections. Custom identity
    projections must remain stable for each stored element.
18. `ManualTestClock.sleep(for:)` must check pre-existing task cancellation even
    for zero or negative durations, matching `StoreClock.continuous`. Uncancelled
    nonpositive sleeps must not park; cancelled sleepers must release their
    registration and leave the clock reusable. Every clock wait is bounded: a
    wait whose event never happens throws `ManualTestClock.WaitTimeout` instead
    of suspending the test. `advance(by:)` moves time in one jump; periodic
    work is driven with `advance(by:inStepsOf:onceSleepersReach:)`. A wait
    without `timeout:` uses the clock's own `waitTimeout`
    (`ManualTestClock(waitTimeout:)`, default ten seconds). The stepped
    advance threshold counts every suspended sleeper, and a zero duration
    still waits once. A clock or `TestStore` deadline above one day is clamped
    to one day.
19. `TestStore` records at initialization whether a Swift Testing test owns it
    and reports every diagnostic through that framework: deinitialization
    diagnostics, and failures of calls made from a task that does not inherit
    the test's task-local values (a detached task, a task created in a
    callback). Neither an isolated deinitializer nor such a task can observe
    `Test.current`, so the channel must not depend on it. The assertion
    helpers that take no store (`assertCasePathExtracts`,
    `assertPhaseMapCovers`, `assertValidGraph`, `assertPhaseCoverage`) have
    no owner to record: they report through Swift Testing when a Swift
    Testing test is running in the calling task and through XCTest otherwise,
    so under Swift Testing they are called from a task that inherits the
    test's task-local values.
20. Weakly referenced scopes and tokens remove their own registry entry from
    a deinitializer that takes the registry lock. A reference loaded from weak
    storage must leave the critical section before it is released; a
    critical section may prune entries whose weak reference is already nil,
    but it never drops a strong reference it loaded.
21. A projection dependency key determines its change predicate. Key-path
    selections and single scopes compare values; collection scopes compare
    element identity in their own registry storage. A refresh pass compares
    the states before and after an action only under the dependency keys and
    collections registered when it began: a projection that an observer
    callback creates during the pass under a new key is first compared by
    the next pass, and one under a key registered before can be refreshed in
    that pass with the projections the key already had. A projection retires
    when it deactivates and when its deinitializer runs, on the thread that
    released its last reference, right after that release. A pass
    evaluates a bucket's predicate only while an observer of the bucket is
    not retired and prunes the bucket otherwise, so no pass that begins
    after a projection retired evaluates its key path on its behalf: after
    a release on the MainActor no later pass does, while a release on
    another thread whose deinitializer has not yet run can let the passes
    that run meanwhile evaluate it, also for states reached after the
    release.
    Releasing a single scope notifies no one; the selections it retained
    after a read are released with it. A single scope's key path is read
    from the state the scope was created from until the scope retires, and
    a collection key path while a row scoped from it has not retired — a
    row retires when its deinitializer runs or the removal of its element
    deactivates it — while the store retains the rows of the active family
    until their elements are removed or the signature changes; those key
    paths must stay valid for every such state. Registry storage is never accessed while an
    observer callback runs or an observer reference is released.
22. A collection scope refreshes only the rows a change can affect: the
    changed element's row for a value change, the changed or removed
    elements' rows for a structural change, and none when the collection
    storage is untouched. Rows index their positions once per structural
    change; a row of the active row family never scans the collection to
    find or miss its element when the collection has contiguous storage.
    Bitwise-identical elements are unchanged by definition; elements whose
    copies differ only in padding fall back to `==`. A collection without
    contiguous storage refreshes every row on a structural change. A removed row is
    deactivated by the pass that classifies its removal, also when a
    callback scopes the collection again during that pass, through the same
    or another action path. A row whose id occurs more than once resolves its
    first occurrence. A scope during that pass, before or after the pass
    classifies the change, changes none of these rules: with contiguous
    storage a row that only moved is not refreshed and a removed row of the
    active family does not scan, and a duplicated id still follows its first
    occurrence. A body that calls `scope(collection:)` depends on the
    collection's structure — its ids, their order and their number — and on
    the parent state only while the collection is empty or its key path is
    shared, and for the evaluation that creates the rows (creating a row
    reads the parent state, so the next action evaluates that body once
    more); repeating the call without a structural change returns the same
    rows without reading the collection. The store retains one row family
    per collection key path. A scope through another signature (action path
    identity or child type) replaces it, and the replaced rows that no
    caller kept are released without a notification, so the key path is
    shared from the first such replacement until the store retains no row
    of it: a body whose rows were replaced is evaluated again after the next
    action, once, and every body that scopes the key path meanwhile depends
    on the parent state, as in 6.1.0. A later replacement notifies no one,
    so two bodies with different paths never invalidate each other without
    an action. A send through a row that the removal of its element
    deactivated returns a finished task, reaches no reducer, and is reported
    through `StoreInstrumentation.didDropAction` with reason
    `.missingChildState` without a diagnostic, since SwiftUI runs a removed
    row's `onDisappear` and a control's binding setter after the removal; a
    send through a projection whose parent store was released keeps its
    debug diagnostic.
23. A Store walks the effects it interprets one at a time, in the order it
    created their root interpreter tasks. A task whose turn has come when it
    runs walks its effect there. One that runs while an earlier walk has not
    finished leaves its walk with the store, which starts it in a MainActor
    task created at the end of the job in which the walk before it finishes:
    behind every job queued before that point, everything that job created
    among them, and ahead of every job queued after it. Never hand a walk
    over by resuming a suspended task: a task awaiting another task's value,
    or a continuation resumed on the MainActor, re-enters through the global
    executor at a load-dependent point. The task that walks a waiting effect
    carries the priority of the task created with the effect and the
    task-local values of the interpreter that started it, which the code
    that sent an earlier action set; the task created with the effect keeps
    awaiting the tasks of the turn before it, so priority escalation still
    reaches a suspended walk, also once that turn's walk was handed off. A turn whose dispatch
    was cancelled or whose store is gone still waits for the turns before it
    and takes a MainActor job of its own; a dispatch cancelled before its
    walk started does not wait with that turn (contract 8). Where a
    suspended walk resumes remains a race. A drop report (the
    `.missingChildState` report `IfLet`/`IfCaseLet` return in release
    builds, and `ForEachReducer`/`ForEachIdentifiedReducer` return for a
    removed row) is not interpreted work: the Store reports it while it
    handles the action and classifies the rest of the effect as the tree its
    reducers return with `.none` in the report's place, so
    `.merge(.send(x), report)` drains `x` with the reduction and a report
    never creates a root interpreter task or takes a job level. The Store
    records every report of the effect, in the order the tree declares them,
    before it emits or starts any of the effect's work, wherever the tree
    declares it, with the cancellation ID an interpreter reports it with:
    that of the innermost `cancellable`, `debounce` or `throttle` around it,
    or of the optional-child lifetime that owns it. 6.1.0 and earlier
    interpreted the effect around an `IfLet`/`IfCaseLet` report and recorded
    the report when the walk reached it: after a sibling `.send` declared
    ahead of it was emitted, later for a report inside a debounce or
    throttle or behind a `.run` in a `concatenate`, and not at all where the
    walk did not reach it, as in a dispatch cancelled before its walk.

`IdentifiedArrayTests` and `ManualTestClockTests` lock contract 17 and the
sleep rules of contract 18, and `ProjectionLifetimeConsistencyTests` locks the
selection rules of contracts 16 and 21; all three are in the focused platform
runtime inventory. Every suite named `…ConsistencyTests` must be in that
inventory (`scripts/validate-focused-runtime-result.py` rejects an unreviewed
one at simulator discovery), so keep wall-clock measurements out of them. The
other contracts added after them are locked by host suites that are not in
that inventory: `ReducerCancellationAcceptanceTests`,
`ThrottleTrailingFallbackTests`, `TestStoreReductionTurnCancellationTests`,
`TestStoreDeliveryOrderTests`, `EffectRunAdmissionCancellationTests`,
`ProjectionReleaseScalingTests`, `ProjectionRetentionTests`,
`CollectionProjectionRefreshTests`, `EffectCancellationScopeTests`,
`ManualTestClockDeadlineTests`, `ClockStepDeadlineTests`,
`TestStoreOwnerFrameworkReportingTests`,
`StoreRootInterpreterHandoffTests`, `DropReportHandlingTests`,
`DropReportTimingTests` and `DropReportCancellationIDTests` (contract 23),
`StoreRootTurnCancellationTests` with `FlowTaskUnstartedActivityTests`
(contracts 8 and 13 for a walk waiting for its turn),
`ThrottleWindowEndTests` with `TestStoreThrottleWindowTests` (the end of a
throttle window, "Runtime completion and result mapping"),
`ThrottleUnrelatedCancellationTests` with
`TestStoreThrottleUnrelatedCancellationTests` (the windows an ID cancellation
leaves as they are, the same section),
`ThrottleHeldFrameObligationTests` with
`TestStoreThrottleHeldFrameObligationTests` (the awaiting frames a window
owes the work it fires, the same section),
`ThrottleLifetimeCloseReleaseTests` (a closing lifetime's windows, the same
section),
`ProjectionReleaseEvaluationTests` (contract 21 for released projections) and
`ProjectionStateReadLivenessTests` with `CollectionRowRemovalTests`,
`CollectionRowUnreadValueRemovalTests` and `CollectionRowViewedRemovalTests`
(the state reads of contract 16),
`KeyPathSelectionQuietRetentionTests` (the quiet-retention sweep of contract 16),
`CollectionRowRemovedSendTests` (a send through a removed row, contract 22) and `CollectionScopeObservationTests` (what a
body that scopes a collection depends on, contract 22). Run
targeted local tests when changing them; the full release/runtime matrix
remains CI-only.

Macro-first means `@InnoFlow` is the canonical feature-authoring path, while
`InnoFlowCore` remains a deliberate compiler-plugin-free runtime and recovery
boundary. Keep plugin trust, SwiftSyntax fallback, sandbox, and CI guidance in
`docs/MACRO_OPERATIONS.md`, and enforce that contract with
`scripts/check-macro-operations.sh`.

Cross-framework ownership:

- The app boundary or another navigation layer owns concrete route stacks and navigation transitions.
- Transport and session lifecycle stay outside InnoFlow.
- Construction-time dependency graphs stay outside InnoFlow and enter reducers as explicit bundles.

Cross-platform implementations live in this repository and share the semantic
contract in `contracts/SEMANTICS.md`. Swift remains macro-first, Kotlin offers
`@InnoFlow` KSP generation with a compiler-plugin-free `FlowFeature` fallback,
and TypeScript uses the declaration-first `defineFlow` boundary. Platform
packages have independent release versions; changes to shared semantics must
update the affected conformance tests, the repository gate, and CI. Do not
reshape the existing Swift API merely to match the Kotlin or TypeScript 1.0
runtime.

## Project Overview

InnoFlow is a SwiftUI-native architecture framework built around:

- `Reducer<State, Action, Output>` (`Output == Never` for reducers without app-boundary events)
- `Store`
- `EffectTask<Action>`
- `FlowTask`
- `TestStore`
- `@InnoFlow`
- `@BindableField`

The data flow is:

`Action -> reducer composition -> state mutation + ReducerEffect/Output -> Store runtime -> View or coordinator`

The Kotlin/Android and React/TypeScript package layout, consumption examples,
and independent release boundary are documented in
[`docs/MULTIPLATFORM.md`](docs/MULTIPLATFORM.md).

## Authoring and testing

Use [contributor recipes](docs/CONTRIBUTOR_RECIPES.md) for the relevant change.

- Start with [feature declarations](docs/CONTRIBUTOR_RECIPES.md#official-authoring-style) and
  [composition](docs/CONTRIBUTOR_RECIPES.md#composition-primitives) when adding reducers.
- Check [case-path synthesis](docs/CONTRIBUTOR_RECIPES.md#casepath-auto-synthesis) before
  changing macro output, conditional cases or `@InnoFlowCasePathIgnored`.
- Keep `PhaseMap` and its derived graph consistent. Follow the
  [phase model](docs/CONTRIBUTOR_RECIPES.md#phase-driven-modeling) when transitions change.
- Cover observable state, effects, typed output and cancellation in the
  [affected tests](docs/CONTRIBUTOR_RECIPES.md#testing).

## Repository Structure

```text
InnoFlow/
├── Sources/
│   ├── InnoFlow/                        # authoring facade + macro declarations
│   │   └── InnoFlow.swift
│   ├── InnoFlowCore/
│   │   ├── Reducer.swift
│   │   ├── ReducerComposition.swift
│   │   ├── ReducerOnChange.swift
│   │   ├── ReducerOutputMapping.swift
│   │   ├── Store.swift                  # main actor state owner + action queue entry point
│   │   ├── Store+EffectDriver.swift
│   │   ├── Store+CancellationAcceptance.swift  # reduction-turn cancellation
│   │   ├── ReductionTurnCancellation.swift     # acceptance pass shared with TestStore
│   │   ├── StoreOutputHub.swift         # live typed reducer-output broadcast
│   │   ├── StoreEffectBridge.swift      # store/runtime bridge
│   │   ├── EffectRuntime.swift          # MainActor run-task bookkeeping
│   │   ├── StoreActionQueue.swift       # queued action drain support
│   │   ├── StoreRootInterpreterLine.swift      # root interpreter turns, handoff, walk payload
│   │   ├── ProjectionObserverRegistry.swift
│   │   ├── StoreCaches.swift
│   │   ├── StoreLifetimeToken.swift
│   │   ├── ScopedStore.swift            # child projections + collection scoping
│   │   ├── SelectedStore.swift          # derived read models + dependency-aware refresh
│   │   ├── BindableField.swift
│   │   ├── BindableProperty.swift
│   │   ├── EffectTask.swift
│   │   ├── FlowTask.swift               # per-dispatch effect-tree lifetime
│   │   ├── EffectWalker.swift
│   │   ├── EffectDriver.swift
│   │   ├── StoreInstrumentation.swift
│   │   ├── CasePath.swift
│   │   ├── CollectionActionPath.swift
│   │   ├── ActionMatcher.swift
│   │   ├── PhaseMap.swift
│   │   ├── PhaseTransitionGraph.swift
│   │   └── PhaseValidationReducer.swift
│   ├── InnoFlowSwiftUI/
│   │   ├── Store+SwiftUIBindings.swift  # binding surface
│   │   ├── Store+SwiftUIPreviews.swift  # Store.preview(...)
│   │   ├── Store+Presentation.swift
│   │   └── EffectTask+SwiftUI.swift
│   ├── InnoFlowMacros/                  # @InnoFlow implementation
│   └── InnoFlowTesting/
│       ├── TestStore.swift
│       ├── TestStore+Public.swift
│       ├── TestStore+EffectDriver.swift      # EffectDriver conformance only
│       ├── TestStore+EffectLifecycle.swift   # task and delayed-effect ownership
│       ├── TestStore+Finish.swift
│       ├── TestStore+Output.swift
│       ├── TestStoreActionQueue.swift        # deterministic test action delivery
│       ├── TestStoreRunSupport.swift         # run endpoint, bridge, and start gate
│       ├── TestStore+DeliveryOrder.swift     # Store-order delivery of buffered actions
│       ├── ScopedTestStore.swift
│       └── ManualTestClock.swift
└── Examples/InnoFlowSampleApp/
```

## Commands

```bash
swift test --package-path .
INNOFLOW_TESTSTORE_EFFECT_TIMEOUT=10 INNOFLOW_TEST_WAIT_SCALE=5 swift test --package-path . --parallel
swift test --package-path Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage --jobs 1
xcodebuild -jobs 1 -project Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj -scheme InnoFlowSampleApp -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
./scripts/principle-gates.sh            # full suite: static gates + release builds + test runs
./scripts/principle-gates.sh --static   # fast local iteration: static gates only
./scripts/principle-gates-selftest.sh  # negative controls for validation tooling
./scripts/run-coverage.sh              # candidate-bound instrumented coverage + module floor
```

## Contribution rule

If a change violates the documented authoring model or ownership rules, update:

- macro diagnostics
- tests
- principle gates
- CI

Do not leave the rule enforced only by prose.

### Runtime completion and result mapping

A throttle window fires the newest trailing request that can still proceed: cancelling the newest request — through its dispatch or through an ID only it carries — gives the window, with its timer, back to the newest retained request that can still proceed (a bounded number of superseded requests is retained), independent of whether the cancelled effect had been interpreted; the window resets only when no retained request can still proceed. A window ends in the MainActor turn in which its timer fires: the timer selects the request to fire there, or finds none. Until then a request belongs to the window, also one that reads the clock after the window's deadline while the window holds a trailing request that can still proceed (a trailing request becomes its newest, a leading-only one is dropped), so a late timer never loses the window's trailing request to a new window; a window past its deadline with no such request has ended, and the request that opens the next window releases it, its stopped timer recording no drop. A request's hold keeps its dispatch waiting until the window ends — a leading opener, a superseded or bounded-out trailing request, the fired request — and ends there. From the fire on, never before, the fired request's dispatch owns the timer's task, which walks that request's effect: the dispatch waits for the walk, and cancelling the dispatch cancels the task. A request that an ID cancellation removes from a window's retained requests no longer holds its dispatch: the dispatch, and the interpreter frame of an awaited request, are released at once, while the window keeps its timer for the requests it still holds. An ID cancellation changes only the windows that carry its ID, through their owner or a request they retain. Any other window stays as it is, also the retained requests that can no longer proceed (for example because their dispatch was cancelled): it never fires them or falls back to them, drops them when a cancellation of an ID it carries reaches it, when it takes a new trailing request, or when it ends, and a request that joins it later still inherits from them that the window's fired work is awaited. A `TestStore` applies ID cancellations to windows the same way. The interpreter frame of an awaited trailing request (such as the next step of a `concatenate`) waits until the window has ended and the work it fired has returned, also another request's work, so awaited work stays ordered behind the window's trailing work, and the frame keeps its own dispatch waiting meanwhile. A window owes this to every such frame it still holds, whichever of its requests carry the wait: it walks the work it fires awaited while it holds one, also when the frame's request was pushed past the retained bound and every request that inherited its wait has left the window. Apart from waits that do not come from a window, such as a scheduled run's admission behind work running in its lane, such frames are the only way a dispatch waits for work a window fired for another request: the step after one of its awaited trailing requests, and — when a window fires the dispatch's own request and walks its effect awaited because a request in that window is awaited — a throttle inside that fired effect, whose frame waits the same way for the work its own window fires. Cancelling the dispatch stops such a frame at once, before or after the fire, by cancelling the frame's task — for a frame inside a fired walk, the timer's task, so that walk stops and the frames waiting on its window continue; a cancellation that stops the composite a frame runs in stops it too. The frames a window releases together continue one at a time, in the order the window took their requests, in a `Store` and a `TestStore` alike. The runtime owns shared throttle completion even when callers discard every handle. Dispatch observers detach independently on cancellation; they never cancel another dispatch's shared timer. Completion and cleanup are idempotent. `perform` maps directly thrown CancellationError to failure unless authoritative cancellation was accepted; general run/AsyncSequence cancellation remains a separate contract.

### Testing dispatch ownership

`TestStore.send`, scoped sends, and phase sends return discardable `TestStoreDispatch`. Effect actions retain their originating context and a queue activity lease through reduction and descendant registration. A buffered effect action is one a Store would already have reduced, and a buffered output one it would already have published. Both buffers keep the order in which a Store handles the values. A plain `.send` or `.output` that a received action's reduction returns (also mapped, lifted by `Scope`, under ownership metadata, or beside a drop report, which the test store leaves out of the effect before classifying it, as a Store does) is queued right behind that action, an output ahead of every output published after it, at any depth. A Store hands any other effect to an interpreter task it creates while it handles the action, and MainActor tasks start in creation order. A test store queues a MainActor marker task, the action's anchor, at the same points — every effect-action delivery outside a walk it follows (a value that walk delivers takes the walk's next level), and every send (also scoped or phase), when it begins — starts such an effect only once its anchor has run, and queues the values that walk delivers before it first suspends at the anchor's position, however late the test receives. `send` and `receive` of such an action therefore let the MainActor jobs queued before the anchor run first, and the jobs a test queues after they return run after the anchors of the interpreter tasks that walk creates. Those anchors are queued when the anchor before them runs: each level stands for the MainActor jobs a Store queues while a job of the level before runs, and among the values of one level the order of the jobs that deliver them decides. A chain has sixteen levels; deeper positions — a deeper follow-up's, a composite task's, or a walk's start or resumption there — share the sixteenth, and an action the test never receives queues sixteen markers. A send takes its place, and queues its anchor, when it begins, since a Store reduces the sent action and creates its interpreter task in that job: it first reduces the buffered values a Store handled before the send (those delivered before it, their plain follow-ups, and the values of interpreter tasks that ran before the send began), then the sent action, whose plain follow-ups share the send's place, and only then starts, in order, the drained effects whose walks had not started when the send began and every interpreted one behind them, also when the drain suspends; values delivered from the send on stay buffered behind the sent action. A Store starts a root interpreter walk only once the one it created before has finished — in its own interpreter task when that has happened by the time the task runs, otherwise in a MainActor task it creates at the end of the job in which that walk finishes, behind every job queued before that point and ahead of every job queued after it — and a walk can suspend before it finishes: a throttle reads its clock (also the test store's default clock, as a Store's does), and a scheduled run (`.run(id:policy:)`) waits for admission. The test store follows every interpreted walk until it returns, in that order, and records where it finished: a walk whose predecessor had not finished when the walk's anchor ran starts at the next level after the point where the predecessor finished, the job in which a Store starts it when the predecessor finished there, and what a walk delivers after each suspension is handled one level deeper than before it — nested throttles, or a throttle around a scheduled run, suspend more than once — behind every job queued before it suspended, where a Store resumes it at the earliest (a Store resumes a suspended walk through the global executor, so it can continue later, behind jobs queued after that point, depending on how soon the global executor hands it back relative to the MainActor's other jobs, and the walk waiting for it then starts later with it). When that level's marker ran only after a send began, the value is behind the sent action, which can cancel it, as in a Store whose send comes right after that walk started. A Store walks the children of an unawaited `concatenate` in a MainActor task it creates while the walk that starts it runs, one level deeper, and each child of an unawaited `merge` once a task group has handed it to the MainActor, two levels deeper at the earliest (an optimized build walks it there, a debug build a job later), where the children race; the test store follows such a task's walk, starting a `merge`'s children in declaration order, until it returns or awaits other work, and takes no buffered value that such a task can still precede while it is pending: a send's drain waits for the task, and `receive`, `receiveOutput` and `finish()` wait for it within their timeout and stop waiting when the calling task is cancelled, so with a zero timeout they take only a value no pending task can precede. Work a walk awaits or leaves to another task (a run, a timer, the children of an awaited `merge`), and what a composite task delivers once it has awaited such work, deliver at their delivery, a known limitation since 6.0.x: a Store can reduce those values before jobs the test store places ahead of them, even when the test receives as early as it can, and a value of that work delivered from a send on is behind the sent action, which can cancel it, although a Store typically reduced it before the send; a test that needs it first receives it before sending. Where a Store's order is a race, such as a run's next emission against the interpreter task created while a follow-up of its previous emission is reduced, the test store's own scheduling decides it, and a test can receive either order; for a suspended walk (and so for the walk that waits for it) and a composite's task, it takes the earliest point at which a Store resumes or starts it, apart from positions past the sixteenth level, which can place a value before jobs a Store runs first. These rules describe calls a test awaits one after another: a `send` or `receive` that begins in another task while an earlier call is still walking an effect does not wait for that walk, so what it delivers can come before values a Store handles first. Only two kinds of cancellation remove a buffered value: one applied while the test reduces a received or sent action — its reduction and reduction-turn acceptance, which remove the covered values a Store would have delivered after that action (for a sent action, every value delivered from the send on), and a walk of its effect that the test store follows, which removes those a Store would have delivered after where that walk runs — except the ones its own effect delivered; and one the test issues itself — `cancelEffects(identifiedBy:)`, `cancelAllEffects()`, a dispatch's `cancel()`, and the cancellation of remaining work when a drain times out or `finish()` fails — which removes every covered value, as in 6.0.x. No other cancellation removes a delivered value. A cancellation that a step of a followed walk requests (`.cancel`, `cancelInFlight: true`, a debounce, a `latest` lane request) is applied when the walk reaches the step, and the test store follows a walk past the actions it buffers. A Store reduces a delivered action before the walk goes on, so when that reduction cancels an ID the step is under, a Store skips the step and still delivers what the step would have cancelled, while the test store runs the step and does not deliver it, a known limitation since 6.0.x: in `.concatenate(.send(.stop), .cancel(b).cancellable(a), .send(.next).cancellable(b))` with `.stop` returning `.cancel(a)`, a Store reduces `.next` and a test never receives it. Task `finish(timeout:)` is non-consuming and diagnoses only its own unverified actions/outputs in both exhaustivity modes. It never drains another dispatch. Global store finish remains the terminal/draining API. In `.off`, receiveOutput takes a ready output that matches; before it skips one that does not, it reduces the buffered actions a Store reduced before that output, so it never skips an output a Store publishes after the expected one; with no time left, as with a zero timeout, it reduces none of them and leaves that output buffered. A ready output that matches is taken even when a buffered action a Store reduced before it publishes an earlier one once the test reduces it, so a matcher that accepts both can receive the two in the other order. It progresses FIFO actions while it waits, checks output between actions, and shares one total deadline; with no output buffered and no time left, as with a zero timeout, it reduces no action and times out. Exhaustive global finish snapshots actions and outputs together before cleanup. A phase helper — `send` or `receive` with `tracking:through:`, or with `through:` a `PhaseMap` — checks the transition its action makes, from the phase right before that action is reduced to the phase right after: the buffered actions a send reduces first and the actions a non-exhaustive receive skips are reduced before it and are not checked, and no transition is checked when the expected action is not received (`TestStorePhaseTransitionTests`).

### Optional child ownership

Use opt-in `OptionalChildLifetime` / `.optionalChild(state:action:instanceID:reducer:)` to bind child effects to an explicit instance ID. Child reduction precedes the complete parent; all owner invalidations apply before effect execution. Instance IDs must change on reopening. Slots, collection elements, nested owners and Stores isolate equal raw effect IDs. Final composed state revalidates active ownership after parent collection removal or replacement. Instance-ID projections must be pure and stable. While a child is open, that revalidation reads every enclosing Scope/IfLet state key path, IfCaseLet case path and collection key path, the optionalChild state key path and the instance-ID projection after every action, so each must be evaluable on every state the parent reaches meanwhile. A positional subscript (`\.sections[2]`) traps once its element is removed and cannot be detected without evaluating it; reach elements through ForEachReducer/ForEachIdentifiedReducer or a nil-yielding identity lookup such as `IdentifiedArray`'s `[id:]` under IfLet. IfCaseLet lifetime identity uses declaration source coordinates; same-helper overlapping paths require distinct stable lifetimeID values. Parent/sibling work survives child closure, and noncooperative tasks remain physically active until return. Existing IfLet runtime behavior is unchanged; its state key-path input, like Scope, ForEachReducer, ForEachIdentifiedReducer, optionalChild and PhaseMap, must preserve Sendable. Hoisted key paths use `any WritableKeyPath<...> & Sendable`; captured subscript indices must be Sendable. Lifetime projections execute as MainActor Sendable closures without unchecked lock storage. See docs/OPTIONAL_CHILD_LIFETIME.md and MIGRATION.md.

### Macro migration diagnostics

Third-generic diagnostics offer source Fix-Its using the feature's actual Output or Never. Swift.Never is accepted as the same output-free type. Explicit-reduce repairs never silently discard typed output. Strict Phase totality evaluates active Phase and phaseMap conditional branches using the compiler build configuration; unavailable configuration is an explicit strict error, not fail-open coverage. Phase totality reads the phase type from the static `phaseMap` declaration: its `PhaseMap<State, Action, Phase>` annotation (also behind a typealias the feature declares) or, without one, the generic arguments or key path of its `PhaseMap` initializer. It checks that enum when the macro finds it in the feature, directly, in a nested type or through a non-generic typealias declared there outside `#if`, and otherwise checks the nested `Phase` in strict mode only; within 6.x it adds no diagnostic to a declaration 6.0.x accepted. An instance `reduce(into:action:)` over `State` and `Action` spelled through typealiases the feature declares directly is rejected with the explicit-reduce error, as in 6.0.x, and its Fix-It repairs it; so is one that writes a type in parentheses (`inout (State)`), or, where the feature declares `State` or `Action` itself as such a typealias (`typealias State = Model`), as the type the typealias stands for (`inout Model`). A method with a variadic action, or whose state or action is one of its own generic parameters, is a helper, whatever the parameter is named. The macro cannot see a typealias declared outside the feature, and the compiler then reports the redeclaration of the synthesized witness. A Fix-It keeps the content of what it rewrites: the `BindableProperty` repair keeps property observers and is not offered where the rewrite would lose a comment or a computed property's accessors, or where an observer reads the property or the value it is handed, and the explicit-reduce repair moves the method body with all its comments (the signature it replaces by `body` goes with its own) and is not offered for a method with generic parameters or a `where` clause of its own, or with a parameter that has a default value or an attribute, which `body` has no place for. Synthesized path helpers preserve availability but do not copy constructor-specific renamed metadata.

### Scheduler admission completeness

Scheduled runs recheck their exact cancellation context before reserving capacity. A delayed older sequence cannot supersede the current latest lane. Start admission occurs exactly once after task attachment; serial promotion skips invalid pending reservations without releasing a still-running physical slot. EffectAdmission includes cancelledBeforeStart and superseded. serial(maxPending:) and queueFull capacities use UInt, removing runtime invalidCapacity rejection. Public enum cases are fixed within 6.x; additions require a major-version review.

### Testing diagnostics and reproducible lifetimes

A scenario or explorer clock step waits for its sleeper threshold within the store's `effectTimeout` only; an unmet threshold is a reported failure (scenario) or a `.configuration` failure (explorer), never a completed step or a reducer reproduction. A failure that no user call site led to — a scenario step without call-site parameters that runs before any assertion on its store — is attributed to the running Swift Testing test, or, from a task that cannot observe it (a detached task, a task created in a callback), to the test that created the store, never to framework code (`ExplorationReplayAttributionTests`). Every generated step therefore reports at one place, so an exploration recognizes a reproduction by the failure's kind and signature and by the kind of step (send, receive or finish) the failure is attributed to, or by the reported place for a failure reported elsewhere, such as an invariant's declaration (`ExplorationFailureOriginTests`). Canonical Testing assertions carry fileID, filePath, line and column through asynchronous and scoped paths. Explicit legacy file: calls remain supported without default-call ambiguity. Active Swift Testing records a source-located Issue; XCTest uses XCTFail at filePath/line because XCTest exposes no column parameter. Public FlowScope construction is lexical via withFlowScope only. Scenario advance requires onceSleepersReach explicitly. Dispatch effectLedger is testing-only, bounded, typed, and closes after physical completion; it never changes reducer/runtime semantics.
