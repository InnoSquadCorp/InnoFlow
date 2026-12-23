// MARK: - InnoFlow.swift (Module Entry Point)
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

@_exported public import Foundation
@_exported public import InnoFlowCore

// MARK: - InnoFlow Macro

/// Generates `Reducer` conformance boilerplate, validates the official
/// body-based InnoFlow authoring contract, and synthesizes reusable paths for
/// scoping nested `Action` enums and matching nested `Output` enums.
///
/// `@InnoFlow` requires:
/// 1. Nested `State` type
/// 2. Nested `Action` type
/// 3. `var body: some Reducer<State, Action, Never>` without a nested `Output`,
///    or `some Reducer<State, Action, Output>` when a nested `Output` is declared
///
/// When the nested `Action` enum exposes:
/// - `case child(ChildAction)` the macro synthesizes `Action.childCasePath`
/// - `case todo(id: ID, action: ChildAction)` the macro synthesizes `Action.todoActionPath`
///
/// Nested `Output` enums receive `<caseName>CasePath` members for no-payload,
/// single-payload, and ordinary multi-payload cases. These paths can be used by
/// `TestStore.receiveOutput` without requiring `Output: Equatable`.
///
/// A canonical static `<caseName>CasePath` (`<caseName>ActionPath` for an
/// `id:action:` case) declared in the enum body replaces the generated path,
/// whatever pattern binds the name. Any other case, static member, nested
/// type or type alias of the enum that takes a generated name is a collision:
/// rename the case or that member. An instance member neither collides nor replaces the
/// path. For a path 6.0.x generated, `Action` counts only members declared
/// directly in the enum body, as 6.0.x did. Paths that 6.0.x did not generate
/// are left out where they could break a declaration that compiled with
/// 6.0.x: an `Action` case inside `#if` or with a `_ name:` payload gets no
/// path where its name is already taken, and such a case, or an `Output` case
/// with a `_ name:` payload, gets none where its availability or payload
/// could keep the path from compiling. An extension is invisible to the
/// macro: a static property, a static function without parameters, a nested
/// type or a type alias with the path's name declared there redeclares the
/// path. Move a manual path into the enum body, or mark the case
/// `@InnoFlowCasePathIgnored`.
///
/// With Swift 6.3 and later, generated code names the runtime types it uses
/// through the module selector `InnoFlowCore::`, so no declaration visible
/// from the feature captures them. Swift 6.2 cannot parse a module selector,
/// so there generated code writes `InnoFlowCore.CasePath`: a type named
/// `CasePath` still does not capture it, but a declaration named
/// `InnoFlowCore` that the feature sees does, and the feature does not
/// compile until that declaration is renamed. With every compiler, the
/// conformance the macro adds keeps the spelling `Reducer`: where the
/// feature's module sees another top-level `Reducer`, declare the feature as
/// `struct Feature: InnoFlow.Reducer`.
///
/// ## Example
/// ```swift
/// @InnoFlow
/// struct CounterFeature {
///     struct State: Equatable, Sendable {
///         var count = 0
///     }
///
///     enum Action: Sendable {
///         case increment
///     }
///
///     var body: some Reducer<State, Action, Never> {
///         Reduce { state, action in
///             switch action {
///             case .increment:
///                 state.count += 1
///                 return .none
///             }
///         }
///     }
/// }
/// ```
@attached(member, names: named(reduce), arbitrary)
@attached(memberAttribute)
@attached(extension, conformances: Reducer, names: arbitrary)
public macro InnoFlow() =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowMacro"
  )

