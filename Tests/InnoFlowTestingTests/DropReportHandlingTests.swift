// MARK: - DropReportHandlingTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlowCore
import InnoFlowTesting
import Synchronization
import Testing

// Locks how a store handles the drop report a composition returns for a
// child action it dropped (`IfLet`/`IfCaseLet` in release builds,
// `ForEachReducer` and `ForEachIdentifiedReducer` in every build): the store
// reports it while it handles the action and classifies the rest of the
// effect as if the report were `.none`, so the report never takes an
// interpreter task's place, and a `TestStore` keeps the same order.

enum DropReportShape: Sendable, CaseIterable, CustomTestStringConvertible {
  /// What `IfLet` returns in a release build, next to a sibling's `.send`.
  case reportBesideSend
  /// A row action for a removed row of a `ForEachReducer`.
  case forEachRow
  /// A row action for a removed row of a `ForEachIdentifiedReducer`.
  case identifiedRow

  var testDescription: String {
    switch self {
    case .reportBesideSend: "report beside a send"
    case .forEachRow: "ForEachReducer"
    case .identifiedRow: "ForEachIdentifiedReducer"
    }
  }
}

private struct Row: Identifiable, Equatable, Sendable {
  let id: Int
  var taps = 0
}

private struct RowFeature: Reducer {
  enum Action: Equatable, Sendable { case tap }

  func reduce(into state: inout Row, action: Action) -> EffectTask<Action> {
    state.taps += 1
    return .none
  }
}

/// A feature whose `dropping` action returns `.merge(report, .send(.followUp))`
/// when `reports` is set, and `.send(.followUp)` otherwise: the report itself,
/// or a row action for a row the parent removed, beside its own `.send`.
private struct DropFeature: Reducer {
  struct State: Equatable, Sendable {
    var rows: [Row] = []
    var identifiedRows = IdentifiedArray<Int, Row>()
    var log: [String] = []
  }

  enum Action: Equatable, Sendable {
    /// Sends `shape`'s dropping action, then `.other`, in one `concatenate`.
    case start(DropReportShape)
    case besideSend
    case row(id: Int, action: RowFeature.Action)
    case identifiedRow(id: Int, action: RowFeature.Action)
    case followUp
    case other

    var label: String {
      switch self {
      case .start: "start"
      case .besideSend: "beside send"
      case .row(let id, _): "row \(id)"
      case .identifiedRow(let id, _): "identified row \(id)"
      case .followUp: "follow-up"
      case .other: "other"
      }
    }
  }

  static let rowPath = CollectionActionPath<Action, Int, RowFeature.Action>(
    embed: { .row(id: $0, action: $1) },
    extract: { action in
      guard case .row(let id, let rowAction) = action else { return nil }
      return (id, rowAction)
    }
  )

  static let identifiedRowPath = CollectionActionPath<Action, Int, RowFeature.Action>(
    embed: { .identifiedRow(id: $0, action: $1) },
    extract: { action in
      guard case .identifiedRow(let id, let rowAction) = action else { return nil }
      return (id, rowAction)
    }
  )

  /// Whether the dropping actions drop: `.besideSend` returns the report
  /// itself, and the rows are missing from the initial state.
  let reports: Bool

  var initialState: State {
    let rows = reports ? [] : [Row(id: 7)]
    return State(rows: rows, identifiedRows: IdentifiedArray(uniqueElements: rows))
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    let rows = ForEachReducer(state: \State.rows, action: Self.rowPath, reducer: RowFeature())
      .reduce(into: &state, action: action)
    let identifiedRows = ForEachIdentifiedReducer(
      state: \State.identifiedRows, action: Self.identifiedRowPath, reducer: RowFeature()
    )
    .reduce(into: &state, action: action)
    state.log.append(action.label)
    let parent: EffectTask<Action>
    switch action {
    case .start(let shape):
      parent = .concatenate(.send(shape.action), .send(.other))
    case .besideSend:
      let report: EffectTask<Action> =
        reports ? .reportDrop(.besideSend, reason: .missingChildState) : .none
      parent = .merge(report, .send(.followUp))
    case .row, .identifiedRow:
      parent = .send(.followUp)
    case .followUp, .other:
      parent = .none
    }
    return .merge(rows, identifiedRows, parent)
  }
}

private final class DropRecorder: Sendable {
  private let storage = Mutex<[String]>([])

  var drops: [String] { storage.withLock { $0 } }

  func record(_ event: StoreInstrumentation<DropFeature.Action>.ActionDropEvent) {
    let action = event.action?.label ?? "nil"
    storage.withLock { $0.append("\(action) \(event.reason)") }
  }
}

extension DropReportShape {
  fileprivate var action: DropFeature.Action {
    switch self {
    case .reportBesideSend: .besideSend
    case .forEachRow: .row(id: 7, action: .tap)
    case .identifiedRow: .identifiedRow(id: 7, action: .tap)
    }
  }

