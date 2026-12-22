# Default isolation consumer

This independent package builds InnoFlow features in a Swift 6 target with
`.defaultIsolation(MainActor.self)`, the setting that makes every unmarked
declaration `@MainActor`. Each feature is declared `@InnoFlow nonisolated
struct` and leaves its nested `State`, `Action` and `Phase` unmarked, as the
user guide teaches. The source composes `Scope`, `IfLet`, `CombineReducers`,
`onChange(of:)`, `.run`, a `PhaseMap` applied in `body`, `phaseManaged: true`,
`@BindableField`, and `Store` and SwiftUI `store.binding` use from main-actor
code.

scripts/check-default-isolation-consumer.sh builds it with warnings as errors,
once with default isolation alone and once with
INNOFLOW_DEFAULT_ISOLATION_CONSUMER_APPROACHABLE=1, which also enables the
NonisolatedNonsendingByDefault and InferIsolatedConformances upcoming
features. The negative variant selected by
INNOFLOW_DEFAULT_ISOLATION_CONSUMER_NEGATIVE=unmarked compiles the same parent
and child composition without `nonisolated` and must fail with the `Sendable`
key-path diagnostic, so an unrelated build failure cannot pass as the control.

Set INNOFLOW_CONSUMER_PACKAGE_PATH to select an alternate candidate package.
The fixture belongs outside the root package target graph.
