// MARK: - ProjectionObserverRegistry.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization

/// Marks an observer that will never need another refresh: it was released,
/// or it deactivated for good.
///
/// A projection retires itself when it deactivates, and from its
/// deinitializer, which runs on whichever thread released its last
/// reference. A refresh pass checks this mark to tell whether a dependency is
/// still vouched for: it costs a load, where loading a weak reference to a
/// class-bound existential costs a trip through the runtime's weak reference
/// handling on every pass. A pass that begins after the mark was set sees
/// it. Until then the observer counts as live: a release on the main actor
/// sets it before any later pass, but one on another thread sets it only
/// when the deinitializer runs there, and passes that run meanwhile can
/// still evaluate the observer's dependency, also for states reached after
/// the release.
package final class ProjectionRetirement: Sendable {
  private let retired = Atomic<Bool>(false)

  package init() {}

  package func retire() {
    retired.store(true, ordering: .releasing)
  }

  package var isRetired: Bool {
    retired.load(ordering: .acquiring)
  }
}

package protocol ProjectionObserver: AnyObject {
  @MainActor
  func refreshFromParentStore() -> Bool

  /// The observer's retirement mark, or `nil` when the registry has to load a
  /// weak reference to the observer to learn whether it still exists.
  var retirement: ProjectionRetirement? { get }
}

extension ProjectionObserver {
  package var retirement: ProjectionRetirement? { nil }
}

/// Identifies one dependency bucket.
///
/// A bucket evaluates a single change predicate for all of its observers, so
/// a key must determine that predicate completely: `keyPath` is always value
/// inequality, and always-refresh and memoized selectors use separate cases.
/// Collection scopes compare element identity instead and are registered
/// through ``ProjectionCollectionRegistration``, in storage of their own, so
/// they can never share a bucket with a key-path selection.
package enum ProjectionDependencyKey: Hashable {
  case keyPath(AnyKeyPath)
  case custom(SelectionCallsite)
  case memoizedCustom(SelectionCallsite)
}

/// How a collection differs between two snapshots, as seen by its rows.
package enum ProjectionCollectionChange {
  /// No row can observe a difference.
  case none
  /// These elements changed value; ids, order and count are intact.
  case elements([AnyHashable])
  /// Ids, order or count changed, so any row may have moved or disappeared.
  case structure
}

/// Registers one row projection of a collection.
///
/// Rows of the same collection share a bucket keyed by the collection key
/// path. The bucket classifies each state change once and refreshes only the
/// rows it affects, instead of refreshing every row whenever any row changes.
package struct ProjectionCollectionRegistration<Snapshot> {
  package let collection: AnyKeyPath
  package let elementID: AnyHashable
  package let change: (Snapshot, Snapshot) -> ProjectionCollectionChange
  /// Runs once per pass, before any row is refreshed, when the change is
  /// structural. Rows use it to resolve their new positions together. It
  /// returns the elements whose rows can observe a difference — a changed
  /// value or a removed element — or `nil` when every row must be refreshed.
  package let prepareStructuralRefresh: (Snapshot, Snapshot) -> [AnyHashable]?
  /// Runs once per pass, after the rows of a structural change were
  /// refreshed, for the readers of the scope that returned them.
  package let structureDidChange: () -> Void

  package init(
    collection: AnyKeyPath,
    elementID: AnyHashable,
    change: @escaping (Snapshot, Snapshot) -> ProjectionCollectionChange,
    prepareStructuralRefresh: @escaping (Snapshot, Snapshot) -> [AnyHashable]?,
    structureDidChange: @escaping () -> Void = {}
  ) {
    self.collection = collection
    self.elementID = elementID
    self.change = change
    self.prepareStructuralRefresh = prepareStructuralRefresh
    self.structureDidChange = structureDidChange
  }
}

package struct ProjectionDependencyRegistration<Snapshot> {
  package let key: ProjectionDependencyKey
  package let hasChanged: (Snapshot, Snapshot) -> Bool

  package init(
    _ key: ProjectionDependencyKey,
    hasChanged: @escaping (Snapshot, Snapshot) -> Bool
  ) {
    self.key = key
    self.hasChanged = hasChanged
  }
}

package enum ProjectionObserverRegistration<Snapshot> {
  case alwaysRefresh
  case dependency(
    ProjectionDependencyKey,
    hasChanged: (Snapshot, Snapshot) -> Bool
  )
  case dependencies([ProjectionDependencyRegistration<Snapshot>])
  case collectionElement(ProjectionCollectionRegistration<Snapshot>)
}

