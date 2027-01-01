// MARK: - SelectedStore.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
public import Observation

private func selectedStoreFailureMessage(
  parentType: Any.Type,
  valueType: Any.Type,
  stableID: AnyHashable?,
  reason: String
) -> String {
  let idSection = stableID.map { "\nStable ID: \($0)" } ?? ""
  return """
    SelectedStore<\(String(reflecting: valueType))> outlived its source projection from \(String(reflecting: parentType)).\(idSection)
    Reason: \(reason)
    Remediation: regenerate the selected store from the current parent store or scoped store before using it again.
    """
}

@Observable
@MainActor
@dynamicMemberLookup
public final class SelectedStore<Value: Equatable & Sendable> {
  @ObservationIgnored private var storedCachedValue: Value
  @ObservationIgnored private let cachedValueKeyPath: KeyPath<SelectedStore<Value>, Value> =
    \SelectedStore<Value>.cachedValue
  private var cachedValue: Value {
    get {
      access(keyPath: cachedValueKeyPath)
      noteTrackedRead()
      return storedCachedValue
    }
    set {
      // Consume the old tracking before willSet. An onChange callback can
      // synchronously read the same selection and install the next tracker.
      noteObserversNotified()
      withMutation(keyPath: cachedValueKeyPath) { storedCachedValue = newValue }
    }
  }
  @ObservationIgnored private weak var parentObject: AnyObject?
  /// The owner's liveness without an Observation access: the check a value
  /// read and a refresh make.
  @ObservationIgnored private let sourceIsAlive: @MainActor () -> Bool
  /// The owner's liveness, recording an Observation access on it: the parent
  /// store's release or the scoped store's deactivation.
  @ObservationIgnored private let observedOwnerIsAlive: @MainActor () -> Bool
  @ObservationIgnored private let valueResolver: @MainActor () -> Value?
  @ObservationIgnored private let inactiveMessage: @MainActor () -> String
  @ObservationIgnored private let parentReleasedMessage: @MainActor () -> String
  /// Tells the source that a view read this selection while the source was
  /// alive: a body that reads a selection created on a collection row reads
  /// the row. `nil` for a selection created on a `Store`.
  @ObservationIgnored private let recordViewReadOfSource: (@MainActor () -> Void)?
  /// Whether the source answers a stale read with its last snapshot: a
  /// collection row that had view readers when the removal of its element
  /// deactivated it, while its parent store is alive. `nil` for a selection
  /// created on a `Store`, whose stale reads are always diagnosed.
  @ObservationIgnored private let sourceAnswersStaleReads: (@MainActor () -> Bool)?
  /// Whether the store the source projects was released, which a selection
  /// created on a collection row can still ask once the row itself is gone.
  /// `nil` for a selection created on a `Store`.
  @ObservationIgnored private let sourceStoreIsReleased: (@MainActor () -> Bool)?
  /// What ``sourceAnswersStaleReads`` said when this selection last asked the
  /// source. The store drops a row with its element, so a view that holds a
  /// selection without the row outlives the row, and SwiftUI can evaluate its
  /// body once more after the removal: that read is answered from here.
  @ObservationIgnored private var sourceAnsweredStaleReads = false
  @ObservationIgnored private var hasRecordedViewReadOfSource = false
  @ObservationIgnored private var storedIsActive: Bool = true
  @ObservationIgnored private let isActiveKeyPath: KeyPath<SelectedStore<Value>, Bool> =
    \SelectedStore<Value>.isActive
  private var isActive: Bool {
    get {
      // Registers a tracker only; retention follows the value read that
      // goes with it.
      access(keyPath: isActiveKeyPath)
      return storedIsActive
    }
    set {
      withMutation(keyPath: isActiveKeyPath) { storedIsActive = newValue }
      // Deactivation is terminal: no later notification will arrive to end a
      // grace period, so retention ends with this one.
      noteObserversNotified(isTerminal: !newValue)
    }
  }

  /// Where this selection stands relative to Observation's one-shot tracking.
  ///
  /// A reader that tracked this selection can only be notified through the
  /// selection itself, so the owner must keep it alive from a tracked read
  /// until the next notification. A notification consumes every tracker; a
  /// reader that is still interested reads again and re-arms retention.
  private enum ObservationPhase {
    /// Never read, or released after going unread across two notifications.
    case unobserved
    /// Read since the last notification: a tracker may be registered.
    case observed
    /// Notified and not read since: no tracker exists. Retention is kept for
    /// one more notification so a view that re-reads keeps the same handle.
    case notified
  }

