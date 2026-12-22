import Foundation
import Testing
import os

@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowTesting

// MARK: - PhaseTransitionGraphTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

// The graph and its exports are nonisolated values, so the tests that number
// and export graphs run off the MainActor: in a parallel run their seconds of
// synchronous work would otherwise delay every MainActor test at startup. The
// suite runs one test at a time, so it occupies one thread of the cooperative
// pool; only the TestStore test needs the MainActor.
@Suite("Phase Transition Graph Tests", .serialized, .timeLimit(.minutes(5)))
struct PhaseTransitionGraphTests {
  @Test("Graph exposes legal successors for a phase")
  func successors() {
    let graph = PhaseDrivenFeature.graph

    #expect(graph.allows(from: .idle, to: .loading))
    #expect(!graph.allows(from: .idle, to: .loaded))
    #expect(graph.successors(from: .loading) == [.loaded, .failed])
  }

  @Test("Graph supports linear declaration for simple workflows")
  func linearGraph() {
    let graph = PhaseTransitionGraph<PhaseDrivenFeature.Phase>.linear(.idle, .loading, .loaded)

    #expect(graph.allows(from: .idle, to: .loading))
    #expect(graph.allows(from: .loading, to: .loaded))
    #expect(!graph.allows(from: .loaded, to: .failed))
    #expect(
      graph.validate(
        allPhases: [.idle, .loading, .loaded],
        terminalPhases: [.loaded]
      ).isEmpty
    )
  }

  @Test("Single-phase linear graph preserves the inferred root")
  func singlePhaseLinearGraphPreservesRoot() {
    let graph = PhaseTransitionGraph<PhaseDrivenFeature.Phase>.linear(.idle)

    let issues = graph.validate(
      allPhases: [.idle],
      terminalPhases: [.idle]
    )

    #expect(issues.isEmpty)
    let report = graph.validationReport(
      allPhases: [.idle],
      terminalPhases: [.idle]
    )
    #expect(report.reachable == [.idle])
    #expect(report.unreachable.isEmpty)
  }

  @Test("Rootless graph validation reports missing root instead of passing silently")
  func rootlessGraphValidationReportsMissingRoot() {
    let graph: PhaseTransitionGraph<PhaseDrivenFeature.Phase> = [
      .idle: [.loading]
    ]

    let report = graph.validationReport(
      allPhases: [.idle, .loading],
      terminalPhases: [.loading]
    )

    #expect(report.issues.contains(.missingRoot))
    #expect(report.reachable.isEmpty)
    #expect(report.unreachable == [.idle, .loading])
  }

  @Test("Graph supports dictionary literal declaration")
  func dictionaryLiteralGraph() {
    let graph: PhaseTransitionGraph<PhaseDrivenFeature.Phase> = [
      .idle: [.loading],
      .loading: [.loaded, .failed],
    ]

    #expect(graph.allows(from: .idle, to: .loading))
    #expect(graph.successors(from: .loading) == [.loaded, .failed])
  }

  @Test("TestStore phase helper validates legal reducer transitions")
  @MainActor
  func testStorePhaseTracking() async {
    let store = TestStore(reducer: PhaseDrivenFeature())

    await store.send(.load, tracking: \.phase, through: PhaseDrivenFeature.graph) {
      $0.phase = .loading
    }

    await store.receive(
      ._loaded("done"),
      tracking: \.phase,
      through: PhaseDrivenFeature.graph,
      timeout: scaledTestDeadline(.seconds(60))
    ) {
      $0.phase = .loaded
      $0.value = "done"
    }

    await store.finish()
  }

  @Test("Graph validation reports unreachable phases and non-terminal dead ends")
  func graphValidationFindsStructuralIssues() {
    let graph: PhaseTransitionGraph<PhaseDrivenFeature.Phase> = [
      .idle: [.loading],
      .loading: [.loaded],
    ]

    let issues = graph.validate(
      allPhases: [.idle, .loading, .loaded, .failed],
      root: .idle
    )

    #expect(issues.contains(.unreachablePhase(.failed)))
    #expect(issues.contains(.nonTerminalDeadEnd(.loaded)))
  }

  @Test("Graph validation reports unknown successors and invalid terminal transitions")
  func graphValidationReportsUnknownSuccessorsAndTerminalViolations() {
    let graph: PhaseTransitionGraph<PhaseDrivenFeature.Phase> = [
      .idle: [.loading],
      .failed: [.loading],
    ]

    let issues = graph.validate(
      allPhases: [.idle, .loading],
      root: .idle,
      terminalPhases: [.idle]
    )

    #expect(issues.contains(.unknownSuccessor(from: .failed, to: .loading)))
    #expect(issues.contains(.terminalHasOutgoingEdges(.idle)))
  }

  @Test("Graph validation report includes root declaration and reachability context")
  func graphValidationReportIncludesReachabilityContext() {
    let graph: PhaseTransitionGraph<PhaseDrivenFeature.Phase> = [
      .idle: [.loading],
      .loading: [.loaded],
    ]

    let report = graph.validationReport(
      allPhases: [.idle, .loading, .loaded],
      root: .failed,
      terminalPhases: [.loaded]
    )

    #expect(report.issues.contains(.rootNotDeclared(.failed)))
    #expect(report.issues.contains(.unreachablePhase(.idle)))
    #expect(report.issues.contains(.unreachablePhase(.loading)))
    #expect(report.issues.contains(.unreachablePhase(.loaded)))
    #expect(report.reachable == [.failed])
    #expect(report.unreachable == [.idle, .loading, .loaded])
    #expect(report.declaredPhases == [.idle, .loading, .loaded])
    #expect(report.terminalPhases == [.loaded])
  }

  @Test("assertValidGraph passes clean graphs through the testing helper")
  func assertValidGraphHelper() {
    assertValidGraph(
      PhaseDrivenFeature.graph,
      allPhases: [.idle, .loading, .loaded, .failed],
      root: .idle,
      terminalPhases: [.loaded]
    )
  }

  // MARK: - Export order

  @Test("Exports number phases by debug description and list edges by their descriptions")
  func exportsKeepDescriptionOrder() {
    let graph = PhaseTransitionGraph<ExportPhase>([
      .idle: [.loading],
      .loading: [.loaded, .failed],
      .failed: [.loading],
    ])

    #expect(
      graph.mermaidDiagram() == """
        stateDiagram-v2
          state "failed" as phase0
          state "idle" as phase1
          state "loaded" as phase2
          state "loading" as phase3
          phase0 --> phase3
          phase1 --> phase3
          phase3 --> phase0
          phase3 --> phase2
        """
    )
  }

  @Test("Exports order phases that share a debug description by their transitions, not hash order")
  func exportsOrderTiedPhasesByTheirTransitions() {
    let a = LabeledPhase(id: 1, label: "Phase.failed")
    let b = LabeledPhase(id: 2, label: "Phase.failed")
    let c = LabeledPhase(id: 3, label: "Phase.failed")
    let mermaid = """
      stateDiagram-v2
        state "Phase.failed" as phase0
        state "Phase.failed" as phase1
        state "Phase.failed" as phase2
        phase0 --> phase2
        phase2 --> phase1
      """
    let dot = """
      digraph "PhaseMap" {
        phase0 [label="Phase.failed"];
        phase1 [label="Phase.failed"];
        phase2 [label="Phase.failed"];
        phase0 -> phase2;
        phase2 -> phase1;
      }
      """

    // Earlier graphs and sets stay alive, so each export hashes its phases
    // into storage at another address, which seeds another iteration order.
    var retained: [Any] = []
    for round in 0..<32 {
      let graph =
        round.isMultiple(of: 2)
        ? PhaseTransitionGraph<LabeledPhase>([a: [b], b: [c]])
        : PhaseTransitionGraph([
          PhaseTransition(from: b, to: c), PhaseTransition(from: a, to: b),
        ])
      #expect(graph.mermaidDiagram() == mermaid, "round \(round)")
      #expect(graph.dotGraph() == dot, "round \(round)")
      retained.append(graph)
      retained.append(Set([a, b, c]))
    }
    #expect(retained.count == 64)
  }

  @Test("Exports refine ties until phases reached only through tied phases are ordered too")
  func exportsRefineTiesThroughTiedNeighbours() {
    let x = LabeledPhase(id: 1, label: "X")
    let y = LabeledPhase(id: 2, label: "Y")
    let p1 = LabeledPhase(id: 3, label: "P")
    let p2 = LabeledPhase(id: 4, label: "P")
    let q1 = LabeledPhase(id: 5, label: "Q")
    let q2 = LabeledPhase(id: 6, label: "Q")
    // q1 and q2 differ only through p1 and p2, which differ through x and y.
    let graph = PhaseTransitionGraph<LabeledPhase>([x: [p1], p1: [q1], y: [p2], p2: [q2]])

    #expect(
      graph.mermaidDiagram() == """
        stateDiagram-v2
          state "P" as phase0
          state "P" as phase1
          state "Q" as phase2
          state "Q" as phase3
          state "X" as phase4
          state "Y" as phase5
          phase0 --> phase2
          phase1 --> phase3
          phase4 --> phase0
          phase5 --> phase1
        """
    )
  }

  @Test("Exports number phases that their transitions cannot tell apart either canonically")
  func exportsNumberInterchangeablePhasesCanonically() {
    let a1 = LabeledPhase(id: 1, label: "A")
    let a2 = LabeledPhase(id: 2, label: "A")
    let b1 = LabeledPhase(id: 3, label: "B")
    let b2 = LabeledPhase(id: 4, label: "B")
    // A two-phase cycle and a three-phase cycle that share one description.
    let x = (5...9).map { LabeledPhase(id: $0, label: "X") }
    let pairs = """
      stateDiagram-v2
        state "A" as phase0
        state "A" as phase1
        state "B" as phase2
        state "B" as phase3
        phase2 --> phase0
        phase3 --> phase1
      """
    let cycles = """
      stateDiagram-v2
        state "X" as phase0
        state "X" as phase1
        state "X" as phase2
        state "X" as phase3
        state "X" as phase4
        phase0 --> phase1
        phase1 --> phase0
        phase2 --> phase3
        phase3 --> phase4
        phase4 --> phase2
      """

    // Earlier graphs and sets stay alive, so each export hashes its phases
    // into storage at another address, which seeds another iteration order.
    var retained: [Any] = []
    for round in 0..<32 {
      let pairGraph = PhaseTransitionGraph<LabeledPhase>([b1: [a1], b2: [a2]])
      let cycleGraph = PhaseTransitionGraph<LabeledPhase>([
        x[0]: [x[1]], x[1]: [x[0]], x[2]: [x[3]], x[3]: [x[4]], x[4]: [x[2]],
      ])
      #expect(pairGraph.mermaidDiagram() == pairs, "round \(round)")
      #expect(
        pairGraph.dotGraph().contains("phase2 -> phase0;\n  phase3 -> phase1;"), "round \(round)")
      #expect(cycleGraph.mermaidDiagram() == cycles, "round \(round)")
      retained.append(pairGraph)
      retained.append(cycleGraph)
      retained.append(Set(x))
    }
    #expect(retained.count == 96)
  }

  @Test("Exports order descriptions that differ only in their bytes by those bytes")
  func exportsOrderCanonicallyEquivalentDescriptionsByBytes() {
    // One scalar, and "e" with a combining accent: equal strings, other bytes.
    let composed = LabeledPhase(id: 1, label: "\u{E9}")
    let decomposed = LabeledPhase(id: 2, label: "e\u{301}")
    #expect(composed.label == decomposed.label)
    let mermaid = Array(
      "stateDiagram-v2\n  state \"e\u{301}\" as phase0\n  state \"\u{E9}\" as phase1".utf8)

    // Earlier graphs and sets stay alive, so each export hashes its phases
    // into storage at another address, which seeds another iteration order.
    var retained: [Any] = []
    for round in 0..<32 {
      let graph = PhaseTransitionGraph<LabeledPhase>([composed: [], decomposed: []])
      #expect(Array(graph.mermaidDiagram().utf8) == mermaid, "round \(round)")
      retained.append(graph)
      retained.append(Set([composed, decomposed]))
    }
    #expect(retained.count == 64)
  }

  // MARK: - Numbering limits

  @Test("Numbering does not depend on the order in which the phases are given")
  func numberingIgnoresTheGivenOrder() {
    // The samples come from the generator's own values, not from the
    // standard library's sampling, so every toolchain numbers the same graphs.
    var generator = SplitMix64(seed: 0x5EED)
    for sample in 0..<200 {
      let graph = NumberedGraph(random: &generator)
      let numbered = Self.numberings(of: graph, orders: 4, &generator)
      #expect(numbered.allComplete, "sample \(sample)")
      #expect(numbered.keepKeyOrder, "sample \(sample)")
      #expect(numbered.exports.count == 1, "sample \(sample)")
    }
  }

  @Test("Tied phases that no transition among them connects are numbered apart")
  func numberingSeparatesUnconnectedTiedPhases() {
    // Three two-cycles and six phases that lead to themselves. No symmetry
    // maps a two-cycle onto such a phase, and the transitions around a phase
    // look the same in both: one search over the twelve would compare the
    // numberings of every arrangement of the nine.
    let units = NumberedGraph(cycles: [2, 2, 2, 1, 1, 1, 1, 1, 1])
    // The same among forty phases with keys of their own that lead to them.
    var surrounded = units
    for extra in 0..<40 {
      surrounded.keys.append(1 + extra)
      surrounded.edges += (0..<12).map { (12 + extra, $0) }
    }
    // A tied phase that leads to all twelve is told apart by that, and
    // leaves them as unconnected as before.
    var hub = units
    hub.keys.append(0)
    hub.edges += (0..<12).map { (12, $0) }
    let graphs: [(name: String, graph: NumberedGraph, orders: Int)] = [
      ("three two-cycles and six self-loops", units, 8),
      ("the same among forty other phases", surrounded, 8),
      ("the same below a tied phase", hub, 8),
      (
        "four times a six-cycle and two three-cycles",
        NumberedGraph(cycles: Array(repeating: [6, 3, 3], count: 4).flatMap { $0 }), 4
      ),
      (
        "two thousand phases without transitions",
        NumberedGraph(keys: Array(repeating: 0, count: 2_000)), 2
      ),
    ]

    var generator = SplitMix64(seed: 0x6E0)
    for (name, graph, orders) in graphs {
      let numbered = Self.numberings(of: graph, orders: orders, &generator)
      #expect(numbered.allComplete, "\(name)")
      #expect(numbered.keepKeyOrder, "\(name)")
      #expect(numbered.exports.count == 1, "\(name)")
      // None of them comes near the limit, whatever the order.
      #expect(numbered.mostWork < DiagramNumbering.workLimit / 16, "\(name)")
    }
  }

  @Test("Tied phases are numbered apart again once the phases that connected them are fixed")
  func numberingSeparatesTiedPhasesBelowFixedOnes() {
    // Two tied phases that both lead to every other phase. Nothing tells the
    // two apart, so they hold the others in one group until one of them is
    // fixed; numbering the others as one group even then would compare every
    // arrangement of the nine again.
    var units = NumberedGraph(cycles: [2, 2, 2, 1, 1, 1, 1, 1, 1])
    units.keys += [0, 0]
    units.edges += (0..<12).flatMap { [(12, $0), (13, $0)] }
    // The same above three rings of twelve.
    var rings = NumberedGraph(cycles: [12, 12, 12])
    rings.keys += [0, 0]
    rings.edges += (0..<36).flatMap { [(36, $0), (37, $0)] }

    var generator = SplitMix64(seed: 0x2B)
    for (name, graph) in [("two-cycles and self-loops", units), ("three rings", rings)] {
      let numbered = Self.numberings(of: graph, orders: 6, &generator)
      #expect(numbered.allComplete, "\(name)")
      #expect(numbered.keepKeyOrder, "\(name)")
      #expect(numbered.exports.count == 1, "\(name)")
      #expect(numbered.mostWork < DiagramNumbering.workLimit / 16, "\(name)")
    }
  }

  @Test("Groups of one size that their classes do not tell apart are ordered by their edges")
  func numberingOrdersGroupsByTheirEdges() {
    // Seven phases that each lead to the next and to the one after it, and
    // seven that each lead to the next and to the third from it. Every phase
    // comes from two phases and leads to two, so all fourteen stay in one
    // class, and no symmetry maps one group onto the other: only their
    // numbered edges order the two.
    var graph = NumberedGraph(keys: Array(repeating: 0, count: 14))
    for phase in 0..<7 {
      graph.edges += [(phase, (phase + 1) % 7), (phase, (phase + 2) % 7)]
      graph.edges += [(7 + phase, 7 + (phase + 1) % 7), (7 + phase, 7 + (phase + 3) % 7)]
    }

    var generator = SplitMix64(seed: 0xC7)
    let numbered = Self.numberings(of: graph, orders: 12, &generator)
    #expect(numbered.allComplete)
    #expect(numbered.keepKeyOrder)
    #expect(numbered.exports.count == 1)
  }

  @Test("Of the numberings below the phases of a class, the one whose edges sort first wins")
  func numberingTriesEveryPhaseOfAClass() {
    // Three phases in a row that each lead to their neighbours, the two at
    // the ends also to themselves. Every phase comes from two phases and
    // leads to two, so the three stay in one class, but no symmetry maps the
    // middle one onto an end: fixing it leads to another numbering than
    // fixing an end does, and the one given first must not decide.
    let row = NumberedGraph(
      keys: [0, 0, 0], edges: [(0, 0), (0, 1), (1, 0), (1, 2), (2, 1), (2, 2)])
    var generator = SplitMix64(seed: 0x2D)
    let everyOrder = Self.numberings(
      of: row, renamings: Self.permutations(of: 3), orders: 0, &generator)
    #expect(everyOrder.outcomes.count == 6)
    #expect(everyOrder.allComplete)
    #expect(everyOrder.keepKeyOrder)
    #expect(everyOrder.exports.count == 1)

    // Phases that each lead to two phases and come from two, chosen at
    // random. Their classes never split either, and most such graphs have
    // few symmetries, so a phase may only be skipped for one that a symmetry
    // really maps it onto.
    for sample in 0..<60 {
      let graph = NumberedGraph(
        count: 5 + Int(generator.below(4)), eachLeadingTo: 2, &generator)
      let numbered = Self.numberings(of: graph, orders: 6, &generator)
      #expect(numbered.allComplete, "sample \(sample)")
      #expect(numbered.keepKeyOrder, "sample \(sample)")
      #expect(numbered.exports.count == 1, "sample \(sample)")
    }
  }

  @Test("Phases with a key of their own, and the transitions to them, cost no work")
  func numberingCountsWorkAmongTiedPhasesOnly() {
    // Two tied phases that lead to the same three thousand phases.
    var graph = NumberedGraph(keys: [0, 0] + Array(1...3_000))
    graph.edges = (0..<3_000).flatMap { [(0, 2 + $0), (1, 2 + $0)] }

    var generator = SplitMix64(seed: 0xFA)
    let numbered = Self.numberings(of: graph, orders: 2, &generator)
    #expect(numbered.allComplete)
    #expect(numbered.keepKeyOrder)
    #expect(numbered.exports.count == 1)
    #expect(numbered.mostWork < 64)
  }

  @Test("Numbering one connected group of tied phases stays within its work limit")
  func numberingCompletesWithinItsWorkLimit() {
    let graphs: [(name: String, graph: NumberedGraph)] = [
      ("a ring of thirty-two", NumberedGraph(cycles: [32])),
      ("twelve phases, each leading to all others", NumberedGraph(complete: 12)),
    ]

    var generator = SplitMix64(seed: 0xC0DE)
    for (name, graph) in graphs {
      let numbered = Self.numberings(of: graph, orders: 2, &generator)
      #expect(numbered.allComplete, "\(name)")
      #expect(numbered.exports.count == 1, "\(name)")
      #expect(numbered.mostWork < DiagramNumbering.workLimit, "\(name)")
    }
  }

  @Test("Numbering stops at its work limit and still returns every phase")
  func numberingStopsAtItsWorkLimit() {
    let graphs: [(name: String, graph: NumberedGraph)] = [
      // Splitting the classes of a chain takes a pass for every two phases.
      (
        "a chain of a thousand",
        NumberedGraph(
          keys: Array(repeating: 0, count: 1_000), edges: (0..<999).map { ($0, $0 + 1) })
      ),
      // Fixing one phase of a ring numbers it in fifty passes, and each of
      // the hundred has to be tried.
      ("a ring of a hundred", NumberedGraph(cycles: [100])),
      // Fixing one phase leaves the others as they were, one fewer.
      ("twenty phases, each leading to all others", NumberedGraph(complete: 20)),
    ]

    var generator = SplitMix64(seed: 0x57)
    for (name, graph) in graphs {
      let numbered = Self.numberings(of: graph, orders: 1, &generator)
      #expect(numbered.outcomes.map(\.isComplete) == [false], "\(name)")
      #expect(numbered.keepKeyOrder, "\(name)")
      // Every phase here is tied, and a step costs at most one for each of
      // them and each transition.
      #expect(
        numbered.mostWork < DiagramNumbering.workLimit + graph.keys.count + graph.edges.count,
        "\(name)")
    }
  }

  @Test("Numbering stops at its nesting limit and still returns every phase")
  func numberingStopsAtItsNestingLimit() {
    // Six pairs in a chain: both phases of a pair lead to both of the next.
    // The two of a pair stay tied until one of them is fixed, pair by pair,
    // each below the one before.
    var pairs = NumberedGraph(keys: Array(repeating: 0, count: 12))
    for pair in 0..<5 {
      pairs.edges += [0, 1].flatMap { phase in
        [0, 1].map { (2 * pair + phase, 2 * (pair + 1) + $0) }
      }
    }
    // Twice two phases that lead to a third. The third is the only one of
    // its class in its group, so the two are put into groups again, which
    // nests as fixing a phase does.
    let twins = NumberedGraph(
      keys: Array(repeating: 0, count: 6), edges: [(0, 2), (1, 2), (3, 5), (4, 5)])
    let graphs: [(name: String, graph: NumberedGraph, levels: Int)] = [
      ("six pairs", pairs, 6), ("twins", twins, 2),
    ]

    var generator = SplitMix64(seed: 0x4E)
    for (name, graph, levels) in graphs {
      let unlimited = Self.numberings(of: graph, orders: 3, &generator)
      #expect(unlimited.allComplete, "\(name)")
      #expect(unlimited.exports.count == 1, "\(name)")

      let deepEnough = Self.numberings(of: graph, orders: 3, nestingLimit: levels, &generator)
      #expect(deepEnough.allComplete, "\(name)")
      #expect(deepEnough.exports == unlimited.exports, "\(name)")

      let stopped = Self.numberings(of: graph, orders: 3, nestingLimit: levels - 1, &generator)
      #expect(stopped.outcomes.map(\.isComplete) == [false, false, false], "\(name)")
      #expect(stopped.keepKeyOrder, "\(name)")
    }
  }

  @Test("A numbering that reports no limit stopped it is the one without limits")
  func numberingsThatSmallerLimitsLeaveCompleteAgree() {
    let limits: [(work: Int, nesting: Int)] = [
      (1, DiagramNumbering.nestingLimit), (8, DiagramNumbering.nestingLimit),
      (24, DiagramNumbering.nestingLimit), (64, DiagramNumbering.nestingLimit),
      (160, DiagramNumbering.nestingLimit), (DiagramNumbering.workLimit, 0),
      (DiagramNumbering.workLimit, 1), (40, 1),
    ]
    var generator = SplitMix64(seed: 0x11D)
    var complete = 0
    var stopped = 0
    for sample in 0..<150 {
      var graph = NumberedGraph(random: &generator)
      // Every other sample ties all its phases, so that the limits matter.
      if sample.isMultiple(of: 2) {
        graph.keys = Array(repeating: 0, count: graph.keys.count)
      }
      let unlimited = Self.numberings(of: graph, orders: 1, &generator)
      #expect(unlimited.allComplete, "sample \(sample)")
      for limit in limits {
        let limited = Self.numberings(
          of: graph, orders: 1, workLimit: limit.work, nestingLimit: limit.nesting, &generator)
        #expect(limited.keepKeyOrder, "sample \(sample), limits \(limit)")
        #expect(
          limited.mostWork < limit.work + graph.keys.count + graph.edges.count,
          "sample \(sample), limits \(limit)")
        guard limited.allComplete else {
          stopped += 1
          continue
        }
        complete += 1
        #expect(limited.exports == unlimited.exports, "sample \(sample), limits \(limit)")
      }
    }
    // Both happen often, so neither expectation above is empty.
    #expect(complete > 100)
    #expect(stopped > 100)
  }

  @Test("An export past the work limit still shows every phase and transition")
  func exportsPastTheWorkLimitStayWhole() {
    // A ring of a hundred phases that share one description, which
    // `numberingStopsAtItsWorkLimit` shows to be past the limit.
    let count = 100
    let phases = (0..<count).map { LabeledPhase(id: $0, label: "S") }
    var adjacency: [LabeledPhase: Set<LabeledPhase>] = [:]
    for index in 0..<count {
      adjacency[phases[index]] = [phases[(index + 1) % count]]
    }
    let lines = PhaseTransitionGraph(adjacency).mermaidDiagram()
      .split(separator: "\n").map(String.init)

    #expect(lines.first == "stateDiagram-v2")
    #expect(
      Array(lines.dropFirst().prefix(count)) == (0..<count).map { "  state \"S\" as phase\($0)" })
    var next: [Int: Int] = [:]
    for line in lines.dropFirst(count + 1) {
      let ends = line.split(separator: " ").filter { $0.hasPrefix("phase") }
        .compactMap { Int($0.dropFirst("phase".count)) }
      #expect(ends.count == 2, "\(line)")
      guard ends.count == 2 else { continue }
      #expect(next.updateValue(ends[1], forKey: ends[0]) == nil, "\(line)")
    }
    #expect(next.count == count)
    // The phases are still one ring.
    var length = 1
    var phase = next[0]
    while let current = phase, current != 0, length <= count {
      length += 1
      phase = next[current]
    }
    #expect(length == count)
  }

  /// What `orders` numberings of `graph` led to, each with its phases and
  /// transitions given in another order.
  private struct Numberings {
    var outcomes: [DiagramNumbering.Outcome] = []
    /// The exports the numberings stand for: the keys in numbered order and
    /// the transitions by position.
    var exports: Set<String> = []
    /// Whether every numbering is one of all phases, ordered by their keys.
    var keepKeyOrder = true

    /// The most work one of the numberings spent.
    var mostWork: Int { outcomes.map(\.work).max() ?? 0 }
    /// Whether no limit stopped a numbering.
    var allComplete: Bool { outcomes.allSatisfy(\.isComplete) }
  }

  /// The numberings of `graph` under `orders` random renamings of its phases,
  /// or under each of `renamings`; its transitions are given in a random
  /// order every time.
  private static func numberings(
    of graph: NumberedGraph, renamings: [[Int]]? = nil, orders: Int,
    workLimit: Int = DiagramNumbering.workLimit,
    nestingLimit: Int = DiagramNumbering.nestingLimit,
    _ generator: inout SplitMix64
  ) -> Numberings {
    func shuffled<Element>(_ elements: [Element]) -> [Element] {
      var elements = elements
      for index in elements.indices.dropLast() {
        let other = index + Int(generator.below(UInt64(elements.count - index)))
        elements.swapAt(index, other)
      }
      return elements
    }

    let count = graph.keys.count
    var result = Numberings()
    for order in 0..<(renamings?.count ?? orders) {
      let renamed = renamings?[order] ?? shuffled(Array(0..<count))
      var keys = Array(repeating: 0, count: count)
      var successors = Array(repeating: [Int](), count: count)
      for phase in 0..<count {
        keys[renamed[phase]] = graph.keys[phase]
      }
      for edge in shuffled(graph.edges) {
        successors[renamed[edge.source]].append(renamed[edge.target])
      }
      let outcome = DiagramNumbering(
        keys: keys, successors: successors, workLimit: workLimit, nestingLimit: nestingLimit
      ).numbering()
      result.outcomes.append(outcome)

      let numberedKeys = outcome.order.map { keys[$0] }
      if outcome.order.sorted() != Array(0..<count) || numberedKeys != numberedKeys.sorted() {
        result.keepKeyOrder = false
        continue
      }
      var positions = Array(repeating: 0, count: count)
      for (position, phase) in outcome.order.enumerated() {
        positions[phase] = position
      }
      let numbered = successors.enumerated()
        .flatMap { source, targets in targets.map { [positions[source], positions[$0]] } }
        .sorted { $0.lexicographicallyPrecedes($1) }
      result.exports.insert("\(numberedKeys) \(numbered)")
    }
    return result
  }

  /// Every order of the numbers below `count`.
  private static func permutations(of count: Int) -> [[Int]] {
    guard count > 1 else { return [Array(0..<count)] }
    return permutations(of: count - 1).flatMap { shorter in
      (0..<count).map { place in
        var longer = shorter
        longer.insert(count - 1, at: place)
        return longer
      }
    }
  }
}

