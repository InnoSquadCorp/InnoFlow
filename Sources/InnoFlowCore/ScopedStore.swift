// MARK: - ScopedStore.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
public import Observation

package enum ScopedStoreFailureKind {
  case parentReleased
  case collectionEntryRemoved
  case collectionIdentityRequired
}

package func scopedStoreFailureMessage(
  parentType: Any.Type,
  childType: Any.Type,
  stableID: AnyHashable?,
  kind: ScopedStoreFailureKind
) -> String {
  let scopedType =
    "ScopedStore<\(String(reflecting: parentType)), \(String(reflecting: childType))>"
  let idSection = stableID.map { "\nElement ID: \($0)" } ?? ""

  switch kind {
  case .parentReleased:
    return """
      \(scopedType) outlived its parent store.\(idSection)
      Remediation: regenerate the scoped store from parent state before using it again.
      """
  case .collectionEntryRemoved:
    return """
      \(scopedType) outlived its source collection entry.\(idSection)
      Remediation: regenerate the scoped store from parent state before using it again.
      """
  case .collectionIdentityRequired:
    return """
      \(scopedType) was scoped with an ID whose type is not the element's Identifiable.ID.
      Remediation: scope the collection by the element's own id, or read the ID you scoped with.
      """
  }
}

extension Store {
  fileprivate func stateProjectionRegistration<ChildState: Equatable>(
    state: KeyPath<R.State, ChildState>
  ) -> ProjectionObserverRegistration<R.State> {
    .dependency(
      .keyPath(state as AnyKeyPath),
      hasChanged: { previousState, nextState in
        previousState[keyPath: state] != nextState[keyPath: state]
      }
    )
  }

  fileprivate func collectionProjectionRegistration<CollectionState>(
    collection: KeyPath<R.State, CollectionState>,
    elementID: AnyHashable
  ) -> ProjectionObserverRegistration<R.State>
  where
    CollectionState: RandomAccessCollection,
    CollectionState.Element: Equatable & Identifiable
  {
    let anyKeyPath = collection as AnyKeyPath
    return .collectionElement(
      .init(
        collection: anyKeyPath,
        elementID: elementID,
        change: { previousState, nextState in
          collectionProjectionChange(
            from: previousState[keyPath: collection],
            to: nextState[keyPath: collection]
          )
        },
        prepareStructuralRefresh: { [weak collectionScopeCache] previousState, nextState in
          // Every row resolves its element through a cached offset. After a
          // structural change those offsets are stale for all of them; index
          // the new collection once so each row still resolves in O(1)
          // instead of scanning the collection on its own.
          collectionScopeCache?.activeBucket(for: anyKeyPath)?.reindex(
            from: previousState[keyPath: collection],
            to: nextState[keyPath: collection]
          )
        },
        structureDidChange: { [weak collectionScopeCache] in
          collectionScopeCache?.structureDidChange(for: anyKeyPath)
        }
      )
    )
  }

  /// Creates a derived store for child state/action pairs.
  fileprivate func makeScopedStore<ChildState: Equatable, ChildAction>(
    state: KeyPath<R.State, ChildState>,
    action: @escaping @Sendable (ChildAction) -> R.Action
  ) -> ScopedStore<R, ChildState, ChildAction> {
    ScopedStore(
      parent: self,
      stateResolver: { parentState in
        parentState[keyPath: state]
      },
      observerRegistration: stateProjectionRegistration(state: state),
      actionTransform: action
    )
  }