  @ObservationIgnored private var observationPhase: ObservationPhase = .unobserved
  @ObservationIgnored private weak var observationRetainer: SelectionCacheEntry?
  /// Whether this selection was read or notified since its owner's last
  /// sweep (see ``sweepQuietRetention()``).
  @ObservationIgnored private var wasActiveSinceSweep = false
  /// Consecutive sweeps that found this selection read and unchanged.
  @ObservationIgnored private var quietSweeps: UInt32 = 0
  /// How many quiet sweeps pass before the owner asks the readers again.
  /// Each answer doubles it, up to ``selectionMaximumQuietSweepLimit``.
  @ObservationIgnored private var quietSweepLimit: UInt32 = 1
  /// Whether the owner asked the readers and none has read since.
  @ObservationIgnored private var awaitsReadAfterQuietNotification = false
  /// Set once this selection will never refresh again: when it deactivates,
  /// and when it is released.
  @ObservationIgnored private nonisolated let retirementMark = ProjectionRetirement()

  /// Only a value read retains. A liveness read (``isAlive``) observes the
  /// owner instead, which notifies its reader without this selection.
  private var needsRetention: Bool {
    observationPhase != .unobserved
  }

  private func updateRetention() {
    if needsRetention {
      observationRetainer?.retainSelection()
    } else {
      observationRetainer?.releaseSelection()
    }
  }

  private func noteTrackedRead() {
    wasActiveSinceSweep = true
    if awaitsReadAfterQuietNotification {
      // A reader is still there. Ask it again only after twice as many
      // quiet sweeps, so a value that never changes costs it rarely.
      awaitsReadAfterQuietNotification = false
      quietSweepLimit = min(quietSweepLimit &* 2, selectionMaximumQuietSweepLimit)
    }
    guard observationPhase != .observed else { return }
    observationPhase = .observed
    updateRetention()
  }

  private func noteObserversNotified(isTerminal: Bool = false) {
    if isTerminal {
      // Deactivation fires every tracker and no later notification can
      // arrive.
      observationPhase = .unobserved
      awaitsReadAfterQuietNotification = false
    } else {
      wasActiveSinceSweep = true
      switch observationPhase {
      case .unobserved:
        break
      case .observed:
        observationPhase = .notified
      case .notified:
        observationPhase = .unobserved
      }
    }
    updateRetention()
  }

  /// Bounds how long the owner retains this selection for readers that may
  /// be gone. The owner's selection cache calls it every
  /// ``selectionQuietSweepInterval`` refresh passes while it retains the
  /// selection.
  ///
  /// A selection read or notified since the previous sweep is left alone.
  /// One that went `quietSweepLimit` sweeps retained after a read, neither
  /// read again nor changed, asks its readers once whether they still read
  /// it: a notification without a value change. A live reader answers by
  /// reading again, which keeps the selection and doubles the quiet sweeps
  /// before the next ask; a reader that is gone does not, and a selection
  /// notified before the previous sweep and not read since is released.
  /// Every reader is notified before it is released, so none misses a
  /// change.
  package func sweepQuietRetention() {
    switch observationPhase {
    case .unobserved:
      return
    case .notified:
      guard !wasActiveSinceSweep else {
        wasActiveSinceSweep = false
        return
      }
      observationPhase = .unobserved
      awaitsReadAfterQuietNotification = false
      updateRetention()
    case .observed:
      guard !wasActiveSinceSweep else {
        wasActiveSinceSweep = false
        quietSweeps = 0
        return
      }
      quietSweeps &+= 1
      guard quietSweeps >= quietSweepLimit else { return }
      quietSweeps = 0
      // The phase changes first, so a reader that reads again while it is
      // notified re-arms retention and answers.
      observationPhase = .notified
      awaitsReadAfterQuietNotification = true
      withMutation(keyPath: cachedValueKeyPath) {}
    }
  }

  /// Lets the owner's selection cache keep this selection alive while a
  /// tracked read may still be waiting for its notification.
  package func retainWhileObserved(by retainer: SelectionCacheEntry) {
    observationRetainer = retainer
    updateRetention()
  }

