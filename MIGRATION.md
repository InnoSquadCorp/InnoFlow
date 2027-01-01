# Migration Notes

This file tracks release-to-release migration guidance when behavior, defaults, or artifact contracts change in a way that users must react to.

The published stable release is **6.1.0**, published on 2026-12-24 from tag
commit `f887c27768d44be0adb2512899730dd74cf00a59`. **6.2.0** is a prepared release
candidate that is not tagged or published yet. The entries below describe
changes in their respective tags; 6.0.0 and 6.0.1 tags do not have published
GitHub releases.
The current development skill fixture now validates exact 6.0.2. Its
[fresh consumer evidence](skills/validation.md) is separate from the historical
6.0.0 receipt retained in the 6.0.1 and 6.0.2 tags.

## 6.2.0

These notes describe the upgrade from 6.1.0 to the 6.2.0 release candidate;
until 6.2.0 is tagged and published they describe unreleased development. No
public API is removed. The [changelog](CHANGELOG.md) lists every change under
6.2.0; the items below can need test or source updates.

- The package builds with Swift 6.2 (Xcode 26.3) as well as Swift 6.3 and
  later; 6.1.0 requires Swift 6.3. Nothing changes on Swift 6.3 and later. On
  Swift 6.2 generated code spells `InnoFlowCore.CasePath`, not
  `InnoFlowCore::CasePath`, so a declaration named `InnoFlowCore` that the
  feature can see captures it. The other differences are in
  [Macro operations](docs/MACRO_OPERATIONS.md#swift-62-differences).
- `TestStore` reports every failure through the framework that created the
  store. A failed assertion made from a task that does not inherit the test's
  task-local values (a detached task, or a task created in a callback) went to
  XCTest and was lost under Swift Testing, so the test passed. Swift Testing
  now records such a failure as an issue without a test, and the run fails.
- A drop report from `IfLet` or `IfCaseLet` is recorded while the store
  handles the action, before any work of its effect, and an effect beside it,
  as in `.merge(.send(x), report)`, is handled as if the report were `.none`:
  `x` is reduced with the action, where 6.1.0 reduced it in a later MainActor
  job. `TestStore` delivers in the same order. `ForEachReducer` and
  `ForEachIdentifiedReducer` now report a row action whose row is gone with
  reason `.missingChildState`, without an assertion: their `reduce` returns
  the report, an effect whose `isNone` is `false`, where 6.1.0 returned
  `.none`.
- A key-path selection that was read and whose value then stops changing is
  asked whether it is still read: every 64 refresh passes its owner sweeps the
  selections it retains, and 65 to 128 passes after the read, then after
  twice as many sweeps each time a reader answers (at most 1,024 sweeps,
  about 65,000 passes), the selection's readers get one notification without
  a value change. A view re-evaluates its body, reads the selection again and
  keeps the same handle; when no reader reads it again, the next sweep
  releases it. Code that counts the notifications of a key-path selection
  can see these. In 6.1.0 such a selection stays registered, with its key
  path evaluated, until its owner is released or deactivated.
- The signpost adapters of `StoreInstrumentation`, `PhaseMapDiagnostics` and
  `PhaseValidationDiagnostics` mark public the action payloads
  (`includeActions`, `includeActionPayload`), cancellation identifiers
  (`includeCancellationIDs`) and phase information (`includePhaseInfo`) you
  opt into, so they appear in captured traces instead of `<private>`. Error
  descriptions stay private, also with `includeErrorPayload`. Check what you
  opt into before you capture traces outside development.
- `PhaseMap` is `Sendable`, so a feature stores its map in a plain
  `static let phaseMap`. A computed `static var` still compiles; a
  phase-managed feature builds such a map again for every action it reduces.
  Delete the workarounds a stored map needed in 6.1.0, where a plain
  `static let` is an error: `nonisolated(unsafe) static let phaseMap` now gets
  the compiler warning that the modifier is unnecessary, and your own
  `extension PhaseMap: @unchecked Sendable` the warning that the conformance
  was already stated. Either one stops a build that treats warnings as errors.
- A binding InnoFlow hands to SwiftUI (`Store.binding`, `ScopedStore.binding`,
  `Store.presentationBinding`) sends its action inside the binding's
  transaction, so `binding.animation(_:)` and `binding.transaction(_:)` apply
  to the state change. In 6.1.0 the setter dropped the transaction, so a
  screen that attached `.animation(_:)` to such a binding changed without an
  animation; it now animates. Remove the modifier where the change should
  stay unanimated. A write made while the store drains its action queue (from
  an Observation callback during a reduction, for example) is queued and
  reduced after its own transaction has ended, so that transaction does not
  apply to it: it is reduced inside the transaction of the send that started
  the drain, and is animated only when that one is. A write inside
  `withAnimation`, and a write without a transaction, are unchanged.
- A state read no longer observes whether its projection is alive. Removing a
  collection element, or releasing the parent store, no longer notifies a
  reader of `ScopedStore.state`, of a dynamic member, of `requireAlive()`, or
  of a `SelectedStore` member; it notifies the readers of `isAlive`,
  `optionalState` and `optionalValue`, as before. Code that waits for that
  notification, such as `withObservationTracking` around a state read to
  notice a removed row or a released store, reads one of those three instead.
  A row that a view read while it was alive answers `state` and
  dynamic-member reads with its last snapshot once its element is removed,
  where 6.1.0 stopped a debug build, and a selection created on it answers
  with its last value, also for a view that holds the selection without the
  row; a row without such a read keeps the stale-read diagnostic.
- A send through a collection row whose element was removed, from the row's
  `onDisappear` or a control's binding setter, returns a finished task and
  reaches no reducer, where 6.1.0 stopped a debug build. It is reported
  through `StoreInstrumentation.didDropAction` with reason
  `.missingChildState`, so instrumentation that counts dropped actions sees
  these.
- A view body that calls `scope(collection:)` depends on the collection's
  structure (its ids, their order and their number), not on the whole parent
  state, so an action that changes neither no longer evaluates that body
  again. A body that showed other state without reading it, and was kept
  current only by that evaluation, has to read the state it shows. A body
  still depends on the parent state while the collection is empty, while the
  collection is scoped through more than one action path or child type, and
  for the one evaluation that creates the rows.
- An effect ID cancellation changes only the throttle windows that carry the
  ID. In 6.1.0 every ID cancellation also dropped, from every window, the
  trailing requests that could no longer proceed, so a cancellation of an
  unrelated ID could change what a window awaited. Work after an awaited
  trailing throttle request, such as the next step of a `concatenate`, now
  always waits until the window has ended and the work it fired has returned;
  in 6.1.0 it could continue earlier once the window had pushed that request
  past its retained bound. `TestStore` follows both rules, so a test that
  asserted the earlier order receives those actions later.
- The `Diff:` section of a `TestStore` state mismatch now prints the stored
  properties of class fields and the first differing byte of `Data`, which
  6.1.0 left out. Keep secrets out of test state, or pass `diffLineLimit: 0`;
  a test or script that matches the failure text sees the new lines.

## 6.1.0

These notes describe the upgrade from 6.0.2 to 6.1.0, published on 2026-12-24.
No public API is removed, but the behavior changes below can require test or
source updates.

### Key-path selection lifetime

In 6.0.x a `Store` or `ScopedStore` kept every key-path selection it had ever
created until the owner itself was released, and kept evaluating the
selection's key path on every action. That retained selections for views that
no longer existed, grew without bound when one call site used dynamic key
paths, and evaluated stale key paths against later states.

A key-path selection is now alive while one of these holds:

- a caller holds the returned `SelectedStore`;
- its value was read and the notification for that read has not been
  delivered yet (this is what keeps a transient view-body read such as
  `store.select(\.count).requireAlive()` working);
- one notification has been delivered since the last read. A reader that
  reads again during this window gets the same handle back.

Reading `isAlive` keeps nothing alive. It observes the owner instead, so its
reader is notified when the store is released or the row is removed, even
after the selection itself was released. A selection on a `ScopedStore` that
is itself released first turns dead without a notification, as in 6.0.x:
hold the scope while its readers need one.

What to check:

- Code that created a key-path selection, discarded the handle, never read
  it, and relied on it staying registered must keep the handle.
- Code that compared handle identity across two value changes without holding
  the handle or reading it in between may now see a new handle.
- A selection's key path is no longer evaluated after the selection is
  released. A selection that was read stays registered until its value has
  changed twice, whether or not the read was tracked, so a key path that can
  trap for some states (for example an `Array` index) is still evaluated for
  that long, and while a reader holds or observes the selection. A single
  `ScopedStore`'s key path is no longer evaluated after the scope is released
  either. A release takes effect when the projection's deinitializer runs,
  on the thread that released the last reference: on the main actor before
  any later refresh pass, while after a release on another thread the
  passes that run before that deinitializer can still evaluate the key
  path, also for states reached after the release. In 6.0.x
  a released scope, like a released selection, stayed registered until the
  store pruned its entry: in the first pass in which its value changed,
  after evaluating it, or in a compaction, which ran every 64 registrations
  or refresh passes and once 16 released observers had been seen. Every
  refresh pass until then evaluated its key path, so one whose `Array` index
  had been removed trapped unless a compaction came first. A collection
  scope's key path is still read while a row scoped from it has not
  retired (its deinitializer has not run, and the removal of its element
  has not deactivated it), and the store keeps the rows of its active family until
  their elements are removed or the action path changes: resolve nested
  collections by identity (a subscript that looks the section up by its ID
  and yields an empty collection once it is gone) instead of by position
  (`\.sections[2].rows`).
- Selecting on a `ScopedStore` whose collection element was removed, or whose
  parent store was released, returns a selection that is not alive:
  `optionalValue` is `nil` and `requireAlive()` traps. A key-path selection,
  or one with an `id:`, is its cached, deactivated handle while that handle
  still exists, and a new selection otherwise. In 6.0.x a key-path selection
  at the same call site returned the cached, deactivated handle even when
  nothing else held it, and creating a closure-based selection or the first
  key-path selection there trapped in debug builds.

Closure-based selections — `select(dependingOn:)`, `select(dependingOnAll:)`
and `select { … }`, with or without `id:` — keep the 6.0.x behavior: the owner
does not retain one for its reader, so creating one during a tracked read
records a read of the owner's state (a `dependingOnAll:` selection with no
dependency reads no state and records none). A view that creates one in its
body is invalidated by any state change until it holds the selection and
reads that handle instead of obtaining it again. Getting
another holder's live selection through the same `id:` records that read
too; in 6.0.x such a reader stopped updating once the holder released the
selection. Key-path selections no longer record that read.

