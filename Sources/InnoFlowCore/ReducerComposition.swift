// MARK: - ReducerComposition.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation

/// A closure-backed reducer primitive.
///
/// User-authored `Reduce { state, action in ... }` blocks store the closure
/// directly. `ReducerBuilder` chains additionally produce a composed form
/// that holds a flat array of children, so an N-reducer block evaluates as
/// a single iteration rather than N nested closures.
public struct Reduce<State: Sendable, Action: Sendable, Output: Sendable>: Reducer {
  @usableFromInline
  enum Storage {
    case closure((inout State, Action) -> ReducerEffect<Action, Output>)
    case composed([Reduce<State, Action, Output>])
  }

  @usableFromInline
  let storage: Storage

  public init(
    _ reducer: @escaping (inout State, Action) -> ReducerEffect<Action, Output>
  ) {
    self.storage = .closure(reducer)
  }

  @usableFromInline
  init(composed children: [Reduce<State, Action, Output>]) {
    self.storage = .composed(children)
  }

  @inlinable
  public func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Output> {
    switch storage {
    case .closure(let body):
      return body(&state, action)

    case .composed(let children):
      var effects: [ReducerEffect<Action, Output>] = []
      effects.reserveCapacity(children.count)
      for child in children {
        let effect = child.reduce(into: &state, action: action)
        if effect.isNone { continue }
        effects.append(effect)
      }
      return .merge(effects)
    }
  }
}

/// A result builder for reducer composition.
///
/// The builder preserves reducer semantics while keeping its intermediate
/// implementation wrappers out of the public API.
@resultBuilder
public enum ReducerBuilder<State: Sendable, Action: Sendable, Output: Sendable> {
  @inlinable
  public static func buildBlock() -> Reduce<State, Action, Output> {
    Reduce { _, _ in .none }
  }

  @inlinable
  public static func buildExpression<R: Reducer>(
    _ reducer: R
  ) -> Reduce<State, Action, Output>
  where R.State == State, R.Action == Action, R.Output == Output {
    Reduce { state, action in
      reducer.reduce(into: &state, action: action)
    }
  }

  @inlinable
  public static func buildPartialBlock(
    first component: Reduce<State, Action, Output>
  ) -> Reduce<State, Action, Output> {
    component
  }

  /// Cumulative-mutation semantics: every reducer in a `ReducerBuilder` block
  /// runs in declaration order on the **same** `State` value, so each later
  /// reducer observes the mutations produced by every earlier one. This is
  /// identical to the contract documented for `CombineReducers`, and matches
  /// the runtime behaviour for `Reduce` reducers added through `Scope`,
  /// `IfLet`, `IfCaseLet`, and `ForEachReducer`.
  ///
  /// Effects from each step are merged with `.merge`, which means follow-up
  /// actions from sibling effects observe completion order, not declaration
  /// order. Use `.concatenate(...)` inside a single reducer when ordering
  /// matters.
  @inlinable
  public static func buildPartialBlock(
    accumulated: Reduce<State, Action, Output>,
    next component: Reduce<State, Action, Output>
  ) -> Reduce<State, Action, Output> {
    switch (accumulated.storage, component.storage) {
    case (.composed(var lhs), .composed(let rhs)):
      lhs.append(contentsOf: rhs)
      return Reduce(composed: lhs)

    case (.composed(var lhs), _):
      lhs.append(component)
      return Reduce(composed: lhs)

    case (_, .composed(let rhs)):
      var combined: [Reduce<State, Action, Output>] = [accumulated]
      combined.append(contentsOf: rhs)
      return Reduce(composed: combined)

    case (_, _):
      return Reduce(composed: [accumulated, component])
    }
  }

  @inlinable
  public static func buildOptional(
    _ component: Reduce<State, Action, Output>?
  ) -> Reduce<State, Action, Output> {
    Reduce { state, action in
      component?.reduce(into: &state, action: action) ?? .none
    }
  }

  @inlinable
  public static func buildEither(
    first component: Reduce<State, Action, Output>
  ) -> Reduce<State, Action, Output> {
    Reduce { state, action in
      component.reduce(into: &state, action: action)
    }
  }

  @inlinable
  public static func buildEither(
    second component: Reduce<State, Action, Output>
  ) -> Reduce<State, Action, Output> {
    Reduce { state, action in
      component.reduce(into: &state, action: action)
    }
  }