package struct ProjectionObserverRegistryStats: Sendable, Equatable {
  package let registeredObservers: Int
  package let refreshPassCount: UInt64
  package let evaluatedObservers: UInt64
  package let refreshedObservers: UInt64
  package let prunedObservers: UInt64
  package let compactionPassCount: UInt64
  /// The buckets a refresh pass looked through for a live observer because
  /// their sentinel had retired or left. A bucket whose sentinel is live is
  /// vouched for without that look, and a look that finds a live observer
  /// with a retirement mark makes that mark the sentinel, so the bucket is
  /// looked through again only once that observer retires or leaves too.
  package let livenessSearches: UInt64
}

package struct WeakProjectionObserver {
  weak var observer: (any ProjectionObserver)?
  /// The observer's ``ProjectionObserver/retirement``, read once.
  let retirement: ProjectionRetirement?

  init(_ observer: any ProjectionObserver) {
    self.observer = observer
    self.retirement = observer.retirement
  }

  /// Whether the observer may still need a refresh. With a retirement mark,
  /// that is the mark, which costs no weak load.
  var isLive: Bool {
    guard let retirement else { return observer != nil }
    return !retirement.isRetired
  }

  /// The observer, unless it is gone or retired: the one to refresh.
  var liveObserver: (any ProjectionObserver)? {
    guard retirement?.isRetired != true else { return nil }
    return observer
  }
}

private let projectionObserverCompactionDeadObserverThresholdDefault = 16
private let projectionObserverPeriodicCompactionIntervalDefault: UInt64 = 64

