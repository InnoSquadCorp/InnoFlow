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

    case .merge(let children):
      let branches = MergeBranches(children)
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
  /// Instead of the branches of every enclosing `merge`, it counts what the
  /// other branches touch: a branch it walked by the touches it found there,
  /// a branch it has yet to walk by that branch's footprint. A `merge` it
  /// finishes hands the touches it counted to the enclosing `merge`, so a
  /// fold that nests its earlier effects in its first branch costs the same
  /// at every level, however many IDs it holds.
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
    // Whether the subtree walked last completes without asynchronous work,
    // and what it touches.
    var completes = true
    var finished = FinishedTouches()
    // The footprint of the deep branch counted last. A `merge` counts a later
    // branch when the walk enters the `merge` and stops counting it when the
    // walk moves into it, so a fold nesting its earlier effects in a later
    // branch finds that branch here instead of collecting it twice.
    var counted: (identity: ObjectIdentifier, footprint: EffectFootprint)?
    func footprint(of branch: ReducerEffect<Action, Output>) -> EffectFootprint {
      guard let identity = branch.deepIdentity else { return .of(branch) }
      if let counted, counted.identity == identity { return counted.footprint }
      let footprint = EffectFootprint.of(branch)
      counted = (identity, footprint)
      return footprint
    }
    while true {
      while let node = visiting {
        visiting = nil
        switch reductionTurnStep(
          node.effect, context: node.context, siblings: siblings, turn: &turn)
        {
        case .completed(let completesSynchronously):
          completes = completesSynchronously
          finished = FinishedTouches(uncounted: .of(node.effect))
        case .nested(let nested, let nestedContext):
          if !frames.isEmpty {
            frames[frames.count - 1].nestingTouches.addOwnTouches(of: node.effect.operation)
          }
          visiting = (nested, nestedContext)
        case .merge(let children):
          guard let first = children.first else {
            completes = true
            finished = FinishedTouches()
            break
          }
          // The branches after the one the walk is in are siblings it has
          // yet to walk.
          for child in children.dropFirst() {
            siblings.count(footprint(of: child), sign: 1)
          }
          frames.append(
            ReductionTurnFrame(children: children, context: node.context, isMerge: true, next: 1))
          visiting = (first, node.context)
        case .concatenate(let children):
          // The frame checks the context before the first child as well.
          frames.append(
            ReductionTurnFrame(children: children, context: node.context, isMerge: false, next: 0))
          completes = true
          finished = FinishedTouches()
        }
      }
      // Hand the result to the innermost `merge` or `concatenate` that is
      // still walking its children; it visits its next child or finishes.
      while visiting == nil {
        guard var frame = frames.popLast() else { return completes }
        var child = FinishedTouches()
        swap(&child, &finished)
        child.uncounted.absorb(&frame.nestingTouches)
        if frame.isMerge {
          frame.completes = frame.completes && completes
          guard frame.next < frame.children.count else {
            // What the branches touch stays counted for the enclosing level.
            child.counted.absorb(&frame.touches)
            finished = child
            completes = frame.completes
            continue
          }
          // The finished branch is a sibling of the next one, which no
          // longer is one.
          siblings.count(child.uncounted, sign: 1)
          frame.touches.absorb(&child.counted)
          frame.touches.absorb(&child.uncounted)
          siblings.count(footprint(of: frame.children[frame.next]), sign: -1)
        } else {
          // The children of a `concatenate` are not siblings.
          siblings.count(child.counted, sign: -1)
          frame.touches.absorb(&child.counted)
          frame.touches.absorb(&child.uncounted)
          guard completes, frame.next < frame.children.count else {
            finished = frame.leave()
            continue
          }
          guard let proceeding = turn.proceeds(frame.context, siblings: siblings) else {
            completes = false
            finished = frame.leave()
            continue
          }
          guard proceeding else {
            finished = frame.leave()
            continue
          }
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
      return .merge(children)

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
  case merge([ReducerEffect<Action, Output>])
  /// The children are walked in order while each completes without
  /// asynchronous work and the node's context still proceeds.
  case concatenate([ReducerEffect<Action, Output>])
}

/// A `merge` or `concatenate` whose children the explicit-stack walk visits.
private struct ReductionTurnFrame<Action: Sendable, Output: Sendable> {
  let children: [ReducerEffect<Action, Output>]
  let context: EffectExecutionContext
  let isMerge: Bool
  /// The child the walk visits next.
  var next: Int
  /// Whether every child of a `merge` visited so far completes without
  /// asynchronous work.
  var completes = true
  /// What the children the walk finished touch. The siblings of the walk
  /// count them while it is in a later branch of a `merge`.
  var touches = EffectTouchCounts()
  /// What the nodes nesting the child the walk is in touch themselves.
  var nestingTouches = EffectTouchCounts()

  /// What a `concatenate` the walk leaves touches: the children it finished
  /// and those it does not reach.
  mutating func leave() -> FinishedTouches {
    var leaving = FinishedTouches()
    swap(&leaving.uncounted, &touches)
    for child in children[next...] {
      var childTouches = EffectTouchCounts.of(child)
      leaving.uncounted.absorb(&childTouches)
    }
    return leaving
  }
}

/// What the subtree the explicit-stack walk finished last touches: the part
/// its siblings still count, from the `merge` levels inside it, and the rest.
private struct FinishedTouches {
  var counted = EffectTouchCounts()
  var uncounted = EffectTouchCounts()
}

/// How many times one subtree touches each ID, sorted as `EffectFootprint`
/// sorts them.
struct EffectTouchCounts {
  var lanes: [AnyEffectID: Int] = [:]
  var cancelled: [AnyEffectID: Int] = [:]
  var released: [AnyEffectID: Int] = [:]

  /// What `effect` touches anywhere, walked with an explicit stack.
  static func of<Action, Output>(_ effect: ReducerEffect<Action, Output>) -> EffectTouchCounts {
    var touches = EffectTouchCounts()
    var pending = [effect]
    while let current = pending.popLast() {
      let operation = current.operation
      touches.addOwnTouches(of: operation)
      operation.appendNestedEffects(to: &pending)
    }
    return touches
  }

  /// Adds what `operation` touches itself, not what its nested effects do.
  mutating func addOwnTouches<Action, Output>(
    of operation: ReducerEffect<Action, Output>.Operation
  ) {
    switch operation {
    case .scheduledRun(let id, let policy, _, _, _):
      lanes[id, default: 0] += 1
      if case .latest = policy {
        released[id, default: 0] += 1
      }
    case .cancel(let id):
      cancelled[id, default: 0] += 1
      released[id, default: 0] += 1
    case .cancellable(_, let id, let cancelInFlight):
      if cancelInFlight {
        released[id, default: 0] += 1
      }
    case .debounce(_, let id, _):
      released[id, default: 0] += 1
    case .none, .send, .output, .run, .throttle, .merge, .concatenate, .animation, .owned,
      .lifetimeScope, .optionalChild, .diagnosticDrop:
      break
    }
  }

  /// Moves `other`'s counts into these and leaves `other` empty. Each table
  /// of the smaller side is added to the larger one, so moving every subtree
  /// into its parent this way costs time in proportion to the touches times
  /// their logarithm at most.
  mutating func absorb(_ other: inout EffectTouchCounts) {
    Self.absorb(&other.lanes, into: &lanes)
    Self.absorb(&other.cancelled, into: &cancelled)
    Self.absorb(&other.released, into: &released)
  }

  private static func absorb(
    _ source: inout [AnyEffectID: Int], into target: inout [AnyEffectID: Int]
  ) {
    if source.count > target.count {
      swap(&source, &target)
    }
    for (id, count) in source {
      target[id, default: 0] += count
    }
    source = [:]
  }
}

/// What a deep tree keeps of the footprint the reduction-turn pass derived
/// from it.
enum EffectFootprintMemo: Sendable {
  /// Not derived yet.
  case unknown
  /// The footprint, small enough to keep.
  case kept(EffectFootprint)
  /// Too large to keep; the pass collects it again when it needs it.
  case tooLarge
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

  /// The most IDs the footprint of a deep subtree keeps, counted once in each
  /// set. A fold that adds an ID at every level would otherwise keep a copy of
  /// a growing set at every level; above the limit the pass collects the
  /// footprint again whenever it needs it.
  static let keptIDLimit = 64

  private var idCount: Int {
    laneIDs.count + cancelledIDs.count + releasedIDs.count
  }

  /// The footprint of `effect`.
  ///
  /// A deep subtree keeps its footprint while it holds at most
  /// `keptIDLimit` IDs, computed nested subtrees first and sharing a nested
  /// subtree's sets when its level adds no new ID, so that every enclosing
  /// `merge` level reads it instead of walking the subtree again.
  static func of<Action, Output>(_ effect: ReducerEffect<Action, Output>) -> EffectFootprint {
    if effect.isDeep, case .unknown = effect.footprintMemo {
      keepFootprints(in: effect)
    }
    if case .kept(let footprint) = effect.footprintMemo {
      return footprint
    }
    var footprint = EffectFootprint()
    footprint.collect(effect)
    return footprint
  }

  /// Decides, nested subtrees first, what every deep subtree of `effect` that
  /// has not decided yet keeps of its footprint.
  private static func keepFootprints<Action, Output>(in effect: ReducerEffect<Action, Output>) {
    var pending: [(effect: ReducerEffect<Action, Output>, nestedDone: Bool)] = [(effect, false)]
    while let entry = pending.popLast() {
      guard case .unknown = entry.effect.footprintMemo else { continue }
      let operation = entry.effect.operation
      let nested = operation.nestedEffects
      guard entry.nestedDone else {
        pending.append((entry.effect, true))
        for child in nested where child.isDeep {
          pending.append((child, false))
        }
        continue
      }
      entry.effect.memoizeFootprint(memo(of: operation, nested: nested))
    }
  }

  /// What a deep subtree whose deep nested subtrees decided keeps.
  private static func memo<Action, Output>(
    of operation: ReducerEffect<Action, Output>.Operation,
    nested: [ReducerEffect<Action, Output>]
  ) -> EffectFootprintMemo {
    // Starting from a kept nested footprint shares its sets, so a level that
    // adds no new ID copies none.
    var footprint: EffectFootprint?
    var shallow: [ReducerEffect<Action, Output>] = []
    for child in nested {
      guard child.isDeep else {
        shallow.append(child)
        continue
      }
      // A subtree touches at least what a nested subtree does.
      guard case .kept(let childFootprint) = child.footprintMemo else { return .tooLarge }
      if footprint == nil {
        footprint = childFootprint
      } else {
        footprint?.formUnion(childFootprint)
      }
    }
    var kept = footprint ?? EffectFootprint()
    kept.insertOwnIDs(of: operation)
    for child in shallow {
      kept.collect(child)
    }
    return kept.idCount <= keptIDLimit ? .kept(kept) : .tooLarge
  }

  /// Adds the IDs `effect` touches anywhere, reading the footprint a deep
  /// subtree kept instead of walking it. The walk uses an explicit stack,
  /// since a branch can nest deeper than native recursion can go; the sets do
  /// not depend on the order it visits nodes in.
  mutating func collect<Action, Output>(_ effect: ReducerEffect<Action, Output>) {
    var pending = [effect]
    while let current = pending.popLast() {
      if case .kept(let kept) = current.footprintMemo {
        formUnion(kept)
        continue
      }
      let operation = current.operation
      insertOwnIDs(of: operation)
      operation.appendNestedEffects(to: &pending)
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

/// Which branches of one `merge` touch each ID, for the recursive walk.
private struct MergeBranches {
  private enum Holders {
    case one(Int)
    case several
  }

  private var lanes: [AnyEffectID: Holders] = [:]
  private var cancelled: [AnyEffectID: Holders] = [:]
  private var released: [AnyEffectID: Holders] = [:]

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

  func otherBranch(than branch: Int, requestsLane id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: lanes, holds: id)
  }

  func otherBranch(than branch: Int, cancels id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: cancelled, holds: id)
  }

  func otherBranch(than branch: Int, releasesWorkUnder id: AnyEffectID) -> Bool {
    Self.another(than: branch, in: released, holds: id)
  }
}

/// The other branches of every `merge` enclosing the node the walk decides.
private struct MergeSiblings {
  /// The levels of the recursive walk: each `merge` with the branch the walk
  /// is in.
  private var levels: [(branches: MergeBranches, branch: Int)] = []
  /// For the explicit-stack walk instead of levels: how many times the
  /// other branches of the enclosing `merge` levels touch each ID. A branch
  /// the walk finished counts every touch, a branch it has yet to walk one
  /// for each ID it touches, so an ID is touched elsewhere exactly when it
  /// has a count.
  private var counts: EffectTouchCounts?

  /// Siblings the walk counts as it enters, moves through and leaves
  /// branches.
  static func counting() -> MergeSiblings {
    var siblings = MergeSiblings()
    siblings.counts = EffectTouchCounts()
    return siblings
  }

  /// The siblings of `branch`'s subtree in a `merge` whose branches are
  /// `branches`.
  func entering(branch: Int, of branches: MergeBranches) -> MergeSiblings {
    guard !branches.isEmpty else { return self }
    var siblings = self
    siblings.levels.append((branches, branch))
    return siblings
  }

  /// Counts `touches` as touches of another branch, or stops counting them
  /// with a `sign` of -1.
  mutating func count(_ touches: EffectTouchCounts, sign: Int) {
    guard counts != nil else { return }
    Self.count(touches.lanes, sign: sign, into: &counts!.lanes)
    Self.count(touches.cancelled, sign: sign, into: &counts!.cancelled)
    Self.count(touches.released, sign: sign, into: &counts!.released)
  }

  /// Counts one touch of every ID in `footprint`, or stops counting it with a
  /// `sign` of -1.
  mutating func count(_ footprint: EffectFootprint, sign: Int) {
    guard counts != nil else { return }
    for id in footprint.laneIDs { Self.count(id, by: sign, into: &counts!.lanes) }
    for id in footprint.cancelledIDs { Self.count(id, by: sign, into: &counts!.cancelled) }
    for id in footprint.releasedIDs { Self.count(id, by: sign, into: &counts!.released) }
  }

  private static func count(
    _ table: [AnyEffectID: Int], sign: Int, into counts: inout [AnyEffectID: Int]
  ) {
    for (id, count) in table {
      Self.count(id, by: sign * count, into: &counts)
    }
  }

  private static func count(
    _ id: AnyEffectID, by delta: Int, into counts: inout [AnyEffectID: Int]
  ) {
    let total = counts[id, default: 0] + delta
    assert(total >= 0, "the walk stopped counting a touch it did not count")
    counts[id] = total == 0 ? nil : total
  }

  /// Whether another branch of an enclosing `merge` cancels `id`.
  func cancel(_ id: AnyEffectID) -> Bool {
    if let counts { return counts.cancelled[id] != nil }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, cancels: id) }
  }

  /// Whether another branch of an enclosing `merge` requests `lane` or
  /// cancels one of `cancellationIDs`, so that the order of the `merge`
  /// children can change what the lane admits.
  func mayReorder(laneRequest lane: AnyEffectID, cancellationIDs: [AnyEffectID]) -> Bool {
    if let counts {
      return counts.lanes[lane] != nil || cancellationIDs.contains { counts.cancelled[$0] != nil }
    }
    return levels.contains { level in
      level.branches.otherBranch(than: level.branch, requestsLane: lane)
        || cancellationIDs.contains { level.branches.otherBranch(than: level.branch, cancels: $0) }
    }
  }

  /// Whether another branch of an enclosing `merge` can release work under
  /// `id`.
  func releaseWork(under id: AnyEffectID) -> Bool {
    if let counts { return counts.released[id] != nil }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, releasesWorkUnder: id) }
  }

  /// Whether another branch of an enclosing `merge` can release work at all.
  /// Without one, no holder of a lane is released and its admission cannot
  /// change.
  private var mayReleaseAnyWork: Bool {
    if let counts { return !counts.released.isEmpty }
    return !levels.isEmpty
  }

  /// Whether another branch can change what `lane` answers a request of
  /// `policy` by releasing a request that holds it.
  func mayChangeAdmission(
    policy: EffectExecutionPolicy.Kind, sequence: UInt64, lane: EffectRunLaneView?
  ) -> Bool {
    guard let lane, mayReleaseAnyWork else { return false }
    let laneWithoutCancelledHolders = lane.afterCancellation(of: releaseWork(under:))
    guard laneWithoutCancelledHolders != lane else { return false }
    return !EffectRunScheduler.decide(policy: policy, sequence: sequence, lane: lane)
      .hasSameOutcome(
        as: EffectRunScheduler.decide(
          policy: policy, sequence: sequence, lane: laneWithoutCancelledHolders))
  }
}
