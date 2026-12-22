// MARK: - EffectTask.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

/// A typed effect identifier used for cancellation.
public struct EffectID<RawValue: Hashable & Sendable>: Hashable, Sendable {
  public let rawValue: RawValue

  public init(_ rawValue: RawValue) {
    self.rawValue = rawValue
  }
}

extension EffectID: ExpressibleByUnicodeScalarLiteral where RawValue == String {
  public typealias UnicodeScalarLiteralType = String

  public init(unicodeScalarLiteral value: String) {
    self.init(value)
  }
}

extension EffectID: ExpressibleByExtendedGraphemeClusterLiteral where RawValue == String {
  public typealias ExtendedGraphemeClusterLiteralType = String

  public init(extendedGraphemeClusterLiteral value: String) {
    self.init(value)
  }
}

extension EffectID: ExpressibleByStringLiteral where RawValue == String {
  public typealias StringLiteralType = String

  public init(stringLiteral value: String) {
    self.init(value)
  }
}

/// The default string-literal effect identifier.
public typealias StaticEffectID = EffectID<String>

/// A type-erased effect identifier used by runtime storage and instrumentation.
public struct AnyEffectID: Hashable, Sendable, CustomStringConvertible {
  private let box: any AnyEffectIDBox

  public init<RawValue: Hashable & Sendable>(_ id: EffectID<RawValue>) {
    self.box = EffectIDBox(rawValue: id.rawValue)
  }

  /// The erased raw identifier value.
  ///
  /// Equality and hashing still include the original raw value type, so two
  /// erased IDs with the same rendered value but different raw value types
  /// remain distinct.
  public var rawValue: AnyHashable {
    box.rawValue
  }

  public var description: String {
    box.description
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.box.isEqual(to: rhs.box)
  }

  public func hash(into hasher: inout Hasher) {
    box.hash(into: &hasher)
  }
}

private protocol AnyEffectIDBox: Sendable {
  var rawValue: AnyHashable { get }
  var description: String { get }
  func isEqual(to other: any AnyEffectIDBox) -> Bool
  func hash(into hasher: inout Hasher)
}

private struct EffectIDBox<RawValue: Hashable & Sendable>: AnyEffectIDBox {
  let typedRawValue: RawValue

  init(rawValue: RawValue) {
    self.typedRawValue = rawValue
  }

  var rawValue: AnyHashable {
    AnyHashable(typedRawValue)
  }

  var description: String {
    String(describing: typedRawValue)
  }

  func isEqual(to other: any AnyEffectIDBox) -> Bool {
    guard let other = other as? Self else { return false }
    return typedRawValue == other.typedRawValue
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(Self.self))
    hasher.combine(typedRawValue)
  }
}

/// A sender used inside `EffectTask.run` to emit actions back to a store.
public struct Send<Action: Sendable>: Sendable {
  private let operation: @Sendable (Action) async -> Void

  public init(_ operation: @escaping @Sendable (Action) async -> Void) {
    self.operation = operation
  }

  public func callAsFunction(_ action: Action) async {
    await operation(action)
  }
}

/// Runtime facilities available inside `EffectTask.run`.
///
/// `sleep(for:)` follows the store's active clock, while `checkCancellation()` performs an
/// authoritative cancellation probe that includes task cancellation and store/runtime boundaries.
public struct EffectContext: Sendable {
  private let nowProvider: @Sendable () async -> StoreClock.Instant
  private let sleepProvider: @Sendable (Duration) async throws -> Void
  private let isCancellationRequestedProvider: @Sendable () async -> Bool
  private let checkCancellationProvider: @Sendable () async throws -> Void
  private let errorReporter: @Sendable (any Error) async -> Void

  /// Creates an `EffectContext` for use inside `EffectTask.run`.
  ///
  /// `errorReporter` mirrors the package init's `reportError` hook so user-supplied
  /// contexts (typically in tests or custom drivers) can surface non-cancellation
  /// errors that escape an `AsyncSequence` run. Cancellation errors must still be
  /// propagated by `throw`, not reported here.
  public init(
    now: @escaping @Sendable () async -> StoreClock.Instant,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    isCancellationRequested: @escaping @Sendable () async -> Bool,
    errorReporter: @escaping @Sendable (any Error) async -> Void = { _ in }
  ) {
    self.nowProvider = now
    self.sleepProvider = sleep
    self.isCancellationRequestedProvider = isCancellationRequested
    self.checkCancellationProvider = {
      if await isCancellationRequested() {
        throw CancellationError()
      }
    }
    self.errorReporter = errorReporter
  }

  package init(
    now: @escaping @Sendable () async -> StoreClock.Instant,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    isCancellationRequested: @escaping @Sendable () async -> Bool,
    checkCancellation: @escaping @Sendable () async throws -> Void,
    reportError: @escaping @Sendable (any Error) async -> Void = { _ in }
  ) {
    self.nowProvider = now
    self.sleepProvider = sleep
    self.isCancellationRequestedProvider = isCancellationRequested
    self.checkCancellationProvider = checkCancellation
    self.errorReporter = reportError
  }

  public func now() async -> StoreClock.Instant {
    await nowProvider()
  }

  public func sleep(for duration: Duration) async throws {
    try await sleepProvider(duration)
  }

  /// Returns whether the effect should cooperatively stop without throwing.
  public func isCancellationRequested() async -> Bool {
    await isCancellationRequestedProvider()
  }

  /// Throws `CancellationError` when the current effect should cooperatively stop.
  public func checkCancellation() async throws {
    try await checkCancellationProvider()
  }

  /// Reports a non-cancellation error escaping an effect to the host driver's
  /// failure channel. Cancellation errors must be propagated by `throw` instead.
  ///
  /// First-error-wins per run: Store suppresses the trailing `didFinishRun`,
  /// while TestStore records one assertion failure. Effects that wish to
  /// surface multiple failures must aggregate them before calling this.
  package func reportError(_ error: any Error) async {
    await errorReporter(error)
  }
}

