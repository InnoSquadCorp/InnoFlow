// MARK: - DeepEffectTreeTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowCore
import Synchronization
import Testing

// An effect folded in one child at a time nests a level per child. Lifting
// such a tree through `Scope`, rebuilding it with `map` or `mapOutput`, and
// releasing it must not take native stack in proportion to its depth. The
// Store test runs in a debug build on the main thread, whose stack a
// recursive walk of `liftedDepth` overflows; the transforms and the release
// run on a thread with a smaller stack, which a recursive walk of a fraction
// of that depth overflows, so they prove the same at a depth that keeps them
// short. The rebuilt tree must be the tree the recursive transforms build,
// node for node, because a Store runs the children of an effect at job levels
// that follow its shape.
//
// The transforms still recurse through a subtree nested fewer than 32
// levels, and a sanitizer build enlarges those frames: under
// AddressSanitizer the shallow subtree of a mixed tree overflowed a secondary
// thread's 512 KiB stack after 23 levels on arm64. The transforms therefore
// run on a quarter of the main thread's stack, which holds that recursion in
// every build. A release takes a few small frames per shallow
// level and runs on a secondary thread's default stack.

// Before the transforms and the release walked deep trees with an explicit
// stack, a lifted fold overflowed the main thread at 2,000 levels (and passed
// at 1,500) and a release overflowed 512 KiB at 2,000 (passed at 1,000).
// Transforms that recursed through every level overflowed 2 MiB with a mixed
// tree of 300 levels (and passed at 200). Each depth is twice the depth that
// overflowed, which leaves a margin.
private let liftedDepth = 4_000
private let transformedDepth = 600
private let releasedDepth = 4_000

// A fold that the interpreter skips, because its cancellation ID was cancelled
// before the walk reached it, is searched for work a cancellation would stop.
// A search that called itself once per level overflowed the main thread at
// 8,000 levels in a debug build (and passed at 6,000) and at 20,000 in a
// release build (and passed at 16,000), so this depth is twice the deeper one.
private let skippedDepth = 40_000

/// The stack of the thread the transforms run on: a quarter of the main
/// thread's.
private let transformStackSize = 2 * 1_024 * 1_024

/// The stack of the thread a release runs on: a secondary thread's default
/// size, a sixteenth of the main thread's.
private let releaseStackSize = 512 * 1_024

/// Runs `body` on a thread whose stack holds `stackSize` bytes and returns
/// its result, so a walk that recursed once per level of a tree would
/// overflow it at a fraction of the depth the main thread allows.
private func onThread<Result: Sendable>(
  stackSize: Int,
  _ body: @escaping @Sendable () -> Result
) async -> Result {
  await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
    let thread = Thread { continuation.resume(returning: body()) }
    thread.stackSize = stackSize
    thread.start()
  }
}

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

/// A mixed tree `depth` levels deep, rebuilt with `map` and `mapOutput`,
/// with what the rebuilt trees must equal.
private struct RebuiltTrees: Sendable {
  let mappedShape: [String]
  let expectedMappedShape: [String]
  let actionCalls: [Int]
  let expectedActionCalls: [Int]
  let mappedKeepsMetadata: Bool
  let outputMappedShape: [String]
  let expectedOutputMappedShape: [String]
  let outputCalls: [Int]
  let expectedOutputCalls: [Int]
  let outputMappedKeepsIdentifiers: Bool

  init(depth: Int) {
    let tree = mixedTree(depth: depth)
    let treeShape = shape(of: tree)

    let actionCalls = TransformCalls()
    let mapped = tree.map { actionCalls.record($0) * 2 }
    mappedShape = shape(of: mapped)
    expectedMappedShape = shape(of: tree, action: { "\($0 * 2)" })
    self.actionCalls = actionCalls.recorded
    expectedActionCalls = values(["send", "drop"], in: treeShape)
    mappedKeepsMetadata =
      mapped.potentialCancellationIDs == tree.potentialCancellationIDs
      && mapped.mayRequestCancellation == tree.mayRequestCancellation
      && mapped.containsLifetimeMetadata == tree.containsLifetimeMetadata

    let outputCalls = TransformCalls()
    let outputMapped = tree.mapOutput { outputCalls.record($0) * 3 }
    outputMappedShape = shape(of: outputMapped)
    expectedOutputMappedShape = shape(of: tree, output: { "\($0 * 3)" })
    self.outputCalls = outputCalls.recorded
    expectedOutputCalls = values(["output"], in: treeShape)
    outputMappedKeepsIdentifiers =
      outputMapped.potentialCancellationIDs == tree.potentialCancellationIDs
  }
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