No source changes are required for selections that are held or read in a view
body.

### Key paths around an open optional child

While an `optionalChild` is open, the store reads the slot through every
enclosing `Scope`, `IfLet`, `IfCaseLet` and collection reducer after every
action, as in 6.0.x. A `Scope(state: \.sections[2], …)` that is safe without
an open child traps when the parent removes that section while a child
below it is open. Lift collection elements with `ForEachReducer` or
`ForEachIdentifiedReducer`, or use a key path that yields `nil` for a
missing element. See docs/OPTIONAL_CHILD_LIFETIME.md.

### Reducer-returned cancellation

A `.cancel(id)`, a `cancelInFlight: true` replacement, a newer debounce
request and a `latest` lane request now take effect in the MainActor turn of
the reduction that returned them, for the work of every earlier effect. An
action that the cancelled or replaced work had already queued is dropped; in
6.0.x it could still be reduced. The effect that issued the request keeps its
declaration order, so `.concatenate(.send(a).cancellable(id), .cancel(id))`
still delivers `a`.

A `latest` request that its lane will admit is accepted completely in that
turn: the run it replaces is reported as superseded and released, also when
the dispatch that returned the request is cancelled before its effect runs.
A `latest` request that a lane with another policy rejects replaces nothing,
as in 6.0.x. `runLaneSnapshots()` does not list the lane between that turn and
the replacement's admission; the replacement keeps the lane's identity, and
until then a request with another policy meets the lane as conflicting. The
same holds when no lane was open: the accepted request holds the lane it
will open.

The reduction turn decides every lane request it reaches against the lane
state of that turn, and the request later reports exactly that decision. A
request the lane rejects (`busy`, `queueFull`, `conflictingPolicy`) completes
without awaiting, so a `.cancel` after it in a `concatenate` is accepted in
the turn too; the request stays rejected even if the lane finished before
the interpreter reached it. In 6.0.x such a request was admitted against the
lane it met at that later point.

Two lane requests for one ID in different branches of one `merge`, a lane
request whose IDs another branch cancels, and a lane request that its lane
admits or rejects differently once another branch has requested the
cancellation of an ID carried by a request holding the lane (a `latest`
lane's running or accepted request, a serial lane's pending request) are
decided by admission, in
whatever order the interpreter reaches them; a `latest` request among them
releases its predecessors when it is admitted, not in the reduction turn.
Use `concatenate` when the order matters.

`TestStore` applies the same rule. A test that received an action from work
its next `send` cancels through a composite effect (for example
`.concatenate(.cancel(id), .send(next))`) no longer receives it, matching
`Store`.

`TestStore` now treats a buffered effect action as one a `Store` has already
reduced, and a buffered output as one it has already published:

- A cancellation that comes after the delivery no longer removes it: the
  delivering effect's own `.cancel` (`.concatenate(.send(a).cancellable(id),
  .cancel(id))`, a run under `id` followed by `.cancel(id)`, the same inside a
  `merge`), another dispatch's effect, or a `send` whose reduction cancels the
  effect of an output buffered before the send (including closing an
  optional child). In 6.0.x
  the value was dropped. Add the missing `receive` or `receiveOutput` to an
  exhaustive test.
- A plain `.send` or `.output` follow-up of a received action is queued
  right behind it, at any depth: receive a follow-up chain before the actions
  delivered after its first action, and a plain output before the outputs
  published after the action. A wrapped follow-up (`.cancellable`,
  `.animation`, …) is queued where the `Store`'s interpreter task for it
  runs: behind what was delivered before that task — the later sends of the
  same `concatenate` (as in 6.0.x), and a run emission whose MainActor job
  was already queued when the action was delivered or sent — and ahead of
  what is delivered later, such as the emitting run's next emission or a
  `concatenate` step after a run. `send` and `receive` now start an effect
  that is not `.none` or a plain `.send` or `.output` only once that task
  would run, so a MainActor job queued before it, such as a run's emission,
  is delivered before they return: an exhaustive test receives that
  emission before the wrapped follow-up. The bullets on suspended walks and
  composite tasks below add three things: a follow-up whose interpreter task
  waits for the one created before it starts later, the children of a
  composite come where a `Store` walks them, and two exceptions can place a
  value before jobs a `Store` runs first. A `send` that first reduces
  buffered actions (in a non-exhaustive store, or after reporting them in an
  exhaustive one) reduces the sent action before it starts the effects of
  those whose interpreter task had not run when the send began, so their
  wrapped follow-ups come after the sent action; in 6.0.x such a follow-up
  was reduced first. Where the
  `Store` order is a race — a run's next emission against a wrapped
  follow-up of a wrapped follow-up of its previous emission — a test can
  receive either order; accept both with `receive(where:)` or use a
  non-exhaustive store. In 6.0.x the order depended on timing; a test that
  received a later action first — for example the target before the `.send`
  follow-up of an action it received as a mismatch, or a run's next
  emission before a wrapped follow-up of its previous one — must swap the
  two receives.
- In a non-exhaustive store, `receiveOutput` keeps a buffered output it
  would have skipped when a buffered action that a `Store` reduced before
  that output publishes the expected one: it reduces that action first, as a
  skipped action. Receiving outputs in the order a `Store` publishes them no
  longer loses the later one. With no time left, as with a zero timeout, it
  reduces nothing and keeps the output.
- A cancellation applied while the test reduces a received or sent action
  still removes the covered actions buffered behind it, and the covered
  outputs a `Store` would publish after it. For a sent action those are the
  values delivered from the send on: a value delivered while the send first
  reduces buffered actions whose effects suspend (a scheduled run waiting for
  admission, a throttle reading its clock) is now removed when the sent
  action cancels its effect, as a `Store` drops it; in 6.0.x it was reduced
  before the sent action.
- A walk that suspends — a throttle reading its clock, a scheduled run waiting
  for admission — now keys what it delivers after each suspension where a
  `Store` resumes it at the earliest, behind the jobs queued before it
  suspended, one level deeper per suspension (nested throttles, a throttle
  around a scheduled run), instead of at its delivery. Short of the depth
  limit below, a walk starts where a `Store` starts it: where a `Store` runs
  its interpreter task, or, when the walk created just before it finishes
  only later, in the job queued when that walk finishes. A `Store` starts
  each root interpreter walk only after the one before it, a walk that
  waited in the job in which that one finishes, and hands a resumed walk
  back to the MainActor from another executor, so where a suspended walk
  continues, and where a walk waiting for it then starts, depends on how
  soon that happens relative to the MainActor's other jobs. A throttle on a
  test store without a `ManualTestClock` now suspends to read the clock
  too, as on a `Store`, so its value comes behind the jobs queued before its
  walk. A test that received those values, or the values of the walk behind
  it, in delivery order receives them in that order instead. A value a
  drained walk delivers after a suspension is reduced before the sent
  action when its resumption point came before the send began, and can
  otherwise come behind it, as in a `Store` that sends right after the walk
  started.
- The tasks in which a `concatenate` or a `merge` walks its children now
  deliver where a `Store` runs them at the earliest, instead of at their
  delivery: a `concatenate`'s children in the job a `Store` queues while the
  walk that starts it runs, and each child of a `merge` two jobs later, in
  declaration order: the earliest point, where an optimized `Store` walks it
  (a debug build a job later) and the children race each other.
  What such a task delivers before it awaits other work therefore comes
  before the jobs a `Store` runs after it, also when the test receives late:
  the leading sends of a `concatenate` come before a run emission whose job
  is queued behind that task, and a run emission's composite follow-up
  before a later `merge` step of the emitting `concatenate`. A test that
  received those values after later ones receives them in that order
  instead. `send` and `receive` return without waiting for those tasks; the
  next call that takes a buffered value such a task can still precede —
  `receive`, `receiveOutput`, a `send`'s drain, `finish()` — waits for it
  first; `receive`, `receiveOutput` and `finish()` wait within their timeout
  and stop when the calling task is cancelled: as in 6.0.x, a zero timeout
  receives no value such a task has not delivered yet. Unlike 6.0.x, it also
  takes no buffered value such a task can still precede, whatever the task
  delivers — an action ahead of an output, or an output ahead of an action:
  give that call a timeout instead. Work a walk awaits or
  leaves to another task — a run, a timer, the children of an awaited
  `merge` — and what a composite task delivers once it awaited such work
  still deliver at their delivery, as in 6.0.x: their values can come behind
  MainActor jobs and walks that a `Store` runs after them; and when that
  work delivers after a send began, its values are behind the sent action,
  which can cancel them, although a `Store` typically reduced them before
  the send. Receive those values before sending an action that cancels
  them. Positions more than sixteen interpreter jobs behind a delivery or
  send — a follow-up that deep, a composite task, or a walk that starts or
  resumes there — share the sixteenth job's position, and can come before
  jobs a `Store` runs first; an action the test never receives queues
  sixteen anchor markers.
- A cancellation the test issues — `cancelEffects(identifiedBy:)`,
  `cancelAllEffects()`, a dispatch's `cancel()` — removes every covered
  buffered action and output, as before.

Cancelling a queued serial request through its dispatch now returns its
capacity at once; the next request is no longer rejected with `queueFull`
while that cancellation is on its way to the scheduler.

Cancellation is delivered synchronously. A task-cancellation handler inside
an effect operation (`withTaskCancellationHandler`, `AsyncStream`
termination) can therefore run on the main thread during `send`,
`cancelEffects(identifiedBy:)` or `Store.deinit`. Do not block there on work
the main thread is waiting to do, such as a lock the caller holds or
`DispatchQueue.main.sync`.

### Interpreter order in a `Store`

A `Store` walks the effects it interprets — every effect but `.none` and a
plain `.send` or `.output` — one at a time, in the order it reduced their
actions. When an effect's interpreter task runs while an earlier walk is
suspended (a throttle reading its clock, a `.run(id:policy:)` waiting for
admission), the effect now starts in the MainActor job queued when that walk
finishes: behind every job queued before that point and ahead of every job
queued after it. In 6.0.x it came back to the MainActor through the global
executor, so its place among the jobs queued after the earlier walk finished
depended on load. Where the suspended walk itself resumes still does.

The store creates the task that walks such an effect at the end of the job in
which the earlier walk finishes. It runs at the priority of the interpreter
task created with the effect, but its task-local values, and those of the
runs it starts, are the ones of the interpreter before it: values that the
code which sent an earlier action set, possibly several dispatches back, not
the ones of the code that sent this action. An effect whose interpreter did
not have to wait still inherits the sender's, as in 6.0.x. Rely on neither:
pass what an effect needs through its action, state or dependency bundle.

### Cancelling a dispatch whose effect waits for its turn

An effect whose turn has not come — its walk waits behind an earlier walk
that is suspended — no longer keeps a cancelled dispatch open. Cancelling the
dispatch, through `FlowTask.cancel()`, a `FlowScope` closing, the
cancellation of a task awaiting `finish()` or the termination of a captured
output stream's consumer, drops that effect and ends the dispatch's hold on
it before the cancellation returns. When nothing else of the dispatch is
running, `isFinished` is `true` and `finish()` returns at once, and a
`FlowScope` closes without waiting for the earlier walks. In 6.0.x they waited
until the turn came, although the cancelled effect walked nothing then.

- A test or coordinator that used a cancelled dispatch's completion as a sign
  that the store's earlier walks had moved on no longer gets one. Wait for a
  dispatch that was not cancelled, or for the state those walks change.
- The dropped effect, with everything its closures capture, is released on
  the thread that cancels, which need not be the main thread: a
  `FlowTask.cancel()` from another task, or the cancellation handler of a
  task awaiting `finish()`. In 6.0.x the walk released it on the MainActor
  when the turn came. A captured value whose deinitializer must run on the
  main actor has to be isolated there.
- The turn stays in line and walks nothing, so the order of the walks behind
  it is unchanged. Work that is already running still holds its dispatch
  until it returns. `Store.cancelAllEffects()`, an effect-ID cancellation and
  releasing the `Store` cancel no dispatch, so a dispatch they leave with
  nothing to walk still ends when its turn comes.

### Throttle trailing requests

When the newest trailing request of a throttle window is cancelled before the
window closes — its dispatch is cancelled, or an ID only it carries is
cancelled — the window now fires the newest request it retains that can
still proceed: the one the cancelled request replaced, unless that one was
cancelled as well. In 6.0.x an ID
cancellation fired nothing, and a dispatch cancellation fired nothing if the
cancelled dispatch's effect had already been interpreted, and the replaced
request otherwise. A window keeps the newest request and up to seven it
replaced.

A window now ends when its timer fires. A request that reads the clock after
the window's deadline, before a late timer has fired, joins the window
instead of opening a new one while the window holds a trailing request that
can still proceed; in 6.0.x it discarded the window's pending trailing
request. A window without such a request is still replaced by the next
request. A request's hold on its window ends when the window fires: the
`FlowTask` of a request the window does not fire finishes then, unless a
step of its own still awaits the window (the next step of a `concatenate`
after an awaited throttle), which waits for the fired work as before; in
6.0.x every dispatch the window held waited for the fired request's work
whenever a request in the window was awaited. A test that awaited a
superseded request's `finish()` to know that the trailing work was done
should await the fired request's dispatch, or receive the actions of that
work, instead. Cancelling the fired request's dispatch now stops the work the
window fired for it, and its `FlowTask` finishes once that work has returned
rather than within `cancel()`: a fired walk suspended in a custom clock's
read that does not return keeps it open until the read returns. In 6.0.x
that `FlowTask` finished within `cancel()` while the work went on. The steps
after awaited throttle requests
(`concatenate` steps) continue in the order the window took the requests; in
6.0.x their order was arbitrary.

### Case-path synthesis

`Action` path synthesis now also covers a payload written `_ name: Payload` and
cases inside `#if`; `Output` now covers `_ name: Payload`. A manual canonical
path declared in the enum body keeps working and replaces the synthesized one.
One source-affecting case is a member with a generated path's name declared
in an *extension* — a manual path or another static property, a static
function without parameters, or a nested type or type alias: the attached
macro cannot see it, so next to such a case it now redeclares the generated
member (`invalid redeclaration of '<name>CasePath'`). A static function with
parameters or an instance member of that name keeps compiling. Move a manual
path into the enum body, rename or delete the member, or mark the case
`@InnoFlowCasePathIgnored`.