@MainActor
package final class ProjectionObserverRegistry<Snapshot> {
  private struct DependencyBucket {
    var observers: [ObjectIdentifier: WeakProjectionObserver]
    let hasChanged: (Snapshot, Snapshot) -> Bool
    /// The retirement mark of one of `observers`. While it is not retired the
    /// bucket is live without a look at its observers; it is cleared when its
    /// observer leaves the bucket.
    var sentinel: ProjectionRetirement?
  }

  private let compactionDeadObserverThreshold: Int
  private let periodicCompactionInterval: UInt64
  private struct CollectionBucket {
    var observersByElement: [AnyHashable: [ObjectIdentifier: WeakProjectionObserver]] = [:]
    let change: (Snapshot, Snapshot) -> ProjectionCollectionChange
    let prepareStructuralRefresh: (Snapshot, Snapshot) -> [AnyHashable]?
    let structureDidChange: () -> Void
    /// As for ``DependencyBucket/sentinel``.
    var sentinel: ProjectionRetirement?
  }

  /// What a look at a bucket's observers found.
  private enum LiveObserverSearch {
    /// No observer may still need a refresh.
    case none
    /// One may: where it is, and its retirement mark, which can become the
    /// bucket's sentinel.
    case live(elementID: AnyHashable?, observerID: ObjectIdentifier, ProjectionRetirement?)
  }

  private struct CollectionMembership {
    let collection: AnyKeyPath
    let elementID: AnyHashable
  }

  private var alwaysObservers: [ObjectIdentifier: WeakProjectionObserver] = [:]
  private var dependencyBuckets: [ProjectionDependencyKey: DependencyBucket] = [:]
  /// Reverse index so removing one observer does not scan every bucket.
  private var dependencyKeysByObserver: [ObjectIdentifier: [ProjectionDependencyKey]] = [:]
  private var collectionBuckets: [AnyKeyPath: CollectionBucket] = [:]
  private var collectionMembershipByObserver: [ObjectIdentifier: CollectionMembership] = [:]
  private var refreshPassCount: UInt64 = 0
  private var evaluatedObservers: UInt64 = 0
  private var refreshedObservers: UInt64 = 0
  private var prunedObservers: UInt64 = 0
  private var compactionPassCount: UInt64 = 0
  private var livenessSearches: UInt64 = 0
  private var staleObserverHints: Int = 0
  /// Registrations since the last compaction, and the entries that
  /// compaction left; see ``register(_:registration:)``.
  private var registrationsSinceCompaction: UInt64 = 0
  private var entriesAfterCompaction: UInt64 = 0
  /// Whether ``refresh(from:to:)`` is running, the collections it has
  /// classified so far, and those first scoped during it, which it does not
  /// classify.
  private var isClassifyingPass = false
  private var classifiedCollections: [AnyKeyPath] = []
  private var collectionsFirstScopedDuringPass: [AnyKeyPath] = []

  package init(
    compactionDeadObserverThreshold: Int = projectionObserverCompactionDeadObserverThresholdDefault,
    periodicCompactionInterval: UInt64 = projectionObserverPeriodicCompactionIntervalDefault
  ) {
    self.compactionDeadObserverThreshold = max(1, compactionDeadObserverThreshold)
    self.periodicCompactionInterval = max(1, periodicCompactionInterval)
  }

  package var statsSnapshot: ProjectionObserverRegistryStats {
    .init(
      registeredObservers: registeredObserverCount,
      refreshPassCount: refreshPassCount,
      evaluatedObservers: evaluatedObservers,
      refreshedObservers: refreshedObservers,
      prunedObservers: prunedObservers,
      compactionPassCount: compactionPassCount,
      livenessSearches: livenessSearches
    )
  }

  package func register(
    _ observer: any ProjectionObserver,
    registration: ProjectionObserverRegistration<Snapshot> = .alwaysRefresh
  ) {
    // A read-only view can create and release many independent selections
    // without ever dispatching an action. Refresh-only maintenance would keep
    // their weak registry metadata until the Store itself was released. A
    // compaction visits every entry, so it waits for as many registrations
    // as the last one left entries, and at least for the periodic interval:
    // registering n projections, such as the rows of a first collection scope,
    // stays O(n) in total, and the entries of released projections stay
    // bounded by the live ones and that interval.
    registrationsSinceCompaction &+= 1
    if registrationsSinceCompaction >= max(periodicCompactionInterval, entriesAfterCompaction) {
      compactDeadObservers()
    }
    let observerID = ObjectIdentifier(observer)
    removeObserver(observerID)
    let weakObserver = WeakProjectionObserver(observer)

    switch registration {
    case .alwaysRefresh:
      alwaysObservers[observerID] = weakObserver

    case .dependency(let dependencyKey, let hasChanged):
      registerDependency(
        observerID,
        weakObserver: weakObserver,
        dependencyKey: dependencyKey,
        hasChanged: hasChanged
      )

    case .dependencies(let registrations):
      guard !registrations.isEmpty else {
        alwaysObservers[observerID] = weakObserver
        return
      }

      var seenDependencies: Set<ProjectionDependencyKey> = []
      for registration in registrations {
        guard seenDependencies.insert(registration.key).inserted else { continue }
        registerDependency(
          observerID,
          weakObserver: weakObserver,
          dependencyKey: registration.key,
          hasChanged: registration.hasChanged
        )
      }

    case .collectionElement(let registration):
      if isClassifyingPass, collectionBuckets[registration.collection] == nil {
        collectionsFirstScopedDuringPass.append(registration.collection)
      }
      // The first row's classification serves the whole bucket. That is
      // sound because the collection key path determines it: every row of
      // one collection compares the same collection the same way.
      collectionBuckets[
        registration.collection,
        default: CollectionBucket(
          change: registration.change,
          prepareStructuralRefresh: registration.prepareStructuralRefresh,
          structureDidChange: registration.structureDidChange
        )
      ].observersByElement[registration.elementID, default: [:]][observerID] = weakObserver
      if let retirement = weakObserver.retirement,
        collectionBuckets[registration.collection]?.sentinel?.isRetired ?? true
      {
        collectionBuckets[registration.collection]?.sentinel = retirement
      }
      collectionMembershipByObserver[observerID] = .init(
        collection: registration.collection,
        elementID: registration.elementID
      )
    }
  }

  /// Removes an observer.
  ///
  /// Projections do not call this when they are released: they retire
  /// instead (see ``ProjectionRetirement``), and a pass prunes a bucket that
  /// has no live observer left before it would evaluate the bucket.
  package func unregister(_ observerID: ObjectIdentifier) {
    removeObserver(observerID)
  }

  package func refreshAll() {
    refreshPassCount &+= 1
    _ = refreshAlwaysObservers()
    let (pendingDependencyObservers, staleCount) = collectDependencyObservers(
      for: Array(dependencyBuckets.keys)
    )
    staleObserverHints &+= staleCount
    refresh(pendingObservers: pendingDependencyObservers)
    for collection in Array(collectionBuckets.keys) {
      refresh(pendingObserverArray: collectCollectionObservers(in: collection, elementIDs: nil))
    }
    staleObserverHints = 0
  }

  /// Whether a refresh pass is running that classifies the change of
  /// `collection` and has not done so yet.
  ///
  /// Observer callbacks run during the pass, after the owner's state already
  /// holds `newSnapshot`. A collection scoped from such a callback before its
  /// classification indexes a collection that the pass has yet to compare
  /// with the one in `oldSnapshot`. A pass classifies only the collections
  /// that had rows when it began; one first scoped during the pass is never
  /// compared with `oldSnapshot`, so its rows index the collection that the
  /// next pass compares from.
  package func isAwaitingClassification(of collection: AnyKeyPath) -> Bool {
    // Without a bucket yet, the collection is first scoped now.
    isClassifyingPass && collectionBuckets[collection] != nil
      && !classifiedCollections.contains(collection)
      && !collectionsFirstScopedDuringPass.contains(collection)
  }

  package func refresh(from oldSnapshot: Snapshot, to newSnapshot: Snapshot) {
    refreshPassCount &+= 1
    guard !alwaysObservers.isEmpty || !dependencyBuckets.isEmpty || !collectionBuckets.isEmpty
    else { return }
    // The pass compares `oldSnapshot` with `newSnapshot` only under the
    // dependency keys and collections registered when it began, read from
    // these copies. A projection that a callback of this pass creates already
    // shows `newSnapshot`, and its key path may not be valid for
    // `oldSnapshot` — an element the reduction appended, an optional it set —
    // so the pass never evaluates a key that only such a projection brings:
    // one under a new key is first compared by the next pass. One that joins
    // a key registered before is collected from the current storage with the
    // projections already there when that key changed, and refreshed with
    // them. The copies also keep the weak references the pass loads apart
    // from the storage it mutates.
    let passDependencyBuckets = dependencyBuckets
    let passCollectionBuckets = collectionBuckets
    let enclosingPass =
      isClassifyingPass ? (classifiedCollections, collectionsFirstScopedDuringPass) : nil
    isClassifyingPass = true
    classifiedCollections.removeAll(keepingCapacity: true)
    collectionsFirstScopedDuringPass.removeAll(keepingCapacity: true)
    defer {
      if let enclosingPass {
        (classifiedCollections, collectionsFirstScopedDuringPass) = enclosingPass
      } else {
        isClassifyingPass = false
        classifiedCollections.removeAll(keepingCapacity: true)
        collectionsFirstScopedDuringPass.removeAll(keepingCapacity: true)
      }
    }
    staleObserverHints &+= refreshAlwaysObservers()

    var firstChangedDependencyKey: ProjectionDependencyKey?
    var multipleChangedDependencyKeys: [ProjectionDependencyKey]?
    var releasedDependencyKeys: [ProjectionDependencyKey] = []
    var replacedSentinels: [(ProjectionDependencyKey, ObjectIdentifier, ProjectionRetirement)] = []
    for (dependencyKey, bucket) in passDependencyBuckets {
      // A predicate reads the state through key paths that only the bucket's
      // observers vouch for; once none of them is live, the key paths may no
      // longer be valid for the new state (an array subscript whose element
      // the reducer removed). Never evaluate it on their behalf. The sentinel
      // answers for the bucket in one load; only when it retired does the
      // pass look for another live observer.
      if !Self.isLive(bucket.sentinel) {
        livenessSearches &+= 1
        switch Self.searchLiveObserver(in: bucket.observers) {
        case .none:
          releasedDependencyKeys.append(dependencyKey)
          continue
        case .live(_, let observerID, let retirement):
          if let retirement {
            replacedSentinels.append((dependencyKey, observerID, retirement))
          }
        }
      }
      guard bucket.hasChanged(oldSnapshot, newSnapshot) else { continue }

      if let firstChangedDependencyKey {
        if multipleChangedDependencyKeys == nil {
          multipleChangedDependencyKeys = [firstChangedDependencyKey]
        }
        multipleChangedDependencyKeys?.append(dependencyKey)
      } else {
        firstChangedDependencyKey = dependencyKey
      }
    }

    for (dependencyKey, observerID, retirement) in replacedSentinels
    where dependencyBuckets[dependencyKey]?.observers[observerID]?.retirement === retirement {
      dependencyBuckets[dependencyKey]?.sentinel = retirement
    }
    if !releasedDependencyKeys.isEmpty {
      staleObserverHints &+= removeReleasedDependencyBuckets(releasedDependencyKeys)
    }

    if let multipleChangedDependencyKeys {
      let (pendingDependencyObservers, staleCount) = collectDependencyObservers(
        for: multipleChangedDependencyKeys
      )
      staleObserverHints &+= staleCount
      refresh(pendingObservers: pendingDependencyObservers)
    } else if let firstChangedDependencyKey {
      let (pendingDependencyObservers, staleCount) = collectDependencyObservers(
        for: firstChangedDependencyKey
      )
      staleObserverHints &+= staleCount
      refresh(pendingObserverArray: pendingDependencyObservers)
    }

    if !passCollectionBuckets.isEmpty {
      refreshCollectionBuckets(passCollectionBuckets, from: oldSnapshot, to: newSnapshot)
    }

    compactIfNeeded()
  }

  /// Refreshes the rows a collection change can affect.
  ///
  /// A value change inside a row refreshes that row only. A structural
  /// change lets the rows resolve their new positions once, together, and
  /// then refreshes the rows whose element changed or was removed.
  private func refreshCollectionBuckets(
    _ passCollectionBuckets: [AnyKeyPath: CollectionBucket],
    from oldSnapshot: Snapshot,
    to newSnapshot: Snapshot
  ) {
    // The collections that had rows when the pass began, from the copy taken
    // then. Its retirement marks and weak references follow the rows, so a
    // row that a callback of an earlier collection released is seen as gone.
    for (collection, bucket) in passCollectionBuckets {
      // As for a dependency bucket, the classification reads the collection
      // key path, which only live rows vouch for.
      if !Self.isLive(bucket.sentinel) {
        livenessSearches &+= 1
        switch Self.searchLiveRow(in: bucket.observersByElement) {
        case .none:
          staleObserverHints &+= removeReleasedCollectionBucket(collection)
          // Nothing of this collection is left to classify in this pass.
          classifiedCollections.append(collection)
          continue
        case .live(let elementID, let observerID, let retirement):
          if let retirement, let elementID,
            collectionBuckets[collection]?.observersByElement[elementID]?[observerID]?
              .retirement === retirement
          {
            collectionBuckets[collection]?.sentinel = retirement
          }
        }
      }
      let pendingObservers: ContiguousArray<any ProjectionObserver>
      var isStructural = false
      switch bucket.change(oldSnapshot, newSnapshot) {
      case .none:
        pendingObservers = []

      case .elements(let elementIDs):
        pendingObservers = collectCollectionObservers(in: collection, elementIDs: elementIDs)

      case .structure:
        isStructural = true
        // Moving a row does not change what it shows. Once positions are
        // resolved, only rows whose element changed or disappeared refresh.
        let affectedElementIDs = bucket.prepareStructuralRefresh(oldSnapshot, newSnapshot)
        pendingObservers = collectCollectionObservers(
          in: collection,
          elementIDs: affectedElementIDs
        )
      }
      // The rows' positions now describe `newSnapshot`, the collection that a
      // scope from a row callback below indexes as well.
      classifiedCollections.append(collection)
      refresh(pendingObserverArray: pendingObservers)
      if isStructural {
        bucket.structureDidChange()
      }
    }
  }

  private static func isLive(_ sentinel: ProjectionRetirement?) -> Bool {
    guard let sentinel else { return false }
    return !sentinel.isRetired
  }

  /// Looks for an observer that may still need a refresh.
  ///
  /// `observers` must be a copy, never the registry storage itself: an
  /// observer without a retirement mark is checked through its weak
  /// reference, which makes a strong one, and releasing that can run the
  /// observer's deinitializer.
  private static func searchLiveObserver(
    in observers: [ObjectIdentifier: WeakProjectionObserver],
    elementID: AnyHashable? = nil
  ) -> LiveObserverSearch {
    for (observerID, box) in observers where box.isLive {
      return .live(elementID: elementID, observerID: observerID, box.retirement)
    }
    return .none
  }

  /// ``searchLiveObserver(in:elementID:)`` over the rows of a collection.
  private static func searchLiveRow(
    in observersByElement: [AnyHashable: [ObjectIdentifier: WeakProjectionObserver]]
  ) -> LiveObserverSearch {
    for (elementID, observers) in observersByElement {
      let search = searchLiveObserver(in: observers, elementID: elementID)
      if case .live = search { return search }
    }
    return .none
  }

  private static func hasLiveObserver(_ bucket: DependencyBucket) -> Bool {
    if isLive(bucket.sentinel) { return true }
    if case .live = searchLiveObserver(in: bucket.observers) { return true }
    return false
  }

  private static func hasLiveRow(_ bucket: CollectionBucket) -> Bool {
    if isLive(bucket.sentinel) { return true }
    if case .live = searchLiveRow(in: bucket.observersByElement) { return true }
    return false
  }

  /// Removes the dependency buckets among `dependencyKeys` that still have no
  /// live observer, and returns how many observer entries that pruned.
  private func removeReleasedDependencyBuckets(
    _ dependencyKeys: [ProjectionDependencyKey]
  ) -> Int {
    var prunedCount = 0
    for dependencyKey in dependencyKeys {
      // Read the storage again: a callback of this pass can have registered
      // an observer in the bucket since the pass copied it.
      guard let bucket = dependencyBuckets[dependencyKey], !Self.hasLiveObserver(bucket)
      else { continue }
      dependencyBuckets.removeValue(forKey: dependencyKey)
      for observerID in bucket.observers.keys {
        forgetDependencyKey(dependencyKey, for: observerID)
      }
      prunedCount += bucket.observers.count
    }
    prunedObservers &+= UInt64(prunedCount)
    return prunedCount
  }

  /// Removes a collection bucket that still has no live row, and returns how
  /// many row entries that pruned.
  private func removeReleasedCollectionBucket(_ collection: AnyKeyPath) -> Int {
    guard let bucket = collectionBuckets[collection], !Self.hasLiveRow(bucket)
    else { return 0 }
    collectionBuckets.removeValue(forKey: collection)
    var prunedCount = 0
    for observers in bucket.observersByElement.values {
      for observerID in observers.keys {
        collectionMembershipByObserver.removeValue(forKey: observerID)
        prunedCount += 1
      }
    }
    prunedObservers &+= UInt64(prunedCount)
    return prunedCount
  }

  /// Strong references to the live rows of a collection, for the given
  /// elements or for all of them, pruning rows that were released.
  private func collectCollectionObservers(
    in collection: AnyKeyPath,
    elementIDs: [AnyHashable]?
  ) -> ContiguousArray<any ProjectionObserver> {
    guard var bucket = collectionBuckets[collection] else { return [] }
    var pendingObservers: ContiguousArray<any ProjectionObserver> = []
    var staleObservers: [(elementID: AnyHashable, observerID: ObjectIdentifier)] = []

    func collect(_ elementID: AnyHashable) {
      guard let observers = bucket.observersByElement[elementID] else { return }
      for (observerID, box) in observers {
        if let observer = box.liveObserver {
          pendingObservers.append(observer)
        } else {
          staleObservers.append((elementID, observerID))
        }
      }
    }

    if let elementIDs {
      for elementID in elementIDs {
        collect(elementID)
      }
    } else {
      for elementID in bucket.observersByElement.keys {
        collect(elementID)
      }
    }

    guard !staleObservers.isEmpty else { return pendingObservers }
    for stale in staleObservers {
      guard
        let removed = bucket.observersByElement[stale.elementID]?
          .removeValue(forKey: stale.observerID)
      else { continue }
      if let retirement = removed.retirement, bucket.sentinel === retirement {
        bucket.sentinel = nil
      }
      if bucket.observersByElement[stale.elementID]?.isEmpty == true {
        bucket.observersByElement.removeValue(forKey: stale.elementID)
      }
      collectionMembershipByObserver.removeValue(forKey: stale.observerID)
      prunedObservers &+= 1
    }
    staleObserverHints &+= staleObservers.count
    if bucket.observersByElement.isEmpty {
      collectionBuckets.removeValue(forKey: collection)
    } else {
      collectionBuckets[collection] = bucket
    }
    return pendingObservers
  }

  package func pruneAllObservers() {
    let bucketPrunedCount = dependencyBuckets.reduce(0) { partialResult, entry in
      partialResult + entry.value.observers.count
    }
    prunedObservers &+= UInt64(
      alwaysObservers.count + bucketPrunedCount + collectionMembershipByObserver.count
    )
    alwaysObservers.removeAll(keepingCapacity: true)
    dependencyBuckets.removeAll(keepingCapacity: true)
    dependencyKeysByObserver.removeAll(keepingCapacity: true)
    collectionBuckets.removeAll(keepingCapacity: true)
    collectionMembershipByObserver.removeAll(keepingCapacity: true)
    staleObserverHints = 0
    registrationsSinceCompaction = 0
    entriesAfterCompaction = 0
  }

  /// The observers the registry still serves: a retired one is not counted,
  /// although its entry stays until a pass or maintenance prunes it.
  private var registeredObserverCount: Int {
    var ids = Set<ObjectIdentifier>()
    func insert(_ observers: [ObjectIdentifier: WeakProjectionObserver]) {
      for (observerID, box) in observers where box.retirement?.isRetired != true {
        ids.insert(observerID)
      }
    }
    insert(alwaysObservers)
    for bucket in dependencyBuckets.values {
      insert(bucket.observers)
    }
    for bucket in collectionBuckets.values {
      for observers in bucket.observersByElement.values {
        insert(observers)
      }
    }
    return ids.count
  }

  /// Refreshes always-refresh observers and prunes released ones.
  ///
  /// Storage is never accessed while a callback runs or while a strong
  /// observer reference is released: a callback may register another
  /// projection, and releasing the last reference runs the observer's
  /// deinitializer. Either would overlap an in-progress access to the storage.
  @discardableResult
  private func refreshAlwaysObservers() -> Int {
    guard !alwaysObservers.isEmpty else { return 0 }
    var liveObservers: ContiguousArray<any ProjectionObserver> = []
    var staleObserverIDs: [ObjectIdentifier] = []
    do {
      let snapshot = alwaysObservers
      liveObservers.reserveCapacity(snapshot.count)
      for (observerID, box) in snapshot {
        if let observer = box.liveObserver {
          liveObservers.append(observer)
        } else {
          staleObserverIDs.append(observerID)
        }
      }
    }

    for observer in liveObservers {
      evaluatedObservers &+= 1
      if observer.refreshFromParentStore() {
        refreshedObservers &+= 1
      }
    }

    for observerID in staleObserverIDs {
      // A callback can register a new object at a recycled address.
      guard let box = alwaysObservers[observerID], box.liveObserver == nil else { continue }
      alwaysObservers.removeValue(forKey: observerID)
      prunedObservers &+= 1
    }

    return staleObserverIDs.count
  }

  private func refresh(pendingObservers: [ObjectIdentifier: any ProjectionObserver]) {
    for observer in pendingObservers.values {
      evaluatedObservers &+= 1
      if observer.refreshFromParentStore() {
        refreshedObservers &+= 1
      }
    }
  }

  private func refresh(
    pendingObserverArray: ContiguousArray<any ProjectionObserver>
  ) {
    for observer in pendingObserverArray {
      evaluatedObservers &+= 1
      if observer.refreshFromParentStore() {
        refreshedObservers &+= 1
      }
    }
  }

  private func collectDependencyObservers(
    for dependencyKey: ProjectionDependencyKey
  ) -> (ContiguousArray<any ProjectionObserver>, Int) {
    guard var bucket = dependencyBuckets[dependencyKey] else { return ([], 0) }

    var pendingObservers: ContiguousArray<any ProjectionObserver> = []
    pendingObservers.reserveCapacity(bucket.observers.count)
    var staleObserverIDs: [ObjectIdentifier]?

    for (observerID, box) in bucket.observers {
      guard let observer = box.liveObserver else {
        if staleObserverIDs == nil {
          staleObserverIDs = []
        }
        staleObserverIDs?.append(observerID)
        continue
      }
      pendingObservers.append(observer)
    }

    guard let staleObserverIDs else { return (pendingObservers, 0) }

    for observerID in staleObserverIDs {
      let removed = bucket.observers.removeValue(forKey: observerID)
      if let retirement = removed?.retirement, bucket.sentinel === retirement {
        bucket.sentinel = nil
      }
      forgetDependencyKey(dependencyKey, for: observerID)
    }
    prunedObservers &+= UInt64(staleObserverIDs.count)

    // Finish pruning the copied bucket before invoking any observer callback.
    // A callback may register another observer in this bucket, so no copy may
    // be written back after `pendingObservers` leaves this method.
    if bucket.observers.isEmpty {
      dependencyBuckets.removeValue(forKey: dependencyKey)
    } else {
      dependencyBuckets[dependencyKey] = bucket
    }

    return (pendingObservers, staleObserverIDs.count)
  }

  private func collectDependencyObservers(
    for dependencyKeys: [ProjectionDependencyKey]
  ) -> ([ObjectIdentifier: any ProjectionObserver], Int) {
    var pendingObservers: [ObjectIdentifier: any ProjectionObserver] = [:]
    var staleObserversByDependency: [ProjectionDependencyKey: [ObjectIdentifier]] = [:]

    for dependencyKey in dependencyKeys {
      guard let bucket = dependencyBuckets[dependencyKey] else { continue }
      for (observerID, box) in bucket.observers {
        guard let observer = box.liveObserver else {
          staleObserversByDependency[dependencyKey, default: []].append(observerID)
          continue
        }
        pendingObservers[observerID] = observer
      }
    }

    var staleObserverCount = 0
    for (dependencyKey, staleObserverIDs) in staleObserversByDependency {
      staleObserverCount += staleObserverIDs.count
      removeObservers(staleObserverIDs, fromDependencyBucket: dependencyKey)
    }

    return (pendingObservers, staleObserverCount)
  }

  private func removeObserver(_ observerID: ObjectIdentifier) {
    alwaysObservers.removeValue(forKey: observerID)

    if let membership = collectionMembershipByObserver.removeValue(forKey: observerID) {
      // In place, for the same reason as the dependency buckets below. A
      // sentinel never answers for an observer that left its bucket.
      let collection = membership.collection
      let elementID = membership.elementID
      let removed = collectionBuckets[collection]?.observersByElement[elementID]?
        .removeValue(forKey: observerID)
      if let retirement = removed?.retirement,
        collectionBuckets[collection]?.sentinel === retirement
      {
        collectionBuckets[collection]?.sentinel = nil
      }
      if collectionBuckets[collection]?.observersByElement[elementID]?.isEmpty == true {
        collectionBuckets[collection]?.observersByElement.removeValue(forKey: elementID)
      }
      if collectionBuckets[collection]?.observersByElement.isEmpty == true {
        collectionBuckets.removeValue(forKey: collection)
      }
    }

    guard let dependencyKeys = dependencyKeysByObserver.removeValue(forKey: observerID) else {
      return
    }
    for dependencyKey in dependencyKeys {
      // Mutate the bucket where it is stored. Copying it out first makes its
      // observer table shared, so removing one observer would copy the whole
      // table: removing N observers of one dependency would cost O(N²).
      let removed = dependencyBuckets[dependencyKey]?.observers.removeValue(forKey: observerID)
      if let retirement = removed?.retirement,
        dependencyBuckets[dependencyKey]?.sentinel === retirement
      {
        dependencyBuckets[dependencyKey]?.sentinel = nil
      }
      if dependencyBuckets[dependencyKey]?.observers.isEmpty == true {
        dependencyBuckets.removeValue(forKey: dependencyKey)
      }
    }
  }

  private func forgetDependencyKey(
    _ dependencyKey: ProjectionDependencyKey,
    for observerID: ObjectIdentifier
  ) {
    guard var dependencyKeys = dependencyKeysByObserver[observerID] else { return }
    dependencyKeys.removeAll { $0 == dependencyKey }
    dependencyKeysByObserver[observerID] = dependencyKeys.isEmpty ? nil : dependencyKeys
  }

  private func removeObservers(
    _ observerIDs: [ObjectIdentifier],
    fromDependencyBucket dependencyKey: ProjectionDependencyKey
  ) {
    guard var bucket = dependencyBuckets[dependencyKey] else { return }

    for observerID in observerIDs {
      if let removed = bucket.observers.removeValue(forKey: observerID) {
        if let retirement = removed.retirement, bucket.sentinel === retirement {
          bucket.sentinel = nil
        }
        prunedObservers &+= 1
        forgetDependencyKey(dependencyKey, for: observerID)
      }
    }

    if bucket.observers.isEmpty {
      dependencyBuckets.removeValue(forKey: dependencyKey)
    } else {
      dependencyBuckets[dependencyKey] = bucket
    }
  }

  private func registerDependency(
    _ observerID: ObjectIdentifier,
    weakObserver: WeakProjectionObserver,
    dependencyKey: ProjectionDependencyKey,
    hasChanged: @escaping (Snapshot, Snapshot) -> Bool
  ) {
    // Every dependency key routes through a bucket so its `hasChanged`
    // predicate is honored. The first registrant's predicate serves the whole
    // bucket, which is sound because a `ProjectionDependencyKey` determines
    // its predicate: key-path buckets compare values, and always-refresh and
    // memoized selectors use separate cases even when they originate at one
    // dynamic call site. Collection rows live in `collectionBuckets`.
    dependencyBuckets[
      dependencyKey,
      default: DependencyBucket(observers: [:], hasChanged: hasChanged)
    ].observers[observerID] = weakObserver
    if let retirement = weakObserver.retirement,
      dependencyBuckets[dependencyKey]?.sentinel?.isRetired ?? true
    {
      dependencyBuckets[dependencyKey]?.sentinel = retirement
    }
    dependencyKeysByObserver[observerID, default: []].append(dependencyKey)
  }

  private func compactIfNeeded() {
    let shouldCompactForStaleObservers = staleObserverHints >= compactionDeadObserverThreshold
    let shouldCompactForPeriodicMaintenance =
      periodicCompactionInterval > 0 && refreshPassCount.isMultiple(of: periodicCompactionInterval)

    guard shouldCompactForStaleObservers || shouldCompactForPeriodicMaintenance else { return }

    compactDeadObservers()
  }

  private func compactDeadObservers() {
    compactionPassCount &+= 1
    alwaysObservers = compacted(alwaysObservers, dependencyKey: nil)
    for (dependencyKey, bucket) in dependencyBuckets {
      let liveObservers = compacted(bucket.observers, dependencyKey: dependencyKey)
      guard liveObservers.count != bucket.observers.count else { continue }
      if liveObservers.isEmpty {
        dependencyBuckets.removeValue(forKey: dependencyKey)
      } else {
        // The sentinel stays only while its observer does.
        let sentinel = bucket.sentinel.flatMap { sentinel in
          liveObservers.values.contains { $0.retirement === sentinel } ? sentinel : nil
        }
        dependencyBuckets[dependencyKey] = DependencyBucket(
          observers: liveObservers,
          hasChanged: bucket.hasChanged,
          sentinel: sentinel
        )
      }
    }
    for collection in Array(collectionBuckets.keys) {
      // Collecting every row prunes the released ones as a side effect; the
      // strong references it returns are dropped after the registry storage
      // is no longer being accessed.
      _ = collectCollectionObservers(in: collection, elementIDs: nil)
    }
    staleObserverHints = 0
    registrationsSinceCompaction = 0
    entriesAfterCompaction = UInt64(
      dependencyBuckets.values.reduce(alwaysObservers.count) { $0 + $1.observers.count }
        + collectionMembershipByObserver.count
    )
  }

  /// Returns the live subset of a detached observer snapshot: without the
  /// observers that were released or retired. The snapshot is a value copy,
  /// so no registry storage is accessed while weak references are loaded.
  private func compacted(
    _ observers: [ObjectIdentifier: WeakProjectionObserver],
    dependencyKey: ProjectionDependencyKey?
  ) -> [ObjectIdentifier: WeakProjectionObserver] {
    var liveObservers = observers
    for (observerID, box) in observers where box.liveObserver == nil {
      liveObservers.removeValue(forKey: observerID)
      prunedObservers &+= 1
      if let dependencyKey {
        forgetDependencyKey(dependencyKey, for: observerID)
      }
    }
    return liveObservers
  }
}
