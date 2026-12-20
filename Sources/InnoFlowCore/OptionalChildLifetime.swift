import Foundation
import Synchronization

/// Runs an optional child before its parent and binds the child's effects to
/// the lifetime of its explicit instance identity.
///
/// Use a fresh instance ID when reopening a child, even if its business ID is
/// unchanged. Keeping the ID denotes the same lifetime. The identity projection
/// must be pure and stable: hosts also evaluate it against final composed state.
/// This wrapper already reduces the child; do not also install `IfLet` for the same slot.
///
/// While the child is open, the host reads its slot again after every action,
/// whichever reducer handled it, from that action's final state: through the
/// state key path, case path or collection key path of every enclosing
/// `Scope`, `IfLet`, `IfCaseLet`, `ForEachReducer` and
/// `ForEachIdentifiedReducer`, then `state` and `instanceID`. Each must be
/// evaluable on every state the parent can reach while the child is open,
/// including the state of the action that removes it. A positional subscript
/// such as `\.sections[2]` traps there once the parent removes that element;
/// the host cannot tell it from a valid key path without evaluating it. Reach
/// collection elements through the collection reducers, which find an element
/// by its ID, or through a key path that yields `nil` for a missing element.
public struct OptionalChildLifetime<Parent: Reducer, Child: Reducer, ID: Hashable & Sendable>:
  Reducer
where Parent.Output == Child.Output {
  public typealias State = Parent.State
  public typealias Action = Parent.Action
  public typealias Output = Parent.Output

  private let parent: Parent
  private let child: Child
  private let statePath: any WritableKeyPath<State, Child.State?> & Sendable
  private let actionPath: CasePath<Action, Child.Action>
  private let instanceID: @Sendable (Child.State) -> ID
  private let slot: ChildLifetimeSlot

  public init(
    parent: Parent,
    state: any WritableKeyPath<State, Child.State?> & Sendable,
    action: CasePath<Action, Child.Action>,
    instanceID: @escaping @Sendable (Child.State) -> ID,
    reducer: Child,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.parent = parent
    self.child = reducer
    self.statePath = state
    self.actionPath = action
    self.instanceID = instanceID
    self.slot = ChildLifetimeSlot(
      state: state, instanceID: instanceID, file: fileID.description, line: line, column: column)
  }

  public func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Output> {
    let before = state[keyPath: statePath].map { AnyEffectID(EffectID(instanceID($0))) }
    var childEffect: ReducerEffect<Action, Output> = .none
    if let childAction = actionPath.extract(action), var childState = state[keyPath: statePath] {
      childEffect = child.reduce(into: &childState, action: childAction).map(actionPath.embed)
      state[keyPath: statePath] = childState
    }
    let parentEffect = parent.reduce(into: &state, action: action)
    let after = state[keyPath: statePath].map { AnyEffectID(EffectID(instanceID($0))) }
    return .init(
      operation: .optionalChild(
        slot: slot, before: before, after: after, child: childEffect, parent: parentEffect
      ))
  }
}

