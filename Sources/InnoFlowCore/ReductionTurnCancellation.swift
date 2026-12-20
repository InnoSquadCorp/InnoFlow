// MARK: - ReductionTurnCancellation.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

/// A runtime that accepts reducer-returned cancellation in the MainActor turn
/// of the reduction that returned it.
///
/// `Store` and `TestStore` interpret an effect tree in a later task. Without
/// this pass an emission from work the reducer has just cancelled — or
/// replaced through `cancelInFlight: true`, a newer debounce request or a
/// `latest` lane request — can still be reduced in the gap between that
/// reduction and the interpreter task. Both runtimes share one traversal so
/// a test observes the ordering production code has.
@MainActor
package protocol ReductionTurnCancellationAcceptor: AnyObject {
  associatedtype Action: Sendable
  associatedtype Output: Sendable

  /// Accepts `request` for every effect sequence issued before `context`'s
  /// own, and records that the interpreter must not accept that part again.
  ///
  /// The sequence that issued the request is deliberately left alone: its own
  /// effect tree is interpreted in declaration order, so an earlier sibling
  /// of a `.cancel` still runs before that cancel takes effect.
  func acceptInReductionTurn(
    _ request: EffectCancellationRequest,
    context: EffectExecutionContext
  )

  /// The run lane a request under `id` meets now, if any: an open lane, or
  /// a `latest` lane held for a request a reduction turn accepted, while
  /// that request can still proceed.
  ///
  /// The pass decides each lane request it reaches against this lane, with
  /// the same rule admission applies. A `latest` request that a lane with
  /// another policy rejects replaces nothing, and a request the lane rejects
  /// completes without awaiting.
  func runLane(for id: AnyEffectID) -> EffectRunLaneView?

  /// Accepts a `latest` lane request that its lane will admit, for every
  /// effect sequence issued before `context`'s own, exactly as admitting it
  /// would: the lane's earlier requests are displaced and reported as
  /// superseded, and every other effect under `id` is released and recorded.
  /// The lane, also one that was closed, is held for the request until it is
  /// admitted or can no longer proceed, so a request with another policy
  /// cannot open it first.
  ///
  /// The acceptance is complete in this turn, like `cancelInFlight: true`, so
  /// nothing is left half-cancelled when the request itself never reaches
  /// admission (its dispatch is cancelled before the interpreter runs).
  func acceptLatestReplacementInReductionTurn(id: AnyEffectID, context: EffectExecutionContext)
}

