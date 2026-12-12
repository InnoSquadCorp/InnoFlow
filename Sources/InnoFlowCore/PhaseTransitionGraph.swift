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
  /// ordered by their label, `String(describing:)`, and descriptions that
  /// compare equal although their bytes differ by those bytes. Phases that
  /// share both descriptions are numbered by the phases they come from and
  /// lead to. Those that the transitions cannot tell apart either are
  /// numbered group by group, a group being the ones that transitions among
  /// them connect: each group takes, of the numberings tried for it, the one
  /// whose edges sort first.
  ///
  /// The output therefore depends only on the descriptions and the
  /// transitions, not on hash order, with one limit: numbering the phases
  /// that share both descriptions stops after a fixed amount of work,
  /// counted in those phases and the transitions among them, and at a fixed
  /// nesting depth. While no transition leads from one of them to another,
  /// that work grows only in proportion to them. Where transitions connect
  /// them it can run out, as it does for a ring of a hundred, a chain of a
  /// thousand, or sixteen that all lead to one another. The export still
  /// lists every phase and transition then, but the order of the phases that
  /// share both descriptions can differ from one process to the next. Phases
  /// with distinct descriptions keep their order either way.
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
  /// order. The phases' descriptions and the transitions decide them:
  ///
  /// 1. Phases sort by `String(reflecting:)`, then by their label,
  ///    `String(describing:)`, then by the bytes of the two.
  /// 2. Phases that share both are numbered by `DiagramNumbering`, from the
  ///    phases they come from and lead to, as far as its limits allow.
  ///    Phases with distinct descriptions keep step 1's order.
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
    ).numbering().order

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
///
/// Keys order as their strings do. Two strings that compare equal although
/// their bytes differ, as canonically equivalent Unicode strings do, are still
/// two keys, ordered by their UTF-8 bytes: an export shows such phases
/// differently, so it must not leave their order open.
private struct DiagramPhaseKey: Comparable {
  let reflected: String
  let described: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.reflected.utf8.elementsEqual(rhs.reflected.utf8)
      && lhs.described.utf8.elementsEqual(rhs.described.utf8)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.reflected != rhs.reflected { return lhs.reflected < rhs.reflected }
    if lhs.described != rhs.described { return lhs.described < rhs.described }
    if !lhs.reflected.utf8.elementsEqual(rhs.reflected.utf8) {
      return lhs.reflected.utf8.lexicographicallyPrecedes(rhs.reflected.utf8)
    }
    return lhs.described.utf8.lexicographicallyPrecedes(rhs.described.utf8)
  }
}

/// Numbers the phases of an export from their keys and transitions alone,
/// independent of the order in which they are given, as far as two limits
/// allow.
///
/// A phase whose key no other phase has is numbered by that key. The others,
/// the tied phases, are numbered by `DiagramTiedPhases` as a graph of their
/// own: the phases outside it never change their rank, so what a tied phase
/// has to do with them is part of its key there.
///
/// Numbering tied phases can take time that grows without a useful bound in
/// their number. A numbering therefore stops splitting classes and trying
/// phases once it has spent `workLimit`, and it nests at most `nestingLimit`
/// deep. Phases that are still tied where it stops keep the order in which
/// they were given: the numbering is still a complete one, but it can then
/// depend on the given order.
struct DiagramNumbering {
  /// The work one numbering may spend on its tied phases: one for every
  /// phase a step ranks and for every transition between tied phases it
  /// reads. Phases with a key of their own cost none, and neither do the
  /// transitions to and from them. A numbering stops at the first step that
  /// finds this spent, so it spends less than this plus one step, which
  /// costs at most the tied phases and the transitions among them.
  static let workLimit = 1 << 18

  /// How deep a numbering may nest: how many phases it fixes one below
  /// another, counting also every group it has to split into groups again.
  /// A level is a fixed number of nested calls, so this bounds the stack a
  /// numbering needs, to well under a hundred kilobytes in a debug build.
  static let nestingLimit = 32

  /// The phases, as indices into the keys, in their numbered order.
  struct Outcome {
    let order: [Int]
    /// The work spent, in the unit of `workLimit`.
    let work: Int
    /// Whether neither limit stopped the numbering, so that an export made
    /// from `order` does not depend on the order in which the phases were
    /// given.
    let isComplete: Bool
  }