The macro emits no new warning for a declaration that 6.0.x accepted without
one, so builds with warnings treated as errors keep compiling: an unsupported
case shape inside `#if` is skipped silently as before, and a `_ name: T?`
payload is synthesized without the optional-payload warning that an unlabeled
`T?` payload still gets.

A path 6.0.x did not synthesize is left out wherever it could stop a
declaration 6.0.x compiled from compiling: an `Action` case inside `#if` or
written `(_ name: Payload)` gets no path when the name is already taken, and
such a case, or an `Output` case with a `_ name:` payload, gets none when it
carries `@available(swift, …)` with `introduced:`, a version or
`unavailable`, `obsoleted:` in any domain, or an `@autoclosure` payload. For
the shapes 6.0.x synthesized nothing changes: a case made unavailable by
`@available(swift, obsoleted: …)` still needs `@InnoFlowCasePathIgnored`.
As in 6.0.x, the path of an `Action` case 6.0.x synthesized is checked only
against members declared directly in the enum body; a member inside `#if`
that conflicts is reported by the compiler where it is active. A static
property bound in a tuple pattern, `static let (childCasePath, other) = …`,
now counts as a manual path; 6.0.x did not read the pattern, so its own path
redeclared the property. Generated code now names the runtime types it uses
through the module selector `InnoFlowCore::` (`InnoFlowCore::CasePath`,
`InnoFlowCore::CollectionActionPath`, `InnoFlowCore::EffectTask`,
`InnoFlowCore::ReducerEffect`), so a type named `CasePath` visible from the
feature no longer captures it, and a declaration named `InnoFlowCore` does
not affect it. A feature whose module sees another top-level `Reducer` did
not compile with 6.0.x; it now compiles when it states the conformance
itself: `struct Feature: InnoFlow.Reducer`.

`Output` paths whose `#if` conditions spell one platform, architecture or
target-environment value in two ways — `os(xrOS)` and `os(visionOS)`,
`targetEnvironment(macabi)` and `targetEnvironment(macCatalyst)`, or two
spellings that differ only in backticks or comments, such as `` os(`iOS`) ``
and `os(iOS)` or `arch(arm64 /* … */)` and `arch(arm64)` — now report their
collision in every configuration. 6.0.x compiled such a declaration only
where that value was inactive and failed with a redeclaration where it was
active. Writing both conditions the same way keeps the collision, since
both cases still generate one path name under one condition: rename one
case so that the generated path names differ, or mark one
`@InnoFlowCasePathIgnored`.

``@InnoFlow(`phaseManaged`: true)`` and a backticked `strictPhaseTotality:`
label now mean what their plain spellings mean. 6.0.x ignored them (the
compiler warned that the label need not be escaped): such a feature now gets
`.phaseMap(Self.phaseMap)` applied and the phase-managed checks, so a missing
static `phaseMap` or an explicit `.phaseMap` in `body` is an error, and
strict totality reports errors. Drop the backticks.

The macro now writes generated compilation conditions on one line without
comments; a `//` comment inside a multi-line `#if` condition no longer breaks
the expansion.

### ManualTestClock wait deadlines

`waitForSleepers(atLeast:)`, `waitForSleepRegistrations(toReach:)`,
`waitForNowReads(toReach:)` and `advance(by:onceSleepersReach:)` keep their
signatures. A wait whose event never happens now throws
`ManualTestClock.WaitTimeout` after the clock's wait deadline
(`ManualTestClock.defaultWaitTimeout`, ten seconds) instead of suspending.
Each method has a sibling overload with an explicit `timeout:` for tests that
need a different bound.

A clock can carry its own bound: `ManualTestClock(waitTimeout: .seconds(2))`.
Calls without `timeout:` use that value.

`TestStoreScenarioStep.advance(_:by:onceSleepersReach:label:)` keeps its
signature, but its wait for the sleeper threshold is now bounded by the
store's effect timeout (one second by default), and an unmet threshold is a
recorded test failure. In 6.0.x the step waited until the test was cancelled
or reached its time limit. A scenario whose effect needs longer than the
store deadline to reach its first sleep must raise that deadline
(`effectTimeout:` or `INNOFLOW_TESTSTORE_EFFECT_TIMEOUT`). The step has no
call-site parameters, so the failure is reported at the store's most recent
assertion call site, or at the running Swift Testing test when no assertion
precedes the step.

A clock wait deadline (`waitTimeout:` or `timeout:`), a `TestStore`
`effectTimeout:` and the `timeout:` of a `receive`, `receiveOutput`, `finish`
or `TestStoreDispatch.finish(timeout:)` call above one day are clamped to one
day. In 6.0.x an extreme `TestStore` deadline such as `.seconds(Int64.max)`
trapped at its first wait.

### TestStore phase helpers

`send` and `receive` with `tracking:through:`, or with `through:` a
`PhaseMap`, keep their signatures. They now check the transition their action
makes: from the phase right before that action is reduced to the phase right
after. In 6.0.x they compared the phase before the call with the phase after
it, which also spans the buffered actions a `send` reduces first and the
actions a non-exhaustive `receive` skips.

What to check:

- A test that failed with `Illegal phase transition detected` for a
  transition no single action makes — `From: idle`, `To: loaded` where one
  action enters `loading` and the next enters `loaded` — now passes. A
  workaround that received every action, or dropped `through:`, is no longer
  needed.
- A test on a non-exhaustive store can newly fail. Behind a drained or
  skipped action, the helper's action is checked from the phase that action
  entered, so a transition the graph does not allow is reported even when
  the combined transition is allowed or ends in the phase the call began in.
  Correct the reducer or the graph.
- The helpers do not check the transitions of the actions a call reduces on
  the way. In 6.0.x such a transition was part of the one the helper
  checked, and a failure named the helper's own action. Receive such an
  action through a helper to check its transition.
- An exhaustive `receive` that gets another action reports the unexpected
  action only. In 6.0.x it also reported that action's transition, under the
  expected action's name, when the graph did not allow it.

## 6.0.2

No runtime or public API migration from the existing 6.0.1 tag is required.
This patch isolates the release tooling's synthetic test fixtures from inherited
workflow variables. It preserves real release gates, the prior tags and the
library-owned skill's exact 6.0.0 consumer baseline. For 5.1.1 upgrades, use the
6.0 migration guidance below.

## 6.0.1

No runtime or public API migration from the existing 6.0.0 tag is required.
This patch adds library-owned AI guidance and corrects release metadata and
preflight date validation. The skill's exact consumer receipt remains bound to
6.0.0 and does not establish 6.0.1 publication or consumer validation.
For upgrades from the last published 5.x stable 5.1.1, follow the 6.0 migration below.

## 6.0.0

### Stable baseline and prerelease scope

The stable upgrade baseline is annotated tag `5.1.1` (tag object
`7782c370bd6c769e1b9fc475146bd1aabce6b97f`, commit
`00a73ed2d2cb94114b0be5c9fbd59c187a4b67c7`). The external migration gate checks
that exact baseline; unreleased 6.0 drafts are not additional stable releases.

Typed outputs, dispatch handles, optional-child lifetime ownership, scheduled
run admission, `FlowScope`, `TestStoreScenario`, `TestStoreExplorer`, and
`DispatchID` are new in 6.0. Changes to their earlier draft spellings or behavior
below affect prerelease adopters, not existing 5.1.1 uses of those APIs.

### Testing source locations

New canonical assertion parameters are `fileID`, `filePath`, `line` and
`column`, all defaulted at the caller. Existing stable `file:line:` assertion
overloads remain accepted and map to column 1. Do not assume every stored
method value breaks: a contextual signature can still select its compatibility
overload. `send` additionally changes its return type, so a stored async
Void-returning send still needs the explicit result-discarding adapter below.
`TestStore.init` did not take source-location parameters in 5.1.1.

### Final names for prerelease adopters