  /// Whether the owner would currently keep this selection alive without an
  /// external reference.
  package var isRetainedForObservation: Bool {
    observationRetainer != nil && needsRetention
  }

  // Retires this selection for its owner's projection registry, so no
  // refresh pass that begins after this ran evaluates the selection's
  // dependencies: its bucket would otherwise keep reading them against
  // states the caller no longer vouches for. This runs on whichever thread
  // releases the last reference, right after it. A release on the main actor
  // therefore retires the selection before any later pass; one on another
  // thread retires it only when this runs there, and passes that run
  // meanwhile can still evaluate its dependencies. The registry prunes its
  // entry in a bucket later: in a pass that finds no live observer left in
  // that bucket, in one in which the bucket's dependency changes, in a
  // compaction, or when the owner deactivates or is released. It touches no
  // main-actor state, so it is not isolated, and like `ScopedStore.deinit` it
  // needs none of the swiftlang/swift#88173 workaround of the isolated
  // deinitializers (see Store.deinit).
  deinit {
    retirementMark.retire()
  }

  /// Whether this selection is still backed by a live source projection.
  ///
  /// Returns `false` once the parent store or scoped store backing this
  /// selection has been released, or once the selection has been marked
  /// inactive because its source collection entry was removed. Callers
  /// can consult this before using ``SelectedStore/requireAlive(file:line:)`` or read
  /// ``optionalValue`` when a dead selection should be treated as absence.
  ///
  /// Reading it observes the liveness of the selection's owner — the parent
  /// store's release, or the scoped store's deactivation — rather than the
  /// selection itself, so it does not keep the selection alive: its reader
  /// is notified when the owner is deactivated, even after the selection
  /// was released.
  public var isAlive: Bool {
    // Observe the owner first, so the access is recorded whatever the
    // result is.
    let ownerIsAlive = observedOwnerIsAlive()
    return ownerIsAlive && parentObject != nil && storedIsActive
  }

  /// Liveness as part of a read that goes on to the value: the value read
  /// decides retention. ``optionalValue`` is a liveness read, so this
  /// observes the owner and the selection.
  private var livenessForRead: Bool {
    parentObject != nil && observedOwnerIsAlive() && isActive
  }

  /// A read accessor that reports a released parent or inactive selection
  /// as `nil` instead of returning the last cached value.
  ///
  /// Callers that need to distinguish "value is fresh" from "parent is
  /// gone" should consult this property and treat `nil` as "regenerate
  /// the selection." When the selection's liveness is a caller-owned
  /// precondition, use ``SelectedStore/requireAlive(file:line:)`` instead — it returns `Value`
  /// directly and crashes loudly on a released parent.
  public var optionalValue: Value? {
    guard livenessForRead else { return nil }
    return cachedValue
  }

  /// Returns the cached selected value when the selection is still alive,
  /// otherwise crashes with a descriptive precondition failure.
  ///
  /// Use this from call sites that have already verified liveness (via
  /// ``isAlive``) or where reading after a released parent is a contract
  /// violation. The crash is intentionally loud in both debug and release so
  /// a missing regenerate-on-dismiss step does not silently surface stale
  /// data, also for a selection of a collection row that views were reading
  /// when its element was removed. SwiftUI view bodies that must survive a
  /// same-tick observer race can use dynamic-member reads instead.
  ///
  /// Replaces the removed `value` accessor whose cached fallback could
  /// silently leak stale state in release builds.
  public func requireAlive(
    file: StaticString = #fileID,
    line: UInt = #line
  ) -> Value {
    guard parentObject != nil else {
      preconditionFailure(parentReleasedMessage(), file: file, line: line)
    }
    // A value read: the precondition is checked, not observed.
    guard sourceIsAlive(), storedIsActive else {
      preconditionFailure(inactiveMessage(), file: file, line: line)
    }
    return cachedValue
  }