  fileprivate var reportedDrop: String {
    "\(action.label) missingChildState"
  }
}

// MARK: - Shape of the rest

/// A generated effect tree: the same tree is built once with its reports and
/// once with `.none` in their places.
private indirect enum EffectSpec {
  case send(Int)
  case report(Int)
  case run
  case cancel(Int)
  case merge([EffectSpec])
  case concatenate([EffectSpec])
  case cancellable(EffectSpec, id: Int, cancelInFlight: Bool)
  case debounce(EffectSpec, id: Int)
  case throttle(EffectSpec, id: Int)
  case animation(EffectSpec)

  /// The reports in the order the tree declares them.
  var reports: [Int] {
    switch self {
    case .report(let index): [index]
    case .send, .run, .cancel: []
    case .merge(let children), .concatenate(let children): children.flatMap(\.reports)
    case .cancellable(let child, _, _), .debounce(let child, _), .throttle(let child, _),
      .animation(let child):
      child.reports
    }
  }

  func build(report: (Int) -> EffectTask<DropFeature.Action>) -> EffectTask<DropFeature.Action> {
    switch self {
    case .send(let index): .send(.row(id: index, action: .tap))
    case .report(let index): report(index)
    case .run: .run { _ in }
    case .cancel(let id): .cancel(EffectID(id))
    case .merge(let children): .merge(children.map { $0.build(report: report) })
    case .concatenate(let children): .concatenate(children.map { $0.build(report: report) })
    case .cancellable(let child, let id, let cancelInFlight):
      child.build(report: report).cancellable(EffectID(id), cancelInFlight: cancelInFlight)
    case .debounce(let child, let id):
      child.build(report: report).debounce(EffectID(id), for: .seconds(1))
    case .throttle(let child, let id):
      child.build(report: report).throttle(EffectID(id), for: .seconds(1))
    case .animation(let child):
      child.build(report: report).applyingAnimation(.init(description: "animation") { $0() })
    }
  }
}

private struct SpecGenerator {
  private var state: UInt64
  private var nextIndex = 0

  init(seed: UInt64) { state = seed }

  private mutating func next(_ bound: Int) -> Int {
    // SplitMix64.
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((value ^ (value >> 31)) % UInt64(bound))
  }

  private mutating func index() -> Int {
    defer { nextIndex += 1 }
    return nextIndex
  }

  mutating func spec(depth: Int) -> EffectSpec {
    let kind = depth == 0 ? next(4) : next(10)
    switch kind {
    case 0: return .send(index())
    case 1: return .report(index())
    case 2: return next(2) == 0 ? .run : .report(index())
    case 3: return .cancel(next(3))
    case 4, 5:
      return .merge((0..<next(4)).map { _ in spec(depth: depth - 1) })
    case 6:
      return .concatenate((0..<next(4)).map { _ in spec(depth: depth - 1) })
    case 7:
      return .cancellable(spec(depth: depth - 1), id: next(3), cancelInFlight: next(2) == 0)
    case 8:
      return next(2) == 0
        ? .debounce(spec(depth: depth - 1), id: next(3))
        : .throttle(spec(depth: depth - 1), id: next(3))
    default: return .animation(spec(depth: depth - 1))
    }
  }

  /// A fold of `levels` generated effects, deep enough to be rebuilt without
  /// native recursion.
  mutating func fold(levels: Int) -> EffectSpec {
    var folded = EffectSpec.merge([])
    for _ in 0..<levels {
      folded = .merge([folded, spec(depth: 2)])
    }
    return folded
  }
}

/// The structure of an effect tree: the kind of every node, in order, with
/// the values that decide how the runtime handles it.
private func structure<Action, Output>(of effect: ReducerEffect<Action, Output>) -> String {
  switch effect.operation {
  case .none: return "none"
  case .send(let action): return "send(\(action))"
  case .output(let output): return "output(\(output))"
  case .run: return "run"
  case .scheduledRun(let id, _, _, _, _): return "scheduledRun(\(id))"
  case .merge(let children):
    return "merge[\(children.map { structure(of: $0) }.joined(separator: ", "))]"
  case .concatenate(let children):
    return "concatenate[\(children.map { structure(of: $0) }.joined(separator: ", "))]"
  case .cancel(let id): return "cancel(\(id))"
  case .cancellable(let child, let id, let cancelInFlight):
    return "cancellable(\(id), \(cancelInFlight))[\(structure(of: child))]"
  case .debounce(let child, let id, let interval):
    return "debounce(\(id), \(interval))[\(structure(of: child))]"
  case .throttle(let child, let id, let interval, let leading, let trailing):
    return "throttle(\(id), \(interval), \(leading), \(trailing))[\(structure(of: child))]"
  case .animation(let child, let animation):
    return "animation(\(animation))[\(structure(of: child))]"
  case .optionalChild(_, _, _, let child, let parent):
    return "optionalChild[\(structure(of: child)), \(structure(of: parent))]"
  case .lifetimeScope(_, let child): return "lifetimeScope[\(structure(of: child))]"
  case .owned(_, let child): return "owned[\(structure(of: child))]"
  case .diagnosticDrop(let action, _): return "report(\(action))"
  }
}

