// MARK: - PhaseTransitionGraph.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation

/// A single legal phase transition for phase-driven feature modeling.
///
/// `PhaseTransition` is intentionally small and deterministic. It is not a
/// general automata runtime and does not model guards, stacks, or
/// non-deterministic transitions. Use it to document and validate feature
/// phases where InnoFlow should remain the top-level orchestration layer.
public struct PhaseTransition<Phase: Hashable & Sendable>: Hashable, Sendable {
  public let from: Phase
  public let to: Phase

  public init(from: Phase, to: Phase) {
    self.from = from
    self.to = to
  }
}

/// A compact graph describing legal phase-to-phase transitions.
///
/// This type is designed for feature-level finite state machine modeling on top
/// of InnoFlow reducers. It keeps the reducer contract unchanged while making
/// legal transitions explicit for documentation, debug assertions, and tests.
public struct PhaseTransitionGraph<Phase: Hashable & Sendable>: Sendable {
  private let adjacency: [Phase: Set<Phase>]
  private let suggestedRoot: Phase?

  /// Creates a graph from an explicit list of legal transitions.
  public init(_ transitions: some Sequence<PhaseTransition<Phase>>) {
    var adjacency: [Phase: Set<Phase>] = [:]
    for transition in transitions {
      adjacency[transition.from, default: []].insert(transition.to)
    }
    self.adjacency = adjacency
    self.suggestedRoot = nil
  }

  /// Creates a graph from adjacency data keyed by source phase.
  public init(_ adjacency: [Phase: Set<Phase>]) {
    self.adjacency = adjacency
    self.suggestedRoot = nil
  }

  /// Returns `true` when a phase can legally move to the next phase.
  public func allows(from: Phase, to: Phase) -> Bool {
    adjacency[from]?.contains(to) == true
  }

  /// Returns all known next phases for the provided phase.
  public func successors(from phase: Phase) -> Set<Phase> {
    adjacency[phase] ?? []
  }

  /// Returns all known outgoing transitions.
  public var transitions: Set<PhaseTransition<Phase>> {
    Set(
      adjacency.flatMap { from, successors in
        successors.map { PhaseTransition(from: from, to: $0) }
      }
    )
  }

  public enum ValidationIssue: Hashable, Sendable {
    case missingRoot
    case rootNotDeclared(Phase)
    case unreachablePhase(Phase)
    case unknownSuccessor(from: Phase, to: Phase)
    case nonTerminalDeadEnd(Phase)
    case terminalHasOutgoingEdges(Phase)
  }

  public struct ValidationReport: Hashable, Sendable {
    public let issues: [ValidationIssue]
    public let reachable: Set<Phase>
    public let unreachable: Set<Phase>
    public let declaredPhases: Set<Phase>
    public let terminalPhases: Set<Phase>

    public init(
      issues: [ValidationIssue],
      reachable: Set<Phase>,
      unreachable: Set<Phase>,
      declaredPhases: Set<Phase>,
      terminalPhases: Set<Phase>
    ) {
      self.issues = issues
      self.reachable = reachable
      self.unreachable = unreachable
      self.declaredPhases = declaredPhases
      self.terminalPhases = terminalPhases
    }
  }

  /// Validates reachability and terminal-state consistency for a declared phase set.
  public func validate(
    allPhases: Set<Phase>,
    root: Phase,
    terminalPhases: Set<Phase> = []
  ) -> [ValidationIssue] {
    validationReport(
      allPhases: allPhases,
      root: root,
      terminalPhases: terminalPhases
    ).issues
  }

  /// Returns a detailed static validation report for a declared phase set.
  public func validationReport(
    allPhases: Set<Phase>,
    root: Phase,
    terminalPhases: Set<Phase> = []
  ) -> ValidationReport {
    let declaredPhases = allPhases.union(terminalPhases)
    var issues = Set<ValidationIssue>()

    if !allPhases.contains(root) {
      issues.insert(.rootNotDeclared(root))
    }

    for (from, successors) in adjacency {
      for to in successors where !declaredPhases.contains(from) || !declaredPhases.contains(to) {
        issues.insert(.unknownSuccessor(from: from, to: to))
      }
    }

    var visited: Set<Phase> = [root]
    var stack: [Phase] = [root]
    while let phase = stack.popLast() {
      for successor in successors(from: phase) where declaredPhases.contains(successor) {
        if visited.insert(successor).inserted {
          stack.append(successor)
        }
      }
    }

    let unreachable = declaredPhases.subtracting(visited)
    for phase in unreachable {
      issues.insert(.unreachablePhase(phase))
    }

    for phase in declaredPhases {
      let knownSuccessors = successors(from: phase).filter { declaredPhases.contains($0) }
      if terminalPhases.contains(phase), !knownSuccessors.isEmpty {
        issues.insert(.terminalHasOutgoingEdges(phase))
      }
      if !terminalPhases.contains(phase), knownSuccessors.isEmpty {
        issues.insert(.nonTerminalDeadEnd(phase))
      }
    }

    return .init(
      issues: issues.sorted { String(reflecting: $0) < String(reflecting: $1) },
      reachable: visited.intersection(declaredPhases.union([root])),
      unreachable: unreachable,
      declaredPhases: declaredPhases,
      terminalPhases: terminalPhases
    )
  }
}