/// Phase-managed variant of `@InnoFlow`. When invoked with `phaseManaged: true`,
/// the macro requires the type to provide a static `phaseMap` declaration and
/// automatically wraps the synthesized `reduce(into:action:)` in
/// `.phaseMap(Self.phaseMap)`. Authors no longer have to remember to call
/// `.phaseMap(Self.phaseMap)` inside `body`; forgetting the static `phaseMap`
/// becomes a compile-time error rather than a silent runtime drift.
///
/// A boolean marker is used instead of a `WritableKeyPath` argument to avoid
/// the self-referential macro-attribute issue where the keypath would refer
/// back to the same type the macro is being applied to. The phase key path
/// itself is declared inside the static `phaseMap` value where it belongs.
///
/// ## Example
/// ```swift
/// @InnoFlow(phaseManaged: true)
/// struct LoadingFeature {
///     struct State: Equatable, Sendable, DefaultInitializable {
///         enum Phase: Hashable, Sendable { case idle, loading, loaded, failed }
///         var phase: Phase = .idle
///     }
///
///     enum Action: Equatable, Sendable {
///         case load
///         case _loaded(String)
///         case _failed(String)
///     }
///
///     static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase) {
///         From(.idle) { On(.load, to: .loading) }
///         From(.loading) {
///             On(Action.loadedCasePath, to: .loaded)
///             On(Action.failedCasePath, to: .failed)
///         }
///     }
///
///     var body: some Reducer<State, Action, Never> {
///         Reduce { state, action in
///             // No need to call `.phaseMap(Self.phaseMap)` — it is applied
///             // by the synthesized `reduce(into:action:)`.
///             return .none
///         }
///     }
/// }
/// ```
@attached(member, names: named(reduce), arbitrary)
@attached(memberAttribute)
@attached(extension, conformances: Reducer, names: arbitrary)
public macro InnoFlow(phaseManaged: Bool) =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowMacro"
  )

/// Strict phase-declaration variant of `@InnoFlow`.
///
/// Set `strictPhaseTotality: true` only with `phaseManaged: true`. The macro
/// then requires every case of the enum the static `phaseMap` is typed over
/// to appear directly in its DSL as a `From` source or an `On` target; when
/// the macro cannot find that enum in the feature, it checks the nested
/// `Phase` enum. Missing phase coverage is a compile-time error instead of
/// the default warning.
///
/// This is syntax-level declaration completeness. Predicate and payload
/// trigger semantics remain runtime values and must still be verified with
/// `PhaseMap.requireComplete(expectedTriggersByPhase:)`.
@attached(member, names: named(reduce), arbitrary)
@attached(memberAttribute)
@attached(extension, conformances: Reducer, names: arbitrary)
public macro InnoFlow(phaseManaged: Bool, strictPhaseTotality: Bool) =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowMacro"
  )

/// Excludes an `Action` or `Output` enum case from `@InnoFlow` path synthesis
/// and from its payload-shape diagnostics.
///
/// Prefer a manually declared `<caseName>CasePath` inside the enum when the
/// case needs a custom path (`<caseName>ActionPath` for an `id:action:` case
/// of `Action`): a canonical static variable in the enum body replaces
/// synthesis for that case. Use this marker when no path is needed, when a
/// manual path must live in an extension that the attached macro cannot
/// inspect, or when the case is unavailable in a way syntax does not show,
/// such as `@available(swift, obsoleted:)`.
/// The canonical static variable name is the manual-path signal, so typealiases
/// and factory-built `CasePath` values are supported.
@attached(peer)
public macro InnoFlowCasePathIgnored() =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowCasePathIgnoredMacro"
  )

/// Synthesizes case-path members for nested `Action` enums.
///
/// This macro remains public so generated members can be emitted across module
/// boundaries, but external projects should treat it as an implementation hook.
/// Use `@InnoFlow` instead of invoking `_InnoFlowActionPaths` directly.
@attached(member, names: arbitrary)
public macro _InnoFlowActionPaths() =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowActionPathsMacro"
  )

/// Synthesizes case-path members for nested `Output` enums.
///
/// This is an implementation hook used by `@InnoFlow`; invoke `@InnoFlow`
/// rather than applying this macro directly.
@attached(member, names: arbitrary)
public macro _InnoFlowOutputPaths() =
  #externalMacro(
    module: "InnoFlowMacros",
    type: "InnoFlowOutputPathsMacro"
  )
