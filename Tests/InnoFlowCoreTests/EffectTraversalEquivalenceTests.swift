// MARK: - EffectTraversalEquivalenceTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

private typealias TraversedEffect = ReducerEffect<Int, Never>

/// SplitMix64, so every run builds the same trees.
private struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

private struct SlotRoot: Sendable {
  var child: Int?
}

/// The ID the end of a deep tree's spine cancels.
private let spineEndID = "spine-end"

/// Random effect trees for one seed: cancellations, debounces, throttles,
/// scheduled runs of every policy, owners (one of them invalidated) and, for
/// preparation, optional children and lifetime scopes.
private struct TreeGenerator {
  private var random: SeededGenerator
  private let owners: [ChildLifetimeOwner]
  private let slots: [ChildLifetimeSlot]
  private let projections: [ChildLifetimeProjection]
  private let carriesLifetimes: Bool

  init(seed: UInt64, carriesLifetimes: Bool) {
    random = SeededGenerator(seed: seed)
    let owners = [ChildLifetimeOwner(), ChildLifetimeOwner(), ChildLifetimeOwner()]
    owners[2].invalidate()
    self.owners = owners
    slots = (1...3).map { line in
      ChildLifetimeSlot(
        state: \SlotRoot.child, instanceID: { $0 }, file: "slot", line: UInt(line), column: 1)
    }
    projections = (1...2).map { index in
      ChildLifetimeProjection(id: AnyEffectID(EffectID("projection-\(index)")), read: { _ in nil })
    }
    self.carriesLifetimes = carriesLifetimes
  }

  private mutating func number(_ count: Int) -> Int {
    Int.random(in: 0..<count, using: &random)
  }

  private mutating func id() -> EffectID<Int> { EffectID(number(4)) }

  private mutating func identity() -> AnyEffectID? {
    number(3) == 0 ? nil : AnyEffectID(EffectID(number(2)))
  }

  mutating func leaf() -> TraversedEffect {
    switch number(10) {
    case 0: return .send(number(100))
    case 1: return .run { _ in }
    case 2: return .run(id: id(), policy: .latest) { _, _ in }
    case 3: return .run(id: id(), policy: .serial(maxPending: 1)) { _, _ in }
    case 4: return .run(id: id(), policy: .dropWhileRunning) { _, _ in }
    case 5, 6: return .cancel(id())
    case 7: return TraversedEffect.send(1).debounce(id(), for: .seconds(1))
    case 8: return TraversedEffect.send(2).throttle(id(), for: .seconds(1))
    default: return TraversedEffect.send(3).cancellable(id(), cancelInFlight: number(2) == 0)
    }
  }

  /// `inner` wrapped in one more level, with random siblings at most
  /// `siblingDepth` levels deep.
  private mutating func wrap(_ inner: TraversedEffect, siblingDepth: Int) -> TraversedEffect {
    switch number(carriesLifetimes ? 9 : 7) {
    case 0, 1:
      var children = [tree(depth: siblingDepth), tree(depth: siblingDepth)]
      children.insert(inner, at: number(3))
      return TraversedEffect(operation: .merge(children))
    case 2, 3:
      var children = [tree(depth: siblingDepth)]
      children.insert(inner, at: number(2))
      return TraversedEffect(operation: .concatenate(children))
    case 4:
      return inner.cancellable(id(), cancelInFlight: number(2) == 0)
    case 5:
      return TraversedEffect(operation: .owned(owner: owners[number(owners.count)], effect: inner))
    case 6:
      return inner.applyingAnimation(EffectAnimation(description: "fade", perform: { $0() }))
    case 7:
      let other = tree(depth: siblingDepth)
      let swapped = number(2) == 0
      return TraversedEffect(
        operation: .optionalChild(
          slot: slots[number(slots.count)], before: identity(), after: identity(),
          child: swapped ? other : inner, parent: swapped ? inner : other))
    default:
      return TraversedEffect(
        operation: .lifetimeScope(id: projections[number(projections.count)], effect: inner))
    }
  }

  /// A random tree at most `depth` levels deep.
  mutating func tree(depth: Int) -> TraversedEffect {
    var effect = leaf()
    guard depth > 0 else { return effect }
    for _ in 0..<number(depth + 1) {
      effect = wrap(effect, siblingDepth: depth - 1)
    }
    return effect
  }

  /// A tree `depth` levels deep along one spine that ends in a `.cancel` of
  /// `spineEndID`. A benign spine never stops the reduction-turn walk before
  /// its end; a random one can.
  mutating func deepTree(depth: Int, benign: Bool) -> TraversedEffect {
    var effect = TraversedEffect.cancel(EffectID(spineEndID))
    for level in 0..<depth {
      guard benign else {
        effect = wrap(effect, siblingDepth: 2)
        continue
      }
      switch number(5) {
      case 0, 1:
        let children = number(2) == 0 ? [effect, leaf()] : [leaf(), effect, leaf()]
        effect = TraversedEffect(operation: .merge(children))
      case 2:
        effect = TraversedEffect(operation: .concatenate([effect, leaf()]))
      case 3:
        effect = effect.cancellable(EffectID(1_000 + level), cancelInFlight: number(2) == 0)
      default:
        effect = TraversedEffect(operation: .owned(owner: owners[number(2)], effect: effect))
      }
    }
    return effect
  }