/// A unified, output-typed effect model for asynchronous work in InnoFlow.
///
/// Most features use the ``EffectTask`` compatibility spelling, whose output
/// is `Never`. Reducers that emit coordinator events use this full type so the
/// output remains checked through composition and store delivery.
public struct ReducerEffect<Action: Sendable, Output: Sendable>: Sendable {
  package indirect enum Operation: Sendable {
    case none
    case send(Action)
    case output(Output)
    case run(
      priority: TaskPriority?,
      operation: @concurrent @Sendable (Send<Action>, EffectContext) async -> Void)
    case scheduledRun(
      id: AnyEffectID,
      policy: EffectExecutionPolicy,
      priority: TaskPriority?,
      onAdmission: (@Sendable (EffectAdmission) -> Action)?,
      operation: @concurrent @Sendable (Send<Action>, EffectContext) async -> Void
    )
    case merge([ReducerEffect<Action, Output>])
    case concatenate([ReducerEffect<Action, Output>])
    case cancel(AnyEffectID)
    case cancellable(
      effect: ReducerEffect<Action, Output>,
      id: AnyEffectID,
      cancelInFlight: Bool
    )
    case debounce(
      effect: ReducerEffect<Action, Output>,
      id: AnyEffectID,
      interval: Duration
    )
    case throttle(
      effect: ReducerEffect<Action, Output>,
      id: AnyEffectID,
      interval: Duration,
      leading: Bool,
      trailing: Bool
    )
    case animation(
      effect: ReducerEffect<Action, Output>,
      animation: EffectAnimation
    )
    case optionalChild(
      slot: ChildLifetimeSlot, before: AnyEffectID?, after: AnyEffectID?,
      child: ReducerEffect<Action, Output>, parent: ReducerEffect<Action, Output>
    )
    case lifetimeScope(id: ChildLifetimeProjection, effect: ReducerEffect<Action, Output>)
    case owned(owner: ChildLifetimeOwner, effect: ReducerEffect<Action, Output>)
    /// Routes a drop event through the effect walker so reducers that do not
    /// own `Send` (e.g., `IfLet`/`IfCaseLet`) can still surface
    /// `StoreInstrumentation.didDropAction` to the host store.
    case diagnosticDrop(action: Action, reason: ActionDropReason)
  }

  /// The operation of a shallow effect, or `.none` when `deepStorage` holds it.
  private let shallowOperation: Operation
  private let deepStorage: DeepStorage?

  package var operation: Operation {
    if let deepStorage { return deepStorage.operation }
    return shallowOperation
  }

  package let containsLifetimeMetadata: Bool

  /// Whether this tree holds a drop report (`.diagnosticDrop`), which the
  /// runtime takes out of the tree before it classifies the rest.
  package let containsDiagnosticDrop: Bool

  /// Whether interpreting this tree can request cancellation before awaiting
  /// asynchronous work (`.cancel`, `cancelInFlight: true`, debounce
  /// replacement, a `latest` lane request). The runtime uses it to skip the
  /// acceptance pass for the common trees that never cancel anything.
  package let mayRequestCancellation: Bool

  /// Whether `potentialCancellationIDs` can be non-empty, so that collecting
  /// the set skips every subtree that introduces no identifier.
  private let hasPotentialCancellationIDs: Bool

  /// The levels of effects this tree nests, saturated at `deepNesting`.
  private let nesting: UInt8

  /// Trees nested this deeply are rebuilt and released without one native
  /// stack frame per level: an effect folded one child at a time
  /// (`effects.reduce(.none) { .merge($0, $1) }`) nests a level per child,
  /// deeper than a thread's stack allows a recursive walk to go. Shallower
  /// subtrees keep the recursive, allocation-free paths.
  private static var deepNesting: UInt8 { 32 }

  /// Whether this tree nests `deepNesting` levels or more, so that a pass
  /// walks it with an explicit stack rather than native recursion.
  package var isDeep: Bool { nesting == Self.deepNesting }

