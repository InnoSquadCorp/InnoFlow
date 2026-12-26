// MARK: - StoreCaches.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Observation

private let singleScopeCachePeriodicCompactionIntervalDefault: UInt64 = 64

package struct SingleScopeCallsite: Hashable {
  package let fileID: String
  package let line: UInt
  package let column: UInt
}

package struct SingleScopeCacheKey: Hashable {
  package let callsite: SingleScopeCallsite
  package let stateKeyPath: AnyKeyPath
  package let childStateType: ObjectIdentifier
  package let childActionType: ObjectIdentifier
}

package struct CollectionScopeCacheSignature: Equatable {
  package let childStateType: ObjectIdentifier
  package let childActionType: ObjectIdentifier
  package let actionPathIdentity: ActionPathIdentity
}

package struct SelectionCallsite: Hashable, Equatable {
  package let fileID: String
  package let line: UInt
  package let column: UInt
}

package enum SelectionSignature: Hashable {
  case keyPath(AnyKeyPath)
  case singleDependency(AnyKeyPath)
  case dependencies([AnyKeyPath])
  /// Closure-only selection (no declared keypath dependencies). `memoized`
  /// reflects whether the cached observer compares snapshots before rerunning
  /// the selector — false maps to "always refresh", true to memoization. The
  /// boolean is part of the cache key so two `select(memoize:)` callsites
  /// with opposite memoize settings cannot collide on the same cache slot.
  case closureSelector(memoized: Bool)
}

package struct SelectionCacheKey: Hashable {
  package let callsite: SelectionCallsite
  package let signature: SelectionSignature
  package let semanticID: String?
  package let valueType: ObjectIdentifier?

  package init(
    callsite: SelectionCallsite,
    signature: SelectionSignature,
    semanticID: String?,
    valueType: ObjectIdentifier? = nil
  ) {
    self.callsite = callsite
    self.signature = signature
    self.semanticID = semanticID
    self.valueType = valueType
  }

  package func forValueType<Value>(_ type: Value.Type) -> Self {
    .init(
      callsite: callsite,
      signature: signature,
      semanticID: semanticID,
      valueType: ObjectIdentifier(type)
    )
  }
}

@MainActor
package final class SingleScopeCacheEntry {
  package weak var scope: AnyObject?

  package init(scope: AnyObject) {
    self.scope = scope
  }
}

/// Weakly caches live single-state projections by call site and projection
/// signature. The action-path token is retained strongly so manual reference
/// identity cannot collide through allocator address reuse after the caller
/// releases a path; generated tokens may compare by their stable macro key.
/// Matching buckets prune on every access; periodic cross-bucket maintenance
/// bounds dead metadata from signatures that are no longer requested.
@MainActor
package final class SingleScopeCache {
  private var entries: [SingleScopeCacheKey: [ActionPathIdentity: SingleScopeCacheEntry]] = [:]
  private let periodicCompactionInterval: UInt64
  private var accessCount: UInt64 = 0

  package init() {
    self.periodicCompactionInterval = singleScopeCachePeriodicCompactionIntervalDefault
  }

  package func cached<ParentReducer: Reducer, ChildState: Equatable, ChildAction>(
    for key: SingleScopeCacheKey,
    actionPathIdentity: ActionPathIdentity
  ) -> ScopedStore<ParentReducer, ChildState, ChildAction>? {
    compactIfNeeded()
    var bucket = prunedBucket(for: key)
    guard let entry = bucket[actionPathIdentity] else { return nil }

    guard
      let scope = entry.scope
        as? ScopedStore<ParentReducer, ChildState, ChildAction>
    else {
      bucket.removeValue(forKey: actionPathIdentity)
      update(bucket, for: key)
      return nil
    }

    return scope
  }

  package func store<ParentReducer: Reducer, ChildState: Equatable, ChildAction>(
    _ scope: ScopedStore<ParentReducer, ChildState, ChildAction>,
    for key: SingleScopeCacheKey,
    actionPathIdentity: ActionPathIdentity
  ) {
    var bucket = prunedBucket(for: key)
    bucket[actionPathIdentity] = .init(scope: scope)
    entries[key] = bucket
  }

  private func compactIfNeeded() {
    accessCount &+= 1
    guard accessCount.isMultiple(of: periodicCompactionInterval) else { return }

    for key in Array(entries.keys) {
      _ = prunedBucket(for: key)
    }
  }

  private func prunedBucket(
    for key: SingleScopeCacheKey
  ) -> [ActionPathIdentity: SingleScopeCacheEntry] {
    guard var bucket = entries[key] else { return [:] }
    guard bucket.values.contains(where: { $0.scope == nil }) else {
      return bucket
    }

    bucket = bucket.filter { $0.value.scope != nil }
    update(bucket, for: key)
    return bucket
  }

  private func update(
    _ bucket: [ActionPathIdentity: SingleScopeCacheEntry],
    for key: SingleScopeCacheKey
  ) {
    if bucket.isEmpty {
      entries.removeValue(forKey: key)
    } else {
      entries[key] = bucket
    }
  }
}