extension Reducer {
  /// Adds opt-in optional-child lifetime management around this parent reducer.
  ///
  /// Child reduction runs first. Removal or replacement by either reducer
  /// invalidates old child actions and outputs before any effects are delivered.
  /// Cancellation IDs and scheduler lanes inside the child are owner-local;
  /// cancelling a raw ID outside it does not cancel that child's work.
  ///
  /// While the child is open, the host reads `state`, `instanceID` and the key
  /// paths of every enclosing composition after every action; see
  /// ``OptionalChildLifetime`` for what they must therefore stay valid for.
  public func optionalChild<Child: Reducer, ID: Hashable & Sendable>(
    state: any WritableKeyPath<State, Child.State?> & Sendable,
    action: CasePath<Action, Child.Action>,
    instanceID: @escaping @Sendable (Child.State) -> ID,
    reducer: Child,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> OptionalChildLifetime<Self, Child, ID> where Child.Output == Output {
    OptionalChildLifetime(
      parent: self, state: state, action: action, instanceID: instanceID, reducer: reducer,
      fileID: fileID, line: line, column: column
    )
  }
}

/// Structural identity whose captured key-path indices are compiler-checked Sendable.
package final class ChildLifetimeKeyPath: Hashable, Sendable {
  private let path: any AnyKeyPath & Sendable
  package init(_ path: any AnyKeyPath & Sendable) { self.path = path }
  package static func == (lhs: ChildLifetimeKeyPath, rhs: ChildLifetimeKeyPath) -> Bool {
    lhs.path == rhs.path
  }
  package func hash(into hasher: inout Hasher) { hasher.combine(path) }
}

/// An immutable, Sendable projection invoked only during MainActor reconciliation.
/// Erased snapshots stay in the caller's isolation domain; no closure or state is
/// transferred by a read, and user projections never run inside a lock.
package final class ChildLifetimeProjection: Hashable, Sendable {
  private let id: AnyEffectID
  private let read: @MainActor @Sendable (Any) -> Any?

  init(id: AnyEffectID, read: @escaping @MainActor @Sendable (Any) -> Any?) {
    self.id = id
    self.read = read
  }

  @MainActor
  func value(in state: Any) -> Any? { read(state) }

  package static func == (lhs: ChildLifetimeProjection, rhs: ChildLifetimeProjection) -> Bool {
    lhs.id == rhs.id
  }

  package func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A declaration identity independent of manually rebuilt CasePath closures.
package struct ChildLifetimeCaseLocation: Hashable, Sendable {
  private let rootType: ObjectIdentifier
  private let valueType: ObjectIdentifier
  private let file: String
  private let line: UInt
  private let column: UInt
  private let explicitID: AnyEffectID?

  package init<Root, Value>(
    state: CasePath<Root, Value>, explicitID: AnyEffectID? = nil,
    fileID: StaticString, line: UInt, column: UInt
  ) {
    rootType = ObjectIdentifier(Root.self)
    valueType = ObjectIdentifier(Value.self)
    file = fileID.description
    self.line = line
    self.column = column
    self.explicitID = explicitID
  }

  package var effectID: AnyEffectID { AnyEffectID(EffectID(self)) }
}

private struct ChildLifetimeCollectionLocation: Hashable, Sendable {
  let state: ChildLifetimeKeyPath
  let element: AnyEffectID
}

package struct ChildLifetimeSlot: Hashable, Sendable {
  let state: ChildLifetimeKeyPath
  let file: String
  let line: UInt
  let column: UInt
  private let read: @MainActor @Sendable (Any) -> (identity: AnyEffectID, state: Any)?

  init<Root, ChildState, ID: Hashable & Sendable>(
    state: any WritableKeyPath<Root, ChildState?> & Sendable,
    instanceID: @escaping @Sendable (ChildState) -> ID,
    file: String, line: UInt, column: UInt
  ) {
    self.state = ChildLifetimeKeyPath(state)
    self.file = file
    self.line = line
    self.column = column
    self.read = { root in
      guard let root = root as? Root, let child = root[keyPath: state] else { return nil }
      return (AnyEffectID(EffectID(instanceID(child))), child)
    }
  }

  @MainActor
  func snapshot(in state: Any) -> (identity: AnyEffectID, state: Any)? {
    read(state)
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state == rhs.state && lhs.file == rhs.file && lhs.line == rhs.line
      && lhs.column == rhs.column
  }

  package func hash(into hasher: inout Hasher) {
    hasher.combine(state)
    hasher.combine(file)
    hasher.combine(line)
    hasher.combine(column)
  }
}

extension ReducerEffect {
  @usableFromInline
  func inLifetimeScope<Root, Value>(state: any KeyPath<Root, Value> & Sendable) -> Self {
    guard containsLifetimeMetadata else { return self }
    return .init(
      operation: .lifetimeScope(
        id: ChildLifetimeProjection(id: AnyEffectID(EffectID(ChildLifetimeKeyPath(state)))) {
          ($0 as? Root).map { $0[keyPath: state] }
        }, effect: self
      ))
  }

  @usableFromInline
  func inLifetimeScope<Root, Value>(state: any KeyPath<Root, Value?> & Sendable) -> Self {
    guard containsLifetimeMetadata else { return self }
    return .init(
      operation: .lifetimeScope(
        id: ChildLifetimeProjection(id: AnyEffectID(EffectID(ChildLifetimeKeyPath(state)))) {
          ($0 as? Root).flatMap { $0[keyPath: state] }
        }, effect: self
      ))
  }

  @usableFromInline
  func inLifetimeScope<Root, Value>(
    state: CasePath<Root, Value>, id: AnyEffectID
  ) -> Self {
    guard containsLifetimeMetadata else { return self }
    return .init(
      operation: .lifetimeScope(
        id: ChildLifetimeProjection(id: id) {
          ($0 as? Root).flatMap(state.extract)
        }, effect: self
      ))
  }

  @usableFromInline
  func inLifetimeScope<Root, Collection, ID: Hashable & Sendable, Element>(
    state: any KeyPath<Root, Collection> & Sendable, elementID: ID,
    element: @escaping @MainActor @Sendable (Collection, ID) -> Element?
  ) -> Self {
    guard containsLifetimeMetadata else { return self }
    let location = ChildLifetimeCollectionLocation(
      state: ChildLifetimeKeyPath(state), element: AnyEffectID(EffectID(elementID)))
    return .init(
      operation: .lifetimeScope(
        id: ChildLifetimeProjection(id: AnyEffectID(EffectID(location))) {
          ($0 as? Root).flatMap { element($0[keyPath: state], elementID) }
        }, effect: self
      ))
  }
}

/// Captured by events, never reconstructed from the current child state.
package final class ChildLifetimeOwner: Sendable {
  package let generation = UUID()
  private let cancelled = Mutex(false)

  package var cancellationID: AnyEffectID {
    AnyEffectID(EffectID(CancellationID(generation: generation)))
  }
  package var isCancelled: Bool { cancelled.withLock { $0 } }
  package func invalidate() { cancelled.withLock { $0 = true } }

  package func namespace(_ id: AnyEffectID) -> AnyEffectID {
    AnyEffectID(EffectID(NamespacedID(owner: generation, raw: id)))
  }

  private struct CancellationID: Hashable, Sendable { let generation: UUID }

  private struct NamespacedID: Hashable, Sendable {
    let owner: UUID
    let raw: AnyEffectID
  }
}

/// Contains only active slots. Retired tokens live solely in outstanding work.
@MainActor
package final class ChildLifetimeRegistry {
  private struct Location: Hashable {
    let path: [ChildLifetimeProjection]
    let slot: ChildLifetimeSlot
  }
  private final class Node {
    let identity: AnyEffectID
    let owner = ChildLifetimeOwner()
    var children: [Location: Node] = [:]
    init(identity: AnyEffectID) { self.identity = identity }
  }
  private var roots: [Location: Node] = [:]

  package init() {}

  package var activeOwnerCount: Int {
    func count(_ nodes: [Location: Node]) -> Int {
      nodes.values.reduce(0) { $0 + 1 + count($1.children) }
    }
    return count(roots)
  }

  /// Check before materializing State at the call site. Existing owners still
  /// need final-state reconciliation even when this effect carries no metadata.
  package func requiresPreparation<Action, Output>(
    for effect: ReducerEffect<Action, Output>
  ) -> Bool {
    effect.containsLifetimeMetadata || !roots.isEmpty
  }

  package func prepare<Action, Output, State>(
    _ effect: ReducerEffect<Action, Output>,
    state: State,
    invalidate: (AnyEffectID) -> Void
  ) -> ReducerEffect<Action, Output> {
    guard requiresPreparation(for: effect) else { return effect }
    let prepared =
      effect.containsLifetimeMetadata
      ? prepareLifetimes(of: effect, traversal: .automatic, invalidate: invalidate) : effect
    // A later parent reducer can remove or replace a collection element without
    // routing another action through that element. Reconcile before delivery.
    reconcile(&roots, state: state, invalidate: invalidate)
    return prepared
  }

  /// Binds the child work of `effect` to this registry's owners and moves
  /// its slots to the identities the effect carries, without reconciling the
  /// registry with a final state.
  ///
  /// A tree nested too deeply to recurse through is prepared with an
  /// explicit stack. Both walks change the slots, and invalidate owners, in
  /// the same order, and build the same tree.
  package func prepareLifetimes<Action, Output>(
    of effect: ReducerEffect<Action, Output>,
    traversal: EffectTreeTraversal,
    invalidate: (AnyEffectID) -> Void
  ) -> ReducerEffect<Action, Output> {
    if traversal.usesExplicitStack(for: effect) {
      return prepareWithoutRecursion(effect, invalidate: invalidate)
    }
    return prepare(effect, parent: nil, path: [], invalidate: invalidate)
  }

  private func reconcile(
    _ nodes: inout [Location: Node], state: Any, invalidate: (AnyEffectID) -> Void
  ) {
    for (location, node) in nodes {
      let parentState = location.path.reduce(Optional(state)) { value, step in
        value.flatMap { step.value(in: $0) }
      }
      guard let parentState, let snapshot = location.slot.snapshot(in: parentState),
        snapshot.identity == node.identity
      else {
        close(node, invalidate: invalidate)
        nodes.removeValue(forKey: location)
        continue
      }
      reconcile(&node.children, state: snapshot.state, invalidate: invalidate)
    }
  }

  package func removeAll() {
    for node in roots.values { close(node, invalidate: { _ in }) }
    roots.removeAll()
  }

  private func close(_ node: Node, invalidate: (AnyEffectID) -> Void) {
    node.owner.invalidate()
    for child in node.children.values { close(child, invalidate: invalidate) }
    node.children.removeAll()
    invalidate(node.owner.cancellationID)
  }

  private func prepare<Action, Output>(
    _ effect: ReducerEffect<Action, Output>,
    parent: Node?,
    path: [ChildLifetimeProjection],
    invalidate: (AnyEffectID) -> Void
  ) -> ReducerEffect<Action, Output> {
    func recurse(_ effect: ReducerEffect<Action, Output>) -> ReducerEffect<Action, Output> {
      prepare(effect, parent: parent, path: path, invalidate: invalidate)
    }
    func id(_ raw: AnyEffectID) -> AnyEffectID { parent?.owner.namespace(raw) ?? raw }
    switch effect.operation {
    case .lifetimeScope(let id, let nested):
      return prepare(nested, parent: parent, path: path + [id], invalidate: invalidate)
    case .optionalChild(let slot, let before, let after, let child, let parentEffect):
      let opened = openSlot(
        slot, before: before, parent: parent, path: path, invalidate: invalidate)
      let childEffect: ReducerEffect<Action, Output>
      if let previous = opened.previous, !child.isNone {
        childEffect = .init(
          operation: .owned(
            owner: previous.owner,
            effect: prepare(child, parent: previous, path: [], invalidate: invalidate)
          ))
      } else {
        childEffect = .none
      }
      closeSlot(opened, after: after, parent: parent, invalidate: invalidate)
      // Prepare every branch before executing any branch, including siblings.
      return .merge(childEffect, recurse(parentEffect))
    case .merge(let effects):
      return .merge(effects.map(recurse))
    case .concatenate(let effects):
      return .concatenate(effects.map(recurse))
    case .cancellable(let effect, let raw, let cancelInFlight):
      return recurse(effect).cancellable(id(raw), cancelInFlight: cancelInFlight)
    case .debounce(let effect, let raw, let interval):
      return recurse(effect).debounce(id(raw), for: interval)
    case .throttle(let effect, let raw, let interval, let leading, let trailing):
      return recurse(effect).throttle(id(raw), for: interval, leading: leading, trailing: trailing)
    case .scheduledRun(let raw, let policy, let priority, let onAdmission, let operation):
      return .init(
        operation: .scheduledRun(
          id: id(raw), policy: policy, priority: priority, onAdmission: onAdmission,
          operation: operation
        ))
    case .cancel(let raw):
      return .cancel(id(raw))
    case .animation(let effect, let animation):
      return recurse(effect).applyingAnimation(animation)
    case .owned:
      return effect
    case .none, .send, .output, .run, .diagnosticDrop:
      return effect
    }
  }

  /// An optional child's slot as preparation finds it, before the child's
  /// effect is prepared.
  private struct OpenedSlot {
    let location: Location
    /// The slot and its siblings as they were when it was opened.
    let slots: [Location: Node]
    /// The owner of the child `before` identifies.
    let previous: Node?
    let before: AnyEffectID?
  }

  /// Finds the owner of the child `before` identifies in `slot`: the slot's
  /// owner when it owns that child, otherwise a new one, after the slot's
  /// owner is closed.
  private func openSlot(
    _ slot: ChildLifetimeSlot,
    before: AnyEffectID?,
    parent: Node?,
    path: [ChildLifetimeProjection],
    invalidate: (AnyEffectID) -> Void
  ) -> OpenedSlot {
    let location = Location(path: path, slot: slot)
    let slots = parent?.children ?? roots
    var previous = slots[location]
    if previous?.identity != before {
      if let previous { close(previous, invalidate: invalidate) }
      previous = before.map(Node.init)
    }
    return OpenedSlot(location: location, slots: slots, previous: previous, before: before)
  }

  /// Hands `opened` to the child `after` identifies, once the child's effect
  /// is prepared.
  private func closeSlot(
    _ opened: OpenedSlot,
    after: AnyEffectID?,
    parent: Node?,
    invalidate: (AnyEffectID) -> Void
  ) {
    var slots = opened.slots
    if opened.before != after {
      if let previous = opened.previous { close(previous, invalidate: invalidate) }
      slots[opened.location] = after.map(Node.init)
    } else {
      slots[opened.location] = opened.previous
    }
    if let parent { parent.children = slots } else { roots = slots }
  }

  /// A node the explicit-stack preparation returns to once an effect nested
  /// in it is prepared.
  private struct PreparationFrame<Action: Sendable, Output: Sendable> {
    enum Kind {
      /// A node rebuilt from its nested effects once they are prepared.
      case rebuild(
        ReducerEffect<Action, Output>.Operation, nested: [ReducerEffect<Action, Output>])
      /// An optional child whose child effect, owned by `previous`, is being
      /// prepared.
      case child(
        OpenedSlot, previous: Node, after: AnyEffectID?,
        parentEffect: ReducerEffect<Action, Output>)
      /// An optional child whose parent effect is being prepared, after its
      /// child effect `childEffect`.
      case parent(childEffect: ReducerEffect<Action, Output>)
    }

    let kind: Kind
    /// The owner the node's IDs belong to.
    let parent: Node?
    /// The projections from that owner's state to the node's slots.
    let path: [ChildLifetimeProjection]
    /// The nested effects of a rebuilt node prepared so far.
    var prepared: [ReducerEffect<Action, Output>] = []
  }

  /// `prepare(_:parent:path:invalidate:)` with an explicit stack, for a tree
  /// too deep to recurse through. It prepares the same nodes in the same
  /// order, so it changes slots and invalidates owners in that order too,
  /// and it builds each node with the same constructor.
  private func prepareWithoutRecursion<Action, Output>(
    _ effect: ReducerEffect<Action, Output>,
    invalidate: (AnyEffectID) -> Void
  ) -> ReducerEffect<Action, Output> {
    typealias Frame = PreparationFrame<Action, Output>
    var frames: [Frame] = []
    var visiting:
      (effect: ReducerEffect<Action, Output>, parent: Node?, path: [ChildLifetimeProjection])? = (
        effect, nil, []
      )
    // The node prepared last.
    var prepared = ReducerEffect<Action, Output>.none
    while true {
      while let node = visiting {
        visiting = nil
        let operation = node.effect.operation
        switch operation {
        case .lifetimeScope(let id, let nested):
          visiting = (nested, node.parent, node.path + [id])
        case .optionalChild(let slot, let before, let after, let child, let parentEffect):
          let opened = openSlot(
            slot, before: before, parent: node.parent, path: node.path, invalidate: invalidate)
          if let previous = opened.previous, !child.isNone {
            frames.append(
              Frame(
                kind: .child(opened, previous: previous, after: after, parentEffect: parentEffect),
                parent: node.parent, path: node.path))
            visiting = (child, previous, [])
          } else {
            closeSlot(opened, after: after, parent: node.parent, invalidate: invalidate)
            frames.append(
              Frame(kind: .parent(childEffect: .none), parent: node.parent, path: node.path))
            visiting = (parentEffect, node.parent, node.path)
          }
        case .merge(let effects), .concatenate(let effects):
          guard let first = effects.first else {
            prepared = Self.rebuilt(operation, from: [], namespacedBy: node.parent)
            break
          }
          frames.append(
            Frame(kind: .rebuild(operation, nested: effects), parent: node.parent, path: node.path))
          visiting = (first, node.parent, node.path)
        case .cancellable(let nested, _, _), .debounce(let nested, _, _),
          .throttle(let nested, _, _, _, _), .animation(let nested, _):
          frames.append(
            Frame(
              kind: .rebuild(operation, nested: [nested]), parent: node.parent, path: node.path))
          visiting = (nested, node.parent, node.path)
        case .scheduledRun(let raw, let policy, let priority, let onAdmission, let run):
          prepared = .init(
            operation: .scheduledRun(
              id: node.parent?.owner.namespace(raw) ?? raw, policy: policy, priority: priority,
              onAdmission: onAdmission, operation: run
            ))
        case .cancel(let raw):
          prepared = .cancel(node.parent?.owner.namespace(raw) ?? raw)
        case .owned, .none, .send, .output, .run, .diagnosticDrop:
          prepared = node.effect
        }
      }
      // Return `prepared` to the node it is nested in.
      while visiting == nil {
        guard let last = frames.indices.last else { return prepared }
        switch frames[last].kind {
        case .rebuild(let operation, let nested):
          frames[last].prepared.append(prepared)
          let count = frames[last].prepared.count
          if count < nested.count {
            visiting = (nested[count], frames[last].parent, frames[last].path)
          } else {
            let frame = frames.removeLast()
            prepared = Self.rebuilt(operation, from: frame.prepared, namespacedBy: frame.parent)
          }
        case .child(let opened, let previous, let after, let parentEffect):
          let frame = frames.removeLast()
          let childEffect = ReducerEffect<Action, Output>(
            operation: .owned(owner: previous.owner, effect: prepared))
          closeSlot(opened, after: after, parent: frame.parent, invalidate: invalidate)
          frames.append(
            Frame(kind: .parent(childEffect: childEffect), parent: frame.parent, path: frame.path))
          visiting = (parentEffect, frame.parent, frame.path)
        case .parent(let childEffect):
          frames.removeLast()
          prepared = .merge(childEffect, prepared)
        }
      }
    }
  }

  /// A node with nested effects, as `prepare(_:parent:path:invalidate:)`
  /// rebuilds it from its prepared nested effects.
  private static func rebuilt<Action, Output>(
    _ operation: ReducerEffect<Action, Output>.Operation,
    from nested: [ReducerEffect<Action, Output>],
    namespacedBy parent: Node?
  ) -> ReducerEffect<Action, Output> {
    func id(_ raw: AnyEffectID) -> AnyEffectID { parent?.owner.namespace(raw) ?? raw }
    switch operation {
    case .merge:
      return .merge(nested)
    case .concatenate:
      return .concatenate(nested)
    case .cancellable(_, let raw, let cancelInFlight):
      return nested[0].cancellable(id(raw), cancelInFlight: cancelInFlight)
    case .debounce(_, let raw, let interval):
      return nested[0].debounce(id(raw), for: interval)
    case .throttle(_, let raw, let interval, let leading, let trailing):
      return nested[0].throttle(id(raw), for: interval, leading: leading, trailing: trailing)
    case .animation(_, let animation):
      return nested[0].applyingAnimation(animation)
    case .none, .send, .output, .run, .scheduledRun, .cancel, .diagnosticDrop, .optionalChild,
      .lifetimeScope, .owned:
      preconditionFailure("Only a node with nested effects is rebuilt")
    }
  }
}
