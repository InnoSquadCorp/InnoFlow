// MARK: - DropReportCancellationIDTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Synchronization
import Testing

@testable import InnoFlowCore

// Locks the cancellation ID a store records with a drop report. A store
// records a report while it handles the action that returned it, not when an
// interpreter reaches the report, but with the ID the interpreter recorded:
// the ID of the innermost `cancellable`, `debounce` or `throttle` around the
// report, or of the optional-child lifetime that owns it. The interpreter's
// own report, which a store no longer reaches, is the reference.

private typealias ReportEffect = EffectTask<Int>

/// The report of the dropped action `index`; reported actions are positive,
/// the action that returns a tree is 0 and the sends of a tree send -1.
private func dropReport(_ index: Int) -> ReportEffect {
  .reportDrop(index, reason: .missingChildState)
}

private let testAnimation = EffectAnimation(description: "animation") { $0() }

/// The cancellation ID of the drop events recorded for each reported action.
private final class DropIDRecorder: Sendable {
  private let storage = Mutex<[Int: AnyEffectID?]>([:])

  var ids: [Int: AnyEffectID?] { storage.withLock { $0 } }

  func record(_ event: StoreInstrumentation<Int>.ActionDropEvent) {
    guard let action = event.action, action > 0 else { return }
    storage.withLock { $0[action] = .some(event.cancellationID) }
  }
}

/// A generated effect tree around drop reports.
private indirect enum ReportSpec {
  case report(Int)
  case send
  case merge([ReportSpec])
  case concatenate([ReportSpec])
  case cancellable(ReportSpec, id: Int)
  case debounce(ReportSpec, id: Int)
  case throttle(ReportSpec, id: Int)
  case animation(ReportSpec)
  case owned(ReportSpec, owner: Int)

  /// The tree. Debounces and throttles wait no time, so an interpreter
  /// reaches the reports in them without a clock to advance.
  func build(owners: [ChildLifetimeOwner]) -> ReportEffect {
    switch self {
    case .report(let index): dropReport(index)
    case .send: .send(-1)
    case .merge(let children): .merge(children.map { $0.build(owners: owners) })
    case .concatenate(let children): .concatenate(children.map { $0.build(owners: owners) })
    case .cancellable(let child, let id): child.build(owners: owners).cancellable(EffectID(id))
    case .debounce(let child, let id):
      child.build(owners: owners).debounce(EffectID(id), for: .zero)
    case .throttle(let child, let id):
      child.build(owners: owners).throttle(EffectID(id), for: .zero)
    case .animation(let child): child.build(owners: owners).applyingAnimation(testAnimation)
    case .owned(let child, let owner):
      ReportEffect(operation: .owned(owner: owners[owner], effect: child.build(owners: owners)))
    }
  }

  /// The ID each report is recorded with: that of the innermost node around
  /// it that declares one.
  func expectedIDs(
    under id: AnyEffectID?, owners: [ChildLifetimeOwner], into ids: inout [Int: AnyEffectID?]
  ) {
    switch self {
    case .report(let index): ids[index] = .some(id)
    case .send: break
    case .merge(let children), .concatenate(let children):
      for child in children {
        child.expectedIDs(under: id, owners: owners, into: &ids)
      }
    case .cancellable(let child, let raw), .debounce(let child, let raw),
      .throttle(let child, let raw):
      child.expectedIDs(under: AnyEffectID(EffectID(raw)), owners: owners, into: &ids)
    case .animation(let child):
      child.expectedIDs(under: id, owners: owners, into: &ids)
    case .owned(let child, let owner):
      child.expectedIDs(under: owners[owner].cancellationID, owners: owners, into: &ids)
    }
  }

  func expectedIDs(owners: [ChildLifetimeOwner]) -> [Int: AnyEffectID?] {
    var ids: [Int: AnyEffectID?] = [:]
    expectedIDs(under: nil, owners: owners, into: &ids)
    return ids
  }
}