  @inlinable
  public static func buildArray(
    _ components: [Reduce<State, Action, Output>]
  ) -> Reduce<State, Action, Output> {
    Reduce { state, action in
      guard !components.isEmpty else { return .none }
      var effects: [ReducerEffect<Action, Output>] = []
      effects.reserveCapacity(components.count)
      for component in components {
        effects.append(component.reduce(into: &state, action: action))
      }
      return .merge(effects)
    }
  }

  @inlinable
  public static func buildLimitedAvailability<R: Reducer>(
    _ component: R
  ) -> Reduce<State, Action, Output>
  where R.State == State, R.Action == Action, R.Output == Output {
    Reduce { state, action in
      component.reduce(into: &state, action: action)
    }
  }
}

/// Runs multiple reducers in declaration order and merges their effects.
public struct CombineReducers<State: Sendable, Action: Sendable, Output: Sendable>: Reducer {
  @usableFromInline let reduceContent: (inout State, Action) -> ReducerEffect<Action, Output>

  @inlinable
  public init<Content: Reducer>(
    @ReducerBuilder<State, Action, Output> _ content: () -> Content
  )
  where Content.State == State, Content.Action == Action, Content.Output == Output {
    let builtContent = content()
    self.reduceContent = { state, action in
      builtContent.reduce(into: &state, action: action)
    }
  }

  @inlinable
  public func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Output> {
    reduceContent(&state, action)
  }
}

/// Lifts a child reducer into a parent's state and action space.
///
/// `state` is non-optional: the child state must exist in every parent state
/// on which the child receives an action. While an ``OptionalChildLifetime``
/// inside the child is open, the host also reads `state` after every action,
/// so it must then exist in every state the parent reaches: a positional
/// subscript such as `\.sections[2]` traps once the parent removes that
/// element. Lift collection elements with ``ForEachReducer`` or
/// ``ForEachIdentifiedReducer``, which find an element by its ID.
public struct Scope<ParentState: Sendable, ParentAction: Sendable, Child: Reducer>: Reducer {
  public typealias State = ParentState
  public typealias Action = ParentAction
  public typealias Output = Child.Output

  @usableFromInline let state: any WritableKeyPath<ParentState, Child.State> & Sendable
  @usableFromInline let extractAction: @Sendable (ParentAction) -> Child.Action?
  @usableFromInline let embedAction: @Sendable (Child.Action) -> ParentAction
  @usableFromInline let reducer: Child

  private init(
    state: any WritableKeyPath<ParentState, Child.State> & Sendable,
    extractAction: @escaping @Sendable (ParentAction) -> Child.Action?,
    embedAction: @escaping @Sendable (Child.Action) -> ParentAction,
    reducer: Child
  ) {
    self.state = state
    self.extractAction = extractAction
    self.embedAction = embedAction
    self.reducer = reducer
  }

  public init(
    state: any WritableKeyPath<ParentState, Child.State> & Sendable,
    action: CasePath<ParentAction, Child.Action>,
    reducer: Child
  ) {
    self.init(
      state: state,
      extractAction: action.extract,
      embedAction: action.embed,
      reducer: reducer
    )
  }

  @inlinable
  public func reduce(into state: inout ParentState, action: ParentAction) -> ReducerEffect<
    ParentAction, Output
  > {
    guard let childAction = extractAction(action) else {
      return .none
    }

    let childEffect = reducer.reduce(into: &state[keyPath: self.state], action: childAction)
    return childEffect.map(embedAction).inLifetimeScope(state: self.state)
  }
}

/// Policy that controls how `IfLet` / `IfCaseLet` react when a child action
/// arrives while child state is unavailable (optional is `nil`, or the parent
/// enum is in a different case).
///
/// - `assertOnly` (default): debug builds emit `assertionFailure`, release
///   builds drop the action and report it through
///   `StoreInstrumentation.didDropAction` with reason `.missingChildState`.
///   Preserves source compatibility with releases prior to the introduction
///   of this policy.
/// - `ignore`: silent no-op in every build configuration, without an
///   assertion or a drop report. Use when the late-arriving action is a known
///   race (e.g. an effect that fired after a dismiss completed) and a debug
///   abort would be more disruptive than the drop itself.
/// - `crash`: traps with `preconditionFailure` in every build configuration.
///   Use when receiving the action is treated as a programming bug that must
///   never reach production.
public enum OnMissingPolicy: Sendable {
  case ignore
  case assertOnly
  case crash
}