extension ReductionTurnCancellationAcceptor {
  /// Accepts every cancellation the interpreter reaches without awaiting
  /// asynchronous work, in whatever order it runs `merge` children.
  ///
  /// The traversal mirrors `EffectWalker`'s admission guards with the real
  /// execution context, and simulates the cancellations this same tree
  /// applies to itself on the way: a subtree the interpreter will skip
  /// because an earlier sibling cancelled its ID completes without awaiting,
  /// so a later sibling is still reached in this turn.
  ///
  /// A lane request the pass reaches is admitted against the lane state of
  /// this turn. A request the lane rejects, or one whose own tree cancelled
  /// its lane ID first, completes without awaiting; the pass records that
  /// outcome and keeps scanning, and the interpreter reports exactly that
  /// outcome later, whatever the lane looks like by then. A request the lane
  /// admits awaits its run, so the scan stops there.
  ///
  /// The pass walks `merge` children in declaration order, but the
  /// interpreter runs them in any order. Work whose outcome another branch
  /// of an enclosing `merge` can change is therefore order-dependent, and
  /// the pass decides nothing for it: it treats that work as awaiting, so the
  /// scan of its branch stops there and the interpreter decides it. That
  /// covers work whose context another branch can cancel (`.cancel` of one
  /// of its IDs), and a lane request that shares its lane with a lane request
  /// in another branch, whose IDs another branch cancels, or whose lane
  /// answers differently once another branch has requested the cancellation
  /// of a request that holds it: the request that owns a `latest` lane (its
  /// running request, or the request a held lane waits for), without which a
  /// request with another policy meets no lane, or a pending request of a
  /// full serial lane, without which a serial request is queued. A request
  /// the lane admits or rejects either way is decided. A cancellation request
  /// is a `.cancel`, `cancelInFlight: true`, a debounce or a `latest` lane
  /// request; a throttle decides only its own window and requests none. All
  /// but `.cancel` cancel in flight: their ID cancellation covers only
  /// sequences issued before their own, so under a lane request's own IDs
  /// they cannot cancel the request, while they can release a request that
  /// holds its lane. Within one sequence a debounce still replaces a pending
  /// debounce under its ID and a `latest` request displaces its own lane's
  /// requests, but the pass decides no work inside a debounce and no request
  /// whose lane another branch requests. Another branch's work counts
  /// wherever it is in that branch, also behind asynchronous work.
  /// Everything the pass does decide therefore holds in every order the
  /// interpreter may pick.
  ///
  /// A tree nested too deeply to recurse through is walked with an explicit
  /// stack instead. Both walks reach the same nodes in the same order and
  /// decide each one with the same step.
  ///
  /// - Returns: `true` when the interpreter completes the tree without
  ///   asynchronous work.
  @discardableResult
  package func acceptSynchronousCancellations(
    in effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext,
    traversal: EffectTreeTraversal = .automatic
  ) -> Bool {
    var turn = ReductionTurnState()
    if traversal.usesExplicitStack(for: effect) {
      return acceptSynchronousCancellationsWithoutRecursion(
        in: effect, context: context, turn: &turn)
    }
    return acceptSynchronousCancellations(
      in: effect, context: context, siblings: MergeSiblings(), turn: &turn)
  }

  /// - Returns: `true` when the subtree completes without asynchronous work,
  ///   which is what lets an enclosing `concatenate` reach its next child.
  private func acceptSynchronousCancellations(
    in effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext,
    siblings: MergeSiblings,
    turn: inout ReductionTurnState
  ) -> Bool {
    switch reductionTurnStep(effect, context: context, siblings: siblings, turn: &turn) {
    case .completed(let completesSynchronously):
      return completesSynchronously

    case .nested(let nested, let nestedContext):
      return acceptSynchronousCancellations(
        in: nested, context: nestedContext, siblings: siblings, turn: &turn)

    case .merge(let children, let branches):
      var completesSynchronously = true
      for (index, child) in children.enumerated() {
        let childCompletes = acceptSynchronousCancellations(
          in: child,
          context: context,
          siblings: siblings.entering(branch: index, of: branches),
          turn: &turn
        )
        completesSynchronously = completesSynchronously && childCompletes
      }
      return completesSynchronously

    case .concatenate(let children):
      for child in children {
        guard let proceeding = turn.proceeds(context, siblings: siblings) else { return false }
        guard proceeding else { return true }
        guard
          acceptSynchronousCancellations(
            in: child, context: context, siblings: siblings, turn: &turn)
        else {
          return false
        }
      }
      return true
    }
  }