  package init(operation: Operation) {
    switch operation {
    case .optionalChild, .lifetimeScope:
      self.containsLifetimeMetadata = true
    case .merge(let effects), .concatenate(let effects):
      self.containsLifetimeMetadata = effects.contains { $0.containsLifetimeMetadata }
    case .cancellable(let effect, _, _), .debounce(let effect, _, _),
      .throttle(let effect, _, _, _, _), .animation(let effect, _), .owned(_, let effect):
      self.containsLifetimeMetadata = effect.containsLifetimeMetadata
    default:
      self.containsLifetimeMetadata = false
    }
    switch operation {
    case .diagnosticDrop:
      self.containsDiagnosticDrop = true
    case .merge(let effects), .concatenate(let effects):
      self.containsDiagnosticDrop = effects.contains { $0.containsDiagnosticDrop }
    case .cancellable(let effect, _, _), .debounce(let effect, _, _),
      .throttle(let effect, _, _, _, _), .animation(let effect, _),
      .lifetimeScope(_, let effect), .owned(_, let effect):
      self.containsDiagnosticDrop = effect.containsDiagnosticDrop
    case .optionalChild(_, _, _, let child, let parent):
      self.containsDiagnosticDrop = child.containsDiagnosticDrop || parent.containsDiagnosticDrop
    case .none, .send, .output, .run, .scheduledRun, .cancel:
      self.containsDiagnosticDrop = false
    }
    switch operation {
    case .cancel, .debounce:
      self.mayRequestCancellation = true
    case .cancellable(let effect, _, let cancelInFlight):
      self.mayRequestCancellation = cancelInFlight || effect.mayRequestCancellation
    case .merge(let effects), .concatenate(let effects):
      self.mayRequestCancellation = effects.contains { $0.mayRequestCancellation }
    case .animation(let effect, _), .owned(_, let effect), .lifetimeScope(_, let effect):
      self.mayRequestCancellation = effect.mayRequestCancellation
    case .optionalChild(_, _, _, let child, let parent):
      self.mayRequestCancellation = child.mayRequestCancellation || parent.mayRequestCancellation
    case .scheduledRun(_, let policy, _, _, _):
      // Only a `latest` request replaces its predecessors; the other lane
      // policies queue or reject and cancel nothing.
      self.mayRequestCancellation = policy == .latest
    case .none, .send, .output, .run, .throttle, .diagnosticDrop:
      // A throttled subtree runs only when its window admits it, so it is
      // not reachable without interpreter-time state.
      self.mayRequestCancellation = false
    }
    let nesting: UInt8
    switch operation {
    case .none:
      self.hasPotentialCancellationIDs = false
      nesting = 0
    case .send, .output, .run, .cancel, .diagnosticDrop:
      self.hasPotentialCancellationIDs = false
      nesting = 1
    case .scheduledRun:
      self.hasPotentialCancellationIDs = true
      nesting = 1
    case .merge(let effects), .concatenate(let effects):
      // One pass for both: a composite can hold any number of children.
      var hasIDs = false
      var deepest: UInt8 = 0
      for effect in effects {
        hasIDs = hasIDs || effect.hasPotentialCancellationIDs
        deepest = max(deepest, effect.nesting)
      }
      self.hasPotentialCancellationIDs = hasIDs
      nesting = Self.nesting(around: deepest)
    case .cancellable(let effect, _, _), .debounce(let effect, _, _),
      .throttle(let effect, _, _, _, _), .owned(_, let effect):
      self.hasPotentialCancellationIDs = true
      nesting = Self.nesting(around: effect.nesting)
    case .lifetimeScope(_, let effect), .animation(let effect, _):
      self.hasPotentialCancellationIDs = effect.hasPotentialCancellationIDs
      nesting = Self.nesting(around: effect.nesting)
    case .optionalChild(_, _, _, let child, let parent):
      self.hasPotentialCancellationIDs =
        child.hasPotentialCancellationIDs || parent.hasPotentialCancellationIDs
      nesting = Self.nesting(around: max(child.nesting, parent.nesting))
    }
    self.nesting = nesting
    if nesting == Self.deepNesting {
      self.shallowOperation = .none
      self.deepStorage = DeepStorage(operation)
    } else {
      self.shallowOperation = operation
      self.deepStorage = nil
    }
  }

  private static func nesting(around nested: UInt8) -> UInt8 {
    min(nested + 1, deepNesting)
  }

  /// Cancellation identifiers that this concrete effect tree may still introduce.
  ///
  /// The runtime uses this finite set to retain pre-registration cancellation
  /// state only for IDs the active interpreter can actually discover. The set
  /// is collected when it is read, from the subtrees that introduce an
  /// identifier, so composing N effects costs O(N) however deeply they nest,
  /// and every reader of one tree sees the same set.
  package var potentialCancellationIDs: Set<AnyEffectID> {
    var ids: Set<AnyEffectID> = []
    var pending: [Self] = []
    var next: Self? = self
    while let effect = next {
      next = nil
      if effect.hasPotentialCancellationIDs {
        switch effect.operation {
        case .scheduledRun(let id, _, _, _, _):
          ids.insert(id)
        case .cancellable(let nested, let id, _), .debounce(let nested, let id, _),
          .throttle(let nested, let id, _, _, _):
          ids.insert(id)
          next = nested
        case .owned(let owner, let nested):
          ids.insert(owner.cancellationID)
          next = nested
        case .lifetimeScope(_, let nested), .animation(let nested, _):
          next = nested
        case .optionalChild(_, _, _, let child, let parent):
          next = child
          pending.append(parent)
        case .merge(let effects), .concatenate(let effects):
          pending.append(contentsOf: effects.lazy.filter { $0.hasPotentialCancellationIDs })
        case .none, .send, .output, .run, .cancel, .diagnosticDrop:
          break
        }
      }
      if next == nil { next = pending.popLast() }
    }
    return ids
  }

  /// No effect.
  public static var none: Self {
    .init(operation: .none)
  }

  /// Returns `true` when this effect is `.none`, which performs no work.
  ///
  /// The effect that only reports a dropped child action is not `.none`: what
  /// `ForEachReducer` and `ForEachIdentifiedReducer` return for a row action
  /// whose element is gone (`.none` in 6.1.0 and earlier), and what `IfLet`
  /// and `IfCaseLet` return for a child action without child state under
  /// their default `OnMissingPolicy.assertOnly`, in release builds, where it
  /// does not assert. Under `.ignore` they return `.none`, and `.crash` traps.
  /// `isNone` is `false` for the report, although a store performs no work
  /// for it: the store records the report while it handles the action.
  ///
  /// Public (rather than `package`) because inlinable hot paths such as
  /// `Reduce.reduce(into:action:)` need it to skip `.none` children without
  /// exposing the underlying `Operation` storage.
  public var isNone: Bool {
    guard deepStorage == nil, case .none = shallowOperation else { return false }
    return true
  }

  /// Emit a single action immediately.
  public static func send(_ action: Action) -> Self {
    .init(operation: .send(action))
  }

  /// Builds the internal output node used by reducer-typed `Self.output(...)`.
  package static func output(_ output: Output) -> Self {
    .init(operation: .output(output))
  }

  /// Runs asynchronous work that can emit actions.
  public static func run(
    priority: TaskPriority? = nil,
    _ operation: @escaping @concurrent @Sendable (Send<Action>) async -> Void
  ) -> Self {
    run(priority: priority) { send, _ in
      await operation(send)
    }
  }