@MainActor
package final class CollectionScopeOffsetBox {
  /// Offset recorded for an element that the indexed collection does not
  /// contain. Valid only while the box's revision is the bucket's revision.
  package static let absent = -1

  package var offset: Int
  package var revision: UInt64

  package init(offset: Int, revision: UInt64 = 0) {
    self.offset = offset
    self.revision = revision
  }
}

/// Notifies the readers of a collection scope when the rows it returns
/// change: when a refresh pass classifies a structural change of the
/// collection (its ids, their order or their number). A change of an
/// element's value reaches only that element's row and notifies no reader of
/// the scope. The signal reads no state. ``CollectionScopeCache`` detaches it
/// from its collection when it notifies, so it lives only while a reader can
/// still be waiting for it.
@MainActor
package final class CollectionStructureSignal: Observable {
  private let registrar = ObservationRegistrar()
  package private(set) var revision: UInt64 = 0

  package init() {}

  /// Records an Observation access that ``structureDidChange()`` invalidates.
  package func recordAccess() {
    registrar.access(self, keyPath: \.revision)
  }

  package func structureDidChange() {
    registrar.withMutation(of: self, keyPath: \.revision) {
      revision &+= 1
    }
  }
}

/// The rows a scope call returned, and the indexing revision of their family
/// they describe.
@MainActor
package final class CollectionScopeRows<Row: AnyObject> {
  package let indexRevision: UInt64
  package let rows: [Row]

  package init(indexRevision: UInt64, rows: [Row]) {
    self.indexRevision = indexRevision
    self.rows = rows
  }
}