/// Runs a child reducer only while optional child state is present.
///
/// While an ``OptionalChildLifetime`` inside the child is open, the host also
/// reads `state` after every action, so it must be evaluable on every state
/// the parent reaches: one that yields `nil` for a missing child closes that
/// child, while a positional subscript such as `\.items[2].detail` traps once
/// the parent removes that element.
public struct IfLet<ParentState: Sendable, ParentAction: Sendable, Child: Reducer>: Reducer {
  public typealias State = ParentState
  public typealias Action = ParentAction
  public typealias Output = Child.Output

  @usableFromInline let state: any WritableKeyPath<ParentState, Child.State?> & Sendable
  @usableFromInline let extractAction: @Sendable (ParentAction) -> Child.Action?
  @usableFromInline let embedAction: @Sendable (Child.Action) -> ParentAction
  @usableFromInline let reducer: Child
  @usableFromInline let onMissing: OnMissingPolicy

  private init(
    state: any WritableKeyPath<ParentState, Child.State?> & Sendable,
    extractAction: @escaping @Sendable (ParentAction) -> Child.Action?,
    embedAction: @escaping @Sendable (Child.Action) -> ParentAction,
    reducer: Child,
    onMissing: OnMissingPolicy
  ) {
    self.state = state
    self.extractAction = extractAction
    self.embedAction = embedAction
    self.reducer = reducer
    self.onMissing = onMissing
  }

  public init(
    state: any WritableKeyPath<ParentState, Child.State?> & Sendable,
    action: CasePath<ParentAction, Child.Action>,
    reducer: Child,
    onMissing: OnMissingPolicy = .assertOnly
  ) {
    self.init(
      state: state,
      extractAction: action.extract,
      embedAction: action.embed,
      reducer: reducer,
      onMissing: onMissing
    )
  }

  @inlinable
  public func reduce(into state: inout ParentState, action: ParentAction) -> ReducerEffect<
    ParentAction, Output
  > {
    guard let childAction = extractAction(action) else {
      return .none
    }
    guard var childState = state[keyPath: self.state] else {
      return missingChildStateEffect(for: action)
    }

    let childEffect = reducer.reduce(into: &childState, action: childAction)
    state[keyPath: self.state] = childState
    return childEffect.map(embedAction).inLifetimeScope(state: self.state)
  }

  /// Cold path for a child action arriving while child state is `nil`.
  ///
  /// Kept out of the inlinable `reduce` body because `.reportDrop` is a
  /// `package`-level instrumentation hook that inlined client code cannot
  /// reference directly.
  @usableFromInline
  func missingChildStateEffect(for action: ParentAction) -> ReducerEffect<ParentAction, Output> {
    switch onMissing {
    case .ignore:
      return .none
    case .assertOnly:
      assertionFailure("IfLet received a child action while child state was nil.")
      return .reportDrop(action, reason: .missingChildState)
    case .crash:
      preconditionFailure("IfLet received a child action while child state was nil.")
    }
  }
}

/// Runs a child reducer only while enum parent state matches the supplied case.
public struct IfCaseLet<ParentState: Sendable, ParentAction: Sendable, Child: Reducer>: Reducer {
  public typealias State = ParentState
  public typealias Action = ParentAction
  public typealias Output = Child.Output

  @usableFromInline let state: CasePath<ParentState, Child.State>
  @usableFromInline let extractAction: @Sendable (ParentAction) -> Child.Action?
  @usableFromInline let embedAction: @Sendable (Child.Action) -> ParentAction
  @usableFromInline let reducer: Child
  @usableFromInline let onMissing: OnMissingPolicy
  @usableFromInline let lifetimeScopeID: AnyEffectID

  private init(
    state: CasePath<ParentState, Child.State>,
    extractAction: @escaping @Sendable (ParentAction) -> Child.Action?,
    embedAction: @escaping @Sendable (Child.Action) -> ParentAction,
    reducer: Child,
    onMissing: OnMissingPolicy,
    lifetimeScopeID: AnyEffectID
  ) {
    self.state = state
    self.extractAction = extractAction
    self.embedAction = embedAction
    self.reducer = reducer
    self.onMissing = onMissing
    self.lifetimeScopeID = lifetimeScopeID
  }