  /// Runs asynchronous work that can emit actions and observe the store runtime context.
  public static func run(
    priority: TaskPriority? = nil,
    _ operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void
  ) -> Self {
    .init(operation: .run(priority: priority, operation: operation))
  }

  /// Schedules one asynchronous run in a Store-local execution lane.
  ///
  /// Unlike `concatenate(_:)`, this policy applies across independent
  /// dispatches that use the same typed effect ID. Cancellation remains
  /// cooperative; only `serial` waits for physical operation completion before
  /// starting its successor.
  public static func run<ID: Hashable & Sendable>(
    id: EffectID<ID>,
    policy: EffectExecutionPolicy,
    priority: TaskPriority? = nil,
    _ operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void
  ) -> Self {
    scheduledRun(
      id: AnyEffectID(id),
      policy: policy,
      priority: priority,
      onAdmission: nil,
      operation: operation
    )
  }

  /// Schedules one asynchronous run and maps admission changes back to actions.
  ///
  /// A queued request first emits `.queued` and emits `.started` when it later
  /// acquires the lane. A rejected request never executes `operation`.
  public static func run<ID: Hashable & Sendable>(
    id: EffectID<ID>,
    policy: EffectExecutionPolicy,
    priority: TaskPriority? = nil,
    onAdmission: @escaping @Sendable (EffectAdmission) -> Action,
    _ operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void
  ) -> Self {
    scheduledRun(
      id: AnyEffectID(id),
      policy: policy,
      priority: priority,
      onAdmission: onAdmission,
      operation: operation
    )
  }

  private static func scheduledRun(
    id: AnyEffectID,
    policy: EffectExecutionPolicy,
    priority: TaskPriority?,
    onAdmission: (@Sendable (EffectAdmission) -> Action)?,
    operation: @escaping @concurrent @Sendable (Send<Action>, EffectContext) async -> Void
  ) -> Self {
    return .init(
      operation: .scheduledRun(
        id: id,
        policy: policy,
        priority: priority,
        onAdmission: onAdmission,
        operation: operation
      )
    )
  }

  /// Performs one throwing async operation and maps its terminal result to an action.
  ///
  /// Cancellation is terminal and silent: neither `success` nor `failure` is
  /// invoked after cancellation has been accepted by the host store. A thrown
  /// `CancellationError` from an otherwise active operation is mapped to
  /// `failure`, just like any other error; its type does not request cancellation.
  public static func perform<Success: Sendable>(
    priority: TaskPriority? = nil,
    operation: @escaping @concurrent @Sendable (EffectContext) async throws -> Success,
    success: @escaping @Sendable (Success) -> Action,
    failure: @escaping @Sendable (any Error) -> Action
  ) -> Self {
    .run(priority: priority) { send, context in
      do {
        try await context.checkCancellation()
        let value = try await operation(context)
        try await context.checkCancellation()
        await send(success(value))
      } catch {
        guard await context.isCancellationRequested() == false else { return }
        await send(failure(error))
      }
    }
  }

  /// Convenience overload for operations that do not need ``EffectContext``.
  public static func perform<Success: Sendable>(
    priority: TaskPriority? = nil,
    operation: @escaping @concurrent @Sendable () async throws -> Success,
    success: @escaping @Sendable (Success) -> Action,
    failure: @escaping @Sendable (any Error) -> Action
  ) -> Self {
    perform(
      priority: priority,
      operation: { _ in try await operation() },
      success: success,
      failure: failure
    )
  }

  /// Runs an async sequence and emits each element as an action.
  ///
  /// The sequence is built from the active ``EffectContext`` so producers can use the
  /// store-controlled clock and cancellation checks. Cancellation stops the effect
  /// silently; any other thrown error from an active run is forwarded to the host
  /// runtime's failure channel before the effect terminates. If host cancellation
  /// is accepted first, a later error from uncooperative work is discarded. `Store`
  /// emits `StoreInstrumentation.didFailRun`; `TestStore` records an assertion failure.
  public static func run<S: AsyncSequence & Sendable>(
    priority: TaskPriority? = nil,
    _ makeSequence: @escaping @concurrent @Sendable (EffectContext) async throws -> S
  ) -> Self where S.Element == Action, S.AsyncIterator: Sendable {
    run(priority: priority) { send, context in
      do {
        let sequence = try await makeSequence(context)
        for try await action in sequence {
          try await context.checkCancellation()
          await send(action)
        }
      } catch is CancellationError {
        return
      } catch {
        await context.reportError(error)
      }
    }
  }

  /// Runs an async sequence and transforms each element into an optional action.
  ///
  /// Returning `nil` from `transform` drops that element without ending the effect.
  /// Cancellation stops the effect silently; any other thrown error from an active
  /// run is forwarded to the host runtime's failure channel before the effect
  /// terminates. If host cancellation is accepted first, a later error from
  /// uncooperative work is discarded. `Store` emits `StoreInstrumentation.didFailRun`;
  /// `TestStore` records an assertion failure.
  public static func run<S: AsyncSequence & Sendable>(
    priority: TaskPriority? = nil,
    sequence makeSequence: @escaping @concurrent @Sendable (EffectContext) async throws -> S,
    transform: @escaping @Sendable (S.Element) -> Action?
  ) -> Self where S.AsyncIterator: Sendable {
    run(priority: priority) { send, context in
      do {
        let sequence = try await makeSequence(context)
        for try await element in sequence {
          try await context.checkCancellation()
          guard let action = transform(element) else { continue }
          await send(action)
        }
      } catch is CancellationError {
        return
      } catch {
        await context.reportError(error)
      }
    }
  }