/// Per-collection cache for stable row projections and their latest fast-path offsets.
///
/// Every indexing — a scope call or a structural refresh — starts a revision
/// and leaves each box at that revision: an element of the indexed
/// collection at the offset of its id's first occurrence, any other box
/// marked ``CollectionScopeOffsetBox/absent``.
@MainActor
package final class CollectionScopeCacheBucket {
  package let signature: CollectionScopeCacheSignature
  package var storesByID: [AnyHashable: AnyObject] = [:]
  /// The rows the last scope call of this family returned, as a
  /// ``CollectionScopeRows``: still the collection's rows, in order, while
  /// no indexing started a revision after it.
  package var scopedRows: AnyObject?
  package private(set) var offsetsByID: [AnyHashable: CollectionScopeOffsetBox] = [:]
  package private(set) var revision: UInt64 = 0
  /// Whether the current revision indexed a collection that the projection
  /// registry has not classified yet: a scope that ran after a reduction and
  /// before the refresh pass compared that collection with the one before
  /// the reduction. The boxes then hold positions in the reduced collection,
  /// not in the pass's previous one.
  package private(set) var isIndexedAheadOfRegistry = false
  private var indexedElementCount = 0
  /// Elements that a row family this one replaced had indexed and this one
  /// has no row for. A row of the replaced family can still be alive — the
  /// collection may be scoped with another action path between a reduction
  /// and the registry's refresh — and only this family is reindexed, so the
  /// next structural change reports these elements for the registry to
  /// refresh, which deactivates such a row when its element is gone.
  package private(set) var supersededElementIDs: Set<AnyHashable> = []

  package init(signature: CollectionScopeCacheSignature) {
    self.signature = signature
  }

  /// Starts the revision a scope call indexes the store's current
  /// collection under. `aheadOfRegistry` says that the registry has yet to
  /// compare that collection with its previous snapshot.
  package func beginIndexing(aheadOfRegistry: Bool) {
    revision &+= 1
    indexedElementCount = 0
    isIndexedAheadOfRegistry = aheadOfRegistry
  }

  /// Records `offset` as the position of `elementID` in the collection being
  /// indexed and returns the element's box. A duplicate id keeps the offset
  /// of its first occurrence, which is the element its row resolves.
  package func index(_ elementID: AnyHashable, at offset: Int) -> CollectionScopeOffsetBox {
    guard let offsetBox = offsetsByID[elementID] else {
      let offsetBox = CollectionScopeOffsetBox(offset: offset, revision: revision)
      offsetsByID[elementID] = offsetBox
      indexedElementCount += 1
      return offsetBox
    }
    if offsetBox.revision != revision {
      offsetBox.offset = offset
      offsetBox.revision = revision
      indexedElementCount += 1
    }
    return offsetBox
  }

  /// Marks every element the current revision did not index as absent, so
  /// a row whose element is gone resolves `nil` without scanning the
  /// collection.
  ///
  /// The box and its row stay cached: the registry deactivates the row when
  /// it refreshes it, and deactivation removes both.
  package func markUnindexedElementsAbsent() {
    guard indexedElementCount < offsetsByID.count else { return }
    for offsetBox in offsetsByID.values where offsetBox.revision != revision {
      offsetBox.offset = CollectionScopeOffsetBox.absent
      offsetBox.revision = revision
    }
  }

  /// Takes over the elements `replaced` indexed that this family has no row
  /// for, so the next structural change can report them.
  package func adoptElements(of replaced: CollectionScopeCacheBucket) {
    var elementIDs = replaced.supersededElementIDs
    elementIDs.formUnion(replaced.offsetsByID.keys)
    elementIDs.subtract(offsetsByID.keys)
    supersededElementIDs.formUnion(elementIDs)
  }

  package func removeStore(_ store: AnyObject, for id: AnyHashable) {
    guard let cachedStore = storesByID[id], cachedStore === store else { return }
    storesByID.removeValue(forKey: id)
    offsetsByID.removeValue(forKey: id)
  }

  /// Records the current offset of every row that still has an element and
  /// returns the elements whose rows can observe a difference: elements that
  /// changed value and elements that are gone.
  ///
  /// Starts a new revision. Every state change reaches the projection
  /// registry before any row resolves its element, and only a structural
  /// change can add or remove an element, so a box indexed by the current
  /// revision stays valid until the next structural change indexes again.
  /// Returns `nil` when the collection exposes no contiguous storage and
  /// every row has to be refreshed.
  package func reindex<CollectionState: Collection>(
    from previousCollection: CollectionState,
    to nextCollection: CollectionState
  ) -> [AnyHashable]?
  where CollectionState.Element: Equatable & Identifiable {
    // The boxes hold positions in `previousCollection` unless a scope
    // indexed the reduced collection before this pass classified it.
    let boxesIndexPreviousCollection = !isIndexedAheadOfRegistry
    isIndexedAheadOfRegistry = false
    let previousRevision = revision
    revision &+= 1
    // The rows a scope returned are no longer the collection's rows, and
    // keeping them would keep the rows of removed elements alive. This runs
    // before the pass refreshes a row, so a scope from a row's callback
    // indexes the collection again.
    scopedRows = nil
    // Reported once: a row of the replaced family that is still alive is
    // refreshed by this pass, and every later change reaches it through this
    // family's own rows.
    let supersededElementIDs = self.supersededElementIDs
    self.supersededElementIDs.removeAll()
    guard !offsetsByID.isEmpty || !supersededElementIDs.isEmpty else { return [] }

    let affected = previousCollection.withContiguousStorageIfAvailable { previous in
      nextCollection.withContiguousStorageIfAvailable { next -> [AnyHashable] in
        // A row shows the first occurrence of its id in the previous
        // collection. Boxes indexed ahead of this pass hold positions in
        // `next`, so those occurrences are looked up instead.
        let previousFirstOffsets =
          boxesIndexPreviousCollection ? nil : firstOffsetsOfIndexedElements(in: previous)
        var affectedElementIDs = Array(supersededElementIDs)
        for offset in 0..<next.count {
          let element = next[offset]
          let elementID = AnyHashable(element.id)
          // A later duplicate of an id keeps the first occurrence's offset,
          // which is the element its row resolves.
          guard let offsetBox = offsetsByID[elementID], offsetBox.revision != revision
          else { continue }

          let previousOffset: Int?
          if let previousFirstOffsets {
            previousOffset = previousFirstOffsets[elementID]
          } else if offsetBox.revision == previousRevision, offsetBox.offset >= 0,
            offsetBox.offset < previous.count
          {
            previousOffset = offsetBox.offset
          } else {
            previousOffset = nil
          }
          // Identical bytes are the same element. An element without a
          // previous occurrence is reported: a row created for it already
          // shows it, and refreshing that row changes nothing.
          let isUnchanged =
            previousOffset.map { previousOffset in
              projectionElementsAreBitwiseEqual(previous, previousOffset, next, offset)
                || (previous[previousOffset].id == element.id
                  && previous[previousOffset] == element)
            } ?? false
          if !isUnchanged {
            affectedElementIDs.append(elementID)
          }
          offsetBox.offset = offset
          offsetBox.revision = revision
        }
        for (elementID, offsetBox) in offsetsByID where offsetBox.revision != revision {
          // The element is gone. Record that for this revision so its row
          // deactivates without scanning the collection for it.
          offsetBox.offset = CollectionScopeOffsetBox.absent
          offsetBox.revision = revision
          affectedElementIDs.append(elementID)
        }
        return affectedElementIDs
      }
    }
    if case .some(.some(let affectedElementIDs)) = affected {
      return affectedElementIDs
    }

    for (offset, element) in nextCollection.enumerated() {
      guard let offsetBox = offsetsByID[AnyHashable(element.id)], offsetBox.revision != revision
      else { continue }
      offsetBox.offset = offset
      offsetBox.revision = revision
    }
    for offsetBox in offsetsByID.values where offsetBox.revision != revision {
      offsetBox.offset = CollectionScopeOffsetBox.absent
      offsetBox.revision = revision
    }
    return nil
  }

  /// The offset of the first occurrence of every indexed id in `collection`.
  private func firstOffsetsOfIndexedElements<Element: Identifiable>(
    in collection: UnsafeBufferPointer<Element>
  ) -> [AnyHashable: Int] {
    var offsets: [AnyHashable: Int] = [:]
    offsets.reserveCapacity(offsetsByID.count)
    for offset in 0..<collection.count {
      let elementID = AnyHashable(collection[offset].id)
      guard offsetsByID[elementID] != nil, offsets[elementID] == nil else { continue }
      offsets[elementID] = offset
    }
    return offsets
  }
}