  public init(
    state: CasePath<ParentState, Child.State>,
    action: CasePath<ParentAction, Child.Action>,
    reducer: Child,
    onMissing: OnMissingPolicy = .assertOnly,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      state: state,
      extractAction: action.extract,
      embedAction: action.embed,
      reducer: reducer,
      onMissing: onMissing,
      lifetimeScopeID: ChildLifetimeCaseLocation(
        state: state, fileID: fileID, line: line, column: column
      ).effectID
    )
  }

  /// Gives separate lifetime namespaces to case reducers created by the same
  /// helper declaration. The ID must remain stable across body reconstruction.
  public init<ID: Hashable & Sendable>(
    state: CasePath<ParentState, Child.State>,
    action: CasePath<ParentAction, Child.Action>,
    reducer: Child,
    onMissing: OnMissingPolicy = .assertOnly,
    lifetimeID: EffectID<ID>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      state: state,
      extractAction: action.extract,
      embedAction: action.embed,
      reducer: reducer,
      onMissing: onMissing,
      lifetimeScopeID: ChildLifetimeCaseLocation(
        state: state, explicitID: AnyEffectID(lifetimeID),
        fileID: fileID, line: line, column: column
      ).effectID
    )
  }

  @inlinable
  public func reduce(into state: inout ParentState, action: ParentAction) -> ReducerEffect<
    ParentAction, Output
  > {
    guard let childAction = extractAction(action) else {
      return .none
    }
    guard var childState = self.state.extract(state) else {
      return missingChildCaseEffect(for: action)
    }

    let childEffect = reducer.reduce(into: &childState, action: childAction)
    state = self.state.embed(childState)
    return childEffect.map(embedAction).inLifetimeScope(state: self.state, id: lifetimeScopeID)
  }

  /// Cold path for a child action arriving while parent state is in a
  /// different case.
  ///
  /// Kept out of the inlinable `reduce` body because `.reportDrop` is a
  /// `package`-level instrumentation hook that inlined client code cannot
  /// reference directly.
  @usableFromInline
  func missingChildCaseEffect(for action: ParentAction) -> ReducerEffect<ParentAction, Output> {
    switch onMissing {
    case .ignore:
      return .none
    case .assertOnly:
      assertionFailure(
        "IfCaseLet received a child action while parent state was in a different case.")
      return .reportDrop(action, reason: .missingChildState)
    case .crash:
      preconditionFailure(
        "IfCaseLet received a child action while parent state was in a different case.")
    }
  }
}

/// Lifts a child reducer across an identifiable collection in parent state.
///
/// A row action for an element the collection no longer holds is dropped,
/// without an assertion, and reported to `StoreInstrumentation.didDropAction`
/// with reason `.missingChildState`: `reduce(into:action:)` returns the
/// report, an effect whose `isNone` is `false` (6.1.0 and earlier returned
/// `.none`), which a store records while it handles the action.
public struct ForEachReducer<
  ParentState: Sendable,
  ParentAction: Sendable,
  CollectionState,
  Child: Reducer
>: Reducer
where
  CollectionState: MutableCollection & RandomAccessCollection,
  CollectionState.Element: Equatable & Identifiable,
  CollectionState.Element.ID: Sendable,
  Child.State == CollectionState.Element
{
  public typealias State = ParentState
  public typealias Action = ParentAction
  public typealias Output = Child.Output

  @usableFromInline let state: any WritableKeyPath<ParentState, CollectionState> & Sendable
  @usableFromInline let action:
    CollectionActionPath<ParentAction, CollectionState.Element.ID, Child.Action>
  @usableFromInline let reducer: Child

  public init(
    state: any WritableKeyPath<ParentState, CollectionState> & Sendable,
    action: CollectionActionPath<ParentAction, CollectionState.Element.ID, Child.Action>,
    reducer: Child
  ) {
    self.state = state
    self.action = action
    self.reducer = reducer
  }

  @inlinable
  public func reduce(into state: inout ParentState, action parentAction: ParentAction)
    -> ReducerEffect<ParentAction, Output>
  {
    guard let (id, childAction) = action.extract(parentAction) else {
      return .none
    }

    guard let index = state[keyPath: self.state].firstIndex(where: { $0.id == id }) else {
      return missingElementEffect(for: parentAction)
    }

    let childEffect = reducer.reduce(
      into: &state[keyPath: self.state][index],
      action: childAction
    )
    let actionPath = self.action
    let elementID = id
    return childEffect.map { followUpAction in
      actionPath.embed(elementID, followUpAction)
    }.inLifetimeScope(state: self.state, elementID: elementID) { collection, id in
      collection.first { $0.id == id }
    }
  }

  /// Cold path for a row action arriving after the parent removed the row:
  /// the action is dropped, without an assertion in any build, and reported
  /// to `StoreInstrumentation.didDropAction` with reason `.missingChildState`.
  /// The report is not `.none` (`isNone` is `false`).
  ///
  /// Kept out of the inlinable `reduce` body because `.reportDrop` is a
  /// `package`-level instrumentation hook that inlined client code cannot
  /// reference directly.
  @usableFromInline
  func missingElementEffect(for action: ParentAction) -> ReducerEffect<ParentAction, Output> {
    .reportDrop(action, reason: .missingChildState)
  }
}