  /// Runs effects concurrently.
  ///
  /// To combine many effects, pass them in one call or as one array instead
  /// of folding them in one at a time (`effects.reduce(.none) { .merge($0, $1) }`):
  /// one call adds one level, while a fold nests a level per effect, and the
  /// runtime walks every level. It walks a deep tree without native stack in
  /// proportion to its depth, and so does the pass that accepts the
  /// cancellation a reducer requests, wherever the fold nests its earlier
  /// effects.
  public static func merge(_ effects: Self...) -> Self {
    merge(effects)
  }

  /// Runs effects concurrently from a collection.
  ///
  /// One call adds one level for all `effects`, however many there are.
  public static func merge(_ effects: [Self]) -> Self {
    let live = effects.filter { !$0.isNone }
    guard !live.isEmpty else { return .none }
    if live.count == 1 { return live[0] }
    return .init(operation: .merge(live))
  }

  /// Runs effects sequentially.
  ///
  /// Cancellation is rechecked before every child, including children inside
  /// nested concatenations. Once cancellation is accepted, remaining effects
  /// are not started.
  ///
  /// To run many effects in order, pass them in one call or as one array
  /// instead of folding them in one at a time: one call adds one level, while
  /// a fold nests a level per effect. The variadic `merge` describes what a
  /// deep nesting still costs.
  public static func concatenate(_ effects: Self...) -> Self {
    concatenate(effects)
  }

  /// Runs effects sequentially from a collection.
  ///
  /// Cancellation is rechecked before every child, including children inside
  /// nested concatenations. Once cancellation is accepted, remaining effects
  /// are not started. One call adds one level for all `effects`, however many
  /// there are.
  public static func concatenate(_ effects: [Self]) -> Self {
    let live = effects.filter { !$0.isNone }
    guard !live.isEmpty else { return .none }
    if live.count == 1 { return live[0] }
    return .init(operation: .concatenate(live))
  }

  /// Emits an `ActionDropEvent` through the host store's instrumentation
  /// without re-delivering the action. Used by composition primitives that
  /// detect a structurally-invalid action (e.g., `IfLet` with `nil` child
  /// state) and need to surface the drop in release builds.
  package static func reportDrop(_ action: Action, reason: ActionDropReason) -> Self {
    .init(operation: .diagnosticDrop(action: action, reason: reason))
  }

  /// Cancels effects tied to an identifier.
  public static func cancel<ID: Hashable & Sendable>(_ id: EffectID<ID>) -> Self {
    cancel(AnyEffectID(id))
  }

  package static func cancel(_ id: AnyEffectID) -> Self {
    .init(operation: .cancel(id))
  }

  /// Marks this effect as cancellable.
  public func cancellable<ID: Hashable & Sendable>(
    _ id: EffectID<ID>,
    cancelInFlight: Bool = false
  ) -> Self {
    cancellable(AnyEffectID(id), cancelInFlight: cancelInFlight)
  }

  package func cancellable(_ id: AnyEffectID, cancelInFlight: Bool = false) -> Self {
    .init(operation: .cancellable(effect: self, id: id, cancelInFlight: cancelInFlight))
  }

  /// Delays effect execution and keeps only the latest run for the same id.
  ///
  /// New runs cancel prior in-flight or delayed runs sharing the same id.
  public func debounce<ID: Hashable & Sendable>(_ id: EffectID<ID>, for interval: Duration)
    -> Self
  {
    debounce(AnyEffectID(id), for: interval)
  }

  package func debounce(_ id: AnyEffectID, for interval: Duration) -> Self {
    .init(operation: .debounce(effect: self, id: id, interval: interval))
  }

  /// Runs the first effect in a window and drops subsequent runs for the same id.
  ///
  /// Leading-only semantics: first event passes, in-window events are dropped.
  /// The request that opens the window keeps the `FlowTask` of its dispatch
  /// open until the window ends, so awaiting that task's `finish()` lasts at
  /// least the whole `interval`, even when the leading effect returns sooner.
  /// A request the window drops does not wait for it.
  public func throttle<ID: Hashable & Sendable>(_ id: EffectID<ID>, for interval: Duration) -> Self
  {
    throttle(id, for: interval, leading: true, trailing: false)
  }

  package func throttle(_ id: AnyEffectID, for interval: Duration) -> Self {
    throttle(id, for: interval, leading: true, trailing: false)
  }

  /// Throttles effect execution with configurable leading/trailing behavior.
  ///
  /// A request opens a window when none is active under `id`. Inside the
  /// window, a request is dropped, or becomes the window's newest trailing
  /// request when `trailing` is `true`. Once `interval` has passed, the
  /// window's timer runs the newest trailing request that can still
  /// proceed: when that request's dispatch, or an identifier only it
  /// carries, is cancelled, the window falls back to the request it
  /// replaced. The window ends when its timer fires. A request that arrives
  /// after `interval` but before a late timer has fired still belongs to
  /// the window while the window holds a trailing request that can run; a
  /// window without one ends when its timer fires or when such a request
  /// replaces it with a new window, whichever comes first.
  ///
  /// Each request the window holds — the one that opens it and every
  /// trailing request — keeps the `FlowTask` of its dispatch open until the
  /// window ends, and the dispatch of the request the window runs until that
  /// work has returned; cancelling that dispatch stops the work. A request
  /// the window drops does not wait for it. Work after an
  /// awaited trailing request, such as the next step of a `concatenate`,
  /// waits until the work the window runs has returned, even when that work
  /// belongs to another request, and keeps its own dispatch open meanwhile;
  /// cancelling that dispatch ends the wait.
  ///
  /// - Parameters:
  ///   - id: Identifier used to scope throttle windows.
  ///   - interval: Time from the request that opens a window to the window's
  ///     timer.
  ///   - leading: Whether to execute immediately when a new window starts.
  ///   - trailing: Whether to execute the latest in-window event when the
  ///     window's timer fires.
  ///
  /// `leading` and `trailing` cannot both be `false`.
  public func throttle<ID: Hashable & Sendable>(
    _ id: EffectID<ID>,
    for interval: Duration,
    leading: Bool = true,
    trailing: Bool = false
  ) -> Self {
    throttle(AnyEffectID(id), for: interval, leading: leading, trailing: trailing)
  }