/// Whether two stored elements have identical bytes.
///
/// Identical bytes mean identical stored properties and identical references
/// to any out-of-line storage, so the elements are the same value and a row
/// showing one cannot observe a difference from the other. The check is only
/// ever used to skip work: elements that differ in bytes are still compared
/// with `==`, which also covers padding that happens to differ. The one
/// deliberate consequence is for irreflexive values such as a `Double` NaN:
/// an element that did not change is treated as unchanged even though `==`
/// would call it different from itself.
package func projectionElementsAreBitwiseEqual<Element>(
  _ lhs: UnsafeBufferPointer<Element>,
  _ lhsOffset: Int,
  _ rhs: UnsafeBufferPointer<Element>,
  _ rhsOffset: Int
) -> Bool {
  let size = MemoryLayout<Element>.size
  guard size > 0 else { return true }
  guard let lhsBase = lhs.baseAddress, let rhsBase = rhs.baseAddress else { return false }
  return memcmp(
    UnsafeRawPointer(lhsBase + lhsOffset),
    UnsafeRawPointer(rhsBase + rhsOffset),
    size
  ) == 0
}

/// CollectionScopeCache pins one active projection signature to each
/// collection key path while retaining stable scoped-store identities for list
/// rendering.
///
/// Invariants:
/// - a matching signature reuses the complete row family
/// - changing the child types or action-path identity replaces it
/// - `storesByID` and `offsetsByID` are pruned to currently live collection ids
/// - a row deactivation evicts its matching cache entry during the same parent refresh
/// - a key path keeps an entry only while it has a row or a reader waiting
///   for a structural change: a family is dropped with its last row, and a
///   structure signal when it notifies. A store can scope collections at
///   ever new key paths — one per section through an identity subscript —
///   and each stops costing memory once it has no row.
/// - a key path whose family another signature replaced is shared from then
///   until its family is dropped: its readers depend on the owner's state,
///   because the rows a reader did not keep are released with the replaced
///   family and report nothing more
@MainActor
package final class CollectionScopeCache {
  private var buckets: [AnyKeyPath: CollectionScopeCacheBucket] = [:]
  private var structureSignals: [AnyKeyPath: CollectionStructureSignal] = [:]
  /// The key paths scoped through more than one signature; see
  /// ``isShared(_:)``.
  private var sharedKeyPaths: Set<AnyKeyPath> = []
  /// The structure signals of key paths that became shared since the owner's
  /// last refresh. Their readers recorded only the structure and may have
  /// lost their rows, so the next refresh notifies them once.
  private var replacedFamilySignals: [CollectionStructureSignal] = []

  /// The structure signal of a collection key path, created by a scope that
  /// returns rows and shared by every family of the key path, so a reader of
  /// one family is notified after another replaced it.
  package func structureSignal(for keyPath: AnyKeyPath) -> CollectionStructureSignal {
    if let signal = structureSignals[keyPath] { return signal }
    let signal = CollectionStructureSignal()
    structureSignals[keyPath] = signal
    return signal
  }

  /// Notifies the readers of a key path's scope that its rows changed.
  ///
  /// The signal is detached before it notifies. Every reader that recorded
  /// it is notified now, and a notification ends that reader's tracking, so
  /// nothing can still wait for it; a reader that scopes the collection
  /// again while it is notified records the next signal instead of this
  /// one, which no change would notify again.
  package func structureDidChange(for keyPath: AnyKeyPath) {
    structureSignals.removeValue(forKey: keyPath)?.structureDidChange()
  }

  /// How many row families and structure signals the cache holds.
  package var entryCounts: (families: Int, structureSignals: Int) {
    (buckets.count, structureSignals.count)
  }

  /// How many key paths the cache holds as shared.
  package var sharedKeyPathCount: Int {
    sharedKeyPaths.count
  }

  /// Whether a family of another signature replaced the family of `keyPath`
  /// while it had rows, and the key path has had a family ever since.
  ///
  /// The cache keeps one family for a key path. A reader of a scope with
  /// rows depends on the collection's structure alone only because the rows
  /// report their elements' values and the cache retains them. A scope
  /// through another action path or child type replaces the family, and the
  /// rows a reader did not keep are released without a notification. While
  /// that can happen, a reader of the key path depends on the owner's state.
  package func isShared(_ keyPath: AnyKeyPath) -> Bool {
    sharedKeyPaths.contains(keyPath)
  }

  /// Notifies the readers whose family was replaced since the last refresh.
  ///
  /// They are notified here, after the reduction that can first have changed
  /// a value they read, not while the scope call that replaced their family
  /// runs: that call is usually part of another reader's evaluation. Each is
  /// notified once; when it scopes the collection again it finds the key
  /// path shared and depends on the owner's state.
  package func ownerDidRefresh() {
    guard !replacedFamilySignals.isEmpty else { return }
    let signals = replacedFamilySignals
    replacedFamilySignals = []
    for signal in signals {
      signal.structureDidChange()
    }
  }

  package init() {}

  package func bucket(
    for keyPath: AnyKeyPath,
    signature: CollectionScopeCacheSignature
  ) -> CollectionScopeCacheBucket {
    guard let bucket = buckets[keyPath], bucket.signature == signature else {
      return .init(signature: signature)
    }

    return bucket
  }

  /// Makes `bucket` the row family of `keyPath` when it has a row.
  ///
  /// A family without rows — the scope of an empty collection — is not kept,
  /// and replaces no family: a family that still holds rows of removed
  /// elements, which a scope between a reduction and the registry's refresh
  /// can find, stays active so that refresh deactivates them.
  package func store(_ bucket: CollectionScopeCacheBucket, for keyPath: AnyKeyPath) {
    guard !bucket.storesByID.isEmpty else {
      if buckets[keyPath] === bucket {
        removeFamily(for: keyPath)
      }
      return
    }
    if let replaced = buckets[keyPath], replaced !== bucket {
      bucket.adoptElements(of: replaced)
      familyWasReplaced(for: keyPath)
    }
    buckets[keyPath] = bucket
  }

  /// Marks `keyPath` shared when a family replaces another for the first
  /// time since the key path had no family.
  ///
  /// The readers that recorded its structure signal are owed one
  /// notification, at the owner's next refresh. The signal is detached now,
  /// so no later reader records it: a reader of a shared key path records
  /// the owner's state instead. Later replacements notify no one, which
  /// keeps two readers with different action paths from invalidating each
  /// other for ever.
  private func familyWasReplaced(for keyPath: AnyKeyPath) {
    guard sharedKeyPaths.insert(keyPath).inserted else { return }
    if let signal = structureSignals.removeValue(forKey: keyPath) {
      replacedFamilySignals.append(signal)
    }
  }

  private func removeFamily(for keyPath: AnyKeyPath) {
    buckets.removeValue(forKey: keyPath)
    sharedKeyPaths.remove(keyPath)
  }

  /// Removes a deactivated row from its family, and the family from the
  /// cache with its last row.
  ///
  /// Rows deactivate while the registry refreshes them, after it reindexed
  /// the family for the change that removed their elements, so the family
  /// owes no later refresh anything. A row of a family another replaced can
  /// outlive the active family; the registry then refreshes every row of the
  /// collection at the next structural change.
  package func removeRow(
    _ store: AnyObject,
    for id: AnyHashable,
    from bucket: CollectionScopeCacheBucket,
    keyPath: AnyKeyPath
  ) {
    bucket.removeStore(store, for: id)
    if bucket.storesByID.isEmpty, buckets[keyPath] === bucket {
      removeFamily(for: keyPath)
    }
  }

  /// The row family currently cached for a collection key path, if any.
  package func activeBucket(for keyPath: AnyKeyPath) -> CollectionScopeCacheBucket? {
    buckets[keyPath]
  }
}