/// Cancellable IDs are below 10, debounce IDs from 10, throttle IDs from 20
/// and the cancellable IDs of a fold's levels from 100.
private struct ReportSpecGenerator {
  private var state: UInt64
  private var nextIndex = 1

  init(seed: UInt64) { state = seed }

  private mutating func next(_ bound: Int) -> Int {
    // SplitMix64.
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((value ^ (value >> 31)) % UInt64(bound))
  }

  private mutating func report() -> ReportSpec {
    defer { nextIndex += 1 }
    return .report(nextIndex)
  }

  mutating func spec(depth: Int) -> ReportSpec {
    guard depth > 0 else { return next(4) == 0 ? .send : report() }
    switch next(11) {
    case 0, 1: return report()
    case 2: return .send
    case 3: return .merge((0..<(1 + next(3))).map { _ in spec(depth: depth - 1) })
    case 4: return .concatenate((0..<(1 + next(3))).map { _ in spec(depth: depth - 1) })
    case 5, 6: return .cancellable(spec(depth: depth - 1), id: next(4))
    case 7: return .debounce(spec(depth: depth - 1), id: 10 + next(3))
    case 8: return .throttle(spec(depth: depth - 1), id: 20 + next(3))
    case 9: return .animation(spec(depth: depth - 1))
    default: return .owned(spec(depth: depth - 1), owner: next(3))
    }
  }

  /// A fold of `levels` levels, deep enough to be walked without native
  /// recursion, whose levels are cancellable, owned or animated.
  mutating func fold(levels: Int) -> ReportSpec {
    var folded = report()
    for level in 0..<levels {
      let merged = ReportSpec.merge([folded, spec(depth: 2)])
      switch next(4) {
      case 0: folded = .cancellable(merged, id: 100 + level)
      case 1: folded = .owned(merged, owner: next(3))
      case 2: folded = .animation(merged)
      default: folded = merged
      }
    }
    return folded
  }
}

/// The IDs a store records while it handles the action whose reducer returns
/// `effect`, before `send` returns.
@MainActor
private func recordedIDs(of effect: ReportEffect) async -> [Int: AnyEffectID?] {
  let recorder = DropIDRecorder()
  let store = Store(
    reducer: Reduce<Int, Int, Never> { _, action in action == 0 ? effect : .none },
    initialState: 0,
    instrumentation: .init(didDropAction: { recorder.record($0) }))
  let task = store.send(0)
  let recorded = recorder.ids
  task.cancel()
  await task.finish()
  return recorded
}

/// The IDs the interpreter records when it walks `effect` to the end, the
/// reports it reaches.
@MainActor
private func interpretedIDs(of effect: ReportEffect) async -> [Int: AnyEffectID?] {
  let recorder = DropIDRecorder()
  let store = Store(
    reducer: Reduce<Int, Int, Never> { _, _ in .none },
    initialState: 0,
    instrumentation: .init(didDropAction: { recorder.record($0) }))
  await EffectWalker(driver: store).walk(effect, context: .unmanaged(sequence: 1), awaited: true)
  withExtendedLifetime(store) {}
  return recorder.ids
}

@MainActor
@Suite("Drop reports keep their cancellation ID", .timeLimit(.minutes(2)))
struct DropReportCancellationIDTests {
  @Test("A report is recorded with the ID of the innermost effect around it that declares one")
  func reportCarriesTheInnermostID() async {
    let owner = ChildLifetimeOwner()
    let tree = ReportEffect.merge(
      dropReport(1),
      dropReport(2).cancellable(EffectID("outer")),
      dropReport(3).cancellable(EffectID("inner")).applyingAnimation(testAnimation)
        .cancellable(EffectID("outer")),
      .concatenate(.send(-1), dropReport(4)).cancellable(EffectID("sequence")),
      dropReport(5).debounce(EffectID("debounce"), for: .seconds(1)),
      dropReport(6).throttle(EffectID("throttle"), for: .seconds(1)),
      ReportEffect(operation: .owned(owner: owner, effect: dropReport(7))),
      ReportEffect(
        operation: .owned(owner: owner, effect: dropReport(8).cancellable(EffectID("child"))))
    )

    let recorded = await recordedIDs(of: tree)

    let expected: [Int: AnyEffectID?] = [
      1: nil,
      2: AnyEffectID(EffectID("outer")),
      3: AnyEffectID(EffectID("inner")),
      4: AnyEffectID(EffectID("sequence")),
      5: AnyEffectID(EffectID("debounce")),
      6: AnyEffectID(EffectID("throttle")),
      7: owner.cancellationID,
      8: AnyEffectID(EffectID("child")),
    ]
    #expect(recorded == expected)
  }