  package func throttle(
    _ id: AnyEffectID,
    for interval: Duration,
    leading: Bool = true,
    trailing: Bool = false
  ) -> Self {
    precondition(leading || trailing, "throttle requires at least one of leading or trailing")
    return .init(
      operation: .throttle(
        effect: self,
        id: id,
        interval: interval,
        leading: leading,
        trailing: trailing
      )
    )
  }

  /// Transforms this effect into another action space while preserving effect semantics.
  public func map<NewAction: Sendable>(
    _ transform: @escaping @Sendable (Action) -> NewAction
  ) -> ReducerEffect<NewAction, Output> {
    switch operation {
    case .none:
      return .none

    case .send(let action):
      return .send(transform(action))

    case .output(let output):
      return .init(operation: .output(output))

    case .cancel(let id):
      return .cancel(id)

    case .diagnosticDrop(let action, let reason):
      return .reportDrop(transform(action), reason: reason)

    case .run, .scheduledRun, .merge, .concatenate, .cancellable, .debounce, .throttle, .animation,
      .optionalChild, .lifetimeScope, .owned:
      // Structural effects are rewritten eagerly, once, at composition time.
      // The interpreter never pays for a deferred mapping layer.
      return eagerMap(transform)
    }
  }

  /// Maps this effect's declared reducer output into a parent output type.
  ///
  /// Use ``Reducer/mapOutput(_:)`` at a feature boundary so child output
  /// ownership stays explicit while action cancellation semantics are kept.
  package func mapOutput<NewOutput: Sendable>(
    _ transform: @escaping @Sendable (Output) -> NewOutput
  ) -> ReducerEffect<Action, NewOutput> {
    if isDeep {
      return rebuildingDeepTree { $0.mapOutput(transform) }
    }
    switch operation {
    case .none:
      return .none

    case .send(let action):
      return .send(action)

    case .run(let priority, let operation):
      return .run(priority: priority, operation)

    case .scheduledRun(let id, let policy, let priority, let onAdmission, let operation):
      return .init(
        operation: .scheduledRun(
          id: id,
          policy: policy,
          priority: priority,
          onAdmission: onAdmission,
          operation: operation
        )
      )

    case .cancel(let id):
      return .cancel(id)

    case .diagnosticDrop(let action, let reason):
      return .reportDrop(action, reason: reason)

    case .output(let output):
      return .output(transform(output))

    case .merge(let effects):
      return .merge(effects.map { $0.mapOutput(transform) })

    case .concatenate(let effects):
      return .concatenate(effects.map { $0.mapOutput(transform) })

    case .cancellable(let effect, let id, let cancelInFlight):
      return effect.mapOutput(transform).cancellable(id, cancelInFlight: cancelInFlight)

    case .debounce(let effect, let id, let interval):
      return effect.mapOutput(transform).debounce(id, for: interval)

    case .throttle(let effect, let id, let interval, let leading, let trailing):
      return effect.mapOutput(transform).throttle(
        id,
        for: interval,
        leading: leading,
        trailing: trailing
      )

    case .optionalChild(let slot, let before, let after, let child, let parent):
      return .init(
        operation: .optionalChild(
          slot: slot, before: before, after: after,
          child: child.mapOutput(transform), parent: parent.mapOutput(transform)
        ))

    case .lifetimeScope(let id, let effect):
      return .init(operation: .lifetimeScope(id: id, effect: effect.mapOutput(transform)))

    case .owned(let owner, let effect):
      return .init(operation: .owned(owner: owner, effect: effect.mapOutput(transform)))

    case .animation(let effect, let animation):
      return effect.mapOutput(transform).applyingAnimation(animation)
    }
  }

  private func eagerMap<NewAction: Sendable>(
    _ transform: @escaping @Sendable (Action) -> NewAction
  ) -> ReducerEffect<NewAction, Output> {
    if isDeep {
      return rebuildingDeepTree { $0.eagerMap(transform) }
    }
    switch operation {
    case .none:
      return .none

    case .send(let action):
      return .send(transform(action))

    case .output(let output):
      return .init(operation: .output(output))

    case .run(let priority, let operation):
      return .run(priority: priority) { send, context in
        let mappedSend = Send<Action> { action in
          await send(transform(action))
        }
        await operation(mappedSend, context)
      }

    case .scheduledRun(let id, let policy, let priority, let onAdmission, let operation):
      let mappedAdmission: (@Sendable (EffectAdmission) -> NewAction)?
      if let onAdmission {
        mappedAdmission = { admission in
          transform(onAdmission(admission))
        }
      } else {
        mappedAdmission = nil
      }
      return .init(
        operation: .scheduledRun(
          id: id,
          policy: policy,
          priority: priority,
          onAdmission: mappedAdmission,
          operation: { send, context in
            let mappedSend = Send<Action> { action in
              await send(transform(action))
            }
            await operation(mappedSend, context)
          }
        )
      )

    case .merge(let effects):
      return .merge(effects.map { $0.eagerMap(transform) })

    case .concatenate(let effects):
      return .concatenate(effects.map { $0.eagerMap(transform) })

    case .cancel(let id):
      return .cancel(id)

    case .cancellable(let effect, let id, let cancelInFlight):
      return effect.eagerMap(transform).cancellable(id, cancelInFlight: cancelInFlight)

    case .debounce(let effect, let id, let interval):
      return effect.eagerMap(transform).debounce(id, for: interval)

    case .throttle(let effect, let id, let interval, let leading, let trailing):
      return effect.eagerMap(transform).throttle(
        id,
        for: interval,
        leading: leading,
        trailing: trailing
      )

    case .optionalChild(let slot, let before, let after, let child, let parent):
      return .init(
        operation: .optionalChild(
          slot: slot, before: before, after: after,
          child: child.eagerMap(transform), parent: parent.eagerMap(transform)
        ))

    case .lifetimeScope(let id, let effect):
      return .init(operation: .lifetimeScope(id: id, effect: effect.eagerMap(transform)))

    case .owned(let owner, let effect):
      return .init(operation: .owned(owner: owner, effect: effect.eagerMap(transform)))

    case .animation(let effect, let animation):
      return effect.eagerMap(transform).applyingAnimation(animation)

    case .diagnosticDrop(let action, let reason):
      return .reportDrop(transform(action), reason: reason)
    }
  }

