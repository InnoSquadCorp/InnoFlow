// MARK: - DeepEffectTreeTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import Synchronization
import Testing

// An effect folded in one child at a time nests a level per child. Lifting
// such a tree through `Scope`, rebuilding it with `map` or `mapOutput`, and
// releasing it must not take native stack in proportion to its depth: these
// tests run in a debug build on the main thread, whose stack a recursive walk
// of these depths overflows. The rebuilt tree must be the tree the recursive
// transforms build, node for node, because a Store runs the children of an
// effect at job levels that follow its shape.

private let liftedDepth = 5_000
private let releasedDepth = 100_000

enum DeepEffectFold: String, CaseIterable, Sendable, CustomTestStringConvertible {
  case leftMerge
  case rightMerge
  case leftConcatenate
  case rightConcatenate

  var testDescription: String { rawValue }

  var isConcatenation: Bool { self == .leftConcatenate || self == .rightConcatenate }

  /// `leaves` folded in one at a time, which nests a level per leaf.
  func fold<Action: Sendable, Output: Sendable>(
    _ leaves: [ReducerEffect<Action, Output>]
  ) -> ReducerEffect<Action, Output> {
    switch self {
    case .leftMerge:
      return leaves.reduce(.none) { .merge($0, $1) }
    case .rightMerge:
      return leaves.reversed().reduce(.none) { .merge($1, $0) }
    case .leftConcatenate:
      return leaves.reduce(.none) { .concatenate($0, $1) }
    case .rightConcatenate:
      return leaves.reversed().reduce(.none) { .concatenate($1, $0) }
    }
  }
}

private struct DeepChildFeature: Reducer {
  struct State: Equatable, Sendable {
    var received: [Int] = []
  }

  enum Action: Equatable, Sendable {
    case start(DeepEffectFold)
    case leaf(Int)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let fold):
      return fold.fold((0..<liftedDepth).map { .send(.leaf($0)) })
    case .leaf(let value):
      state.received.append(value)
      return .none
    }
  }
}

private struct DeepParentFeature: Reducer {
  struct State: Equatable, Sendable {
    var child = DeepChildFeature.State()
  }

  enum Action: Equatable, Sendable {
    case child(DeepChildFeature.Action)
  }

  static let childPath = CasePath<Action, DeepChildFeature.Action>(
    embed: { .child($0) },
    extract: { action in
      guard case .child(let childAction) = action else { return nil }
      return childAction
    }
  )

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    Scope(state: \State.child, action: Self.childPath, reducer: DeepChildFeature())
      .reduce(into: &state, action: action)
  }
}

/// The values a transform was called with, in call order.
private final class TransformCalls: Sendable {
  private let values = Mutex<[Int]>([])

  func record(_ value: Int) -> Int {
    values.withLock { $0.append(value) }
    return value
  }

  var recorded: [Int] { values.withLock { $0 } }
}

/// The nodes of `effect` in pre-order, children in order. Walks with an
/// explicit stack, so a deep tree takes no native stack per level.
private func shape<Action, Output>(
  of effect: ReducerEffect<Action, Output>,
  action: (Action) -> String = { "\($0)" },
  output: (Output) -> String = { "\($0)" }
) -> [String] {
  var nodes: [String] = []
  var pending = [effect]
  while let next = pending.popLast() {
    switch next.operation {
    case .none:
      nodes.append("none")
    case .send(let value):
      nodes.append("send \(action(value))")
    case .output(let value):
      nodes.append("output \(output(value))")
    case .run(let priority, _):
      nodes.append("run \(String(describing: priority))")
    case .scheduledRun(let id, let policy, let priority, let onAdmission, _):
      nodes.append(
        "scheduledRun \(id) \(policy) \(String(describing: priority)) \(onAdmission != nil)")
    case .merge(let children):
      nodes.append("merge \(children.count)")
      pending.append(contentsOf: children.reversed())
    case .concatenate(let children):
      nodes.append("concatenate \(children.count)")
      pending.append(contentsOf: children.reversed())
    case .cancel(let id):
      nodes.append("cancel \(id)")
    case .cancellable(let nested, let id, let cancelInFlight):
      nodes.append("cancellable \(id) \(cancelInFlight)")
      pending.append(nested)
    case .debounce(let nested, let id, let interval):
      nodes.append("debounce \(id) \(interval)")
      pending.append(nested)
    case .throttle(let nested, let id, let interval, let leading, let trailing):
      nodes.append("throttle \(id) \(interval) \(leading) \(trailing)")
      pending.append(nested)
    case .animation(let nested, let animation):
      nodes.append("animation \(animation)")
      pending.append(nested)
    case .optionalChild(let slot, let before, let after, let child, let parent):
      nodes.append(
        "optionalChild \(slot) \(String(describing: before)) \(String(describing: after))")
      pending.append(parent)
      pending.append(child)
    case .lifetimeScope(let id, let nested):
      nodes.append("lifetimeScope \(id)")
      pending.append(nested)
    case .owned(let owner, let nested):
      nodes.append("owned \(owner.cancellationID)")
      pending.append(nested)
    case .diagnosticDrop(let value, let reason):
      nodes.append("drop \(action(value)) \(reason)")
    }
  }
  return nodes
}

/// The values of the nodes of `kinds` in a shape, in pre-order.
private func values(_ kinds: Set<String>, in shape: [String]) -> [Int] {
  shape.compactMap { node in
    let words = node.split(separator: " ")
    guard words.count > 1, kinds.contains(String(words[0])) else { return nil }
    return Int(words[1])
  }
}