  private let keyed: DiagramPhaseClasses
  private let successors: [[Int]]
  private let workLimit: Int
  private let nestingLimit: Int

  init<Key: Comparable>(
    keys: [Key], successors: [[Int]],
    workLimit: Int = DiagramNumbering.workLimit,
    nestingLimit: Int = DiagramNumbering.nestingLimit
  ) {
    keyed = DiagramPhaseClasses(keys: keys)
    self.successors = successors
    self.workLimit = workLimit
    self.nestingLimit = nestingLimit
  }

  func numbering() -> Outcome {
    var progress = DiagramNumberingProgress(workLimit: workLimit, nestingLimit: nestingLimit)
    let tied = keyed.tiedPhases
    var places = Array(repeating: 0, count: keyed.ranks.count)
    if !tied.isEmpty {
      for (place, index) in tiedOrder(of: tied, &progress).enumerated() {
        places[tied[index]] = place
      }
    }
    let order = keyed.ranks.indices.sorted {
      (keyed.ranks[$0], places[$0]) < (keyed.ranks[$1], places[$1])
    }
    return Outcome(order: order, work: progress.work, isComplete: progress.isComplete)
  }

  /// The tied phases in their numbered order, as positions in `tied`.
  private func tiedOrder(
    of tied: [Int], _ progress: inout DiagramNumberingProgress
  ) -> [Int] {
    // A tied phase's key among the tied phases: its rank and the ranks of
    // all its predecessors and successors, which is also the first split by
    // neighbours. Later splits then need the tied neighbours only. Reading
    // every transition once is not counted as work: an export does that
    // anyway.
    var position = Array(repeating: -1, count: keyed.ranks.count)
    for (index, phase) in tied.enumerated() {
      position[phase] = index
    }
    var predecessorRanks = Array(repeating: [Int](), count: tied.count)
    for (source, targets) in successors.enumerated() {
      for target in targets where position[target] >= 0 {
        predecessorRanks[position[target]].append(keyed.ranks[source])
      }
    }
    let keys = tied.indices.map { index in
      DiagramPhaseRefinementKey(
        rank: keyed.ranks[tied[index]],
        predecessors: predecessorRanks[index].sorted(),
        successors: successors[tied[index]].map { keyed.ranks[$0] }.sorted()
      )
    }
    return DiagramTiedPhases(
      keys: keys,
      successors: tied.map { phase in
        successors[phase].compactMap { position[$0] < 0 ? nil : position[$0] }
      }
    ).numbering(&progress, nesting: 0, tryingEveryPhase: true).order
  }
}

/// The work a numbering has spent, its limits, and whether they stopped it.
private struct DiagramNumberingProgress {
  let workLimit: Int
  let nestingLimit: Int
  var work = 0
  var isComplete = true

  var isSpent: Bool { work >= workLimit }
}

/// One numbered group of tied phases: its phases in numbered order, their
/// classes, its edges as numbered, and the first of its phases as given.
private struct DiagramNumberedGroup {
  let members: [Int]
  let classes: [Int]
  let edges: [Int]
  let first: Int
}