@MainActor
package final class SelectionCacheEntry {
  package let key: SelectionCacheKey
  package let valueType: Any.Type
  private var strongSelection: AnyObject?
  private weak var weakSelection: AnyObject?

  package var selection: AnyObject? { weakSelection }

  /// The selection while this entry keeps it alive for a read.
  package var retainedSelection: AnyObject? { strongSelection }

  package init(
    key: SelectionCacheKey,
    valueType: Any.Type,
    selection: AnyObject
  ) {
    self.key = key
    self.valueType = valueType
    self.weakSelection = selection
  }

  /// Keeps the selection alive on behalf of a tracked read that has not been
  /// notified yet.
  package func retainSelection() {
    strongSelection = weakSelection
  }

  package func releaseSelection() {
    strongSelection = nil
  }
}

/// The refresh passes of an owner between two sweeps of the key-path
/// selections it retains for a read (see ``SelectionCache/ownerDidRefresh()``).
package let selectionQuietSweepInterval: UInt64 = 64

/// The most quiet sweeps a selection waits before its owner asks its readers
/// again: about 65,000 refresh passes.
package let selectionMaximumQuietSweepLimit: UInt32 = 1024

/// A selection whose retention its owner's selection cache sweeps.
@MainActor
package protocol QuietRetentionSweepable: AnyObject {
  func sweepQuietRetention()
}