/// Phases numbered from zero, with the keys they are numbered by and their
/// transitions.
private struct NumberedGraph {
  var keys: [Int]
  var edges: [(source: Int, target: Int)] = []

  init(keys: [Int], edges: [(source: Int, target: Int)] = []) {
    self.keys = keys
    self.edges = edges
  }

  /// Cycles of the given lengths, whose phases all share one key. A cycle of
  /// one is a phase that leads to itself.
  init(cycles lengths: [Int]) {
    keys = []
    for length in lengths {
      let start = keys.count
      edges += (0..<length).map { (start + $0, start + ($0 + 1) % length) }
      keys += Array(repeating: 0, count: length)
    }
  }

  /// Phases that share one key and each lead to all the others.
  init(complete count: Int) {
    keys = Array(repeating: 0, count: count)
    edges = (0..<count).flatMap { phase in
      (0..<count).filter { $0 != phase }.map { (phase, $0) }
    }
  }

  /// Phases that share one key and each lead to `degree` phases and come
  /// from as many, chosen at random: a phase can lead to itself, and to one
  /// phase more than once.
  init(count: Int, eachLeadingTo degree: Int, _ generator: inout SplitMix64) {
    keys = Array(repeating: 0, count: count)
    for _ in 0..<degree {
      var targets = Array(0..<count)
      for index in targets.indices.dropLast() {
        targets.swapAt(index, index + Int(generator.below(UInt64(count - index))))
      }
      edges += (0..<count).map { ($0, targets[$0]) }
    }
  }

  /// Up to seven phases with up to three keys, and each possible transition,
  /// a phase's to itself included, with one chance in four.
  init(random generator: inout SplitMix64) {
    let count = 1 + Int(generator.below(7))
    let labels = 1 + generator.below(3)
    keys = (0..<count).map { _ in Int(generator.below(labels)) }
    for source in 0..<count {
      for target in 0..<count where generator.below(4) == 0 {
        edges.append((source, target))
      }
    }
  }
}

private enum ExportPhase: Hashable, Sendable {
  case idle, loading, loaded, failed
}

/// A phase whose debug description is only its label, so distinct phases can
/// share one.
private struct LabeledPhase: Hashable, Sendable, CustomDebugStringConvertible {
  let id: Int
  let label: String
  var debugDescription: String { label }
}
