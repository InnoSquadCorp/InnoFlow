# Optional child lifetime

Use `parent.optionalChild(state:action:instanceID:reducer:)` or `OptionalChildLifetime(parent:state:action:instanceID:reducer:)` to opt into state-owned effects. The wrapper reduces a matching child first and then the complete parent. Do not also install IfLet for that child slot. Existing IfLet behavior is unchanged.

Supply a Hashable and Sendable child instance identity. Its projection must be pure and stable: the host may evaluate it again against the final composed state, without rerunning reducers or phase matchers. A business record ID is not a lifetime ID: create a fresh instance ID when closing/reopening the same record. Replacing payload while keeping the instance ID preserves the lifetime. A close/reopen hidden within one reducer call using the same ID cannot be inferred.

The shared host boundary resolves all reduction lifetime metadata before interpreting any effect. Removal/replacement invalidates old owners before same-action output or subsequent queued-action admission. Outstanding events retain their captured owner; they cannot be reassigned to a reopened child. Cancellation requests do not pretend uncooperative work has physically returned.

Ownership is transparent to scheduling: a bare child send is drained with the
action that returned it, as a root `.send` is (before Store.send returns,
unless that send was made during another action's drain), and a bare output is
delivered synchronously. Emission and
queue-drop/output-suppression observations remain visible during reentrant
closure or replacement. Explicit merge/concatenate/run effects keep their normal
asynchronous boundary. The wrapper combines the child's effect with the effect
the parent returns for the same action as `CombineReducers` combines its
reducers' effects: when both return work, they form a merge, which keeps that
boundary, so the child's bare send or output is delivered after Store.send
returns, as it is under `IfLet` in `CombineReducers`. A child effect stays
bare only while the parent returns `.none`. TestStore still requires explicit
receives in exhaustive mode; its dispatch handle stays unfinished while that
action is unverified.

Composition location, enclosing owner, Store and instance generation isolate ownership. Collection locations include the collection state key path and element ID, so a row reducer reused by ForEachReducer or ForEachIdentifiedReducer has separate child lifetimes for every element. After complete reduction, the host reprojects active slots from final state: parent removal or replacement of a row closes its old child even when that row receives no action. Reordering rows preserves their owners. Reusing a removed row ID cannot revive a retired owner. Equal raw cancellation/scheduler IDs in sibling children do not share lanes. A raw ID cancellation outside a child cannot accidentally cancel its namespaced work. Parent effects returned outside the child wrapper retain the root dispatch without inheriting child ownership. Closing an outer child closes nested owners while preserving unrelated parents and siblings.

While a child is open, that reprojection runs after every action, whichever reducer handled it, against the action's final state — including the state of the action that removes the child's slot. It reads the slot through everything that encloses it: the state key path of every enclosing `Scope` and `IfLet`, the case path of every `IfCaseLet`, the collection key path of every `ForEachReducer` and `ForEachIdentifiedReducer`, then the `optionalChild` state key path and the instance-ID projection. Each of them must therefore be evaluable — return a value instead of trapping — on every state the parent can reach while a child below it is open. The collection reducers find their element by its ID, and an optional key path without positional subscripts yields `nil` for a missing child, so their removals close the child without reading anything that is gone. A key path that subscripts a position does not: a `Scope(state: \.sections[2], …)` reads `sections[2]` only for its own actions while no child below it is open, so removing that section is safe, but with a child open below it the same removal traps during reprojection. The host cannot recognize such a key path without evaluating it: Swift exposes neither the components of a key path nor whether a subscript is in range, and a `Scope` state key path is non-optional, so the composition carries no sign that its slot can disappear. Nor is there a sound fallback: treating a slot it cannot read as closed would cancel the work of a child that may still exist, and treating it as open would keep a removed child's owner and its work alive. Reach collection elements through `ForEachReducer` or `ForEachIdentifiedReducer`, or through a key path that yields `nil` for a missing element, such as `IdentifiedArray`'s `[id:]` subscript under `IfLet`.

IfCaseLet uses its declaration source coordinates for the lifetime path, so rebuilding manual CasePath values in a computed body preserves ownership. If a helper builds distinct overlapping case reducers at one declaration, pass a stable, distinct lifetimeID: EffectID<ID> for each namespace. This does not change CasePath cache identity.

Parent and child Output types must match. Use mapOutput for typed lifting or promoteOutput for a Never-output child. There is no Core-to-Testing dependency. Production Store and TestStore share the same registry, owner tokens, preparation and admission rules.

The registry stores active slots only. Retired tokens remain referenced only by outstanding events/operations and are reclaimed with them. Tests cover 1,000 open/close cycles, same-action output, late uncooperative action, ID replacement, nested/sibling isolation, and unchanged IfLet behavior. See `Tests/InnoFlowTestingTests/OptionalChildLifetimeConsistencyTests.swift` for executable examples. Linux mirror validation does not certify Apple lock or SwiftUI integration.

State key paths at optionalChild and its Scope/IfLet/collection composition
boundaries must be Sendable. Direct literals retain compiler inference; a hoisted
path must explicitly preserve `any WritableKeyPath<...> & Sendable`. Non-Sendable
subscript captures are rejected. This strengthens the 6.0 source contract while
preserving IfLet's runtime behavior; see the migration guide.