  @Test("map and mapOutput rebuild a tree node for node", arguments: [8, transformedDepth])
  func transformsRebuildTheSameTree(depth: Int) async {
    let rebuilt = await onThread(stackSize: transformStackSize) { RebuiltTrees(depth: depth) }

    #expect(rebuilt.mappedShape == rebuilt.expectedMappedShape)
    #expect(rebuilt.actionCalls == rebuilt.expectedActionCalls)
    #expect(rebuilt.mappedKeepsMetadata)
    #expect(rebuilt.outputMappedShape == rebuilt.expectedOutputMappedShape)
    #expect(rebuilt.outputCalls == rebuilt.expectedOutputCalls)
    #expect(rebuilt.outputMappedKeepsIdentifiers)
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

  // One fold of each kind, nested on either side.
  @Test(
    "Releasing a deep fold takes no native stack per level",
    arguments: [DeepEffectFold.leftMerge, .rightConcatenate]
  )
  func releasingDeepFold(_ fold: DeepEffectFold) async {
    let released = await onThread(stackSize: releaseStackSize) {
      var tree: EffectTask<Int>? = fold.fold((0..<releasedDepth).map { .send($0) })
      let built = tree?.isNone == false
      tree = nil
      return built && tree == nil
    }
    #expect(released)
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

  @Test(
    "A deep fold whose cancellation ID is cancelled before its walk is skipped",
    arguments: DeepSkippedFold.allCases
  )
  func skippingDeepFold(_ kind: DeepSkippedFold) async {
    let store = Store(reducer: DeepSkippedFeature(), initialState: .init())

    let task = store.send(.start(kind))
    switch kind {
    case .cancellable, .concatenation, .debounced, .throttled:
      // Reduced in this turn, before the interpreter walks the first effect.
      store.send(.stop)
      await task.finish()
      #expect(store.state.received == 0)
    case .cancelsItselfFirst:
      await task.finish()
      #expect(store.state.received == 0)
    case .replaced:
      // The second request cancels the first before its walk and runs itself.
      let replacement = store.send(.start(kind))
      await task.finish()
      await replacement.finish()
      #expect(store.state.received == skippedDepth)
    }
  }

  // The later child is a tree of empty effects that shares its subtrees, so
  // entering it costs two visits per level of doubling: the search has to
  // stop at the work in front of it.
  @Test(
    "Work in an earlier child ends the search of a skipped effect before a later child is entered",
    .timeLimit(.minutes(1))
  )
  func skippedSearchStopsAtEarlierWork() async {
    let store = Store(reducer: SkippedSearchOrderFeature(), initialState: .init())

    let task = store.send(.start)
    // Reduced in this turn, before the interpreter walks the first effect.
    store.send(.stop)
    await task.finish()
    #expect(store.state.received == 0)
  }
}

/// A cancellable merge of one action and a tree that does nothing, which a
/// later action of the same turn cancels before the interpreter walks it.
private struct SkippedSearchOrderFeature: Reducer {
  struct State: Equatable, Sendable {
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start
    case stop
    case leaf
  }

  private static let job = EffectID("skipped-search-order")
  /// Each level merges the tree below it with itself: 2^32 leaves.
  private static let doublings = 32

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start:
      // An animation around `.none` is kept, so the merges are not folded
      // away while the tree is built.
      var empty = EffectTask<Action>.none.applyingAnimation(
        EffectAnimation(description: "empty", perform: { $0() }))
      for _ in 0..<Self.doublings {
        empty = .merge(empty, empty)
      }
      return .merge(.send(.leaf), empty).cancellable(Self.job)
    case .stop:
      return .cancel(Self.job)
    case .leaf:
      state.received += 1
      return .none
    }
  }
}

/// How a deep fold comes to be skipped before the interpreter walks it.
enum DeepSkippedFold: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// `fold.cancellable(id)`, cancelled by a later action of the same turn.
  case cancellable
  /// The same with a fold of concatenations.
  case concatenation
  /// `fold.cancellable(id, cancelInFlight: true)`, requested twice in one turn.
  case replaced
  /// `.concatenate(.cancel(id), fold.cancellable(id))`.
  case cancelsItselfFirst
  /// `fold.debounce(id, for:)`, cancelled by a later action of the same turn.
  case debounced
  /// `fold.throttle(id, for:)`, cancelled by a later action of the same turn.
  case throttled

  var testDescription: String { rawValue }
}

private struct DeepSkippedFeature: Reducer {
  struct State: Equatable, Sendable {
    var received = 0
  }

  enum Action: Equatable, Sendable {
    case start(DeepSkippedFold)
    case stop
    case leaf
  }

  private static let job = EffectID("deep-skipped-fold")

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .start(let kind):
      // The deep child comes first, which is the shape the search descended.
      let side: DeepEffectFold = kind == .concatenation ? .leftConcatenate : .leftMerge
      let fold: EffectTask<Action> = side.fold((0..<skippedDepth).map { _ in .send(.leaf) })
      switch kind {
      case .cancellable, .concatenation:
        return fold.cancellable(Self.job)
      case .replaced:
        return fold.cancellable(Self.job, cancelInFlight: true)
      case .cancelsItselfFirst:
        return .concatenate(.cancel(Self.job), fold.cancellable(Self.job))
      case .debounced:
        return fold.debounce(Self.job, for: .seconds(60))
      case .throttled:
        return fold.throttle(Self.job, for: .seconds(60), leading: true, trailing: false)
      }
    case .stop:
      return .cancel(Self.job)
    case .leaf:
      state.received += 1
      return .none
    }
  }
}