`TestStoreDispatch` is the sole testing handle name. Replace the unreleased
`TestFlowTask` alias. OptionalChildLifetime and optionalChild now use `reducer:`
in place of their draft-only `child:` label, matching the other composition APIs.
New receiveOutput, invariant, scenario and dispatch-finish APIs accept only the
complete `fileID:filePath:line:column:` coordinates. Their draft-only `file:`
overloads are removed; published 5.1.1 assertion overloads remain.

Framework public enum case changes after 6.0.0 require a major release. Package
consumers may switch exhaustively; omitting `@frozen` does not waive SwiftPM
source compatibility. See [the API freeze decisions](docs/PUBLIC_API_FREEZE_6_0.md).

### Prerelease lexical scopes and scheduler admission

For earlier 6.0 drafts, direct `FlowScope` construction is now unavailable:
move owned work into `withFlowScope`. Scenario `advance` requires
`onceSleepersReach` to make clock progression deterministic.
`TestStoreDispatch.effectLedger` reports bounded typed lifecycle events
separately from action/output assertions.

The new scheduler's `serial(maxPending:)` and `queueFull(maxPending:)` carry
`UInt`. Nonnegative literals continue to work; validate signed input with
`UInt(exactly:)` rather than trapping or clamping implicitly. The draft
`invalidCapacity` case is removed. Exhaustive draft `EffectAdmission` switches
must handle `cancelledBeforeStart` and `superseded`. A delayed older latest
request no longer evicts a newer live request. Terminal admission observations
never authorize action delivery after accepted cancellation.

### Sendable key paths in reducer composition and PhaseMap

`Scope`, `IfLet`, `ForEachReducer`, `ForEachIdentifiedReducer`,
`OptionalChildLifetime` / `optionalChild`, and `PhaseMap` now require a
Sendable state key path. This is an intentional 6.0 source change: lifetime
metadata and phase coverage can outlive the reducer call, so captured subscript
indices must satisfy the compiler's Sendable checks.

Direct stored-property literals such as `state: \.child` still compile. Preserve
the marker on a hoisted value or helper return type, for example
`let path: any WritableKeyPath<Parent.State, Child.State> & Sendable = \.child`.
The optional-child form uses `Child.State?` and collection forms use their exact
collection value type. A plain `WritableKeyPath<...>` annotation erases this
proof and must be changed at its declaration; do not cast it back or wrap it in
unchecked storage. Subscript indices should be immutable Sendable values.
A non-Sendable reference index is rejected even when the root State is Sendable.

The supported Swift 6.3 and 6.4 compilers verify this contract. Independent
consumer fixtures cover literals, explicitly typed values, Sendable indices,
and rejection of erased or non-Sendable captured paths. Existing IfLet runtime
behavior stays the same; its key-path input type is strengthened. IfCaseLet's
CasePath inputs and Store selection key-path APIs are unaffected.

### Optional-child lifetime adoption

Existing IfLet keeps its behavior. To adopt state-owned cancellation, replace duplicate child composition with OptionalChildLifetime or the parent optionalChild modifier. Provide a fresh explicit instance ID on reopening; keeping the ID preserves the same lifetime. The wrapper already reduces the child before its complete parent. Lift typed outputs explicitly. Raw effect IDs inside a child are owner-local, so outside raw-ID cancellation no longer reaches opt-in child work. This is an additive opt-in API; see docs/OPTIONAL_CHILD_LIFETIME.md.

### IfCaseLet declaration identity

IfCaseLet now captures defaulted fileID, line and column parameters so optional-child lifetimes remain stable when a computed reducer body rebuilds manual CasePath values. Existing constructor calls continue to compile. A stored initializer function value with the previous four-argument signature needs a closure adapter that calls the initializer. Helpers that create separate overlapping case reducers at one declaration must supply a stable, distinct lifetimeID: EffectID<ID> for each namespace. CasePath cache identity is unchanged. The independent CollectionLifetimeConsumer checks ordinary calls, the explicit-ID overload, a function-value adapter, and rejection of the old direct initializer reference.

### Testing send return value and output progress

`TestStore.send`, `ScopedTestStore.send`, and phase helper sends return `TestStoreDispatch`. The unreleased `TestFlowTask` alias is removed; use the single canonical name `TestStoreDispatch`. Existing statement calls need no change. Explicit async Void method values and protocol adapters must wrap the call and discard its result. A dispatch handle's finish diagnoses only its own unverified work without consuming it; global store finish retains its whole-store role. In `.off`, receiveOutput now reduces intermediate actions and their follow-up effects while seeking the output under the original deadline. Exhaustive global finish reports both pending action and output counts together.

### Prerelease perform cancellation errors

`perform` is new in 6.0. Compared with its earlier draft, it maps every thrown
error, including a directly thrown `CancellationError`, to its failure action
while the host remains active. Accepted task/dispatch/runtime cancellation
remains silent. Stable `run` and AsyncSequence cancellation-error behavior is
unchanged. Draft code that used a thrown `CancellationError` to abandon an
active request should use explicit cancellation instead.

### Compiler-assisted authoring migration

Apply the macro Fix-It for a missing or incorrect third reducer generic; it selects Output only when the feature declares one and otherwise Never. Swift.Never is also accepted. Explicit-reduce repairs preserve existing Never effects with an explicit promoteOutput when moving to a typed-output body. Strict totality now checks active conditional Phase declarations and map references; missing compiler configuration produces a clear error instead of silently approving incomplete coverage. Constructor renamed availability does not rename the generated CasePath helper.

### Identifier corrections

Keyword Phase cases no longer fail strict totality merely because declaration and reference use different optional backticks. Raw Action/Output names retain spaces and punctuation in generated CasePath names; reference those members with Swift backticks. Existing ordinary and leading-underscore path names are unchanged. Missing Phase cases and actual generated-member collisions still diagnose.

### Who is affected

- Every `@InnoFlow` feature body must add the reducer output generic. Use
  `Never` when the feature emits no output, and its nested `Output` type when
  it does. Explicit generic uses of `Reduce` and `CombineReducers` must do the
  same.
- Manual reducers that emit output now return
  `ReducerEffect<Action, Output>`. `EffectTask<Action>` remains available as
  the `Output == Never` alias for reducers without outputs.
- Direct statement calls to `store.send(...)` remain source-compatible because
  the new `FlowTask` result is discardable. Code that stores `send` as a
  `Void`-returning function value must wrap it in a closure and discard the
  result explicitly.
- Tests still calling `assertNoMoreActions()` must choose the terminal or
  checkpoint contract described below.
- Features adopting typed outputs must subscribe before sending the action that
  emits them when using the store-wide broadcast. Output streams are live and
  non-replaying by design.

### Required action

Migrate reducer bodies and any explicitly specialized composition primitives:

```swift
// No app-boundary output
var body: some Reducer<State, Action, Never> {
  Reduce { state, action in
    // ...
    return .none
  }
}

// Typed app-boundary output
enum Output: Sendable { case dismiss }

var body: some Reducer<State, Action, Output> {
  Reduce { _, _ in
    Self.output(.dismiss)
  }
}
```

Child and parent output types must match at a composition boundary. Use
`mapOutput(_:)` when they differ; an unmapped mismatch is now a compile-time
error instead of a value that can disappear at runtime.

Use the dispatch handle when a caller owns an action tree's lifetime:

```swift
let task = store.send(.load)
await task.finish()

let cancelTask = store.send(.startSearch)
cancelTask.cancel()
await cancelTask.finish()
```

When adapting a method value that previously returned `Void`, discard the
handle explicitly:

```swift
let send: (Feature.Action) -> Void = { action in
  _ = store.send(action)
}
```

Replace terminal `assertNoMoreActions()` calls with `await store.finish()`.
Replace immediate queue-only checks with
`await store.assertNoBufferedActions()`.

Typed outputs are for one-shot app-boundary commands, not renderable or
restorable state:

```swift
@InnoFlow
struct Feature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case select(Int)
  }

  enum Output: Equatable, Sendable {
    case openDetail(Int)
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, action in
      switch action {
      case .select(let id):
        return Self.output(.openDetail(id))
      }
    }
  }
}

var outputs = store.outputs().makeAsyncIterator()
await store.send(.select(42)).finish()
let output = await outputs.next()
```

If output must be correlated to one action tree, prefer the atomic dispatch
capture. It is installed before enqueue, so synchronous output cannot race the
subscriber:

```swift
let task = store.send(.select(42), capturingOutputs: .unbounded)
var outputs = task.outputs.makeAsyncIterator()
await task.finish()
let output = await outputs.next()
```

`OutputFlowTask.outputs` is single-consumer and terminates with the dispatch.
Choose a bounded capture only when dropping is part of the feature contract.
Cancelling a task awaiting captured outputs cancels that dispatch, including
when consumption lives in SwiftUI `.task`. A plain `break` is not task
cancellation: call `task.cancel()` if the retained capture is being abandoned.
Cancelling a store-wide broadcast subscription never cancels dispatch work.

Use `mapOutput(_:)` at a child composition boundary when the child and parent
output types differ. Tests must consume emitted values with
`receiveOutput(_:)`; exhaustive `finish()` reports unhandled outputs.
For an output-free child or `EffectTask` helper, use
`promoteOutput(to: Output.self)` instead of manually mapping an impossible
`Never` value. Real child outputs still require `mapOutput(_:)`.
Non-equatable outputs can be received by predicate (`receiveOutput(where:)`)
or by `CasePath`. Like action matching, output matching honors exhaustivity and
one total timeout, including skipped mismatches and invalidated buffered values.

`Store.outputs()` now defaults to unbounded buffering so one-shot coordinator
commands are not silently dropped during a burst. Hosts may pass a bounded
`AsyncStream` buffering policy only when dropping is an explicit product
decision and should keep the stream continuously consumed.

Prefer `EffectTask.perform` for one async request with explicit success and
failure actions. Cancellation deliberately emits neither terminal action.
Use `onChange(of:perform:)` only for a narrow equatable state projection, not
an entire application state.

Independent requests that share an external resource can opt into Store-local
admission. Handle rejection explicitly so UI ownership is not stranded:

```swift
return .run(
  id: EffectID("profile-load"),
  policy: .dropWhileRunning,
  onAdmission: { .loadAdmission($0) }
) { send, context in
  // Cancellation remains cooperative.
}
```

Use `.serial(maxPending:)` only for bounded run admission. It does not replace
an application's persistence revision, transaction, retry, or rollback model.
Use `FlowScope` when one lexical caller owns several dispatch trees; register
only work that should be cancelled together.

`StoreDiagnostics` is opt-in and payload-free. Supplying one to `Store.init`
enables a bounded lifecycle history; omitting it allocates no history buffer.
Tests may supply `TestStoreInvariant` and replay `TestStoreScenario` values.
Invariant checks run once after the composed reducer for every reduction path.
Scenario callers that cancel execution can inspect `wasCancelled`,
`cancelledStepIndex`, and `cancelledStepLabel`; cancelled runs no longer execute
subsequent steps or look like fully completed scenarios.

Supported nested `Output` enum cases now receive macro-generated case paths.
`ScopedTestStore.receiveOutput` still consumes the root output queue, preserving
its ordering, exhaustivity, and total timeout. Existing manual canonical paths
continue to win, and `@InnoFlowCasePathIgnored` remains the explicit opt-out.

`PhaseMap` remains partial at runtime. Add `try phaseMap.requireComplete(...)`
to a test or release gate only when a feature intentionally promises complete
trigger coverage.

For directly declared phase enums, opt into compile-time declaration coverage
with `@InnoFlow(phaseManaged: true, strictPhaseTotality: true)`. This turns an
unreferenced `Phase` case into an error; predicate and payload-domain coverage
still belongs in `requireComplete(...)` tests.

### Collection identity and cancelled test-clock waits

`IdentifiedArray` equality and hashing now compare the stored ID-to-position
mapping as well as ordered element values. Arrays with equal values but
different custom IDs (or the same IDs at different positions) are no longer
interchangeable selection snapshots or Set/Dictionary keys. If a consumer
intentionally compares payloads only, compare `values` explicitly; do not use
payload-only equality to suppress identity-dependent updates. An identity
projection must remain stable for each stored element and must not depend on
mutable external state. Equivalent projections still compare equally when
they produce the same stored mapping and values.

`ManualTestClock.sleep(for:)` now throws `CancellationError` for a task that is
already cancelled, even when the duration is zero or negative. Remove tests
that expect code after that sleep to run successfully in a cancelled task.
Use an uncancelled task to test immediate completion, and separately assert
cancellation propagation. Nonpositive sleeps do not register a sleeper;
positive waits still use the deterministic registration APIs before advancing
manual time. These corrections do not require source-signature changes.


### Nested Output is an authoring declaration

A nested type named Output opts the feature into the typed-output contract. A previously unrelated nested Output in a 5.x feature must be renamed or deliberately adopted; it is not silently ignored. The body diagnostic names the expected output type. Live Store.outputs streams do not replay prior values; dispatch capture buffers from before its send is enqueued.

### EffectTask extensions need an explicit output contract

In 5.1.1, `EffectTask<Action>` is a nominal struct. In 6.0 it is the typealias
`ReducerEffect<Action, Never>`. Ordinary explicitly specialized uses retain
their output-free meaning, including helpers returning `EffectTask<Action>`.
Extensions require a separate review on both supported Swift 6.3 and 6.4:

The 5.1.1 spelling `extension EffectTask { static func helper() -> EffectTask { .none } }`
needs an explicit review. For an output-free helper, the 6.0 replacement is:

```swift
extension ReducerEffect where Output == Never {
  static func helper() -> Self { .none }
}
```

Changing only the return to `Self` makes the old extension compile, but Swift
also exposes that helper on `ReducerEffect<Int, String>`: extending the alias
does not automatically carry its `Never` restriction. An explicit
`EffectTask<Action>` return still returns an output-free value even when the
helper is called on that wider receiver. If the helper intentionally supports
every Output, declare `extension ReducerEffect` and review its implementation
and return type accordingly. Do not add `Output == Never` to an intentionally
generic helper or replace a concrete output-free return with `Self` blindly.

The syntax-only migration CLI reports recognized `EffectTask` extensions as
manual-review blockers and leaves their bytes intact. It cannot decide that
semantic intent. `scripts/check-migration-consumer.sh` compiles unchanged
stable forms, current forms, the widened receiver, and the explicitly
restricted replacement as independent clients. A blocker-free codemod report
still requires compilation of the complete application.

### Dispatch correlation and timing JSONL

`DispatchID` is new in 6.0. Compared with earlier drafts, its `rawValue` is a
process-local monotonic `UInt64` and `init(rawValue:)` is unavailable. Use your
own domain or tracing identifier for persisted and cross-process correlation.
JSON consumers must retain integer precision beyond JavaScript's safe-integer
range; use a lossless UInt64-capable parser instead of floating-point conversion.

EffectTimingRecorder.Entry.dispatchID is UInt64? and new JSONL records declare schemaVersion 2. Stable 5.1.1 records without dispatch correlation still decode. UUID-string records from earlier 6.0 drafts fail with an explicit migration diagnostic rather than silently losing identity. The offline scripts/migrate-effect-timing-jsonl.py takes explicit input and a new output path; it preserves the original file and maps each archived UUID to a collision-free file-local integer while retaining legacyDispatchID in the raw converted JSON. These imported numbers are archival correlation only, not live DispatchID values. Keep both raw files; decoding and re-encoding Entry retains its public fields, not the converter's extra provenance field. Numeric IDs are not globally unique and separate process/file captures must not be concatenated as one correlation namespace.

OnChange merges the base and change effects concurrently. Neither Store nor TestStore promises declaration-order emissions from those branches. If the application requires ordered work, express that order with concatenate; completing one branch earlier is not a host mismatch.

PhaseMap's defaulted source coordinates distinguish coverage declaration sites without requiring new arguments at ordinary call sites. If you store the initializer as a function value, use an explicit closure adapter. On Swift6.3, a TestStoreExplorer factory with multiple statements may need an explicit TestStoreExplorer<YourFeature> generic argument; its behavior is unchanged.

## 5.1.1

- Existing unlabeled single-payload and `id:action:` collection cases require
  no changes; their action paths continue to be synthesized.
- For a labeled or multi-payload case that needs routing, declare the canonical
  static `<caseName>CasePath` inside `Action`. The static variable name is the
  syntactic intent signal, so its value may use a `CasePath` typealias or factory.
- If the case intentionally needs no path, or the manual path must live in an
  extension that the attached macro cannot inspect, annotate the case with
  `@InnoFlowCasePathIgnored`. Both unqualified and module-qualified spellings
  are supported.

