import Foundation
import Testing
import os

@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowTesting

// MARK: - PhaseTransitionGraphTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

@Suite("Phase Transition Graph Tests", .timeLimit(.minutes(5)))
@MainActor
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
  func testStorePhaseTracking() async {
    let store = TestStore(reducer: PhaseDrivenFeature())

    await store.send(.load, tracking: \.phase, through: PhaseDrivenFeature.graph) {
      $0.phase = .loading
    }

    await store.receive(
      ._loaded("done"),
      tracking: \.phase,
      through: PhaseDrivenFeature.graph,
      timeout: .seconds(60)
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