  /// The walk of `acceptSynchronousCancellations(in:context:siblings:turn:)`
  /// with an explicit stack, for a tree too deep to recurse through.
  ///
  /// It keeps one `MergeSiblings`, which it extends on entering a `merge` and
  /// trims on leaving it, so each step sees the siblings a recursive call
  /// would have been handed.
  private func acceptSynchronousCancellationsWithoutRecursion(
    in effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext,
    turn: inout ReductionTurnState
  ) -> Bool {
    var siblings = MergeSiblings.counting()
    var frames: [ReductionTurnFrame<Action, Output>] = []
    var visiting: (effect: ReducerEffect<Action, Output>, context: EffectExecutionContext)? = (
      effect, context
    )
    // Whether the subtree walked last completes without asynchronous work.
    var completes = true
    while true {
      while let node = visiting {
        visiting = nil
        switch reductionTurnStep(
          node.effect, context: node.context, siblings: siblings, turn: &turn)
        {
        case .completed(let completesSynchronously):
          completes = completesSynchronously
        case .nested(let nested, let nestedContext):
          visiting = (nested, nestedContext)
        case .merge(let children, let branches):
          guard let first = children.first else {
            completes = true
            break
          }
          frames.append(
            ReductionTurnFrame(
              children: children, context: node.context, isMerge: true,
              entersBranches: siblings.enterFirstBranch(of: branches), next: 1))
          visiting = (first, node.context)
        case .concatenate(let children):
          // The frame checks the context before the first child as well.
          frames.append(
            ReductionTurnFrame(
              children: children, context: node.context, isMerge: false,
              entersBranches: false, next: 0))
          completes = true
        }
      }
      // Hand the result to the innermost `merge` or `concatenate` that is
      // still walking its children; it visits its next child or finishes.
      while visiting == nil {
        guard var frame = frames.popLast() else { return completes }
        if frame.isMerge {
          frame.completes = frame.completes && completes
          guard frame.next < frame.children.count else {
            if frame.entersBranches { siblings.leaveBranches() }
            completes = frame.completes
            continue
          }
          if frame.entersBranches { siblings.moveToBranch(frame.next) }
        } else {
          guard completes, frame.next < frame.children.count else { continue }
          guard let proceeding = turn.proceeds(frame.context, siblings: siblings) else {
            completes = false
            continue
          }
          guard proceeding else { continue }
        }
        visiting = (frame.children[frame.next], frame.context)
        frame.next += 1
        frames.append(frame)
      }
    }
  }

  /// Decides `effect` itself, as the interpreter reaches it in `context`, and
  /// says what the walk reaches next. Both walks take every step here.
  private func reductionTurnStep(
    _ effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext,
    siblings: MergeSiblings,
    turn: inout ReductionTurnState
  ) -> ReductionTurnStep<Action, Output> {
    func proceeds(_ context: EffectExecutionContext) -> Bool? {
      turn.proceeds(context, siblings: siblings)
    }

    switch effect.operation {
    case .none, .send, .output, .diagnosticDrop:
      return .completed(true)

    case .run, .throttle:
      // An admitted run or throttle awaits; a skipped one returns at its
      // admission guard.
      return .completed(proceeds(context) == false)

    case .scheduledRun(let id, let policy, _, _, _):
      // The interpreter skips a request whose enclosing context it will not
      // admit before the lane sees it.
      guard let enclosingProceeds = proceeds(context) else { return .completed(false) }
      guard enclosingProceeds else { return .completed(true) }
      let scheduledContext = EffectExecutionContext.withCancellation(id, on: context)
      // Another branch can change the lane, or cancel the request, before
      // the interpreter admits it or after: only admission can decide it.
      guard
        !siblings.mayReorder(laneRequest: id, cancellationIDs: scheduledContext.cancellationIDs),
        let requestProceeds = proceeds(scheduledContext)
      else { return .completed(false) }
      let lane = runLane(for: id)
      // So can a branch that cancels a request holding the lane, when the
      // lane answers this request differently without it. A request its own
      // tree cancelled completes whatever the lane is.
      if requestProceeds,
        siblings.mayChangeAdmission(
          policy: policy.kind, sequence: scheduledContext.sequence ?? 0, lane: lane)
      {
        return .completed(false)
      }
      let admission = admitInReductionTurn(
        id: id,
        policy: policy.kind,
        context: scheduledContext,
        proceeds: requestProceeds,
        lane: lane
      )
      scheduledContext.cancellationScope?.recordTurnLaneAdmission(
        admission,
        cancellationIDs: scheduledContext.cancellationIDs,
        policy: policy.kind
      )
      // A request the lane does not admit awaits nothing, so a later
      // `concatenate` sibling is still reached in this turn.
      if case .completed = admission { return .completed(true) }
      return .completed(false)

    case .cancel(let id):
      guard let proceeding = proceeds(context) else { return .completed(false) }
      guard proceeding else { return .completed(true) }
      acceptInReductionTurn(.all(id), context: context)
      turn.cancelledBySelf.insert(id)
      return .completed(true)

    case .cancellable(let nested, let id, let cancelInFlight):
      guard let proceeding = proceeds(context) else { return .completed(false) }
      guard proceeding else { return .completed(true) }
      if cancelInFlight {
        acceptInReductionTurn(.inFlight(id), context: context)
      }
      return .nested(nested, .withCancellation(id, on: context))

    case .debounce(_, let id, _):
      guard let proceeding = proceeds(context) else { return .completed(false) }
      guard proceeding else { return .completed(true) }
      // A newer debounce request supersedes its predecessors when it is
      // returned, not when its timer is eventually scheduled.
      acceptInReductionTurn(.inFlight(id), context: .withCancellation(id, on: context))
      return .completed(false)

    case .merge(let children):
      guard let proceeding = proceeds(context) else { return .completed(false) }
      guard proceeding else { return .completed(true) }
      return .merge(children, MergeBranches(children))

    case .concatenate(let children):
      return .concatenate(children)

    case .animation(let nested, _):
      return .nested(nested, context)

    case .owned(let owner, let nested):
      return .nested(nested, .withOwner(owner, on: context))

    case .optionalChild, .lifetimeScope:
      preconditionFailure("Child lifetime metadata must be prepared synchronously after reduction")
    }
  }