  /// Creates a derived store using a case path for action lifting.
  ///
  /// Repeated calls from the same source location reuse the live scoped store
  /// when the state key path, child types, and case-path identity all match.
  /// The cache is weak: releasing every external reference also releases the
  /// scoped store. Independently reconstructed case paths safely create a new
  /// projection instead of reusing an outdated action transform. Computed
  /// macro-generated paths preserve their identity across repeated access.
  ///
  /// The parent reads `state` for every state it reaches from the one the
  /// scoped store was created from until the scoped store is released, so the
  /// key path must be valid for all of them; a positional subscript such as
  /// `\.items[2]` traps once the parent removes that element. A release takes
  /// effect when the scoped store's deinitializer runs, on the thread that
  /// released the last reference: after a release on the main actor, no
  /// refresh pass reads the key path, while after a release on another thread
  /// the passes that run before its deinitializer has run there can still
  /// read it, also for states reached after the release.
  public func scope<ChildState: Equatable, ChildAction>(
    state: KeyPath<R.State, ChildState>,
    action: CasePath<R.Action, ChildAction>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> ScopedStore<R, ChildState, ChildAction> {
    let cacheKey = SingleScopeCacheKey(
      callsite: singleScopeCallsite(fileID: fileID, line: line, column: column),
      stateKeyPath: state as AnyKeyPath,
      childStateType: ObjectIdentifier(ChildState.self),
      childActionType: ObjectIdentifier(ChildAction.self)
    )

    if let cached: ScopedStore<R, ChildState, ChildAction> = singleScopeCache.cached(
      for: cacheKey,
      actionPathIdentity: action.identity
    ) {
      return cached
    }

    let scopedStore = makeScopedStore(state: state, action: action.embed)
    singleScopeCache.store(
      scopedStore,
      for: cacheKey,
      actionPathIdentity: action.identity
    )
    return scopedStore
  }

  /// Creates derived stores for each element in an identifiable collection.
  ///
  /// The returned stores carry a stable identity snapshot so they can be
  /// rendered directly in `ForEach`.
  fileprivate func makeScopedCollectionStores<CollectionState, ChildAction>(
    collection: KeyPath<R.State, CollectionState>,
    action: @escaping @Sendable (CollectionState.Element.ID, ChildAction) -> R.Action,
    actionPathIdentity: ActionPathIdentity
  ) -> [ScopedStore<R, CollectionState.Element, ChildAction>]
  where
    CollectionState: RandomAccessCollection,
    CollectionState.Element: Equatable & Identifiable,
    CollectionState.Element.ID: Sendable
  {
    let anyKeyPath = collection as AnyKeyPath
    let signature = CollectionScopeCacheSignature(
      childStateType: ObjectIdentifier(CollectionState.Element.self),
      childActionType: ObjectIdentifier(ChildAction.self),
      actionPathIdentity: actionPathIdentity
    )
    let bucket = collectionScopeCache.bucket(
      for: anyKeyPath,
      signature: signature
    )
    // An observation callback can scope the collection after a reduction and
    // before the refresh pass classified it. The rows' positions then belong
    // to the reduced collection, and that pass must not read them as
    // positions in the collection before the reduction.
    let aheadOfRegistry = isAwaitingProjectionClassification(of: anyKeyPath)
    // Without a structural change classified since this family returned its
    // rows, they are still the collection's rows, in order: return them
    // without reading the collection.
    if !aheadOfRegistry,
      let scoped = bucket.scopedRows
        as? CollectionScopeRows<ScopedStore<R, CollectionState.Element, ChildAction>>,
      scoped.indexRevision == bucket.revision
    {
      recordCollectionScopeAccess(of: anyKeyPath)
      return scoped.rows
    }
    bucket.beginIndexing(aheadOfRegistry: aheadOfRegistry)
    let elements = untrackedState[keyPath: collection]
    var stores: [ScopedStore<R, CollectionState.Element, ChildAction>] = []

    for (offset, element) in elements.enumerated() {
      let scopedElementID = element.id
      let elementID = AnyHashable(scopedElementID)
      let offsetBox = bucket.index(elementID, at: offset)

      // Checked without an Observation access: the reader of this call
      // depends on the collection's structure, which already covers a row
      // that deactivates with its element.
      if let cached = bucket.storesByID[elementID]
        as? ScopedStore<R, CollectionState.Element, ChildAction>,
        cached.untrackedIsAlive
      {
        stores.append(cached)
        continue
      }

      let scopedStore = ScopedStore(
        parent: self,
        stateResolver: { [collection, scopedElementID, weak bucket, offsetBox] state in
          resolveScopedCollectionElement(
            in: state,
            collection: collection,
            id: scopedElementID,
            bucket: bucket,
            offsetBox: offsetBox
          )
        },
        stableID: elementID,
        failureKind: .collectionEntryRemoved,
        observerRegistration: collectionProjectionRegistration(
          collection: collection,
          elementID: elementID
        ),
        onDeactivation: { [weak bucket, weak collectionScopeCache] store in
          guard let bucket else { return }
          collectionScopeCache?.removeRow(store, for: elementID, from: bucket, keyPath: anyKeyPath)
        },
        actionTransform: { childAction in
          action(scopedElementID, childAction)
        }
      )
      bucket.storesByID[elementID] = scopedStore
      stores.append(scopedStore)
    }

    // A row whose element is gone keeps its box, now marked absent, and its
    // place in the cache: the projection registry deactivates it when it
    // classifies the change that removed the element — without scanning for
    // the element, also when this call runs in the middle of that pass — and
    // deactivation is what removes it here. Dropping it now would hide it
    // from that pass when this call runs between a reduction and the
    // registry's refresh (an observation callback that scopes the collection
    // again), leaving a removed row alive with its last value.
    bucket.markUnindexedElementsAbsent()
    collectionScopeCache.store(bucket, for: anyKeyPath)
    // Each row notifies the readers of its element's value, so a reader of
    // this call depends only on which rows there are: on the collection's
    // structure, which the refresh pass classifies while rows exist. With no
    // row nothing classifies it, so the reader depends on the state instead,
    // and the key path keeps no signal for it.
    if stores.isEmpty {
      recordStateAccess()
      bucket.scopedRows = nil
    } else {
      recordCollectionScopeAccess(of: anyKeyPath)
      bucket.scopedRows = CollectionScopeRows(indexRevision: bucket.revision, rows: stores)
    }
    return stores
  }

  /// Records what the reader of a collection scope that returned rows
  /// depends on: the collection's structure, or the state while the key path
  /// is shared.
  ///
  /// The structure is enough while the rows a reader reads stay alive, and
  /// the store retains the rows of the active family. A scope of the same
  /// key path through another action path or child type replaces that
  /// family, and rows a reader did not keep are released with it. From the
  /// first such replacement until the store retains no row of the key path,
  /// every reader of it depends on the state, as every reader did in 6.1.0.
  fileprivate func recordCollectionScopeAccess(of keyPath: AnyKeyPath) {
    if collectionScopeCache.isShared(keyPath) {
      recordStateAccess()
    } else {
      collectionScopeCache.structureSignal(for: keyPath).recordAccess()
    }
  }

  /// Creates derived stores for an identifiable collection using a typed
  /// collection action path.
  ///
  /// Repeated calls reuse the active row family across source locations when
  /// the child types and opaque action-path identity match. Changing that
  /// signature replaces the complete cached family, while previously returned
  /// row handles keep their original action transform. Computed macro-generated
  /// paths preserve the matching identity across repeated access. The parent
  /// retains only one active family per collection key path.
  ///
  /// The rows report their own elements' values, so a body that calls this
  /// depends on the collection's structure — its ids, their order and their
  /// number — and, while the collection is empty, on the parent's state; no
  /// other change invalidates it. Creating a row reads the parent's state,
  /// so the evaluation that creates the rows depends on that state too: the
  /// next action evaluates that body once more, and the rows then exist.
  /// Repeating the call while the structure is unchanged returns the same
  /// rows without reading the collection.
  ///
  /// Scope one collection through one action path. A scope of the same key
  /// path through another action path or child type replaces the row family,
  /// and the rows of the replaced family that no caller kept are released.
  /// From the first such replacement until the store retains no row of the
  /// key path, a body that scopes it depends on the parent's state instead:
  /// every action re-evaluates it, as in 6.1.0, and a body whose rows were
  /// replaced is re-evaluated after the next action.
  ///
  /// The parent reads `collection` while a row scoped from it is live — not
  /// released, and not deactivated by the removal of its element — for every
  /// state it reaches from the one that row was scoped from. It retains the
  /// rows of the active family itself until their elements are removed or the
  /// signature changes, so this goes on after the rows a caller received are
  /// gone, and the key path must be valid for all of those states. A row
  /// released on another thread counts as live until its deinitializer has
  /// run there, as for `scope(state:action:)`. A
  /// positional subscript such as `\.sections[2].rows` traps once the parent
  /// removes that section while rows of it are live; resolve nested
  /// collections by identity instead, for example through a subscript that
  /// looks the section up by its ID and yields an empty collection once it is
  /// gone.
  public func scope<CollectionState, ChildAction>(
    collection: KeyPath<R.State, CollectionState>,
    action: CollectionActionPath<R.Action, CollectionState.Element.ID, ChildAction>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> [ScopedStore<R, CollectionState.Element, ChildAction>]
  where
    CollectionState: RandomAccessCollection,
    CollectionState.Element: Equatable & Identifiable,
    CollectionState.Element.ID: Sendable
  {
    makeScopedCollectionStores(
      collection: collection,
      action: action.embed,
      actionPathIdentity: action.identity
    )
  }

}

@MainActor
private func resolveScopedCollectionElement<ParentState, CollectionState>(
  in state: ParentState,
  collection: KeyPath<ParentState, CollectionState>,
  id: CollectionState.Element.ID,
  bucket: CollectionScopeCacheBucket?,
  offsetBox: CollectionScopeOffsetBox
) -> CollectionState.Element?
where
  CollectionState: RandomAccessCollection,
  CollectionState.Element: Equatable & Identifiable
{
  let collectionState = state[keyPath: collection]

  if let bucket, offsetBox.revision == bucket.revision {
    if offsetBox.offset == CollectionScopeOffsetBox.absent {
      // The current revision indexed this collection and found no element
      // with this id.
      return nil
    }
    if let candidate = scopedCollectionElement(
      in: collectionState,
      at: offsetBox.offset
    ),
      candidate.id == id
    {
      return candidate
    }
  }

  for (offset, candidate) in collectionState.enumerated() where candidate.id == id {
    offsetBox.offset = offset
    if let bucket {
      offsetBox.revision = bucket.revision
    }
    return candidate
  }

  return nil
}

private func scopedCollectionElement<CollectionState>(
  in collection: CollectionState,
  at offset: Int
) -> CollectionState.Element?
where CollectionState: RandomAccessCollection {
  guard offset >= 0 else { return nil }
  guard
    let index = collection.index(
      collection.startIndex, offsetBy: offset, limitedBy: collection.endIndex),
    index != collection.endIndex
  else {
    return nil
  }
  return collection[index]
}

/// Classifies how a collection differs between two snapshots for its rows.
///
/// Rows are identified by `Identifiable.id`, so a change is structural when
/// ids, their order or the count differ, and otherwise limited to the
/// elements whose value changed.
private func collectionProjectionChange<CollectionState>(
  from previousCollection: CollectionState,
  to nextCollection: CollectionState
) -> ProjectionCollectionChange
where
  CollectionState: RandomAccessCollection,
  CollectionState.Element: Equatable & Identifiable
{
  let contiguousChange = previousCollection.withContiguousStorageIfAvailable { previous in
    nextCollection.withContiguousStorageIfAvailable { next in
      contiguousCollectionProjectionChange(from: previous, to: next)
    }
  }
  if case .some(.some(let change)) = contiguousChange {
    return change
  }

  guard previousCollection.count == nextCollection.count else { return .structure }
  var changedElementIDs: [AnyHashable] = []
  for (previousElement, nextElement) in zip(previousCollection, nextCollection) {
    guard previousElement.id == nextElement.id else { return .structure }
    if previousElement != nextElement {
      changedElementIDs.append(AnyHashable(nextElement.id))
    }
  }
  return changedElementIDs.isEmpty ? .none : .elements(changedElementIDs)
}

/// The contiguous-storage form of ``collectionProjectionChange(from:to:)``.
///
/// A state copy shares its collection storage until the reducer mutates it,
/// so an action that never touches the collection is recognized without
/// looking at an element. When the storage did change, elements whose bytes
/// are identical are skipped (see ``projectionElementsAreBitwiseEqual``) and
/// only the remaining ones pay for an `id` and `==` comparison.
private func contiguousCollectionProjectionChange<Element: Equatable & Identifiable>(
  from previous: UnsafeBufferPointer<Element>,
  to next: UnsafeBufferPointer<Element>
) -> ProjectionCollectionChange {
  guard previous.count == next.count else { return .structure }
  if previous.baseAddress == next.baseAddress {
    return .none
  }

  var changedElementIDs: [AnyHashable] = []
  for offset in 0..<next.count
  where !projectionElementsAreBitwiseEqual(previous, offset, next, offset) {
    let previousElement = previous[offset]
    let nextElement = next[offset]
    guard previousElement.id == nextElement.id else { return .structure }
    if previousElement != nextElement {
      changedElementIDs.append(AnyHashable(nextElement.id))
    }
  }
  return changedElementIDs.isEmpty ? .none : .elements(changedElementIDs)
}

/// A read-only projection of parent store state with action forwarding.
@Observable
@MainActor
@dynamicMemberLookup
public final class ScopedStore<ParentReducer: Reducer, ChildState: Equatable, ChildAction> {
  @ObservationIgnored private var storedCachedState: ChildState
  @ObservationIgnored private let cachedStateKeyPath:
    KeyPath<ScopedStore<ParentReducer, ChildState, ChildAction>, ChildState> =
      \ScopedStore<ParentReducer, ChildState, ChildAction>.cachedState
  package var cachedState: ChildState {
    get {
      access(keyPath: cachedStateKeyPath)
      return storedCachedState
    }
    set { withMutation(keyPath: cachedStateKeyPath) { storedCachedState = newValue } }
  }
  @ObservationIgnored private weak var parent: Store<ParentReducer>?
  @ObservationIgnored private let parentLifetime: StoreLifetimeToken
  @ObservationIgnored private let stateResolver: @MainActor (ParentReducer.State) -> ChildState?
  @ObservationIgnored private let actionTransform: @Sendable (ChildAction) -> ParentReducer.Action
  @ObservationIgnored package let failureKind: ScopedStoreFailureKind
  @ObservationIgnored package let observerRegistry = ProjectionObserverRegistry<ChildState>()
  @ObservationIgnored package let selectionCache = SelectionCache()
  @ObservationIgnored private var storedIsActive: Bool = true
  @ObservationIgnored private let isActiveKeyPath:
    KeyPath<ScopedStore<ParentReducer, ChildState, ChildAction>, Bool> =
      \ScopedStore<ParentReducer, ChildState, ChildAction>.isActive
  package var isActive: Bool {
    get {
      access(keyPath: isActiveKeyPath)
      return storedIsActive
    }
    set { withMutation(keyPath: isActiveKeyPath) { storedIsActive = newValue } }
  }
  @ObservationIgnored private var onDeactivation: (@MainActor (AnyObject) -> Void)?
  /// Whether this projection's state was read while it was alive, as a view
  /// body reads it: through `state`, a dynamic member, or a dynamic member of
  /// a selection created on it.
  @ObservationIgnored private var hasViewReaders = false
  /// Whether the removal of this row's element deactivated it after it had
  /// view readers. SwiftUI can evaluate a body that read the row after the
  /// list body dropped the row, whatever invalidated that body, so from then
  /// on `state` answers with the last snapshot, and every selection created
  /// on the row with its last value, instead of the stale-read diagnostic.
  @ObservationIgnored private var answersStaleReadsWithLastSnapshot = false
  @ObservationIgnored package let stableID: AnyHashable?
  @ObservationIgnored private nonisolated let stableIDDebugDescription: String?
  /// Set once this projection will never refresh again: when it deactivates,
  /// and when it is released.
  @ObservationIgnored private nonisolated let retirementMark = ProjectionRetirement()

  /// The current child state, falling back to the last cached snapshot
  /// when the parent store is released or the projection is inactive.
  ///
  /// This accessor exists so SwiftUI observer races do not crash release
  /// builds; it is **not** intended as a stable lifecycle-aware read path.
  /// New non-UI call sites should prefer ``optionalState`` (or gate on
  /// ``isAlive``) and treat `nil` as "regenerate the projection." Use
  /// ``ScopedStore/requireAlive(file:line:)`` when dead ownership must trap in every build. Reserve
  /// `state` for tick-bounded observers (SwiftUI view bodies, dynamic-member
  /// lookups) that must always return something.
  ///
  /// Reading it observes the value, not the projection's liveness: the
  /// projection's deactivation notifies readers of ``isAlive`` and
  /// ``optionalState`` only.
  ///
  /// A read of a projection that is no longer alive is diagnosed in debug
  /// builds, except for a collection row that was read through `state`, a
  /// dynamic member, or a dynamic member of a selection created on it before
  /// the removal of its element deactivated it: a view body read it, SwiftUI
  /// can evaluate that body after dropping the row, whatever invalidated it,
  /// and from then on the read gets the last snapshot.
  ///
  /// See ARCHITECTURE_CONTRACT.md — "Projection lifecycle contract".
  public var state: ChildState {
    // Lifecycle race: a SwiftUI observer may read this projection on the same
    // tick that its parent store is released. Rather than aborting the
    // process in release builds, return the last valid cached projection.
    // This fallback is intended only for that observer race; debug builds
    // surface a stale read via `assertionFailure`. Liveness is checked
    // without observing it: a reader that shows the state is notified by
    // value changes, and deactivation notifies liveness readers only.
    // Otherwise removing a row would invalidate its own body, which SwiftUI
    // evaluates again after the list body has dropped the row, and that
    // evaluation would trap on this read.
    guard parent != nil else {
      assertionFailure(parentReleasedMessage())
      return cachedState
    }
    guard storedIsActive else {
      // A row that view readers were reading when its element was removed:
      // SwiftUI can evaluate such a body after the list body dropped the
      // row, whatever invalidated it, and that read gets the last snapshot.
      if !answersStaleReadsWithLastSnapshot {
        assertionFailure(staleMessage())
      }
      return cachedState
    }
    hasViewReaders = true
    return cachedState
  }

  /// The last snapshot, without registering an Observation access and
  /// without a liveness check.
  ///
  /// Creating a key-path selection reads the projection to seed its
  /// snapshot. That read must not make the caller's tracking scope depend on
  /// the whole projection (the owner retains the selection for its reader
  /// instead; a closure-based selection seeds from ``cachedState``, which
  /// records the read without a liveness check, because nothing retains it
  /// after the reading body), and it must not trap: a view body can be evaluated once
  /// more after its row was removed, and a selection is no longer cached
  /// past the notification that deactivated it. A selection created on a
  /// projection that is no longer alive reports that through its own
  /// accessors — `optionalValue` is `nil`, `requireAlive()` traps — which is
  /// where the caller's lifecycle policy is stated.
  package var untrackedState: ChildState {
    storedCachedState
  }

  /// Records the Observation access that reading ``cachedState`` records,
  /// without copying the snapshot.
  package func recordCachedStateAccess() {
    access(keyPath: cachedStateKeyPath)
  }

  /// Records a dynamic-member read of a selection created on this projection
  /// while it is alive: a view body that reads the selection reads the row,
  /// as one that reads ``state`` does.
  package func recordViewReadThroughSelection() {
    guard parent != nil, storedIsActive else { return }
    hasViewReaders = true
  }

  /// Whether a selection created on this projection answers a stale
  /// dynamic-member read with its last value: when ``state`` answers it with
  /// the last snapshot, a collection row that had view readers when the
  /// removal of its element deactivated it, while its parent store is alive.
  package var answersStaleSelectionReadsWithLastValue: Bool {
    parent != nil && answersStaleReadsWithLastSnapshot
  }

  /// Whether the parent store was released, without this projection: a
  /// selection created on a collection row asks it after the store dropped
  /// the row with its element.
  package var parentStoreIsReleased: @MainActor () -> Bool {
    let parentLifetime = parentLifetime
    return { parentLifetime.isReleased }
  }

  /// Whether this projection is still backed by a live parent store.
  ///
  /// Returns `false` once the parent `Store` has been released or the
  /// projection has been marked inactive (for example, when a collection
  /// element corresponding to this projection is removed). Callers can use
  /// this to skip work that would otherwise read a stale cached snapshot
  /// from `state` or have its action dropped by `send(_:)`.
  ///
  /// See ARCHITECTURE_CONTRACT.md — "Projection lifecycle contract".
  public var isAlive: Bool {
    parent != nil && !parentLifetime.isReleased && isActive
  }

  /// ``isAlive`` without an Observation access, for checks that are part of
  /// a state read rather than a liveness read.
  package var untrackedIsAlive: Bool {
    parent != nil && !parentLifetime.isReleased && storedIsActive
  }

  /// A read accessor that reports a released parent or inactive projection
  /// as `nil` instead of returning the last cached snapshot.
  ///
  /// `state` keeps the existing cached-read contract for SwiftUI observer
  /// races. `optionalState` is the explicit form: callers that need to
  /// distinguish "value is fresh" from "parent is gone" without hitting a
  /// debug assertion or a release-time stale read should consult this
  /// property and treat `nil` as "regenerate the projection."
  public var optionalState: ChildState? {
    guard isAlive else { return nil }
    return cachedState
  }

  /// Returns the current child state when this projection is alive, otherwise
  /// crashes with a descriptive precondition failure in every build mode.
  ///
  /// Use this for ownership paths where liveness is a caller-owned
  /// precondition. SwiftUI view bodies should normally use dynamic-member
  /// reads, while release-tolerant non-UI code should use ``optionalState``.
  public func requireAlive(
    file: StaticString = #fileID,
    line: UInt = #line
  ) -> ChildState {
    guard parent != nil else {
      preconditionFailure(parentReleasedMessage(), file: file, line: line)
    }
    // A state read, like `state`: the precondition is checked, not observed.
    guard storedIsActive else {
      preconditionFailure(staleMessage(), file: file, line: line)
    }
    return cachedState
  }

  init(
    parent: Store<ParentReducer>,
    stateResolver: @escaping @MainActor (ParentReducer.State) -> ChildState?,
    stableID: AnyHashable? = nil,
    failureKind: ScopedStoreFailureKind = .parentReleased,
    observerRegistration: ProjectionObserverRegistration<ParentReducer.State> = .alwaysRefresh,
    onDeactivation: (@MainActor (AnyObject) -> Void)? = nil,
    actionTransform: @escaping @Sendable (ChildAction) -> ParentReducer.Action
  ) {
    guard let initialState = stateResolver(parent.state) else {
      preconditionFailure(
        scopedStoreFailureMessage(
          parentType: ParentReducer.self,
          childType: ChildState.self,
          stableID: stableID,
          kind: failureKind
        )
      )
    }
    self.storedCachedState = initialState
    self.parent = parent
    self.parentLifetime = parent.lifetime
    self.stateResolver = stateResolver
    self.stableID = stableID
    self.stableIDDebugDescription = stableID.map(String.init(describing:))
    self.failureKind = failureKind
    self.onDeactivation = onDeactivation
    self.actionTransform = actionTransform
    parent.registerProjectionObserver(self, registration: observerRegistration)
  }

  // Retires this projection for its parent's projection registry when the
  // last reference goes, on whichever thread that is, so no refresh pass that
  // begins after this ran evaluates its key path; passes that run between a
  // release on another thread and this can still evaluate it. Nothing else
  // happens here: releasing a scope notifies no one and accesses no registry
  // storage (the selections it retained are released with it). A
  // deinitializer that also deactivated the scope's selections was reverted
  // in a247a1b.
  deinit {
    retirementMark.retire()
  }

  private func staleMessage() -> String {
    scopedStoreFailureMessage(
      parentType: ParentReducer.self,
      childType: ChildState.self,
      stableID: stableID,
      kind: failureKind
    )
  }

  private func parentReleasedMessage() -> String {
    scopedStoreFailureMessage(
      parentType: ParentReducer.self,
      childType: ChildState.self,
      stableID: stableID,
      kind: .parentReleased
    )
  }

  private func refreshStateFromParent() -> Bool {
    guard isActive else {
      return false
    }
    if parentLifetime.isReleased {
      isActive = false
      retirementMark.retire()
      onDeactivation = nil
      observerRegistry.refreshAll()
      observerRegistry.pruneAllObservers()
      return true
    }
    guard let parent else { return false }
    let previousState = cachedState
    guard let nextState = stateResolver(parent.state) else {
      // Background refresh deactivates a stale projection; direct access follows
      // the projection lifecycle contract via cached reads/no-op sends plus
      // debug assertions. Prune child observers in the same drain pass so a
      // burst of activations followed by a single deactivation does not leave
      // the registry holding weak references to dead observers until the next
      // parent dispatch — that gap was previously unbounded when the parent
      // went quiescent after the deactivation. A deactivated projection never
      // refreshes again, so it no longer vouches for its key path either: a
      // caller that still holds a removed row does not keep its collection's
      // key path evaluated.
      // A willSet observer still sees a live row and can be its first
      // reader. Capture those reads before didSet exposes the inactive row.
      withMutation(keyPath: isActiveKeyPath) {
        answersStaleReadsWithLastSnapshot = hasViewReaders
        storedIsActive = false
      }
      retirementMark.retire()
      let onDeactivation = onDeactivation
      self.onDeactivation = nil
      onDeactivation?(self)
      observerRegistry.refreshAll()
      observerRegistry.pruneAllObservers()
      return true
    }
    if nextState != previousState {
      cachedState = nextState
      observerRegistry.refresh(from: previousState, to: nextState)
      selectionCache.ownerDidRefresh()
      return true
    }
    return false
  }

  public subscript<Value>(dynamicMember keyPath: KeyPath<ChildState, Value>) -> Value {
    state[keyPath: keyPath]
  }

  public subscript<Value>(dynamicMember keyPath: KeyPath<ChildState, BindableProperty<Value>>)
    -> Value
  where Value: Equatable & Sendable {
    state[keyPath: keyPath].value
  }

  /// Sends a child action through the parent store.
  ///
  /// A send through a collection row whose element was removed reaches no
  /// reducer: it returns a finished task and is reported through
  /// `StoreInstrumentation.didDropAction` with reason
  /// ``ActionDropReason/missingChildState``, without a diagnostic. SwiftUI
  /// runs a removed row's `onDisappear` and a control's binding setter after
  /// the removal. A send after the parent store's release returns a finished
  /// task as well and is diagnosed in debug builds.
  @discardableResult
  public func send(_ action: ChildAction) -> FlowTask {
    // Lifecycle race: silently drop the action if the parent store is gone.
    // See `state` above and ARCHITECTURE_CONTRACT.md — "Projection lifecycle
    // contract". Debug builds still surface the race via `assertionFailure`.
    guard let parent else {
      assertionFailure(parentReleasedMessage())
      return .completed
    }
    guard isActive else {
      dropActionOfRemovedRow(action, parent: parent)
      return .completed
    }
    return parent.send(actionTransform(action))
  }

  /// Reports a send through a row whose element was removed. Only the
  /// removal of a row's element deactivates a projection whose parent store
  /// is still alive.
  private func dropActionOfRemovedRow(_ action: ChildAction, parent: Store<ParentReducer>) {
    parent.reportActionDrop(actionTransform(action), reason: .missingChildState, context: nil)
  }

  /// Sends a child action and captures parent outputs from only that dispatch tree.
  @discardableResult
  public func send(
    _ action: ChildAction,
    capturingOutputs bufferingPolicy: AsyncStream<ParentReducer.Output>.Continuation.BufferingPolicy
  ) -> OutputFlowTask<ParentReducer.Output> {
    guard let parent else {
      assertionFailure(parentReleasedMessage())
      return .completed
    }
    guard isActive else {
      dropActionOfRemovedRow(action, parent: parent)
      return .completed
    }
    return parent.send(
      actionTransform(action),
      capturingOutputs: bufferingPolicy
    )
  }

  package var projectionObserverStats: ProjectionObserverRegistryStats {
    observerRegistry.statsSnapshot
  }
}

extension ScopedStore: ProjectionObserver {
  package func refreshFromParentStore() -> Bool {
    refreshStateFromParent()
  }

  package nonisolated var retirement: ProjectionRetirement? {
    retirementMark
  }
}

extension ScopedStore: CustomDebugStringConvertible {
  /// An actor-independent identity summary suitable for background logging.
  ///
  /// Mutable lifecycle state is intentionally omitted. Read ``isAlive`` on
  /// the main actor when current projection liveness is required.
  public nonisolated var debugDescription: String {
    "ScopedStore(parentType: \(String(reflecting: ParentReducer.self)), "
      + "childType: \(String(reflecting: ChildState.self)), "
      + "stableID: \(stableIDDebugDescription ?? "nil"), "
      + "lifecycle: inspect isAlive on MainActor)"
  }
}

extension ScopedStore: @MainActor Identifiable where ChildState: Identifiable {
  /// The identity of the scoped element.
  ///
  /// A collection row keeps the ID it was scoped with. A single scope, such as
  /// `store.scope(state: \.detail, action: ...)` presented with
  /// `.sheet(item:)`, has no stored ID and reports its child state's current
  /// `id`. A collection row scoped with an ID of another type than the
  /// element's `Identifiable.ID` traps.
  public var id: ChildState.ID {
    if stableID == nil {
      return state.id
    }
    guard let id = stableID as? ChildState.ID else {
      preconditionFailure(
        scopedStoreFailureMessage(
          parentType: ParentReducer.self,
          childType: ChildState.self,
          stableID: stableID,
          kind: .collectionIdentityRequired
        )
      )
    }
    return id
  }
}