extension PhaseTransitionGraph: ExpressibleByDictionaryLiteral {
  public init(dictionaryLiteral elements: (Phase, Set<Phase>)...) {
    self.init(Dictionary(uniqueKeysWithValues: elements))
  }
}

extension PhaseTransitionGraph {
  /// Creates a simple linear phase graph where each phase points to the next.
  ///
  /// Example:
  /// ```swift
  /// let graph = PhaseTransitionGraph.linear(.idle, .loading, .loaded)
  /// ```
  public static func linear(_ phases: Phase...) -> Self {
    guard phases.count > 1 else {
      return .init([:], suggestedRoot: phases.first)
    }

    var adjacency: [Phase: Set<Phase>] = [:]
    for index in phases.indices.dropLast() {
      adjacency[phases[index], default: []].insert(phases[index + 1])
    }
    return .init(adjacency, suggestedRoot: phases.first)
  }

  /// Validates a graph using its suggested root.
  ///
  /// A suggested root exists when the graph came from `linear(_:)`, from
  /// `PhaseMap.derivedGraph` with an unambiguous entry phase, or from
  /// `PhaseMap.derivedGraph(root:)`. Graphs built directly from transitions
  /// or adjacency have no suggested root and report `.missingRoot`; use the
  /// `validate(allPhases:root:terminalPhases:)` overload for those.
  public func validate(
    allPhases: Set<Phase>,
    terminalPhases: Set<Phase> = []
  ) -> [ValidationIssue] {
    validationReport(allPhases: allPhases, terminalPhases: terminalPhases).issues
  }

  /// Returns a detailed validation report using the graph's suggested root.
  ///
  /// See `validate(allPhases:terminalPhases:)` for which construction paths
  /// carry a suggested root; without one this reports `.missingRoot`.
  public func validationReport(
    allPhases: Set<Phase>,
    terminalPhases: Set<Phase> = []
  ) -> ValidationReport {
    let declaredPhases = allPhases.union(terminalPhases)
    guard let suggestedRoot else {
      let issues: [ValidationIssue] = declaredPhases.isEmpty ? [] : [.missingRoot]
      return .init(
        issues: issues,
        reachable: [],
        unreachable: declaredPhases,
        declaredPhases: declaredPhases,
        terminalPhases: terminalPhases
      )
    }
    return validationReport(
      allPhases: allPhases,
      root: suggestedRoot,
      terminalPhases: terminalPhases
    )
  }
}

extension PhaseTransitionGraph {
  /// Exports this graph as a deterministic Mermaid state diagram.
  ///
  /// Phases are numbered in `String(reflecting:)` order and edges are listed
  /// by the text `source->target` of those descriptions. Phases that share a
  /// debug description, through a custom `debugDescription` for example, are
  /// numbered by the phases they come from and lead to, and phases that the
  /// transitions cannot tell apart either by the numbering whose edges sort
  /// first. The output therefore depends only on the descriptions and the
  /// transitions, never on hash order.
  public func mermaidDiagram() -> String {
    let layout = diagramLayout
    var lines = ["stateDiagram-v2"]
    for (position, phase) in layout.phases.enumerated() {
      lines.append("  state \"\(diagramLabel(phase))\" as \(phaseID(position))")
    }
    for edge in layout.edges {
      lines.append("  \(phaseID(edge.source)) --> \(phaseID(edge.target))")
    }
    return lines.joined(separator: "\n")
  }