@MainActor
@Suite("Drop reports are handled with the action", .timeLimit(.minutes(2)))
struct DropReportHandlingTests {
  private func makeStore(reports: Bool, recorder: DropRecorder) -> Store<DropFeature> {
    let feature = DropFeature(reports: reports)
    return Store(
      reducer: feature, initialState: feature.initialState,
      instrumentation: .init(didDropAction: { recorder.record($0) }))
  }

  @Test(
    "A Store reduces a dropping action's follow-up in the drain, as without the report",
    arguments: DropReportShape.allCases)
  func storeDrainsTheFollowUp(shape: DropReportShape) async {
    let expected = [shape.action.label, "follow-up", "other"]
    for reports in [false, true] {
      let recorder = DropRecorder()
      let store = makeStore(reports: reports, recorder: recorder)
      let dropping = store.send(shape.action)
      let other = store.send(.other)
      // Both sends returned without an interpreter task having run.
      #expect(store.state.log == expected, "reports: \(reports)")
      #expect(recorder.drops == (reports ? [shape.reportedDrop] : []), "reports: \(reports)")
      await dropping.finish()
      await other.finish()
      #expect(store.state.log == expected, "reports: \(reports)")
    }
  }

  @Test(
    "A TestStore delivers a dropping action's follow-up where a Store reduces it",
    arguments: DropReportShape.allCases)
  func testStoreKeepsTheStoreOrder(shape: DropReportShape) async {
    // A walk sends the dropping action and then `.other`: a `Store` reduces
    // the follow-up the dropping action's reduction returns before `.other`.
    let expected = ["start", shape.action.label, "follow-up", "other"]
    for reports in [false, true] {
      let store = makeStore(reports: reports, recorder: DropRecorder())
      await store.send(.start(shape)).finish()
      #expect(store.state.log == expected, "reports: \(reports)")
    }

    let feature = DropFeature(reports: true)
    let store = TestStore(reducer: feature, initialState: feature.initialState)
    store.exhaustivity = .off
    await store.send(.start(shape))
    await store.receive(shape.action)
    await store.receive(.followUp)
    await store.receive(.other)
    await store.finish()
    #expect(store.state.log == expected)
  }

  @Test("Every report of an effect is recorded while the action is handled, in order")
  func everyReportIsRecordedInOrder() async {
    let recorder = DropRecorder()
    let store = Store(
      reducer: Reduce<DropFeature.State, DropFeature.Action, Never> { state, action in
        guard case .start = action else {
          state.log.append(action.label)
          return .none
        }
        // A fold deep enough to be rebuilt without native recursion, with a
        // report on every level, beside a send and inside a concatenation.
        let fold = (0..<40).reduce(EffectTask<DropFeature.Action>.none) { folded, index in
          .merge(folded, .reportDrop(.row(id: index, action: .tap), reason: .missingChildState))
        }
        return .merge(
          fold,
          .concatenate(.send(.followUp), .reportDrop(.other, reason: .missingChildState)))
      },
      initialState: .init(),
      instrumentation: .init(didDropAction: { recorder.record($0) }))

    let task = store.send(.start(.reportBesideSend))
    let handled = store.state.log
    let recorded = recorder.drops
    await task.finish()

    let expected =
      (0..<40).map { "row \($0) missingChildState" } + ["other missingChildState"]
    #expect(recorded == expected)
    // The rest of the effect is the lone `.send`, which the drain reduces.
    #expect(handled == ["follow-up"])
  }

  @Test("The rest of the effect is the tree its reducers return with `.none` for each report")
  func restIsTheTreeWithoutReports() {
    var generator = SpecGenerator(seed: 0x38C)
    let shallow = (0..<300).map { _ in generator.spec(depth: 4) }
    let deep = (0..<20).map { _ in generator.fold(levels: 40) }
    let specs = shallow + deep
    for spec in specs {
      var reported: [Int] = []
      let rest = spec.build { .reportDrop(.row(id: $0, action: .tap), reason: .missingChildState) }
        .strippingDiagnosticDrops { action, reason, _ in
          guard case .row(let id, _) = action, reason == .missingChildState else { return }
          reported.append(id)
        }
      let withoutReports = spec.build { _ in .none }

      #expect(structure(of: rest) == structure(of: withoutReports))
      #expect(!rest.containsDiagnosticDrop)
      #expect(reported == spec.reports)
    }
  }
}