  init(
    initialValue: Value,
    parentObject: AnyObject,
    sourceIsAlive: @escaping @MainActor () -> Bool,
    observedOwnerIsAlive: @escaping @MainActor () -> Bool,
    valueResolver: @escaping @MainActor () -> Value?,
    inactiveMessage: @escaping @MainActor () -> String,
    parentReleasedMessage: @escaping @MainActor () -> String,
    recordViewReadOfSource: (@MainActor () -> Void)? = nil,
    sourceAnswersStaleReads: (@MainActor () -> Bool)? = nil,
    sourceStoreIsReleased: (@MainActor () -> Bool)? = nil
  ) {
    self.storedCachedValue = initialValue
    self.parentObject = parentObject
    self.sourceIsAlive = sourceIsAlive
    self.observedOwnerIsAlive = observedOwnerIsAlive
    self.valueResolver = valueResolver
    self.inactiveMessage = inactiveMessage
    self.parentReleasedMessage = parentReleasedMessage
    self.recordViewReadOfSource = recordViewReadOfSource
    self.sourceAnswersStaleReads = sourceAnswersStaleReads
    self.sourceStoreIsReleased = sourceStoreIsReleased
    // A body evaluated after the removal can create this selection on a row
    // that already answers stale reads.
    self.sourceAnsweredStaleReads = sourceAnswersStaleReads?() == true
  }

  /// The selected value's member, for SwiftUI view bodies.
  ///
  /// A read of a selection that is no longer alive returns the last value
  /// and is diagnosed in debug builds, except for a selection created on a
  /// collection row that had view readers when the removal of its element
  /// deactivated it: a read of the row through `state` or a dynamic member,
  /// or a read of any selection created on it through a dynamic member,
  /// while the row was alive. SwiftUI can evaluate a body that read the row
  /// after dropping the row, whatever invalidated it, and from then on every
  /// selection created on the row, also one that body creates, answers with
  /// its last value. It does so while the row's store is alive, also once the
  /// row itself was released: the store drops a row with its element, so a
  /// view that holds the selection without the row outlives the row.
  /// ``optionalValue`` still returns `nil` and ``requireAlive(file:line:)``
  /// still traps.
  ///
  /// See ARCHITECTURE_CONTRACT.md — "Projection lifecycle contract".
  public subscript<Member>(dynamicMember keyPath: KeyPath<Value, Member>) -> Member {
    // SwiftUI can read a projection on the same tick that its parent is
    // released. Match ScopedStore's observer-facing contract: diagnose the
    // stale read in debug, but keep optimized view-body evaluation alive with
    // the last valid snapshot. Non-UI callers should use optionalValue or
    // requireAlive() so their lifecycle policy remains explicit. Liveness is
    // checked without observing it, as `ScopedStore.state` does: deactivation
    // notifies liveness readers only, so it never re-evaluates a body only to
    // reach this diagnostic.
    guard parentObject != nil else {
      // The source is gone. A row that answered stale reads when this
      // selection last saw it still does through the selection, while the
      // row's store is alive: only the row object went away, not what a view
      // was shown.
      if !(sourceAnsweredStaleReads && sourceStoreIsReleased?() == false) {
        assertionFailure(parentReleasedMessage())
      }
      return cachedValue[keyPath: keyPath]
    }
    guard sourceIsAlive(), storedIsActive else {
      // A selection of a row that view readers were reading when its element
      // was removed: SwiftUI can evaluate such a body after the list body
      // dropped the row, whatever invalidated it, and that read gets the
      // last value, as the row's own state read gets its last snapshot.
      sourceAnsweredStaleReads = sourceAnswersStaleReads?() == true
      if !sourceAnsweredStaleReads {
        assertionFailure(inactiveMessage())
      }
      return cachedValue[keyPath: keyPath]
    }
    if !hasRecordedViewReadOfSource, let recordViewReadOfSource {
      hasRecordedViewReadOfSource = true
      recordViewReadOfSource()
    }
    return cachedValue[keyPath: keyPath]
  }
}

extension SelectedStore: QuietRetentionSweepable {}

extension SelectedStore: ProjectionObserver {
  package nonisolated var retirement: ProjectionRetirement? {
    retirementMark
  }