  /// Decides a lane request against `lane`, the lane it meets now, with the
  /// rule admission applies.
  ///
  /// The request is order-independent, so no other lane request or
  /// cancellation of this tree can change its admission first: an earlier
  /// request on the same lane in the same branch either completed without
  /// changing the lane or was admitted, which stops the scan before this
  /// one, and no other branch requests the lane or cancels a request whose
  /// loss changes what the lane answers.
  private func admitInReductionTurn(
    id: AnyEffectID,
    policy: EffectExecutionPolicy.Kind,
    context: EffectExecutionContext,
    proceeds: Bool,
    lane: EffectRunLaneView?
  ) -> ReductionTurnLaneAdmission {
    // The request's own tree cancelled its lane ID on the way.
    guard proceeds else { return .completed(.cancelledBeforeStart) }
    let sequence = context.sequence ?? 0
    switch EffectRunScheduler.decide(policy: policy, sequence: sequence, lane: lane) {
    case .open, .replace:
      if case .latest = policy {
        // A `latest` request supersedes its predecessors when it is returned,
        // not when the lane eventually admits it.
        acceptLatestReplacementInReductionTurn(id: id, context: context)
      }
      return .admitted
    case .queue:
      return .admitted
    case .reject(let reason):
      return .completed(.rejected(reason))
    case .superseded:
      return .completed(.superseded)
    }
  }
}

/// What one reduction-turn pass has simulated so far.
private struct ReductionTurnState {
  /// IDs this tree cancelled on the way; the interpreter skips their work.
  var cancelledBySelf: Set<AnyEffectID> = []

  /// Whether the interpreter will still admit work in `context` once it has
  /// applied the cancellations this tree issued before reaching it, or
  /// `nil` when that depends on the order it runs `merge` children in.
  ///
  /// An ID this tree cancelled on the way stops the work only when no other
  /// branch of an enclosing `merge` cancels it: such a cancel may have been
  /// recorded by a branch the interpreter reaches after this work.
  func proceeds(_ context: EffectExecutionContext, siblings: MergeSiblings) -> Bool? {
    guard context.shouldProceed else { return false }
    let ids = context.cancellationIDs
    if ids.contains(where: { cancelledBySelf.contains($0) && !siblings.cancel($0) }) {
      return false
    }
    if ids.contains(where: siblings.cancel) { return nil }
    return true
  }
}