## 5.1.0

- `PhaseMapExpectedTrigger.predicate(_:sampleAction:)` is deprecated. Use the
  identical `PhaseMapExpectedTrigger("label", sampleAction:)` initializer —
  the compiler fix-it applies the rename. The factory never took a predicate
  closure; coverage has always been decided by running the sample action
  through the declared transitions.
- Tests that polled `ManualTestClock.sleeperCount` (or inserted
  `Task.yield()` / wall-clock sleeps) before `advance(by:)` can migrate to
  the deterministic waits: `advance(by:onceSleepersReach:)`,
  `waitForSleepers(atLeast:)`, and `waitForSleepRegistrations(toReach:)` for
  latest-wins restarts. The polling pattern keeps working but is no longer
  the recommended idiom.

## 5.0.0

Historical 5.0 migration guidance follows. Its partial examples describe that
version's transition and are not copy-ready 6.0 recipes; use the 6.0.0 section
above for current feature authoring and testing contracts.

### Who is affected

- Consumers upgrading to 5.0.0 with a Swift toolchain older
  than 6.3 are affected. All package targets now compile in Swift 6 language
  mode under the Swift 6.3 toolchain contract.
- Ordinary `store.scope(state:action:)` call sites are source-compatible and
  require no changes.
- Consumers that store `store.scope` itself as a two-argument method value are
  affected. The method now includes defaulted `fileID`, `line`, and `column`
  parameters so runtime scope identity can include the source location; Swift
  does not apply default arguments when converting a method to a function
  value.
- Consumers that intentionally relied on every repeated
  `Store.scope(state:action:)` call allocating a distinct `ScopedStore` are
  affected. Calls with the same source location, state key path, child types,
  and `CasePath` identity now return the same live projection.
- Consumers that reconstructed a `CollectionActionPath` but relied on
  `Store.scope(collection:action:)` returning the previous row objects are
  affected. Independently constructed paths now replace the active row family
  so a row can never inherit an outdated action transform.
- Consumers that relied on `SelectedStore` dynamic-member reads trapping after
  parent release or source-collection removal in optimized builds are affected.
  Those view-facing reads now return the last valid snapshot, matching
  `ScopedStore`'s observer-race behavior.
- Consumers whose child state declares a member named `requireAlive` and reads
  it through `scoped.requireAlive` are affected. The new real
  `ScopedStore.requireAlive()` method takes precedence over dynamic-member
  lookup, so that expression now resolves to a function value.
- Consumers that read `ScopedStore.id` from a non-MainActor context are
  affected. Its `Identifiable` conformance is now MainActor-isolated so the
  underlying type-erased identifier never crosses executors unsafely.
- Tests that relied on partial `TestStore` state assertions are affected.
  `TestStore.exhaustivity` now defaults to `.on`, and an omitted `send` or
  `receive` assertion closure means that the reducer must not change state.
- Tests that sent a new user action while effect actions were still pending are
  affected. Exhaustive stores reduce those pending actions to preserve runtime
  order and report that each one should have been received first.
- Tests that assumed a mismatched effect action was discarded are affected.
  The action is now reduced exactly once before exhaustive mode reports the
  mismatch; non-exhaustive mode continues searching under one total deadline.
- Tests that let an exhaustive `TestStore` leave scope with valid buffered
  actions or active framework-owned effects are affected. Deinitialization now
  snapshots that work, cancels it, and then records one terminal-verification
  failure from the captured snapshot. Idle stores and stores whose `finish()`
  already completed or reported a failure are unaffected.
- Tests whose `EffectTask.run(sequence:)` stream throws a non-cancellation
  error are affected. `TestStore` previously discarded that error and could
  let `finish()` succeed; it now records one hard failure at the action
  assertion that created the run, regardless of exhaustivity.
- Call sites using `assertNoMoreActions()` are affected by a deprecation
  warning. Its legacy behavior remains available during the 5.x line and is
  planned for removal in 6.0.

### Required action

Upgrade downstream development and CI environments to Swift 6.3 or newer
before adopting the 5.0 line. The root package, compile-contract clients,
canonical sample package, Xcode sample targets, and DocC workflow are validated
against that toolchain contract.

For exhaustive tests, describe every complete state transition and receive
every effect-emitted action:

```swift
let store = TestStore(reducer: Feature())

await store.send(.start) {
  $0.phase = .loading
}

await store.receive(._finished(.fixture)) {
  $0.phase = .loaded
  $0.value = .fixture
}

await store.finish()
```

Use `finish()` at the terminal boundary and `assertNoBufferedActions()` only
for an intermediate, immediate queue checkpoint. Replace
`assertNoMoreActions()` according to that intent; there is no single renamed
replacement because the legacy API mixed both purposes.

If a test is intentionally partial or needs an incremental migration, opt out
explicitly:

```swift
store.exhaustivity = .off(showSkippedAssertions: true)
```

In `.off` mode, expected-state closures start from the actual post-reducer
state, unexpected effect actions are reduced automatically, and
`showSkippedAssertions: true` emits non-failing warnings. `finish()` drains
buffered, late, and follow-up actions until the harness is idle.

Do not rely on deinitialization to drain a test. It does not wait for effects
or reduce buffered actions. In `.on`, omitted terminal work records one
failure; `.off(showSkippedAssertions: true)` records one warning; `.off`
cancels silently. Tests that intentionally exercise `TestStore` release with
active work can opt out explicitly, but ordinary tests should receive or
cancel expected work and still end with `finish()`.

Handle expected `AsyncSequence` failures inside the effect and convert them
into domain actions that the test can receive. Reserve thrown cancellation for
normal cooperative termination. `.off` relaxes state and action assertions;
it does not hide runtime errors. Once Store or TestStore has accepted an effect
cancellation, however, a later domain error from cancellation-ignoring work is
classified as part of that cancelled run and is not reported through
`didFailRun` or the TestStore assertion channel.

Scoped stores forward the parent exhaustivity policy. Because exhaustive child
assertions compare the complete root state, send through the parent
`TestStore` when a child action intentionally mutates parent or sibling state.

For scoped projection identity changes, either include the source-location
parameters in the stored function type:

```swift
typealias LocatedScopeMethod = @MainActor @Sendable (
  KeyPath<Feature.State, Feature.Child>,
  CasePath<Feature.Action, Feature.ChildAction>,
  StaticString,
  UInt,
  UInt
) -> ScopedStore<Feature, Feature.Child, Feature.ChildAction>

let scope: LocatedScopeMethod = store.scope
let child = scope(
  \.child,
  Feature.Action.childCasePath,
  #fileID,
  #line,
  #column
)
```

Or preserve a two-argument function shape with a closure:

```swift
typealias ScopeMethod = @MainActor @Sendable (
  KeyPath<Feature.State, Feature.Child>,
  CasePath<Feature.Action, Feature.ChildAction>
) -> ScopedStore<Feature, Feature.Child, Feature.ChildAction>

let scope: ScopeMethod = { state, action in
  store.scope(state: state, action: action)
}
```

If a caller genuinely needs an independent projection, use a distinct source
location or an independently constructed `CasePath`. Features whose macro
expansion emits a stored static action path should keep that path so repeated
body evaluation reuses one observer and projection identity. Generic or
extension lexical contexts still synthesize computed action paths, but 5.0
assigns each generated member a stable identity from its specialized root
action type and a private generated marker. Repeated access therefore reuses
the same live projection without a manual hoist.

Ordinary `store.scope(collection:action:)` calls remain source-compatible. To
preserve stable row object identity, reuse a stored `CollectionActionPath`
(normally the macro-generated `static let`). The collection cache retains one
active signature per collection key path: matching child types and opaque path
identity reuse the same ID-keyed rows across source locations. Changing either
part replaces the complete cached family; previously returned row handles
remain valid and keep their original action transform.

Generic or extension lexical contexts synthesize a computed
`CollectionActionPath` whose generated identity is stable for the specialized
root action type and a private per-member marker. Repeated rendering therefore
reuses the active row family. Construct a path explicitly only when a separate
routing identity is intentional.

`SelectedStore` dynamic-member reads are now reserved for SwiftUI view bodies
and similarly tick-bounded observers. If a dead projection must remain a hard
failure in every build, replace `selected.someMember` with
`selected.requireAlive().someMember`. For release-tolerant non-UI reads, use
`selected.optionalValue` and regenerate the projection when it returns `nil`.