  package func refreshFromParentStore() -> Bool {
    // Internal bookkeeping reads the stored values directly: a refresh is not
    // an observation and must neither register a tracker nor re-arm retention.
    guard storedIsActive else { return false }
    // Deactivation is terminal, so it also retires the selection: its owner
    // stops evaluating the selection's dependencies.
    guard parentObject != nil, sourceIsAlive() else {
      // The row refreshes its selections as it deactivates, before the store
      // drops it: keep what it says about stale reads past its release.
      if parentObject != nil {
        sourceAnsweredStaleReads = sourceAnswersStaleReads?() == true
      }
      retirementMark.retire()
      isActive = false
      return true
    }
    guard let nextValue = valueResolver() else {
      retirementMark.retire()
      isActive = false
      return true
    }
    if nextValue != storedCachedValue {
      cachedValue = nextValue
      return true
    }
    return false
  }
}

private func selectionDependencyRegistration<Snapshot, Dependency: Equatable>(
  _ keyPath: KeyPath<Snapshot, Dependency>
) -> ProjectionDependencyRegistration<Snapshot> {
  .init(
    .keyPath(keyPath as AnyKeyPath),
    hasChanged: { previousState, nextState in
      previousState[keyPath: keyPath] != nextState[keyPath: keyPath]
    }
  )
}

private func selectionDependencyRegistrations<Snapshot>(
  _ registrations: ProjectionDependencyRegistration<Snapshot>...
) -> ProjectionObserverRegistration<Snapshot> {
  selectionDependencyRegistrations(fromArray: registrations)
}

private func selectionDependencyRegistrations<Snapshot>(
  fromArray registrations: [ProjectionDependencyRegistration<Snapshot>]
) -> ProjectionObserverRegistration<Snapshot> {
  guard !registrations.isEmpty else {
    return .alwaysRefresh
  }

  if registrations.count == 1, let registration = registrations.first {
    return .dependency(registration.key, hasChanged: registration.hasChanged)
  }

  return .dependencies(registrations)
}

private func alwaysRefreshSelectionRegistration<Snapshot>(
  callsite: SelectionCallsite
) -> ProjectionObserverRegistration<Snapshot> {
  .dependency(
    .custom(callsite),
    hasChanged: { _, _ in true }
  )
}

private func memoizedCustomSelectionRegistration<Snapshot: Equatable>(
  callsite: SelectionCallsite
) -> ProjectionObserverRegistration<Snapshot> {
  // Snapshot-equality short-circuits valueResolver invocation when the
  // parent state has not changed between refresh passes. Pair this with
  // `select(_:memoize:)` for closure-only selections whose selector
  // body is expensive enough that always-rerun pays a real cost.
  .dependency(
    .memoizedCustom(callsite),
    hasChanged: { $0 != $1 }
  )
}

private func selectionCacheKey(
  callsite: SelectionCallsite,
  signature: SelectionSignature,
  semanticID: String? = nil
) -> SelectionCacheKey {
  .init(callsite: callsite, signature: signature, semanticID: semanticID)
}

private func scopedSelectionCallsite(
  fileID: StaticString,
  line: UInt,
  column: UInt
) -> SelectionCallsite {
  .init(fileID: fileID.description, line: line, column: column)
}

extension Store {
  /// Returns the live selection for `cacheKey`, or creates one.
  ///
  /// `recordsStateRead` says whether creating the selection reads ``state``
  /// for `initialValue`. A closure-based selection does: nothing retains it
  /// after the reading body returns, so that recorded read of the owner is
  /// what notifies its reader. A cache hit records the same Observation
  /// access, so a reader that obtains another holder's selection is still
  /// notified after that holder releases it. The hit reads no state, so a
  /// reducer can obtain a cached selection while its store reduces. A
  /// key-path selection reads ``untrackedState`` and relies on its owner's
  /// retention instead.
  private func cachedSelectedStore<Value: Equatable & Sendable>(
    cacheKey: SelectionCacheKey?,
    recordsStateRead: Bool,
    initialValue: @autoclosure () -> Value,
    registration: ProjectionObserverRegistration<R.State>,
    valueResolver: @escaping @MainActor () -> Value?
  ) -> SelectedStore<Value> {
    let cacheKey = cacheKey?.forValueType(Value.self)
    if let cacheKey,
      let cached: SelectedStore<Value> = selectionCache.cached(
        for: cacheKey, valueType: Value.self)
    {
      if recordsStateRead {
        recordStateAccess()
      }
      return cached
    }

    let lifetime = self.lifetime
    let selectedStore = SelectedStore(
      initialValue: initialValue(),
      parentObject: self,
      sourceIsAlive: { @MainActor in
        !lifetime.isReleased
      },
      observedOwnerIsAlive: { @MainActor in
        !lifetime.observedIsReleased
      },
      valueResolver: valueResolver,
      inactiveMessage: { @MainActor @Sendable in
        selectedStoreFailureMessage(
          parentType: R.self,
          valueType: Value.self,
          stableID: nil,
          reason: "the parent store was released"
        )
      },
      parentReleasedMessage: { @MainActor @Sendable in
        selectedStoreFailureMessage(
          parentType: R.self,
          valueType: Value.self,
          stableID: nil,
          reason: "the parent store was released"
        )
      }
    )
    if let cacheKey {
      selectionCache.store(selectedStore, for: cacheKey, valueType: Value.self)
    }
    registerProjectionObserver(selectedStore, registration: registration)
    return selectedStore
  }