/// What the reduction-turn walk reaches after deciding one node.
private enum ReductionTurnStep<Action: Sendable, Output: Sendable> {
  /// The node is decided: whether it completes without asynchronous work.
  case completed(Bool)
  /// The node completes as its one nested effect does, walked in the given
  /// context.
  case nested(ReducerEffect<Action, Output>, EffectExecutionContext)
  /// Every child is walked, each with the other branches as siblings, and the
  /// node completes without asynchronous work when all of them do.
  case merge([ReducerEffect<Action, Output>], MergeBranches)
  /// The children are walked in order while each completes without
  /// asynchronous work and the node's context still proceeds.
  case concatenate([ReducerEffect<Action, Output>])
}

/// A `merge` or `concatenate` whose children the explicit-stack walk visits.
private struct ReductionTurnFrame<Action: Sendable, Output: Sendable> {
  let children: [ReducerEffect<Action, Output>]
  let context: EffectExecutionContext
  let isMerge: Bool
  /// Whether the `merge` added a level to the walk's `MergeSiblings`.
  let entersBranches: Bool
  /// The child the walk visits next.
  var next: Int
  /// Whether every child of a `merge` visited so far completes without
  /// asynchronous work.
  var completes = true
}

/// The IDs one subtree touches anywhere: work the interpreter reaches only
/// after awaiting, and delayed work, count as much as work it reaches at once.
struct EffectFootprint: Sendable {
  /// Lanes the subtree requests.
  var laneIDs: Set<AnyEffectID> = []
  /// IDs the subtree cancels, its own sequence included (`.cancel`).
  var cancelledIDs: Set<AnyEffectID> = []
  /// IDs the subtree requests any cancellation of, which can release work
  /// another effect owns under them: `.cancel`, `cancelInFlight: true`, a
  /// `latest` lane request or a debounce request. A throttle request decides
  /// only its own window and releases nothing.
  var releasedIDs: Set<AnyEffectID> = []

  /// The footprint of `effect`.
  ///
  /// A deep tree keeps the footprint of each of its deep subtrees, computed
  /// nested subtrees first, so that every enclosing `merge` level reads it
  /// instead of walking the subtree again: a fold costs time in proportion to
  /// its depth when its levels add few new IDs.
  static func of<Action, Output>(_ effect: ReducerEffect<Action, Output>) -> EffectFootprint {
    guard effect.isDeep else {
      var footprint = EffectFootprint()
      footprint.collect(effect)
      return footprint
    }
    if let footprint = effect.memoizedFootprint { return footprint }
    var computed = EffectFootprint()
    var pending: [(effect: ReducerEffect<Action, Output>, nestedDone: Bool)] = [(effect, false)]
    while let entry = pending.popLast() {
      guard entry.effect.memoizedFootprint == nil else { continue }
      let operation = entry.effect.operation
      let nested = operation.nestedEffects
      guard entry.nestedDone else {
        pending.append((entry.effect, true))
        for child in nested where child.isDeep {
          pending.append((child, false))
        }
        continue
      }
      // Starting from a nested footprint shares its sets, so a level that
      // adds no new ID copies none.
      var footprint: EffectFootprint?
      var shallow: [ReducerEffect<Action, Output>] = []
      for child in nested {
        guard let childFootprint = child.memoizedFootprint else {
          shallow.append(child)
          continue
        }
        if footprint == nil {
          footprint = childFootprint
        } else {
          footprint?.formUnion(childFootprint)
        }
      }
      computed = footprint ?? EffectFootprint()
      computed.insertOwnIDs(of: operation)
      for child in shallow {
        computed.collect(child)
      }
      entry.effect.memoizeFootprint(computed)
    }
    return computed
  }