  @Test("A store records every report with the ID the interpreter recorded it with")
  func storeRecordsTheInterpreterID() async {
    var generator = ReportSpecGenerator(seed: 0x38D)
    let shallow = (0..<200).map { _ in generator.spec(depth: 4) }
    let deep = (0..<12).map { _ in generator.fold(levels: 40) }
    var interpreted = 0
    var interpretedByKind: [String: Int] = [:]
    for spec in shallow + deep {
      let owners = [ChildLifetimeOwner(), ChildLifetimeOwner(), ChildLifetimeOwner()]
      let tree = spec.build(owners: owners)
      let expected = spec.expectedIDs(owners: owners)

      let recorded = await recordedIDs(of: tree)
      let reference = await interpretedIDs(of: tree)

      // Every report is recorded, also one an interpreter reaches late or
      // never, with the ID of the innermost effect around it.
      #expect(recorded == expected)
      // The interpreter recorded the same ID for every report it reached.
      for (action, id) in reference {
        #expect(recorded[action] == .some(id), "action \(action)")
        interpreted += 1
        interpretedByKind[kind(of: id, owners: owners), default: 0] += 1
      }
    }
    // The reference reached reports under every kind of ID (725 reports, at
    // least 74 of each kind, when this was written).
    #expect(interpreted >= 600)
    for kind in ["none", "cancellable", "debounce", "throttle", "owner", "fold"] {
      #expect(interpretedByKind[kind, default: 0] >= 50, "\(kind): \(interpretedByKind)")
    }
  }

  @Test("A Store and a TestStore take each report's ID from where the tree declares the report")
  func strippedReportsCarryTheirIDs() {
    // Both stores report what `strippingDiagnosticDrops` hands them; a
    // `TestStore` records nothing of it, as in 6.1.0.
    var generator = ReportSpecGenerator(seed: 0x38D1)
    let shallow = (0..<200).map { _ in generator.spec(depth: 4) }
    let deep = (0..<12).map { _ in generator.fold(levels: 40) }
    var deepTrees = 0
    for spec in shallow + deep {
      let owners = [ChildLifetimeOwner(), ChildLifetimeOwner(), ChildLifetimeOwner()]
      let tree = spec.build(owners: owners)
      var reported: [Int: AnyEffectID?] = [:]
      let rest = tree.strippingDiagnosticDrops { action, _, cancellationID in
        reported[action] = .some(cancellationID)
      }

      #expect(reported == spec.expectedIDs(owners: owners))
      #expect(!rest.containsDiagnosticDrop)
      if tree.isDeep { deepTrees += 1 }
    }
    #expect(deepTrees == deep.count)
  }
}

/// Which kind of effect declares `id`.
private func kind(of id: AnyEffectID?, owners: [ChildLifetimeOwner]) -> String {
  guard let id else { return "none" }
  if owners.contains(where: { $0.cancellationID == id }) { return "owner" }
  for raw in 0..<10 where id == AnyEffectID(EffectID(raw)) { return "cancellable" }
  for raw in 10..<20 where id == AnyEffectID(EffectID(raw)) { return "debounce" }
  for raw in 20..<30 where id == AnyEffectID(EffectID(raw)) { return "throttle" }
  return "fold"
}