  public func select<Value: Equatable & Sendable>(
    _ keyPath: KeyPath<R.State, Value>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> SelectedStore<Value> {
    let callsite = selectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: selectionCacheKey(
        callsite: callsite,
        signature: .keyPath(keyPath as AnyKeyPath)
      ),
      recordsStateRead: false,
      initialValue: untrackedState[keyPath: keyPath],
      registration: selectionDependencyRegistrations(
        selectionDependencyRegistration(keyPath)
      ),
      valueResolver: { [weak self] in
        guard let self else { return nil }
        return self.state[keyPath: keyPath]
      }
    )
  }

  /// Creates a derived selection. Each call without `id` owns an independent
  /// selector, even when the source location and dependency are identical.
  /// Supply a stable `id` only when repeated calls have the same captured
  /// inputs and meaning. Live matching handles are reused; the cache keeps
  /// them weakly, so callers that require persistent identity must retain one.
  public func select<Dependency: Equatable & Sendable, Value: Equatable & Sendable>(
    dependingOn dependency: KeyPath<R.State, Dependency>,
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ transform: @escaping @Sendable (Dependency) -> Value
  ) -> SelectedStore<Value> {
    let callsite = selectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .singleDependency(dependency as AnyKeyPath),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: transform(state[keyPath: dependency]),
      registration: selectionDependencyRegistrations(
        selectionDependencyRegistration(dependency)
      ),
      valueResolver: { [weak self] in
        guard let self else { return nil }
        return transform(self.state[keyPath: dependency])
      }
    )
  }

  /// Variadic selection: declares an arbitrary number of explicit
  /// dependency key paths through Swift parameter packs and projects them
  /// into a derived value.
  ///
  /// Use this overload whenever a projection depends on two or more state
  /// fields. The single-field convenience `select(dependingOn:)` remains
  /// available for the common one-dependency case; the closure-only
  /// `select(_:)` form is reserved for projections that cannot enumerate
  /// their dependencies and intentionally fall back to `.alwaysRefresh`.
  public func select<each Dep: Equatable & Sendable, Value: Equatable & Sendable>(
    dependingOnAll dependencies: repeat KeyPath<R.State, each Dep>,
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ transform: @escaping @Sendable (repeat each Dep) -> Value
  ) -> SelectedStore<Value> {
    let callsite = selectionCallsite(fileID: fileID, line: line, column: column)

    var registrations: [ProjectionDependencyRegistration<R.State>] = []
    var dependencyKeyPaths: [AnyKeyPath] = []
    for keyPath in repeat each dependencies {
      registrations.append(selectionDependencyRegistration(keyPath))
      dependencyKeyPaths.append(keyPath as AnyKeyPath)
    }

    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .dependencies(dependencyKeyPaths),
          semanticID: $0
        )
      },
      // An empty pack reads no state, so it can be created during a reduction.
      recordsStateRead: !dependencyKeyPaths.isEmpty,
      initialValue: transform(repeat state[keyPath: each dependencies]),
      registration: selectionDependencyRegistrations(fromArray: registrations),
      valueResolver: { [weak self] in
        guard let self else { return nil }
        return transform(repeat self.state[keyPath: each dependencies])
      }
    )
  }

  public func select<Value: Equatable & Sendable>(
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ selector: @escaping @Sendable (R.State) -> Value
  ) -> SelectedStore<Value> {
    let callsite = selectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .closureSelector(memoized: false),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: selector(state),
      registration: alwaysRefreshSelectionRegistration(callsite: callsite),
      valueResolver: { [weak self] in
        guard let self else { return nil }
        return selector(self.state)
      }
    )
  }

  /// Memoized closure-only selection: requires `R.State: Equatable` so the
  /// projection registry can skip a refresh pass entirely when the parent
  /// snapshot is unchanged. Pass `memoize: false` to retain the legacy
  /// always-refresh contract.
  public func select<Value: Equatable & Sendable>(
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    memoize: Bool,
    _ selector: @escaping @Sendable (R.State) -> Value
  ) -> SelectedStore<Value> where R.State: Equatable {
    let callsite = selectionCallsite(fileID: fileID, line: line, column: column)
    let registration: ProjectionObserverRegistration<R.State> =
      memoize
      ? memoizedCustomSelectionRegistration(callsite: callsite)
      : alwaysRefreshSelectionRegistration(callsite: callsite)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .closureSelector(memoized: memoize),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: selector(state),
      registration: registration,
      valueResolver: { [weak self] in
        guard let self else { return nil }
        return selector(self.state)
      }
    )
  }
}