  /// Run lanes for the IDs the trees request, of every policy.
  mutating func lanes() -> [AnyEffectID: EffectRunLaneView] {
    var lanes: [AnyEffectID: EffectRunLaneView] = [:]
    for raw in 0..<4 {
      let id = AnyEffectID(EffectID(raw))
      let holder = AnyEffectID(EffectID(number(4)))
      let holderSequence = UInt64(number(10))
      switch number(4) {
      case 0:
        continue
      case 1:
        lanes[id] = EffectRunLaneView(
          policy: .latest, holderSequence: holderSequence, pendingCount: 0,
          ownerCancellationIDs: [holder])
      case 2:
        let pending = number(2)
        lanes[id] = EffectRunLaneView(
          policy: .serial(maxPending: 1), holderSequence: holderSequence, pendingCount: pending,
          pendingCancellationIDs: Array(repeating: [holder], count: pending))
      default:
        lanes[id] = EffectRunLaneView(
          policy: .dropWhileRunning, holderSequence: holderSequence, pendingCount: 0)
      }
    }
    return lanes
  }
}

/// Records, in order, every call the reduction-turn pass makes.
@MainActor
private final class RecordingAcceptor: ReductionTurnCancellationAcceptor {
  typealias Action = Int
  typealias Output = Never

  private let lanes: [AnyEffectID: EffectRunLaneView]
  private(set) var events: [String] = []

  init(lanes: [AnyEffectID: EffectRunLaneView]) {
    self.lanes = lanes
  }

  func acceptInReductionTurn(
    _ request: EffectCancellationRequest, context: EffectExecutionContext
  ) {
    events.append("accept \(request) under \(context.cancellationIDs)")
  }

  func runLane(for id: AnyEffectID) -> EffectRunLaneView? {
    events.append("lane \(id)")
    return lanes[id]
  }

  func acceptLatestReplacementInReductionTurn(id: AnyEffectID, context: EffectExecutionContext) {
    events.append("latest \(id) under \(context.cancellationIDs)")
  }
}

/// The nodes of `effect` in pre-order, with every identifier and owner.
private func render(_ effect: TraversedEffect) -> String {
  var lines: [String] = []
  var pending = [effect]
  while let node = pending.popLast() {
    var nested: [TraversedEffect] = []
    switch node.operation {
    case .none: lines.append("none")
    case .send(let action): lines.append("send \(action)")
    case .output: lines.append("output")
    case .run: lines.append("run")
    case .scheduledRun(let id, let policy, _, _, _): lines.append("lane \(id) \(policy)")
    case .cancel(let id): lines.append("cancel \(id)")
    case .diagnosticDrop: lines.append("drop")
    case .merge(let children):
      lines.append("merge \(children.count)")
      nested = children
    case .concatenate(let children):
      lines.append("concatenate \(children.count)")
      nested = children
    case .cancellable(let inner, let id, let cancelInFlight):
      lines.append("cancellable \(id) \(cancelInFlight)")
      nested = [inner]
    case .debounce(let inner, let id, let interval):
      lines.append("debounce \(id) \(interval)")
      nested = [inner]
    case .throttle(let inner, let id, let interval, let leading, let trailing):
      lines.append("throttle \(id) \(interval) \(leading) \(trailing)")
      nested = [inner]
    case .animation(let inner, _):
      lines.append("animation")
      nested = [inner]
    case .optionalChild(_, let before, let after, let child, let parent):
      lines.append("optionalChild \(String(describing: before)) \(String(describing: after))")
      nested = [child, parent]
    case .lifetimeScope(_, let inner):
      lines.append("lifetimeScope")
      nested = [inner]
    case .owned(let owner, let inner):
      lines.append("owned \(owner.generation)")
      nested = [inner]
    }
    pending.append(contentsOf: nested.reversed())
  }
  return lines.joined(separator: "\n")
}

/// `text` with every UUID replaced by a name given in order of appearance,
/// so that two registries' owners compare by where they are used. A UUID
/// without a name stays unnamed when `naming` is false.
private func canonical(_ text: String, names: inout [String: String], naming: Bool) -> String {
  let uuid = #/[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/#
  var result = ""
  var rest = text[...]
  while let match = rest.firstMatch(of: uuid) {
    result += rest[..<match.range.lowerBound]
    let key = String(match.output)
    if let name = names[key] {
      result += name
    } else if naming {
      let name = "owner\(names.count)"
      names[key] = name
      result += name
    } else {
      result += "unnamed"
    }
    rest = rest[match.range.upperBound...]
  }
  return result + rest
}