/// A tree that nests `depth` levels and uses every kind of node that a
/// transform rebuilds and a test can build: leaves that carry identifiers,
/// wrappers around the deep spine, and side subtrees just below the depth at
/// which the transforms stop recursing.
private func mixedTree(depth: Int) -> ReducerEffect<Int, Int> {
  let animation = EffectAnimation(description: "fade", perform: { $0() })
  func leaf(_ value: Int) -> ReducerEffect<Int, Int> {
    switch value % 6 {
    case 0: return .send(value)
    case 1: return .output(value)
    case 2:
      return ReducerEffect<Int, Int>.send(value).cancellable(EffectID(value), cancelInFlight: true)
    case 3:
      return ReducerEffect<Int, Int>.output(value).debounce(
        EffectID("d\(value)"), for: .milliseconds(value))
    case 4: return .reportDrop(value, reason: .missingChildState)
    default: return .cancel(EffectID(value))
    }
  }
  var tree: ReducerEffect<Int, Int> = .none
  for level in 0..<depth {
    switch level % 5 {
    case 0: tree = .merge(tree, leaf(level))
    case 1: tree = .concatenate(leaf(level), tree)
    case 2: tree = .merge(leaf(level), tree, .send(-level))
    case 3: tree = .concatenate(tree, leaf(level)).cancellable(EffectID(-level))
    default:
      tree = .merge(tree, leaf(level)).throttle(EffectID(-level), for: .seconds(1))
    }
    if level % 7 == 0 { tree = tree.debounce(EffectID("level \(level)"), for: .seconds(1)) }
    if level % 11 == 0 {
      tree = tree.throttle(
        EffectID(level), for: .seconds(2), leading: level % 2 == 0, trailing: true)
    }
    if level % 13 == 0 { tree = tree.applyingAnimation(animation) }
    if level > 0, level % 97 == 0 {
      let side = DeepEffectFold.rightConcatenate.fold((0..<30).map { leaf(level * 1_000 + $0) })
      tree = .merge(side, tree)
    }
  }
  return tree
}

@MainActor
@Suite("Deep effect trees", .serialized, .timeLimit(.minutes(5)))
struct DeepEffectTreeTests {
  @Test("A deep fold lifted through Scope reduces every action", arguments: DeepEffectFold.allCases)
  func liftedDeepFoldReducesEveryAction(_ fold: DeepEffectFold) async {
    let store = Store(reducer: DeepParentFeature(), initialState: .init())

    await store.send(.child(.start(fold))).finish()

    let received = store.state.child.received
    let expected = Array(0..<liftedDepth)
    if fold.isConcatenation {
      #expect(received == expected, "a concatenation reduces its actions in order")
    } else {
      #expect(received.sorted() == expected)
    }
  }

  @Test("map and mapOutput rebuild a tree node for node", arguments: [8, liftedDepth])
  func transformsRebuildTheSameTree(depth: Int) {
    let tree = mixedTree(depth: depth)
    let treeShape = shape(of: tree)

    let actionCalls = TransformCalls()
    let mapped = tree.map { actionCalls.record($0) * 2 }
    #expect(shape(of: mapped) == shape(of: tree, action: { "\($0 * 2)" }))
    #expect(actionCalls.recorded == values(["send", "drop"], in: treeShape))
    #expect(mapped.potentialCancellationIDs == tree.potentialCancellationIDs)
    #expect(mapped.mayRequestCancellation == tree.mayRequestCancellation)
    #expect(mapped.containsLifetimeMetadata == tree.containsLifetimeMetadata)

    let outputCalls = TransformCalls()
    let outputMapped = tree.mapOutput { outputCalls.record($0) * 3 }
    #expect(shape(of: outputMapped) == shape(of: tree, output: { "\($0 * 3)" }))
    #expect(outputCalls.recorded == values(["output"], in: treeShape))
    #expect(outputMapped.potentialCancellationIDs == tree.potentialCancellationIDs)
  }

  @Test("A deep tree collects the cancellation identifiers of every level")
  func deepTreeCollectsEveryIdentifier() {
    let ids = (0..<liftedDepth).map { AnyEffectID(EffectID($0)) }
    let tree = DeepEffectFold.leftMerge.fold(
      (0..<liftedDepth).map { EffectTask<Int>.send($0).cancellable(EffectID($0)) })

    #expect(tree.potentialCancellationIDs == Set(ids))
    #expect(
      DeepEffectFold.rightConcatenate.fold([EffectTask<Int>](repeating: .send(1), count: 100))
        .potentialCancellationIDs.isEmpty)
  }

  // One fold of each kind, nested on either side, keeps a debug run short.
  @Test(
    "Releasing a deep fold takes no native stack per level",
    arguments: [DeepEffectFold.leftMerge, .rightConcatenate]
  )
  func releasingDeepFold(_ fold: DeepEffectFold) {
    var tree: EffectTask<Int>? = fold.fold((0..<releasedDepth).map { .send($0) })
    #expect(tree?.isNone == false)
    tree = nil
    #expect(tree == nil)
  }

  @Test("Releasing a deep tree keeps the deep subtrees another tree still holds")
  func releasingKeepsSharedSubtrees() {
    let shared = DeepEffectFold.leftConcatenate.fold((0..<1_000).map { EffectTask<Int>.send($0) })
    let sharedShape = shape(of: shared)
    var tree: EffectTask<Int>? = (0..<2_000).reduce(EffectTask<Int>.none) { tree, level in
      .merge(tree, level % 500 == 0 ? shared : .send(-level))
    }
    #expect(tree.map { values(["send"], in: shape(of: $0)).count } == 4 * 1_000 + 1_996)

    tree = nil

    #expect(shape(of: shared) == sharedShape)
  }
}