/// Lifts a child reducer across an `IdentifiedArray` in parent state using
/// the array's `id → index` map for O(1) child resolution.
///
/// A row action for an element the array no longer holds is dropped, without
/// an assertion, and reported to `StoreInstrumentation.didDropAction` with
/// reason `.missingChildState`: `reduce(into:action:)` returns the report, an
/// effect whose `isNone` is `false` (6.1.0 and earlier returned `.none`),
/// which a store records while it handles the action.
///
/// Use this in preference to the generic `ForEachReducer` whenever the
/// parent stores its rows as an `IdentifiedArray` — the only behavior
/// difference is that lookup, routing, and the in-place mutation address
/// resolve in constant time rather than scanning with `firstIndex(where:)`.
/// Equality, identity, and action-embedding semantics are unchanged so
/// migration is mechanical. Child reducers must not mutate their own
/// `Child.State.id`: `reduce(into:action:)` copies the addressed element out of
/// the parent `IdentifiedArray`, runs the child reducer, then writes it back via
/// `IdentifiedArray[id:]`, which ignores a write whose element has another id
/// (debug builds assert): every state change of that action is lost, while
/// its effects still run.
public struct ForEachIdentifiedReducer<
  ParentState: Sendable,
  ParentAction: Sendable,
  ElementID: Hashable & Sendable,
  Child: Reducer
>: Reducer
where
  Child.State: Sendable,
  Child.State: Identifiable,
  Child.State.ID == ElementID
{
  public typealias State = ParentState
  public typealias Action = ParentAction
  public typealias Output = Child.Output

  @usableFromInline let state:
    any WritableKeyPath<ParentState, IdentifiedArray<ElementID, Child.State>> & Sendable
  @usableFromInline let action: CollectionActionPath<ParentAction, ElementID, Child.Action>
  @usableFromInline let reducer: Child

  /// Creates an identified collection reducer for the parent `state` key path.
  ///
  /// The child reducer must treat `Child.State.id` as stable for the duration of
  /// `reduce(into:action:)`; this reducer writes the copied child state back
  /// through the same `IdentifiedArray[id:]` address used for lookup. A child
  /// that changes its id loses that action's state changes: the write is
  /// ignored (debug builds assert), while the action's effects still run.
  public init(
    state: any WritableKeyPath<ParentState, IdentifiedArray<ElementID, Child.State>> & Sendable,
    action: CollectionActionPath<ParentAction, ElementID, Child.Action>,
    reducer: Child
  ) {
    self.state = state
    self.action = action
    self.reducer = reducer
  }

  @inlinable
  public func reduce(into state: inout ParentState, action parentAction: ParentAction)
    -> ReducerEffect<ParentAction, Output>
  {
    guard let (id, childAction) = action.extract(parentAction) else {
      return .none
    }
    guard var element = state[keyPath: self.state][id: id] else {
      return missingElementEffect(for: parentAction)
    }

    let childEffect = reducer.reduce(into: &element, action: childAction)
    state[keyPath: self.state][id: id] = element

    let actionPath = self.action
    let elementID = id
    return childEffect.map { followUpAction in
      actionPath.embed(elementID, followUpAction)
    }.inLifetimeScope(state: self.state, elementID: elementID) { collection, id in
      collection[id: id]
    }
  }

  /// Cold path for a row action arriving after the parent removed the row:
  /// the action is dropped, without an assertion in any build, and reported
  /// to `StoreInstrumentation.didDropAction` with reason `.missingChildState`.
  /// The report is not `.none` (`isNone` is `false`).
  ///
  /// Kept out of the inlinable `reduce` body because `.reportDrop` is a
  /// `package`-level instrumentation hook that inlined client code cannot
  /// reference directly.
  @usableFromInline
  func missingElementEffect(for action: ParentAction) -> ReducerEffect<ParentAction, Output> {
    .reportDrop(action, reason: .missingChildState)
  }
}