/// What one walk of optional-child preparation did over several rounds on
/// one registry, with owners named by where they first appear.
private struct PreparationRecord: Equatable {
  var trees: [String] = []
  var invalidated: [String] = []
  var activeOwners = 0

  @MainActor
  init(_ rounds: [TraversedEffect], traversal: EffectTreeTraversal) {
    let registry = ChildLifetimeRegistry()
    var invalidatedIDs: [AnyEffectID] = []
    let rendered = rounds.map { tree in
      render(
        registry.prepareLifetimes(of: tree, traversal: traversal) { invalidatedIDs.append($0) })
    }
    var names: [String: String] = [:]
    trees = rendered.map { canonical($0, names: &names, naming: true) }
    // Closing an owner closes its children in dictionary order, so the
    // invalidations compare as a multiset.
    invalidated = invalidatedIDs.map { canonical("\($0)", names: &names, naming: false) }.sorted()
    activeOwners = registry.activeOwnerCount
  }
}

@MainActor
@Suite("Effect traversal equivalence", .serialized, .timeLimit(.minutes(5)))
struct EffectTraversalEquivalenceTests {
  @Test("Both walks of the reduction-turn pass make the same calls, shallow and deep")
  func reductionTurnWalksAgree() async {
    let context = EffectExecutionContext.unmanaged(sequence: 5)
    var deepTrees = 0
    var reachedSpineEnd = 0
    var events = 0
    // A benign spine adds context IDs and merge levels all the way down, and
    // every node checks its IDs against every level, so depths stay modest.
    for seed in 0..<UInt64(480) {
      var generator = TreeGenerator(seed: seed, carriesLifetimes: false)
      let lanes = generator.lanes()
      let tree =
        seed % 4 == 0
        ? generator.deepTree(depth: 32 + Int(seed % 64), benign: seed % 8 == 0)
        : generator.tree(depth: 6)
      let recursive = RecordingAcceptor(lanes: lanes)
      let iterative = RecordingAcceptor(lanes: lanes)

      let recursiveCompletes = recursive.acceptSynchronousCancellations(
        in: tree, context: context, traversal: .recursive)
      let iterativeCompletes = iterative.acceptSynchronousCancellations(
        in: tree, context: context, traversal: .explicitStack)

      #expect(iterative.events == recursive.events, "seed \(seed)")
      #expect(iterativeCompletes == recursiveCompletes, "seed \(seed)")
      if tree.isDeep { deepTrees += 1 }
      if recursive.events.contains(where: { $0.hasPrefix("accept") && $0.contains(spineEndID) }) {
        reachedSpineEnd += 1
      }
      events += recursive.events.count
      // Each seed is one short turn of the MainActor.
      await Task.yield()
    }
    // The trees exercise the pass: deep ones, walked to their end, and many calls.
    #expect(deepTrees == 120)
    #expect(reachedSpineEnd >= 60)
    #expect(events >= 2_000)
  }

  @Test("The reduction-turn pass walks a fold deeper than native recursion can go")
  func reductionTurnWalksFoldDeeperThanTheStack() {
    // Every send completes without awaiting, so the walk reaches the end. A
    // recursive pass overflowed a debug build's main thread at 10,000 levels
    // and passed at 5,000; twice the deeper depth leaves a margin.
    let leaves = (0..<20_000).map { TraversedEffect.send($0) } + [.cancel(EffectID(spineEndID))]
    let fold = leaves.reversed().reduce(TraversedEffect.none) { .concatenate($1, $0) }
    let acceptor = RecordingAcceptor(lanes: [:])

    let completes = acceptor.acceptSynchronousCancellations(
      in: fold, context: .unmanaged(sequence: 5))

    #expect(completes)
    #expect(acceptor.events.count == 1)
    #expect(acceptor.events.first?.contains(spineEndID) == true)
  }

  @Test("Both walks of optional-child preparation bind the same owners and build the same tree")
  func preparationWalksAgree() async {
    var deepTrees = 0
    var ownedNodes = 0
    for seed in 0..<UInt64(400) {
      var generator = TreeGenerator(seed: seed, carriesLifetimes: true)
      let rounds = (0..<2).map { _ in
        seed % 4 == 0
          ? generator.deepTree(depth: 32 + Int(seed % 200), benign: false)
          : generator.tree(depth: 6)
      }

      let recursive = PreparationRecord(rounds, traversal: .recursive)
      let iterative = PreparationRecord(rounds, traversal: .explicitStack)

      #expect(iterative == recursive, "seed \(seed)")
      deepTrees += rounds.filter(\.isDeep).count
      ownedNodes += recursive.trees.joined().components(separatedBy: "owned owner").count - 1
      await Task.yield()
    }
    #expect(deepTrees == 200)
    #expect(ownedNodes >= 1_000)
  }
}