  /// Rebuilds a deep tree in post-order with an explicit stack, so that its
  /// levels take heap memory instead of native stack. `mapShallow` rebuilds
  /// every shallow child, and every deep node is rebuilt with the constructor
  /// that the recursive transforms use, children first and in order, so both
  /// produce the same tree and transform its values in the same order.
  private func rebuildingDeepTree<NewAction: Sendable, NewOutput: Sendable>(
    mappingShallow mapShallow: (Self) -> ReducerEffect<NewAction, NewOutput>
  ) -> ReducerEffect<NewAction, NewOutput> {
    var levels:
      [(operation: Operation, children: [Self], rebuilt: [ReducerEffect<NewAction, NewOutput>])] =
        []
    var deepChild: Self? = self
    while true {
      if let effect = deepChild {
        let operation = effect.operation
        levels.append((operation, operation.nestedEffects, []))
        deepChild = nil
      }
      let innermost = levels.count - 1
      let next = levels[innermost].rebuilt.count
      if next < levels[innermost].children.count {
        let child = levels[innermost].children[next]
        if child.isDeep {
          deepChild = child
        } else {
          levels[innermost].rebuilt.append(mapShallow(child))
        }
        continue
      }
      let level = levels.removeLast()
      let rebuilt = Self.rebuilding(level.operation, from: level.rebuilt)
      guard !levels.isEmpty else { return rebuilt }
      levels[levels.count - 1].rebuilt.append(rebuilt)
    }
  }

  /// Rebuilds a node of `operation`'s kind around `children`, which are
  /// already rebuilt, with the constructor that `eagerMap` and `mapOutput` use.
  private static func rebuilding<NewAction: Sendable, NewOutput: Sendable>(
    _ operation: Operation,
    from children: [ReducerEffect<NewAction, NewOutput>]
  ) -> ReducerEffect<NewAction, NewOutput> {
    switch operation {
    case .merge:
      return .merge(children)
    case .concatenate:
      return .concatenate(children)
    case .cancellable(_, let id, let cancelInFlight):
      return children[0].cancellable(id, cancelInFlight: cancelInFlight)
    case .debounce(_, let id, let interval):
      return children[0].debounce(id, for: interval)
    case .throttle(_, let id, let interval, let leading, let trailing):
      return children[0].throttle(id, for: interval, leading: leading, trailing: trailing)
    case .animation(_, let animation):
      return children[0].applyingAnimation(animation)
    case .optionalChild(let slot, let before, let after, _, _):
      return .init(
        operation: .optionalChild(
          slot: slot, before: before, after: after,
          child: children[0], parent: children[1]
        ))
    case .lifetimeScope(let id, _):
      return .init(operation: .lifetimeScope(id: id, effect: children[0]))
    case .owned(let owner, _):
      return .init(operation: .owned(owner: owner, effect: children[0]))
    case .none, .send, .output, .run, .scheduledRun, .cancel, .diagnosticDrop:
      preconditionFailure("Only an effect that nests other effects is deep")
    }
  }

  /// This tree without its drop reports, which `report` receives in the
  /// order the tree declares them, each with the cancellation ID the
  /// interpreter's context carries where the report is: the ID of the
  /// innermost `cancellable`, `debounce` or `throttle` around it, or of the
  /// optional-child lifetime that owns it, and `nil` outside them.
  ///
  /// A drop report is not work: a composition returns it for an action it
  /// dropped while reducing that action. The rest of the tree is the one the
  /// reducers would have returned had each report been `.none`: a `merge` or
  /// `concatenate` leaves the report out and collapses to a lone remaining
  /// child, ownership or a lifetime scope around nothing is nothing, and every
  /// other node keeps its kind. A tree without a report is returned as is.
  package func strippingDiagnosticDrops(
    _ report: (Action, ActionDropReason, AnyEffectID?) -> Void
  ) -> Self {
    guard containsDiagnosticDrop else { return self }
    guard isDeep else { return strippingShallowDiagnosticDrops(under: nil, report) }
    // A deep tree is rebuilt without one native frame per level, as the
    // transforms rebuild it; subtrees without a report are kept as they are.
    // Each level keeps the cancellation ID its children are under.
    var levels:
      [(operation: Operation, children: [Self], rebuilt: [Self], cancellationID: AnyEffectID?)] =
        []
    var deepChild: (effect: Self, cancellationID: AnyEffectID?)? = (self, nil)
    while true {
      if let (effect, cancellationID) = deepChild {
        let operation = effect.operation
        levels.append(
          (
            operation, operation.nestedEffects, [],
            operation.nestedCancellationID ?? cancellationID
          ))
        deepChild = nil
      }
      let innermost = levels.count - 1
      let next = levels[innermost].rebuilt.count
      if next < levels[innermost].children.count {
        let child = levels[innermost].children[next]
        let cancellationID = levels[innermost].cancellationID
        if !child.containsDiagnosticDrop {
          levels[innermost].rebuilt.append(child)
        } else if child.isDeep {
          deepChild = (child, cancellationID)
        } else {
          levels[innermost].rebuilt.append(
            child.strippingShallowDiagnosticDrops(under: cancellationID, report))
        }
        continue
      }
      let level = levels.removeLast()
      let rebuilt = Self.rebuildingWithoutDrops(level.operation, from: level.rebuilt)
      guard !levels.isEmpty else { return rebuilt }
      levels[levels.count - 1].rebuilt.append(rebuilt)
    }
  }