extension ScopedStore {
  /// Returns the live selection for `cacheKey`, or creates one. As on
  /// `Store`, a cache hit records the Observation access of the
  /// ``cachedState`` read that creating a closure-based selection records
  /// (`recordsStateRead`), without copying the snapshot.
  private func cachedSelectedStore<Value: Equatable & Sendable>(
    cacheKey: SelectionCacheKey?,
    recordsStateRead: Bool,
    initialValue: @autoclosure () -> Value,
    registration: ProjectionObserverRegistration<ChildState>,
    valueResolver: @escaping @MainActor () -> Value?
  ) -> SelectedStore<Value> {
    let cacheKey = cacheKey?.forValueType(Value.self)
    if let cacheKey,
      let cached: SelectedStore<Value> = selectionCache.cached(
        for: cacheKey, valueType: Value.self)
    {
      if recordsStateRead {
        recordCachedStateAccess()
      }
      return cached
    }

    let selectedStore = SelectedStore(
      initialValue: initialValue(),
      parentObject: self,
      sourceIsAlive: { @MainActor [weak self] in
        self?.untrackedIsAlive == true
      },
      // `isAlive` reads `isActive`, which deactivation invalidates.
      observedOwnerIsAlive: { @MainActor [weak self] in
        self?.isAlive == true
      },
      valueResolver: valueResolver,
      inactiveMessage: { @MainActor @Sendable [weak self] in
        guard let self else {
          return selectedStoreFailureMessage(
            parentType: ParentReducer.self,
            valueType: Value.self,
            stableID: nil,
            reason: "the parent scoped store was released"
          )
        }
        return selectedStoreFailureMessage(
          parentType: ParentReducer.self,
          valueType: Value.self,
          stableID: self.stableID,
          reason: self.failureKind == .collectionEntryRemoved
            ? "the source collection entry was removed"
            : "the parent scoped store became unavailable"
        )
      },
      parentReleasedMessage: { @MainActor @Sendable [weak self] in
        selectedStoreFailureMessage(
          parentType: ParentReducer.self,
          valueType: Value.self,
          stableID: self?.stableID,
          reason: "the parent scoped store was released"
        )
      },
      recordViewReadOfSource: { @MainActor [weak self] in
        self?.recordViewReadThroughSelection()
      },
      sourceAnswersStaleReads: { @MainActor [weak self] in
        self?.answersStaleSelectionReadsWithLastValue == true
      },
      sourceStoreIsReleased: parentStoreIsReleased
    )
    if let cacheKey {
      selectionCache.store(selectedStore, for: cacheKey, valueType: Value.self)
    }
    observerRegistry.register(selectedStore, registration: registration)
    return selectedStore
  }

  public func select<Value: Equatable & Sendable>(
    _ keyPath: KeyPath<ChildState, Value>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> SelectedStore<Value> {
    let callsite = scopedSelectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: selectionCacheKey(
        callsite: callsite,
        signature: .keyPath(keyPath as AnyKeyPath)
      ),
      recordsStateRead: false,
      initialValue: untrackedState[keyPath: keyPath],
      registration: selectionDependencyRegistrations(
        selectionDependencyRegistration(keyPath)
      ),
      valueResolver: { [weak self] in
        guard let self, self.isActive else { return nil }
        return self.cachedState[keyPath: keyPath]
      }
    )
  }