  /// Adds the IDs `effect` touches anywhere. The walk uses an explicit stack,
  /// since a branch can nest deeper than native recursion can go; the sets do
  /// not depend on the order it visits nodes in.
  mutating func collect<Action, Output>(_ effect: ReducerEffect<Action, Output>) {
    var next: ReducerEffect<Action, Output>? = effect
    var pending: [ReducerEffect<Action, Output>] = []
    while let current = next {
      next = nil
      let operation = current.operation
      insertOwnIDs(of: operation)
      switch operation {
      case .none, .send, .output, .run, .scheduledRun, .cancel, .diagnosticDrop:
        break
      case .cancellable(let nested, _, _), .debounce(let nested, _, _),
        .throttle(let nested, _, _, _, _), .animation(let nested, _), .owned(_, let nested),
        .lifetimeScope(_, let nested):
        next = nested
      case .merge(let children), .concatenate(let children):
        pending.append(contentsOf: children)
      case .optionalChild(_, _, _, let child, let parent):
        next = child
        pending.append(parent)
      }
      if next == nil {
        next = pending.popLast()
      }
    }
  }

  /// Adds the IDs `operation` itself touches, not those of its nested effects.
  mutating func insertOwnIDs<Action, Output>(
    of operation: ReducerEffect<Action, Output>.Operation
  ) {
    switch operation {
    case .scheduledRun(let id, let policy, _, _, _):
      laneIDs.insert(id)
      if case .latest = policy {
        releasedIDs.insert(id)
      }
    case .cancel(let id):
      cancelledIDs.insert(id)
      releasedIDs.insert(id)
    case .cancellable(_, let id, let cancelInFlight):
      if cancelInFlight {
        releasedIDs.insert(id)
      }
    case .debounce(_, let id, _):
      releasedIDs.insert(id)
    case .none, .send, .output, .run, .throttle, .merge, .concatenate, .animation, .owned,
      .lifetimeScope, .optionalChild, .diagnosticDrop:
      break
    }
  }

  mutating func formUnion(_ other: EffectFootprint) {
    laneIDs.formUnion(other.laneIDs)
    cancelledIDs.formUnion(other.cancelledIDs)
    releasedIDs.formUnion(other.releasedIDs)
  }
}

/// Which branches of one `merge` touch each ID.
private struct MergeBranches {
  fileprivate enum Holders {
    case one(Int)
    case several
  }

  fileprivate private(set) var lanes: [AnyEffectID: Holders] = [:]
  fileprivate private(set) var cancelled: [AnyEffectID: Holders] = [:]
  fileprivate private(set) var released: [AnyEffectID: Holders] = [:]

  /// The IDs each branch alone touches, by branch.
  fileprivate struct SoleHolders {
    var lanes: [Int: [AnyEffectID]] = [:]
    var cancelled: [Int: [AnyEffectID]] = [:]
    var released: [Int: [AnyEffectID]] = [:]
  }

  fileprivate func soleHolders() -> SoleHolders {
    func index(_ holders: [AnyEffectID: Holders]) -> [Int: [AnyEffectID]] {
      var byBranch: [Int: [AnyEffectID]] = [:]
      for (id, holder) in holders {
        if case .one(let branch) = holder {
          byBranch[branch, default: []].append(id)
        }
      }
      return byBranch
    }
    return SoleHolders(
      lanes: index(lanes), cancelled: index(cancelled), released: index(released))
  }

  init<Action, Output>(_ branches: [ReducerEffect<Action, Output>]) {
    for (index, branch) in branches.enumerated() {
      let footprint = EffectFootprint.of(branch)
      Self.add(footprint.laneIDs, branch: index, to: &lanes)
      Self.add(footprint.cancelledIDs, branch: index, to: &cancelled)
      Self.add(footprint.releasedIDs, branch: index, to: &released)
    }
  }

  var isEmpty: Bool {
    lanes.isEmpty && released.isEmpty
  }

  private static func add(
    _ ids: Set<AnyEffectID>, branch: Int, to holders: inout [AnyEffectID: Holders]
  ) {
    for id in ids {
      switch holders[id] {
      case nil:
        holders[id] = .one(branch)
      case .one(let holder) where holder != branch:
        holders[id] = .several
      case .one, .several:
        break
      }
    }
  }