  /// Exports this graph as deterministic Graphviz DOT source.
  ///
  /// Phases and edges follow the order described in ``mermaidDiagram()``.
  public func dotGraph(name: String = "PhaseMap") -> String {
    let layout = diagramLayout
    var lines = ["digraph \"\(escapeDiagramText(name))\" {"]
    for (position, phase) in layout.phases.enumerated() {
      lines.append("  \(phaseID(position)) [label=\"\(diagramLabel(phase))\"];")
    }
    for edge in layout.edges {
      lines.append("  \(phaseID(edge.source)) -> \(phaseID(edge.target));")
    }
    lines.append("}")
    return lines.joined(separator: "\n")
  }

  /// The phases of an export in order, and its edges as positions in that
  /// order. Only the phases' descriptions and the transitions decide them:
  ///
  /// 1. Phases sort by `String(reflecting:)`, then by their label,
  ///    `String(describing:)`.
  /// 2. Phases that share both are numbered by `DiagramNumbering`, from the
  ///    phases they come from and lead to. Phases with distinct descriptions
  ///    keep step 1's order.
  /// 3. Edges sort by the text `source->target` of their phases'
  ///    descriptions, the order earlier releases used, then by the positions
  ///    of their source and target.
  private var diagramLayout: (phases: [Phase], edges: [(source: Int, target: Int)]) {
    let phases = Array(Set(adjacency.keys).union(adjacency.values.flatMap { $0 }))
    let indices = Dictionary(
      uniqueKeysWithValues: phases.enumerated().map { ($0.element, $0.offset) }
    )
    let successors = phases.map { phase in
      (adjacency[phase] ?? []).compactMap { indices[$0] }
    }
    let descriptions = phases.map { String(reflecting: $0) }
    let order = DiagramNumbering(
      keys: phases.indices.map {
        DiagramPhaseKey(reflected: descriptions[$0], described: String(describing: phases[$0]))
      },
      successors: successors
    ).order()

    var positions = Array(repeating: 0, count: phases.count)
    for (position, phase) in order.enumerated() {
      positions[phase] = position
    }
    let edges = successors.enumerated()
      .flatMap { source, targets in
        targets.map { target in
          (
            key: "\(descriptions[source])->\(descriptions[target])",
            source: positions[source],
            target: positions[target]
          )
        }
      }
      .sorted { ($0.key, $0.source, $0.target) < ($1.key, $1.source, $1.target) }
    return (order.map { phases[$0] }, edges.map { (source: $0.source, target: $0.target) })
  }

  private func phaseID(_ index: Int) -> String {
    "phase\(index)"
  }

  private func diagramLabel(_ phase: Phase) -> String {
    escapeDiagramText(String(describing: phase))
  }

  private func escapeDiagramText(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n")
  }
}

extension PhaseTransitionGraph {
  internal init(_ adjacency: [Phase: Set<Phase>], suggestedRoot: Phase?) {
    self.adjacency = adjacency
    self.suggestedRoot = suggestedRoot
  }

  /// Returns a copy of this graph whose suggested root is `root`.
  ///
  /// Used by `PhaseMap.derivedGraph(root:)` so cyclic graphs (where no
  /// unambiguous entry phase can be inferred from in-degrees) can still
  /// feed the root-inferring `validate` / `validationReport` overloads.
  internal func withSuggestedRoot(_ root: Phase) -> Self {
    .init(adjacency, suggestedRoot: root)
  }
}

/// What an export shows of a phase: its debug description, then its label.
private struct DiagramPhaseKey: Comparable {
  let reflected: String
  let described: String

  static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.reflected, lhs.described) < (rhs.reflected, rhs.described)
  }
}

/// Numbers the phases of an export from their keys and transitions alone,
/// independent of the order in which they are given.
///
/// Classes of phases with equal keys are split by the classes of each
/// phase's predecessors and successors until none splits further; a split
/// keeps the order between classes. While phases remain tied, each phase of
/// the first tied class in turn is fixed ahead of the rest of its class and
/// the classes are split again, until every phase has its own class. Of the
/// numberings reached that way, the one whose edges, as sorted source and
/// target positions, come first wins. A phase whose first numbering equals
/// that of a phase already tried is skipped: a symmetry of the graph then
/// maps the two phases, and every numbering below them, onto each other.
private struct DiagramNumbering {
  let initial: DiagramPhaseClasses
  let successors: [[Int]]
  let predecessors: [[Int]]

  init<Key: Comparable>(keys: [Key], successors: [[Int]]) {
    initial = DiagramPhaseClasses(keys: keys)
    self.successors = successors
    var predecessors = Array(repeating: [Int](), count: keys.count)
    for (source, targets) in successors.enumerated() {
      for target in targets {
        predecessors[target].append(source)
      }
    }
    self.predecessors = predecessors
  }