  /// Closure selections are independent unless a stable semantic `id` is
  /// supplied. Include every captured input that can change the result in it.
  public func select<Dependency: Equatable & Sendable, Value: Equatable & Sendable>(
    dependingOn dependency: KeyPath<ChildState, Dependency>,
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ transform: @escaping @Sendable (Dependency) -> Value
  ) -> SelectedStore<Value> {
    let callsite = scopedSelectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .singleDependency(dependency as AnyKeyPath),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: transform(cachedState[keyPath: dependency]),
      registration: selectionDependencyRegistrations(
        selectionDependencyRegistration(dependency)
      ),
      valueResolver: { [weak self] in
        guard let self, self.isActive else { return nil }
        return transform(self.cachedState[keyPath: dependency])
      }
    )
  }

  /// Variadic selection: declares an arbitrary number of explicit child-state
  /// dependency key paths through Swift parameter packs and projects them into
  /// a derived value.
  ///
  /// Use this overload whenever a scoped projection depends on two or more
  /// child-state fields. The single-field convenience
  /// `select(dependingOn:)` remains available for the common
  /// one-dependency case; the closure-only `select(_:)` form is reserved
  /// for projections that cannot enumerate their dependencies and
  /// intentionally fall back to `.alwaysRefresh`.
  public func select<each Dep: Equatable & Sendable, Value: Equatable & Sendable>(
    dependingOnAll dependencies: repeat KeyPath<ChildState, each Dep>,
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ transform: @escaping @Sendable (repeat each Dep) -> Value
  ) -> SelectedStore<Value> {
    let callsite = scopedSelectionCallsite(fileID: fileID, line: line, column: column)

    var registrations: [ProjectionDependencyRegistration<ChildState>] = []
    var dependencyKeyPaths: [AnyKeyPath] = []
    for keyPath in repeat each dependencies {
      registrations.append(selectionDependencyRegistration(keyPath))
      dependencyKeyPaths.append(keyPath as AnyKeyPath)
    }

    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .dependencies(dependencyKeyPaths),
          semanticID: $0
        )
      },
      recordsStateRead: !dependencyKeyPaths.isEmpty,
      initialValue: transform(repeat cachedState[keyPath: each dependencies]),
      registration: selectionDependencyRegistrations(fromArray: registrations),
      valueResolver: { [weak self] in
        guard let self, self.isActive else { return nil }
        return transform(repeat self.cachedState[keyPath: each dependencies])
      }
    )
  }

  public func select<Value: Equatable & Sendable>(
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ selector: @escaping @Sendable (ChildState) -> Value
  ) -> SelectedStore<Value> {
    let callsite = scopedSelectionCallsite(fileID: fileID, line: line, column: column)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .closureSelector(memoized: false),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: selector(cachedState),
      registration: alwaysRefreshSelectionRegistration(callsite: callsite),
      valueResolver: { [weak self] in
        guard let self, self.isActive else { return nil }
        return selector(self.cachedState)
      }
    )
  }

  /// Memoized closure-only selection: ChildState is already required to be
  /// `Equatable`, so the projection registry can skip refresh passes whose
  /// child snapshot is unchanged. Pass `memoize: false` to retain the
  /// legacy always-refresh contract.
  public func select<Value: Equatable & Sendable>(
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    memoize: Bool,
    _ selector: @escaping @Sendable (ChildState) -> Value
  ) -> SelectedStore<Value> {
    let callsite = scopedSelectionCallsite(fileID: fileID, line: line, column: column)
    let registration: ProjectionObserverRegistration<ChildState> =
      memoize
      ? memoizedCustomSelectionRegistration(callsite: callsite)
      : alwaysRefreshSelectionRegistration(callsite: callsite)
    return cachedSelectedStore(
      cacheKey: id.map {
        selectionCacheKey(
          callsite: callsite,
          signature: .closureSelector(memoized: memoize),
          semanticID: $0
        )
      },
      recordsStateRead: true,
      initialValue: selector(cachedState),
      registration: registration,
      valueResolver: { [weak self] in
        guard let self, self.isActive else { return nil }
        return selector(self.cachedState)
      }
    )
  }
}