  private static func another(
    than branch: Int, in holders: [AnyEffectID: Holders], holds id: AnyEffectID
  ) -> Bool {
    switch holders[id] {
    case nil: return false
    case .one(let holder): return holder != branch
    case .several: return true
    }
  }

  /// Whether a branch other than `branch` requests the lane `id`.
  func otherBranch(than branch: Int, requestsLane id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: lanes, holds: id)
  }

  /// Whether a branch other than `branch` cancels `id`, its own sequence
  /// included.
  func otherBranch(than branch: Int, cancels id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: cancelled, holds: id)
  }

  /// Whether a branch other than `branch` requests any cancellation of `id`,
  /// which can release work another effect owns under it.
  func otherBranch(than branch: Int, releasesWorkUnder id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: released, holds: id)
  }
}

/// What the other branches of the `merge` nodes enclosing a node touch: work
/// the interpreter may run before that node or after it.
private struct MergeSiblings {
  private var levels: [(branches: MergeBranches, branch: Int)] = []
  /// For a walk that enters and leaves `merge` levels in place: for each ID,
  /// how many levels have a branch other than the current one that touches
  /// it, so a question takes one lookup instead of a scan of every level.
  /// `nil` for a walk that hands each subtree a copy.
  private var counts: Counts?

  private struct Counts {
    var lanes: [AnyEffectID: Int] = [:]
    var cancelled: [AnyEffectID: Int] = [:]
    var released: [AnyEffectID: Int] = [:]
    /// The IDs each branch alone touches, for every entered level.
    var soleHolders: [MergeBranches.SoleHolders] = []
  }

  /// Siblings for a walk that changes them in place, answering from counts.
  static func counting() -> MergeSiblings {
    var siblings = MergeSiblings()
    siblings.counts = Counts()
    return siblings
  }

  /// Adds `delta` for every ID in `holders` that a branch other than
  /// `branch` touches.
  private static func count(
    _ holders: [AnyEffectID: MergeBranches.Holders],
    otherThan branch: Int,
    by delta: Int,
    into counts: inout [AnyEffectID: Int]
  ) {
    for (id, holder) in holders {
      if case .one(let only) = holder, only == branch { continue }
      count(id, by: delta, into: &counts)
    }
  }

  private static func count(
    _ id: AnyEffectID, by delta: Int, into counts: inout [AnyEffectID: Int]
  ) {
    let total = counts[id, default: 0] + delta
    counts[id] = total == 0 ? nil : total
  }

  /// The siblings of `branch`'s subtree in a `merge` whose branches are
  /// `branches`.
  func entering(branch: Int, of branches: MergeBranches) -> MergeSiblings {
    var siblings = self
    if siblings.enterFirstBranch(of: branches), branch != 0 {
      siblings.moveToBranch(branch)
    }
    return siblings
  }

  /// Enters the first branch of a `merge` whose branches are `branches`, in
  /// place, for a walk that leaves each subtree before it enters the next.
  ///
  /// - Returns: whether that adds a level, which `moveToBranch(_:)` and
  ///   `leaveBranches()` then change. Like `entering(branch:of:)`, a `merge`
  ///   whose branches request no lane and release nothing adds none.
  mutating func enterFirstBranch(of branches: MergeBranches) -> Bool {
    guard !branches.isEmpty else { return false }
    levels.append((branches, 0))
    if counts != nil {
      counts!.soleHolders.append(branches.soleHolders())
      Self.count(branches.lanes, otherThan: 0, by: 1, into: &counts!.lanes)
      Self.count(branches.cancelled, otherThan: 0, by: 1, into: &counts!.cancelled)
      Self.count(branches.released, otherThan: 0, by: 1, into: &counts!.released)
    }
    return true
  }