In 6.0, closure-based `select` calls no longer infer identity from their call
site alone. Each call creates an independent handle unless a stable semantic
`id:` is supplied, including the dependency-aware and `memoize:` overloads.
If a view relied on repeated closure calls at one call site returning the
same handle, pass an ID that covers every captured input and retain the handle
for as long as that identity is needed. Calls from different source locations
do not share a handle. Key-path-only selections keep one identity per call
site and key path. In 6.0.x the owner keeps that selection for its own
lifetime; the lifetime rules that follow 6.0.2 are described under
"6.1.0" above.
Code that stores a closure-based `select` method itself as a function value
must adapt to the new defaulted `id:` parameter; Swift does not apply default
arguments when converting a method to a function value.
Tracked `isAlive`, `optionalState`, and `optionalValue` reads now invalidate
when the parent store is released, not only when a collection element is
removed or when the caller checks liveness again.

`ScopedStore` now provides the same explicit strict path through
`scoped.requireAlive()`. Its existing `state` and dynamic-member reads retain
the view-facing cached fallback, while `optionalState` remains the
release-tolerant absence path.

Read collection-scoped `ScopedStore.id` values on the MainActor. SwiftUI view
bodies already satisfy this contract. Non-UI async code should obtain the ID
inside `await MainActor.run { scoped.id }` and pass the resulting domain ID,
not the scoped store itself, across executors.

If child state already has a property named `requireAlive`, make that lookup
explicit. Use `scoped.state.requireAlive` only in a SwiftUI view body that needs
the cached observer-race fallback, `scoped.optionalState?.requireAlive` for a
release-tolerant non-UI read, or `scoped.requireAlive().requireAlive` when a dead
projection is a programming error.

## 4.0.0

### Who is affected

- Consumers upgrading from 3.x to the 4.0.0 public surface.
- Consumers that directly referenced `ReducerBuilder` underscored implementation
  wrapper types instead of composing through public reducers.
- SwiftUI app targets that call `Store.binding`, `ScopedStore.binding`,
  `Store.preview`, or `EffectTask.animation(Animation?)`.
- Effects that still read `context.isCancelled` from inside `EffectTask.run`.
- Maintainers or downstream CI jobs that run the canonical sample package or
  sample app build under macro-heavy toolchains.
- Call sites that read `SelectedStore.value` directly. The accessor has been
  removed; reads now go through `optionalValue` (returns `nil` once the
  projection deactivates) or `requireAlive()` (traps when the projection
  is dead).
- Tests that asserted on the per-action `Task { @MainActor }` scheduling
  hop in `TestStore`. Action delivery now drains on the same serial queue
  as `Store.send`, so one fewer scheduling boundary exists between
  `await store.send(.x)` and the next reducer step.
- Feature authors that route collection state through
  `ForEachReducer<[Element]>` and want O(1) child lookup; the new
  `ForEachIdentifiedReducer` overload accepts an
  `IdentifiedArrayOf<Element>` and is the preferred path for hot routing
  surfaces.

### Required action

- Keep feature bodies typed as `some Reducer<State, Action, Never>` and compose with
  public reducers (`Reduce`, `CombineReducers`, `Scope`, `IfLet`, `IfCaseLet`,
  `ForEachReducer`) instead of naming `_EmptyReducer`, `_ReducerSequence`,
  `_OptionalReducer`, `_ConditionalReducer`, or `_ArrayReducer`.
- Add the `InnoFlowSwiftUI` product dependency and `import InnoFlowSwiftUI` in
  SwiftUI targets that use binding, preview, or animation conveniences. Non-UI
  feature/domain targets can continue to depend on `InnoFlow` alone.
- Replace synchronous `context.isCancelled` checks with
  `try await context.checkCancellation()` when cancellation should abort the
  effect, or `await context.isCancellationRequested()` when a non-throwing
  probe is needed.
- `validatePhaseTransitions(tracking:through:)` now accepts an optional
  `diagnostics:` parameter (defaults to `.disabled` for source compatibility).
  Pass a non-`.disabled` `PhaseValidationDiagnostics` to surface undeclared
  transitions in release builds; the historical `assertionFailure`-only
  behavior is preserved when the parameter is omitted, but new code should
  prefer `PhaseMap` with `PhaseMapDiagnostics` for runtime-observable phase
  contracts.
- Run canonical sample package tests and sample Xcode builds serially
  (`--jobs 1` / `-jobs 1`) so CI fails on real diagnostics instead of Swift
  macro worker log corruption.
- Replace `store.value` reads with one of:
  - `store.optionalValue ?? fallback` for graceful degradation when the
    projection is no longer alive (typical SwiftUI body usage during a
    parent-driven dismiss),
  - `store.requireAlive()` for assertions / explicit ownership paths
    where the caller has external proof that the projection is still
    routable.
  Dynamic member lookup (`store.someField`) and the SwiftUI bindings
  continue to work; they internally route through `requireAlive()` and
  surface a deterministic trap if the projection deactivates between the
  binding read and the action send.
- Migrate hot collection routing to `ForEachIdentifiedReducer` and
  `IdentifiedArrayOf<Element>` where the parent feature already keys child
  state by identity. The `ForEachReducer<[Element]>` overload remains for
  source-compatible call sites, but moving hot paths to the identified
  collection eliminates the per-action O(N) `firstIndex(where:)` scan.
- Tests that interleaved `await store.send(...)` with other awaits and
  relied on the per-action `Task { @MainActor }` hop should re-check
  their interleaving. The reducer-visible action sequence and the
  receive/expect API are unchanged; assert on reducer state, not on
  scheduler micro-timing.

### Notes

- Platform floors raised to iOS 18, macOS 15, tvOS 18, watchOS 11, and
  visionOS 2 (Swift 6.0 standard library). The 4.0.0 release dropped the
  prior iOS 17 / macOS 14 floor — apps that still need iOS 17 support must
  stay on the 3.x line. The bump unlocks direct use of Swift 6.0 standard
  library primitives (typed throws, `sending` parameters, `~Copyable`
  generics) without availability branches. Note that `AsyncThrowingStream
  .Iterator: Sendable` still requires `Failure: Sendable`, so the common
  `any Error` spelling continues to need a hand-rolled sequence — the
  bump removes that constraint for typed-failure stream wrappers but does
  not eliminate it universally.
- The sample package no longer compiles against `InnoNetworkWebSocket`; concrete
  transport/session ownership remains an app-boundary integration concern.
- The root package now enforces the Swift 6 package contract and pins
  `swift-syntax` exactly to `603.0.1`; update downstream lockfiles deliberately
  when adopting the release.
- The retired `FRAMEWORK_EVALUATION*` documents were removed. Use
  `docs/FRAMEWORK_COMPARISON.md` for adjacent-library positioning.
- Exact package pins can move to `4.0.0`.

## 3.0.2

### Who is affected

- Maintainers and CI jobs that build the `InnoFlowMacros` target through SwiftPM or Xcode package resolution.

### Required action

- No source migration is required for framework consumers.
- Update downstream lockfiles only if you want the quieter macro dependency graph from the `3.0.2` tag.

### Notes

- This patch release only aligns the declared `swift-syntax` macro dependencies with what the compiler already loads during package builds.

## 3.0.1

### Who is affected

- SwiftPM consumers that inspect resolved dependencies for InnoFlow.
- Maintainers or CI jobs that generate DocC documentation.

### Required action

- No source code migration is required for framework consumers.
- Switch DocC generation to `Tools/generate-docc.sh` instead of calling `swift package generate-documentation` directly from the checked-in package manifest.

### Notes

- This patch release removes `swift-docc-plugin` from the consumer dependency graph.
- DocC generation remains available for maintainers and CI through the docs-only generation flow.

## 3.0.0

### Who is affected

- Existing app features migrating to `PhaseMap`-owned phase transitions.

### Required action

- Stop mutating an owned phase directly once `.phaseMap(...)` is active.
- Update references to generated action path names that previously kept one leading underscore.

### Notes

- `PhaseMap` is the canonical runtime phase-transition layer for phase-heavy features.
- `validatePhaseTransitions(...)` remains available for backward compatibility.