  /// The phases, as indices into the keys, in their numbered order.
  func order() -> [Int] {
    search(initial).order
  }

  private func search(_ start: DiagramPhaseClasses) -> DiagramNumberingLeaf {
    let classes = refined(start)
    guard let members = firstTiedClass(of: classes) else { return leaf(classes) }
    let first = fixed(members[0], in: classes)
    var tried: Set<[Int]> = [firstLeaf(first).certificate]
    var best = search(first)
    for member in members.dropFirst() {
      let child = fixed(member, in: classes)
      guard tried.insert(firstLeaf(child).certificate).inserted else { continue }
      let candidate = search(child)
      if candidate.certificate.lexicographicallyPrecedes(best.certificate) {
        best = candidate
      }
    }
    return best
  }

  /// The numbering reached by always fixing the first phase of the first tied
  /// class.
  private func firstLeaf(_ start: DiagramPhaseClasses) -> DiagramNumberingLeaf {
    var classes = refined(start)
    while let members = firstTiedClass(of: classes) {
      classes = refined(fixed(members[0], in: classes))
    }
    return leaf(classes)
  }

  private func refined(_ start: DiagramPhaseClasses) -> DiagramPhaseClasses {
    var classes = start
    while classes.count < classes.ranks.count {
      let next = DiagramPhaseClasses(
        keys: classes.ranks.indices.map { phase in
          DiagramPhaseRefinementKey(
            rank: classes.ranks[phase],
            predecessors: predecessors[phase].map { classes.ranks[$0] }.sorted(),
            successors: successors[phase].map { classes.ranks[$0] }.sorted()
          )
        }
      )
      guard next.count > classes.count else { break }
      classes = next
    }
    return classes
  }

  /// `classes` with `phase` ranked ahead of the rest of its class.
  private func fixed(_ phase: Int, in classes: DiagramPhaseClasses) -> DiagramPhaseClasses {
    DiagramPhaseClasses(
      keys: classes.ranks.indices.map { 2 * classes.ranks[$0] + ($0 == phase ? 0 : 1) }
    )
  }

  /// The phases of the first class that has more than one, if any.
  private func firstTiedClass(of classes: DiagramPhaseClasses) -> [Int]? {
    guard classes.count < classes.ranks.count else { return nil }
    var sizes = Array(repeating: 0, count: classes.count)
    for rank in classes.ranks {
      sizes[rank] += 1
    }
    guard let tied = sizes.firstIndex(where: { $0 > 1 }) else { return nil }
    return classes.ranks.indices.filter { classes.ranks[$0] == tied }
  }

  /// The order and edge certificate of classes in which every phase has its
  /// own rank.
  private func leaf(_ classes: DiagramPhaseClasses) -> DiagramNumberingLeaf {
    var order = Array(repeating: 0, count: classes.ranks.count)
    for (phase, rank) in classes.ranks.enumerated() {
      order[rank] = phase
    }
    let edges = successors.enumerated()
      .flatMap { source, targets in
        targets.map { [classes.ranks[source], classes.ranks[$0]] }
      }
      .sorted { $0.lexicographicallyPrecedes($1) }
    return DiagramNumberingLeaf(order: order, certificate: edges.flatMap { $0 })
  }
}

/// One complete numbering: the phases in order, and its edges as sorted
/// source and target positions, flattened.
private struct DiagramNumberingLeaf {
  let order: [Int]
  let certificate: [Int]
}

/// Dense ranks of export keys: equal keys share a rank, and ranks follow the
/// order of the keys.
private struct DiagramPhaseClasses {
  let ranks: [Int]
  let count: Int

  init<Key: Comparable>(keys: [Key]) {
    var ranks = Array(repeating: 0, count: keys.count)
    var rank = -1
    var previous: Key?
    for index in keys.indices.sorted(by: { keys[$0] < keys[$1] }) {
      if previous != keys[index] {
        rank += 1
        previous = keys[index]
      }
      ranks[index] = rank
    }
    self.ranks = ranks
    self.count = rank + 1
  }
}

/// A phase's current rank followed by the sorted ranks of its predecessors
/// and successors; comparing it never reorders two different ranks.
private struct DiagramPhaseRefinementKey: Comparable {
  let rank: Int
  let predecessors: [Int]
  let successors: [Int]

  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
    if lhs.predecessors != rhs.predecessors {
      return lhs.predecessors.lexicographicallyPrecedes(rhs.predecessors)
    }
    return lhs.successors.lexicographicallyPrecedes(rhs.successors)
  }
}