  /// Moves the innermost level to `branch` of its `merge`.
  mutating func moveToBranch(_ branch: Int) {
    let innermost = levels.count - 1
    let previous = levels[innermost].branch
    levels[innermost].branch = branch
    guard counts != nil else { return }
    // Only the IDs that the previous or the new branch alone touches change
    // whether another branch touches them.
    let sole = counts!.soleHolders[innermost]
    for id in sole.lanes[previous] ?? [] { Self.count(id, by: 1, into: &counts!.lanes) }
    for id in sole.lanes[branch] ?? [] { Self.count(id, by: -1, into: &counts!.lanes) }
    for id in sole.cancelled[previous] ?? [] { Self.count(id, by: 1, into: &counts!.cancelled) }
    for id in sole.cancelled[branch] ?? [] { Self.count(id, by: -1, into: &counts!.cancelled) }
    for id in sole.released[previous] ?? [] { Self.count(id, by: 1, into: &counts!.released) }
    for id in sole.released[branch] ?? [] { Self.count(id, by: -1, into: &counts!.released) }
  }

  /// Leaves the innermost level's `merge`.
  mutating func leaveBranches() {
    let level = levels.removeLast()
    guard counts != nil else { return }
    counts!.soleHolders.removeLast()
    Self.count(level.branches.lanes, otherThan: level.branch, by: -1, into: &counts!.lanes)
    Self.count(
      level.branches.cancelled, otherThan: level.branch, by: -1, into: &counts!.cancelled)
    Self.count(level.branches.released, otherThan: level.branch, by: -1, into: &counts!.released)
  }

  /// Whether another branch cancels `id`, its own sequence included.
  func cancel(_ id: AnyEffectID) -> Bool {
    if let counts { return counts.cancelled[id] != nil }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, cancels: id) }
  }

  /// Whether another branch can decide a lane request first or last: it
  /// requests the same lane, or cancels one of the request's IDs. The ID
  /// cancellation of a request that cancels in flight (`cancelInFlight:
  /// true`, a debounce, a `latest` lane request) covers only sequences issued
  /// before its own, and a throttle decides only its own window, so neither
  /// cancels the request. The `.cancel` check restates `proceeds`: the pass
  /// has checked the enclosing IDs with `proceeds(context)` already, and
  /// checks the lane ID with `proceeds(scheduledContext)` in the same guard.
  func mayReorder(laneRequest lane: AnyEffectID, cancellationIDs: [AnyEffectID]) -> Bool {
    if let counts {
      return counts.lanes[lane] != nil || cancellationIDs.contains { counts.cancelled[$0] != nil }
    }
    return levels.contains { level in
      level.branches.otherBranch(than: level.branch, requestsLane: lane)
        || cancellationIDs.contains { level.branches.otherBranch(than: level.branch, cancels: $0) }
    }
  }

  /// Whether another branch requests any cancellation of `id`, which can
  /// release work another effect owns under it.
  func releaseWork(under id: AnyEffectID) -> Bool {
    if let counts { return counts.released[id] != nil }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, releasesWorkUnder: id) }
  }

  /// Whether another branch can change what `lane` answers a request with
  /// `policy`: it can release an ID carried by a request that holds the lane
  /// (a `.cancel`, `cancelInFlight: true`, a debounce or a `latest` lane
  /// request under that ID; a throttle releases nothing), and the lane admits
  /// or rejects the request differently once that request is gone.
  func mayChangeAdmission(
    policy: EffectExecutionPolicy.Kind, sequence: UInt64, lane: EffectRunLaneView?
  ) -> Bool {
    guard let lane, !levels.isEmpty else { return false }
    let laneWithoutCancelledHolders = lane.afterCancellation(of: releaseWork(under:))
    guard laneWithoutCancelledHolders != lane else { return false }
    return !EffectRunScheduler.decide(policy: policy, sequence: sequence, lane: lane)
      .hasSameOutcome(
        as: EffectRunScheduler.decide(
          policy: policy, sequence: sequence, lane: laneWithoutCancelledHolders))
  }
}