/// SelectionCache gives a selection one identity per owner-local call site,
/// signature, semantic ID and value type while that selection is alive.
///
/// Invariants:
/// - every entry references its selection weakly; an external handle always
///   keeps the identity alive
/// - a key-path selection is additionally retained by its entry from a tracked
///   read until the notification that consumes it, so a transient SwiftUI body
///   read (`store.select(\.count).requireAlive()`) still invalidates the view
/// - a key-path selection that is never read, or that is notified twice
///   without being read again, is released; the owner never keeps evaluating a
///   key path nobody can observe
/// - a retained key-path selection that goes unread and unchanged for its
///   quiet-sweep limit asks its readers once and is released unless one reads
///   it again before the next sweep, so a read whose value never changes does
///   not keep it for the owner's whole life
/// - semantic closure selections are reused only while an external handle lives
/// - keyless closures are never cached; because no entry retains a closure
///   selection, creating one records a read of the owner's state, so a reader
///   that keeps no handle is notified through the owner instead
///
/// Key paths and explicit semantic IDs may both be dynamic, so released
/// entries are periodically compacted instead of growing for the owner's
/// entire lifetime.
@MainActor
package final class SelectionCache {
  private var entries: [SelectionCacheKey: SelectionCacheEntry] = [:]
  private var accessCount: UInt64 = 0
  private var refreshPasses: UInt64 = 0

  package init() {}

  /// Counts a refresh pass of the owner and, every
  /// ``selectionQuietSweepInterval`` passes, sweeps the selections the owner
  /// retains for a read (see `SelectedStore.sweepQuietRetention()`).
  package func ownerDidRefresh() {
    refreshPasses &+= 1
    guard refreshPasses.isMultiple(of: selectionQuietSweepInterval) else { return }
    // A sweep notifies readers, whose callbacks can select again and change
    // the entries, so it works on the retained selections it found first.
    let retained = entries.values.compactMap {
      $0.retainedSelection as? any QuietRetentionSweepable
    }
    for selection in retained {
      selection.sweepQuietRetention()
    }
  }

  package func cached<Value>(
    for key: SelectionCacheKey,
    valueType: Value.Type
  ) -> SelectedStore<Value>? {
    compactIfNeeded()
    guard let entry = entries[key] else { return nil }
    guard let selection = entry.selection else {
      entries.removeValue(forKey: key)
      return nil
    }
    precondition(
      entry.valueType == valueType,
      """
      select(...) must use a single value type per call site and selection signature for a given Store or ScopedStore instance.
      Existing type: \(String(reflecting: entry.valueType))
      Requested type: \(String(reflecting: valueType))
      Call site: \(key.callsite.fileID):\(key.callsite.line):\(key.callsite.column)
      """
    )
    return selection as? SelectedStore<Value>
  }

  package func store<Value>(
    _ selection: SelectedStore<Value>,
    for key: SelectionCacheKey,
    valueType: Value.Type
  ) {
    compactIfNeeded()
    let entry = SelectionCacheEntry(key: key, valueType: valueType, selection: selection)
    entries[key] = entry
    if key.semanticID == nil {
      selection.retainWhileObserved(by: entry)
    }
  }

  package var entryCount: Int { entries.count }

  private func compactIfNeeded() {
    accessCount &+= 1
    guard accessCount % 64 == 0 else { return }
    entries = entries.filter { $0.value.selection != nil }
  }
}
