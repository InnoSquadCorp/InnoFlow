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
  /// a branch it has yet to walk by the touches in it. A `merge` it finishes
  /// hands the touches it counted to the enclosing `merge`, so a fold that
  /// nests its earlier effects in its first branch costs the same at every
  /// level, however many IDs it holds.
  ///
  /// A later branch that nests deeply would be counted again at every
  /// `merge` level it nests. At the first `merge` with such a branch, the
  /// walk indexes that `merge`'s subtree in pre-order, and inside it the
  /// largest branch of a `merge`, when it is a later one, is not counted:
  /// the siblings look up what it touches in the index instead. So a fold
  /// that nests its earlier effects in a later branch costs the same at
  /// every level as well. Every branch counted there is smaller than half its
  /// `merge`, and every shallow branch counted elsewhere is fewer levels
  /// above its nodes than a deep tree nests, so the walk counts a node for a
  /// bounded or logarithmic number of `merge` levels, and looks up a
  /// logarithmic number of branches at once at most.
  private func acceptSynchronousCancellationsWithoutRecursion(
    in effect: ReducerEffect<Action, Output>,
    context: EffectExecutionContext,
    turn: inout ReductionTurnState
  ) -> Bool {
    var siblings = MergeSiblings.counting()
    var frames: [ReductionTurnFrame<Action, Output>] = []
    // The subtree the walk indexed, while it is in it, and the frame of the
    // `merge` at its root.
    var index: EffectTouchIndex?
    var indexRoot = 0
    // The node the walk decides next, with its position in the pre-order of
    // the indexed subtree when it is in one.
    var visiting:
      (effect: ReducerEffect<Action, Output>, context: EffectExecutionContext, position: Int?)? =
        (effect, context, nil)
    // Whether the subtree walked last completes without asynchronous work,
    // and what it touches.
    var completes = true
    var finished = FinishedTouches()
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
          // A nested effect follows its parent in the pre-order.
          visiting = (nested, nestedContext, node.position.map { $0 + 1 })
        case .merge(let children):
          guard let first = children.first else {
            completes = true
            finished = FinishedTouches()
            break
          }
          var position = node.position
          // A key path would be instantiated for the generic arguments at
          // every level.
          if position == nil, children.dropFirst().contains(where: { $0.isDeep }) {
            let subtree = EffectTouchIndex(node.effect)
            siblings.lookUp(in: subtree)
            index = subtree
            indexRoot = frames.count
            position = 0
          }
          // The branches after the one the walk is in are siblings it has
          // yet to walk: in an indexed subtree the largest one by its place
          // in the pre-order when it is one of them, the others by their
          // touches.
          guard let index, let position else {
            for child in children.dropFirst() {
              siblings.count(.of(child), sign: 1)
            }
            frames.append(
              ReductionTurnFrame(
                children: children, context: node.context, isMerge: true, next: 1))
            visiting = (first, node.context, nil)
            break
          }
          let largest = index.largestSubtree(from: position + 1, count: children.count)
          for (branch, child) in children.enumerated().dropFirst() where branch != largest.offset {
            siblings.count(.of(child), sign: 1)
          }
          if largest.offset > 0 {
            siblings.lookUp(largest.range)
          }
          frames.append(
            ReductionTurnFrame(
              children: children, context: node.context, isMerge: true, next: 1,
              nextPosition: index.end(of: position + 1),
              lookedUpBranch: largest.offset > 0 ? largest.offset : nil))
          visiting = (first, node.context, position + 1)
        case .concatenate(let children):
          // The frame checks the context before the first child as well.
          frames.append(
            ReductionTurnFrame(
              children: children, context: node.context, isMerge: false, next: 0,
              nextPosition: node.position.map { $0 + 1 }))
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
            if index != nil, frames.count == indexRoot {
              // The walk leaves the subtree it indexed.
              siblings.stopLookingUpInIndex()
              index = nil
            }
            continue
          }
          // The finished branch is a sibling of the next one, which no
          // longer is one.
          siblings.count(child.uncounted, sign: 1)
          frame.touches.absorb(&child.counted)
          frame.touches.absorb(&child.uncounted)
          if frame.next == frame.lookedUpBranch {
            siblings.stopLookingUp()
          } else {
            siblings.count(.of(frame.children[frame.next]), sign: -1)
          }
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
        visiting = (frame.children[frame.next], frame.context, frame.nextPosition)
        if let index, let position = frame.nextPosition {
          frame.nextPosition = index.end(of: position)
        }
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
  /// The position of that child in the pre-order of the indexed subtree,
  /// when the walk is in one.
  var nextPosition: Int?
  /// The child of a `merge` whose touches the siblings look up instead of
  /// counting them, until the walk moves into it.
  var lookedUpBranch: Int?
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
    guard let touch = operation.ownTouch else { return }
    if touch.requestsLane {
      lanes[touch.id, default: 0] += 1
    }
    if touch.cancels {
      cancelled[touch.id, default: 0] += 1
    }
    if touch.releases {
      released[touch.id, default: 0] += 1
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

/// The IDs one subtree touches anywhere: work the interpreter reaches only
/// after awaiting, and delayed work, count as much as work it reaches at once.
private struct EffectFootprint {
  /// Lanes the subtree requests.
  var laneIDs: Set<AnyEffectID> = []
  /// IDs the subtree cancels, its own sequence included (`.cancel`).
  var cancelledIDs: Set<AnyEffectID> = []
  /// IDs the subtree requests any cancellation of, which can release work
  /// another effect owns under them: `.cancel`, `cancelInFlight: true`, a
  /// `latest` lane request or a debounce request. A throttle request decides
  /// only its own window and releases nothing.
  var releasedIDs: Set<AnyEffectID> = []

  /// The footprint of `effect`, walked with an explicit stack, since a branch
  /// can nest deeper than native recursion can go. The sets do not depend on
  /// the order it visits nodes in.
  static func of<Action, Output>(_ effect: ReducerEffect<Action, Output>) -> EffectFootprint {
    var footprint = EffectFootprint()
    var pending = [effect]
    while let current = pending.popLast() {
      let operation = current.operation
      if let touch = operation.ownTouch {
        if touch.requestsLane {
          footprint.laneIDs.insert(touch.id)
        }
        if touch.cancels {
          footprint.cancelledIDs.insert(touch.id)
        }
        if touch.releases {
          footprint.releasedIDs.insert(touch.id)
        }
      }
      operation.appendNestedEffects(to: &pending)
    }
    return footprint
  }
}

/// The ID one node touches itself, and how.
private struct EffectOwnTouch {
  let id: AnyEffectID
  /// A scheduled run requests the lane of its ID.
  var requestsLane = false
  /// A `.cancel` cancels its ID, its own sequence included.
  var cancels = false
  /// The node requests a cancellation of its ID, which can release work
  /// another effect owns under it: `.cancel`, `cancelInFlight: true`, a
  /// `latest` lane request or a debounce request. A throttle request decides
  /// only its own window and releases nothing.
  var releases = false
}

extension ReducerEffect.Operation {
  /// What this operation touches itself, not what its nested effects do.
  fileprivate var ownTouch: EffectOwnTouch? {
    switch self {
    case .scheduledRun(let id, let policy, _, _, _):
      if case .latest = policy {
        return EffectOwnTouch(id: id, requestsLane: true, releases: true)
      }
      return EffectOwnTouch(id: id, requestsLane: true)
    case .cancel(let id):
      return EffectOwnTouch(id: id, cancels: true, releases: true)
    case .cancellable(_, let id, let cancelInFlight):
      return cancelInFlight ? EffectOwnTouch(id: id, releases: true) : nil
    case .debounce(_, let id, _):
      return EffectOwnTouch(id: id, releases: true)
    case .none, .send, .output, .run, .throttle, .merge, .concatenate, .animation, .owned,
      .lifetimeScope, .optionalChild, .diagnosticDrop:
      return nil
    }
  }
}

/// Which IDs one kind of touch concerns.
private enum EffectTouchKind {
  /// Lane requests.
  case lane
  /// `.cancel` requests.
  case cancel
  /// Requests that can release work another effect owns.
  case release
}

/// The pre-order of a subtree the explicit-stack walk decides, and which of
/// its nodes touch each ID, so the siblings can tell whether a branch the
/// walk has yet to walk touches an ID without counting that branch's
/// touches first.
private struct EffectTouchIndex {
  /// For the node at each position of the pre-order, the position after its
  /// subtree.
  private var ends: [Int] = []
  /// For each kind of touch and ID, the positions of the nodes that touch
  /// it, in increasing order.
  private var lanes: [AnyEffectID: [Int]] = [:]
  private var cancelled: [AnyEffectID: [Int]] = [:]
  private var released: [AnyEffectID: [Int]] = [:]
  /// The positions of the nodes that release work under any ID, in
  /// increasing order.
  private var releasing: [Int] = []

  /// Numbers the nodes of `effect` in the order the walk reaches them: a
  /// node, then the subtrees of its nested effects in their order.
  init<Action, Output>(_ effect: ReducerEffect<Action, Output>) {
    // An entry without an effect ends the subtree of the node at its position.
    var pending: [(effect: ReducerEffect<Action, Output>?, position: Int)] = [(effect, 0)]
    var nested: [ReducerEffect<Action, Output>] = []
    while let entry = pending.popLast() {
      guard let node = entry.effect else {
        ends[entry.position] = ends.count
        continue
      }
      let position = ends.count
      ends.append(position)
      let operation = node.operation
      if let touch = operation.ownTouch {
        record(touch, at: position)
      }
      pending.append((nil, position))
      operation.appendNestedEffects(to: &nested)
      // The first nested effect is numbered first.
      while let child = nested.popLast() {
        pending.append((child, 0))
      }
    }
  }

  private mutating func record(_ touch: EffectOwnTouch, at position: Int) {
    if touch.requestsLane {
      lanes[touch.id, default: []].append(position)
    }
    if touch.cancels {
      cancelled[touch.id, default: []].append(position)
    }
    if touch.releases {
      released[touch.id, default: []].append(position)
      releasing.append(position)
    }
  }

  /// The position after the subtree of the node at `position`.
  func end(of position: Int) -> Int {
    ends[position]
  }

  /// The largest of `count` consecutive subtrees, the first of which starts at
  /// `position`: its offset among them, the first of equal ones, and its
  /// positions.
  func largestSubtree(from position: Int, count: Int) -> (offset: Int, range: Range<Int>) {
    var largest = (offset: 0, range: position..<ends[position])
    var start = ends[position]
    for offset in 1..<max(count, 1) {
      let range = start..<ends[start]
      if range.count > largest.range.count {
        largest = (offset, range)
      }
      start = range.upperBound
    }
    return largest
  }

  /// Whether a node at a position in `range` touches `id` that way.
  func touches(_ kind: EffectTouchKind, _ id: AnyEffectID, in range: Range<Int>) -> Bool {
    let positions =
      switch kind {
      case .lane: lanes[id]
      case .cancel: cancelled[id]
      case .release: released[id]
      }
    guard let positions else { return false }
    return Self.contains(positions, in: range)
  }

  /// Whether a node at a position in `range` releases work under any ID.
  func releasesAnyWork(in range: Range<Int>) -> Bool {
    Self.contains(releasing, in: range)
  }

  /// Whether `positions`, in increasing order, hold one in `range`.
  private static func contains(_ positions: [Int], in range: Range<Int>) -> Bool {
    // The first position at or after the start of the range.
    var low = 0
    var high = positions.count
    while low < high {
      let middle = (low + high) / 2
      if positions[middle] < range.lowerBound {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low < positions.count && positions[low] < range.upperBound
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
  /// For the explicit-stack walk instead of levels: what the other branches
  /// of the enclosing `merge` levels touch.
  private var counted: CountedSiblings?

  /// Siblings the walk counts as it enters, moves through and leaves
  /// branches.
  static func counting() -> MergeSiblings {
    var siblings = MergeSiblings()
    siblings.counted = CountedSiblings()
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
    counted?.count(touches, sign: sign)
  }

  /// Looks up branches in `index` from now on, until
  /// `stopLookingUpInIndex()`.
  mutating func lookUp(in index: EffectTouchIndex) {
    counted?.index = index
  }

  /// Looks up the touches of the branch at `range` of the indexed pre-order
  /// as touches of another branch, until `stopLookingUp()`.
  mutating func lookUp(_ range: Range<Int>) {
    counted?.lookedUp.append(range)
  }

  /// Stops looking up the touches of the branch looked up last.
  mutating func stopLookingUp() {
    counted?.lookedUp.removeLast()
  }

  /// Stops looking up branches in the index, once the walk has moved into
  /// every branch it looked up there.
  mutating func stopLookingUpInIndex() {
    assert(counted?.lookedUp.isEmpty ?? true, "the walk left a branch it looks up")
    counted?.index = nil
  }

  /// Whether another branch of an enclosing `merge` cancels `id`.
  func cancel(_ id: AnyEffectID) -> Bool {
    if let counted { return counted.touches(.cancel, id) }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, cancels: id) }
  }

  /// Whether another branch of an enclosing `merge` requests `lane` or
  /// cancels one of `cancellationIDs`, so that the order of the `merge`
  /// children can change what the lane admits.
  func mayReorder(laneRequest lane: AnyEffectID, cancellationIDs: [AnyEffectID]) -> Bool {
    if let counted {
      return counted.touches(.lane, lane)
        || cancellationIDs.contains { counted.touches(.cancel, $0) }
    }
    return levels.contains { level in
      level.branches.otherBranch(than: level.branch, requestsLane: lane)
        || cancellationIDs.contains { level.branches.otherBranch(than: level.branch, cancels: $0) }
    }
  }

  /// Whether another branch of an enclosing `merge` can release work under
  /// `id`.
  func releaseWork(under id: AnyEffectID) -> Bool {
    if let counted { return counted.touches(.release, id) }
    return levels.contains { $0.branches.otherBranch(than: $0.branch, releasesWorkUnder: id) }
  }

  /// Whether another branch of an enclosing `merge` can release work at all.
  /// Without one, no holder of a lane is released and its admission cannot
  /// change.
  private var mayReleaseAnyWork: Bool {
    if let counted { return counted.releasesAnyWork }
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

/// What the other branches of the `merge` levels enclosing the node the
/// explicit-stack walk decides touch.
private struct CountedSiblings {
  /// How many times the branches counted touch each ID. A branch the walk
  /// finished counts every touch, a branch it has yet to walk every touch in
  /// it, so an ID is touched there exactly when it has a count.
  private var counts = EffectTouchCounts()
  /// The pre-order of the subtree the walk indexed, while it is in it.
  var index: EffectTouchIndex?
  /// The positions of the branches the walk has yet to walk whose touches are
  /// looked up in `index` instead of counted, the innermost last.
  var lookedUp: [Range<Int>] = []

  /// Whether another branch touches `id` that way.
  func touches(_ kind: EffectTouchKind, _ id: AnyEffectID) -> Bool {
    let count =
      switch kind {
      case .lane: counts.lanes[id]
      case .cancel: counts.cancelled[id]
      case .release: counts.released[id]
      }
    guard count == nil else { return true }
    guard let index else { return false }
    return lookedUp.contains { index.touches(kind, id, in: $0) }
  }

  /// Whether another branch releases work under any ID.
  var releasesAnyWork: Bool {
    guard counts.released.isEmpty else { return true }
    guard let index else { return false }
    return lookedUp.contains { index.releasesAnyWork(in: $0) }
  }

  /// Counts `touches`, or stops counting them with a `sign` of -1.
  mutating func count(_ touches: EffectTouchCounts, sign: Int) {
    Self.count(touches.lanes, sign: sign, into: &counts.lanes)
    Self.count(touches.cancelled, sign: sign, into: &counts.cancelled)
    Self.count(touches.released, sign: sign, into: &counts.released)
  }

  private static func count(
    _ table: [AnyEffectID: Int], sign: Int, into counts: inout [AnyEffectID: Int]
  ) {
    for (id, count) in table {
      let total = counts[id, default: 0] + sign * count
      assert(total >= 0, "the walk stopped counting a touch it did not count")
      counts[id] = total == 0 ? nil : total
    }
  }
}