/// Phases with their classes and the transitions among them, and their
/// numbering:
///
/// 1. Classes are split by the classes of each phase's predecessors and
///    successors until none splits further; a split keeps the order between
///    classes.
/// 2. The phases that are still tied fall into groups: two of them are in
///    one group when transitions between phases that are still tied connect
///    them. Each group is numbered on its own by step 3, the smaller ones
///    first so that a group that is too large does not use up the work of
///    the others. Within a class the phases then follow their groups, and
///    within a group its numbering. Groups are ordered by the classes of
///    their phases and then by their numbered edges; groups that agree in
///    both map onto each other, so their order does not show in an export.
/// 3. In a group whose phases all share their class with another phase of
///    the group, each phase of the first class in turn is fixed ahead of the
///    rest of its class and the group is numbered again, from step 1. Of the
///    numberings reached that way, the one whose edges, as sorted source and
///    target positions, come first wins. A phase whose first numbering
///    equals a numbering already reached below another phase is skipped: a
///    symmetry of the graph then maps the two phases, and every numbering
///    below them, onto each other. A group with a phase that is the only one
///    of its class there needs no phase fixed yet: its other phases are put
///    into groups again, step 2.
///
/// Fixing a phase usually leaves the others in several groups, which step 2
/// then numbers apart; without that, step 3 would compare every way to
/// arrange them.
private struct DiagramTiedPhases {
  private let initial: DiagramPhaseClasses
  private let successors: [[Int]]
  private let predecessors: [[Int]]
  /// What ranking every phase by its neighbours costs: one for each phase
  /// and each transition.
  private let passCost: Int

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
    passCost = keys.count + successors.reduce(0) { $0 + $1.count }
  }

  /// The same phases and transitions with other classes.
  private init(_ phases: DiagramTiedPhases, classes: DiagramPhaseClasses) {
    initial = classes
    successors = phases.successors
    predecessors = phases.predecessors
    passCost = phases.passCost
  }

  /// The numbering of these phases.
  ///
  /// - Parameters:
  ///   - nesting: How many levels enclose these phases; see
  ///     `DiagramNumbering.nestingLimit`.
  ///   - tryingEveryPhase: Whether step 3 tries every phase of the first
  ///     class. The first numbering below a phase follows only the first
  ///     phase of each.
  func numbering(
    _ progress: inout DiagramNumberingProgress, nesting: Int, tryingEveryPhase: Bool
  ) -> DiagramNumberingLeaf {
    numbering(
      ofSplit: refined(initial, &progress), &progress,
      nesting: nesting, tryingEveryPhase: tryingEveryPhase)
  }

  /// Step 2 for classes that no longer split, or that the spent work left as
  /// they are.
  private func numbering(
    ofSplit classes: DiagramPhaseClasses, _ progress: inout DiagramNumberingProgress,
    nesting: Int, tryingEveryPhase: Bool
  ) -> DiagramNumberingLeaf {
    let tied = classes.tiedPhases
    if tied.isEmpty { return leaf(order(by: classes), &progress) }
    guard !progress.isSpent, nesting < progress.nestingLimit else {
      progress.isComplete = false
      return leaf(order(by: classes), &progress)
    }

    progress.work += tied.reduce(0) { $0 + 1 + successors[$1].count }
    let groups = groups(of: tied)
    var numbered: [DiagramNumberedGroup] = []
    for members in groups.members.sorted(by: { ($0.count, $0[0]) < ($1.count, $1[0]) }) {
      // The classes of a group no longer split either: among the phases
      // still tied, a phase has its neighbours in its own group only.
      let group = DiagramTiedPhases(
        keys: members.map { classes.ranks[$0] },
        successors: members.map { phase in
          successors[phase].compactMap { groups.slot[$0] < 0 ? nil : groups.slot[$0] }
        }
      )
      // A phase can be the only one of its class in its group. The others
      // then fall into groups again, without it.
      let leaf =
        group.initial.tiedPhases.count == members.count
        ? group.numbering(
          fixingEachIn: group.initial, &progress,
          nesting: nesting, tryingEveryPhase: tryingEveryPhase)
        : group.numbering(
          ofSplit: group.initial, &progress,
          nesting: nesting + 1, tryingEveryPhase: tryingEveryPhase)
      let ordered = leaf.order.map { members[$0] }
      numbered.append(
        DiagramNumberedGroup(
          members: ordered,
          classes: ordered.map { classes.ranks[$0] },
          edges: leaf.certificate,
          first: members[0]
        )
      )
    }
    // Groups that agree in their classes and edges map onto each other, so
    // the order between them does not show; the first phase given only keeps
    // it the same from one call to the next.
    numbered.sort { lhs, rhs in
      if lhs.classes != rhs.classes { return lhs.classes.lexicographicallyPrecedes(rhs.classes) }
      if lhs.edges != rhs.edges { return lhs.edges.lexicographicallyPrecedes(rhs.edges) }
      return lhs.first < rhs.first
    }

    var place = Array(repeating: (group: 0, number: 0), count: classes.ranks.count)
    for (position, group) in numbered.enumerated() {
      for (number, phase) in group.members.enumerated() {
        place[phase] = (position, number)
      }
    }
    let order = classes.ranks.indices.sorted {
      (classes.ranks[$0], place[$0].group, place[$0].number)
        < (classes.ranks[$1], place[$1].group, place[$1].number)
    }
    return leaf(order, &progress)
  }

  /// The groups of `tied`, each in the order given, and every phase's place
  /// in its group, which is negative for a phase that is not in `tied`.
  private func groups(of tied: [Int]) -> (members: [[Int]], slot: [Int]) {
    // `leader` leads from a phase to an earlier one of its group, and from
    // the first one to itself.
    var slot = Array(repeating: -1, count: successors.count)
    for phase in tied {
      slot[phase] = 0
    }
    var leader = Array(successors.indices)
    func first(inGroupOf phase: Int) -> Int {
      var phase = phase
      while leader[phase] != phase {
        leader[phase] = leader[leader[phase]]
        phase = leader[phase]
      }
      return phase
    }
    for phase in tied {
      for neighbour in successors[phase] where slot[neighbour] >= 0 {
        let (one, other) = (first(inGroupOf: phase), first(inGroupOf: neighbour))
        if one != other { leader[max(one, other)] = min(one, other) }
      }
    }
    var members: [[Int]] = []
    var groupOfFirst = Array(repeating: -1, count: successors.count)
    for phase in tied {
      let start = first(inGroupOf: phase)
      if groupOfFirst[start] < 0 {
        groupOfFirst[start] = members.count
        members.append([])
      }
      slot[phase] = members[groupOfFirst[start]].count
      members[groupOfFirst[start]].append(phase)
    }
    return (members, slot)
  }

  /// Step 3 for a group whose phases are all tied: the numbering whose edges
  /// come first below the phases of the first class, or the one below its
  /// first phase when not every phase is tried.
  private func numbering(
    fixingEachIn classes: DiagramPhaseClasses, _ progress: inout DiagramNumberingProgress,
    nesting: Int, tryingEveryPhase: Bool
  ) -> DiagramNumberingLeaf {
    // The numberings reached below the phases tried so far.
    var reached: Set<[Int]> = []
    var best: DiagramNumberingLeaf?
    for phase in classes.ranks.indices where classes.ranks[phase] == 0 {
      guard !progress.isSpent else {
        progress.isComplete = false
        break
      }
      progress.work += classes.ranks.count
      let fixed = DiagramTiedPhases(
        self,
        classes: DiagramPhaseClasses(
          keys: classes.ranks.indices.map { 2 * classes.ranks[$0] + ($0 == phase ? 0 : 1) }
        )
      )
      let first = fixed.numbering(&progress, nesting: nesting + 1, tryingEveryPhase: false)
      guard tryingEveryPhase else { return first }
      guard reached.insert(first.certificate).inserted else { continue }
      let found = fixed.numbering(&progress, nesting: nesting + 1, tryingEveryPhase: true)
      reached.insert(found.certificate)
      if let best, !found.certificate.lexicographicallyPrecedes(best.certificate) { continue }
      best = found
    }
    return best ?? leaf(order(by: classes), &progress)
  }

  /// `start` with its classes split by their neighbours until none splits
  /// further, or until the work is spent.
  private func refined(
    _ start: DiagramPhaseClasses, _ progress: inout DiagramNumberingProgress
  ) -> DiagramPhaseClasses {
    var classes = start
    while classes.count < classes.ranks.count {
      guard !progress.isSpent else {
        progress.isComplete = false
        break
      }
      progress.work += passCost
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

  /// The phases by class; phases that share one keep the order in which
  /// they were given.
  private func order(by classes: DiagramPhaseClasses) -> [Int] {
    classes.ranks.indices.sorted { (classes.ranks[$0], $0) < (classes.ranks[$1], $1) }
  }

  /// `order` with its edges as numbered. Once the work is spent, numberings
  /// are no longer compared, and the edges are left out.
  private func leaf(
    _ order: [Int], _ progress: inout DiagramNumberingProgress
  ) -> DiagramNumberingLeaf {
    guard !progress.isSpent else {
      progress.isComplete = false
      return DiagramNumberingLeaf(order: order, certificate: [])
    }
    progress.work += passCost
    var positions = Array(repeating: 0, count: order.count)
    for (position, phase) in order.enumerated() {
      positions[phase] = position
    }
    let edges = successors.enumerated()
      .flatMap { source, targets in
        targets.map { [positions[source], positions[$0]] }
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

  /// The phases that share their rank with another one, in the order given.
  var tiedPhases: [Int] {
    guard count < ranks.count else { return [] }
    var sizes = Array(repeating: 0, count: count)
    for rank in ranks {
      sizes[rank] += 1
    }
    return ranks.indices.filter { sizes[ranks[$0]] > 1 }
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