  private func strippingShallowDiagnosticDrops(
    under cancellationID: AnyEffectID?,
    _ report: (Action, ActionDropReason, AnyEffectID?) -> Void
  ) -> Self {
    guard containsDiagnosticDrop else { return self }
    let operation = self.operation
    if case .diagnosticDrop(let action, let reason) = operation {
      report(action, reason, cancellationID)
      return .none
    }
    let nestedID = operation.nestedCancellationID ?? cancellationID
    let children = operation.nestedEffects.map {
      $0.strippingShallowDiagnosticDrops(under: nestedID, report)
    }
    return Self.rebuildingWithoutDrops(operation, from: children)
  }

  /// Rebuilds a node around `children`, from which the drop reports are gone,
  /// as `rebuilding` does, except that ownership or a lifetime scope around
  /// nothing is nothing: lifetime preparation wraps no `.none` child in
  /// ownership, and a lifetime scope wraps only an effect with lifetime
  /// metadata.
  private static func rebuildingWithoutDrops(_ operation: Operation, from children: [Self]) -> Self
  {
    switch operation {
    case .owned, .lifetimeScope:
      guard !children[0].isNone else { return .none }
    default:
      break
    }
    return rebuilding(operation, from: children)
  }

  /// Holds the operation of a deep effect. Releasing a nested effect releases
  /// its children from inside its own release, one native frame per level;
  /// this storage instead moves the deep children of the operation it
  /// releases to a worklist and releases them one at a time.
  private final class DeepStorage: Sendable {
    private let state: Mutex<Operation>

    init(_ operation: Operation) {
      state = Mutex(operation)
    }

    var operation: Operation {
      state.withLock { $0 }
    }

    deinit {
      var pending: [DeepStorage] = []
      Self.moveDeepChildren(of: takeOperation(), to: &pending)
      while var storage = pending.popLast() {
        // A storage that another tree still holds is released with that tree.
        if isKnownUniquelyReferenced(&storage) {
          Self.moveDeepChildren(of: storage.takeOperation(), to: &pending)
        }
      }
    }

    private func takeOperation() -> Operation {
      state.withLock { operation in
        defer { operation = .none }
        return operation
      }
    }

    private static func moveDeepChildren(
      of operation: Operation,
      to pending: inout [DeepStorage]
    ) {
      for effect in operation.nestedEffects {
        if let storage = effect.deepStorage {
          pending.append(storage)
        }
      }
    }
  }
}

extension ReducerEffect.Operation {
  /// The cancellation ID the interpreter adds to the context of the effects
  /// this operation nests: that of a `cancellable`, `debounce` or `throttle`,
  /// or of the lifetime that owns the nested effect.
  fileprivate var nestedCancellationID: AnyEffectID? {
    switch self {
    case .cancellable(_, let id, _), .debounce(_, let id, _), .throttle(_, let id, _, _, _):
      return id
    case .owned(let owner, _):
      return owner.cancellationID
    case .none, .send, .output, .run, .scheduledRun, .merge, .concatenate, .cancel, .animation,
      .optionalChild, .lifetimeScope, .diagnosticDrop:
      return nil
    }
  }

  /// The effects this operation nests, in the order the transforms rebuild them.
  var nestedEffects: [ReducerEffect<Action, Output>] {
    switch self {
    case .merge(let effects), .concatenate(let effects):
      return effects
    case .cancellable(let effect, _, _), .debounce(let effect, _, _),
      .throttle(let effect, _, _, _, _), .animation(let effect, _),
      .lifetimeScope(_, let effect), .owned(_, let effect):
      return [effect]
    case .optionalChild(_, _, _, let child, let parent):
      return [child, parent]
    case .none, .send, .output, .run, .scheduledRun, .cancel, .diagnosticDrop:
      return []
    }
  }

  /// Appends `nestedEffects` to `stack` without building an array of a
  /// single nested effect first, for a walk that visits every node.
  func appendNestedEffects(to stack: inout [ReducerEffect<Action, Output>]) {
    switch self {
    case .merge(let effects), .concatenate(let effects):
      stack.append(contentsOf: effects)
    case .cancellable(let effect, _, _), .debounce(let effect, _, _),
      .throttle(let effect, _, _, _, _), .animation(let effect, _),
      .lifetimeScope(_, let effect), .owned(_, let effect):
      stack.append(effect)
    case .optionalChild(_, _, _, let child, let parent):
      stack.append(child)
      stack.append(parent)
    case .none, .send, .output, .run, .scheduledRun, .cancel, .diagnosticDrop:
      break
    }
  }
}

/// The source-compatible spelling for reducers that do not emit outputs.
public typealias EffectTask<Action: Sendable> = ReducerEffect<Action, Never>

/// How a synchronous pass walks an effect tree.
///
/// A pass recurses through a shallow tree and walks a deep one with an
/// explicit stack, so that its native stack use does not grow with the
/// depth. Both walks visit the same nodes in the same order; tests choose one
/// to compare them.
package enum EffectTreeTraversal: Sendable {
  /// Recursion for a shallow tree, an explicit stack for a deep one.
  case automatic
  /// Recursion, whatever the depth.
  case recursive
  /// An explicit stack, whatever the depth.
  case explicitStack

  package func usesExplicitStack<Action, Output>(
    for effect: ReducerEffect<Action, Output>
  ) -> Bool {
    switch self {
    case .automatic: effect.isDeep
    case .recursive: false
    case .explicitStack: true
    }
  }
}
