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
  /// them connect: each group takes the numbering whose edges sort first.
  ///
  /// The output therefore depends only on the descriptions and the
  /// transitions, not on hash order, with one limit: numbering the phases
  /// that share both descriptions stops after a fixed amount of work. While
  /// no transition leads from one of them to another, that work grows only
  /// in proportion to them. Where transitions connect many of them it can run
  /// out, as it does for a ring of a hundred or a chain of a thousand; the
  /// export still lists every phase and transition, but the order of the
  /// phases that share both descriptions can then differ from one process to
  /// the next. Phases with distinct descriptions keep their order either
  /// way.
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
  ///    phases they come from and lead to, as far as its work limit allows.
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
/// independent of the order in which they are given, as far as a fixed amount
/// of work allows.
///
/// A phase whose key no other phase has is numbered by that key. The others,
/// the tied phases, are numbered in three steps:
///
/// 1. Classes of tied phases with equal keys are split by the classes of each
///    phase's predecessors and successors until none splits further; a split
///    keeps the order between classes.
/// 2. The phases that are still tied fall into groups: two of them are in one
///    group when transitions between phases that are still tied connect them.
///    `DiagramTiedGroup` numbers each group on its own, the smaller ones
///    first, so that a group that is too large does not use up the work of
///    the others.
/// 3. Within a class the phases follow their groups, and within a group its
///    numbering. Groups are ordered by the classes of their phases and then
///    by their numbered edges. Groups that agree in both map onto each other,
///    so their order does not show in an export.
///
/// Numbering one group can take time that grows without a useful bound in
/// its size, so the work of the three steps together is limited to
/// `workLimit`. Once it is spent, no class is split and no further phase is
/// tried: the phases still tied keep the order in which they were given.
/// The numbering is still a complete one, but it can then depend on the
/// given order.
struct DiagramNumbering {
  /// The work one numbering may spend, counted in tied phases and their
  /// transitions visited: one for every tied phase a step ranks and every
  /// transition it reads at that phase. Phases with a key of their own cost
  /// none. A numbering spends at most this plus three times the number of
  /// tied phases and of the transition ends at them.
  static let workLimit = 1 << 18

  /// The phases, as indices into the keys, in their numbered order.
  struct Outcome {
    let order: [Int]
    /// The work spent, in the unit of `workLimit`.
    let work: Int
    /// Whether every class was split and every phase that could lead to
    /// another numbering was tried, so that an export made from `order` does
    /// not depend on the order in which the phases were given.
    let isComplete: Bool
  }

  private let keyed: DiagramPhaseClasses
  private let successors: [[Int]]

  init<Key: Comparable>(keys: [Key], successors: [[Int]]) {
    keyed = DiagramPhaseClasses(keys: keys)
    self.successors = successors
  }

  func numbering() -> Outcome {
    var progress = DiagramNumberingProgress()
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
    // The tied phases as a graph of their own. The phases outside it never
    // change their rank, so what a tied phase has to do with them is part of
    // its key: the ranks of all its predecessors and successors, which is
    // also the first split by neighbours.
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
    progress.work += keys.reduce(0) { $0 + 1 + $1.predecessors.count + $1.successors.count }
    let all = DiagramTiedGroup(
      keys: keys,
      successors: tied.map { phase in
        successors[phase].compactMap { position[$0] < 0 ? nil : position[$0] }
      }
    )
    let classes = all.refined(all.initial, &progress)

    // The phases still tied, in groups that no transition between two of
    // them connects.
    var isTied = Array(repeating: false, count: tied.count)
    for index in classes.tiedPhases {
      isTied[index] = true
    }
    var isGrouped = Array(repeating: false, count: tied.count)
    var groups: [[Int]] = []
    for start in tied.indices where isTied[start] && !isGrouped[start] {
      var found = [start]
      isGrouped[start] = true
      var next = 0
      while next < found.count {
        let index = found[next]
        next += 1
        progress.work += 1 + all.successors[index].count + all.predecessors[index].count
        for neighbour in all.successors[index] + all.predecessors[index]
        where isTied[neighbour] && !isGrouped[neighbour] {
          isGrouped[neighbour] = true
          found.append(neighbour)
        }
      }
      groups.append(found.sorted())
    }
    var slot = Array(repeating: 0, count: tied.count)
    for members in groups {
      for (number, index) in members.enumerated() {
        slot[index] = number
      }
    }

    var numbered: [DiagramNumberedGroup] = []
    for members in groups.sorted(by: { ($0.count, $0[0]) < ($1.count, $1[0]) }) {
      let leaf = DiagramTiedGroup(
        keys: members.map { classes.ranks[$0] },
        successors: members.map { index in
          all.successors[index].compactMap { isTied[$0] ? slot[$0] : nil }
        }
      ).numbering(&progress)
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

    var place = Array(repeating: (group: 0, number: 0), count: tied.count)
    for (group, entry) in numbered.enumerated() {
      for (number, index) in entry.members.enumerated() {
        place[index] = (group, number)
      }
    }
    return tied.indices.sorted {
      (classes.ranks[$0], place[$0].group, place[$0].number)
        < (classes.ranks[$1], place[$1].group, place[$1].number)
    }
  }
}

/// The work a numbering has spent, and whether it had enough.
private struct DiagramNumberingProgress {
  var work = 0
  var isComplete = true

  var isSpent: Bool { work >= DiagramNumbering.workLimit }
}

/// One numbered group of tied phases: its phases in numbered order, their
/// classes, its edges as numbered, and the first of its phases as given.
private struct DiagramNumberedGroup {
  let members: [Int]
  let classes: [Int]
  let edges: [Int]
  let first: Int
}

/// Phases with their classes and the transitions among them, and the search
/// that numbers them.
///
/// While phases remain tied, each phase of the first tied class in turn is
/// fixed ahead of the rest of its class and the classes are split again by
/// their neighbours, until every phase has its own class. Of the numberings
/// reached that way, the one whose edges, as sorted source and target
/// positions, come first wins. A phase whose first numbering equals that of
/// a phase already tried is skipped: a symmetry of the graph then maps the
/// two phases, and every numbering below them, onto each other.
private struct DiagramTiedGroup {
  let initial: DiagramPhaseClasses
  let successors: [[Int]]
  let predecessors: [[Int]]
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

  /// One tied class on the way to a numbering, and what its phases led to.
  private struct Level {
    let classes: DiagramPhaseClasses
    let members: [Int]
    /// The member to try next; the descent that met the class fixed the
    /// first one.
    var next = 1
    /// The first numbering below each member tried so far.
    var tried: Set<[Int]> = []
    /// The first and the best numbering below the members tried so far.
    var first: DiagramNumberingLeaf?
    var best: DiagramNumberingLeaf?
  }

  func numbering(_ progress: inout DiagramNumberingProgress) -> DiagramNumberingLeaf {
    var path: [Level] = []
    // What the member just finished led to: its best numbering, and the
    // first one, which the level above compares with those it has seen.
    var first = descend(from: initial, onto: &path, &progress)
    var best = first
    while var level = path.popLast() {
      if let known = level.best {
        if !best.certificate.lexicographicallyPrecedes(known.certificate) { best = known }
      } else {
        level.first = first
        level.tried = [first.certificate]
      }
      level.best = best

      var descended = false
      while level.next < level.members.count, !progress.isSpent {
        let child = fixed(level.members[level.next], in: level.classes, &progress)
        level.next += 1
        let depth = path.count
        path.append(level)
        // The first numbering below the member. Its descent is also the
        // start of the search below it, should the numbering be a new one.
        let probe = descend(from: child, onto: &path, &progress)
        if path[depth].tried.insert(probe.certificate).inserted {
          first = probe
          best = probe
          descended = true
          break
        }
        path.removeSubrange((depth + 1)...)
        level = path.removeLast()
      }
      if descended { continue }
      if level.next < level.members.count { progress.isComplete = false }
      // Every member is done: hand this class's result to the level above.
      first = level.first ?? first
      best = level.best ?? best
    }
    return best
  }

  /// The numbering reached from `start` by always fixing the first phase of
  /// the first tied class. Every class it fixes a phase in is added to
  /// `path`, so that the search can come back for the other phases.
  private func descend(
    from start: DiagramPhaseClasses, onto path: inout [Level],
    _ progress: inout DiagramNumberingProgress
  ) -> DiagramNumberingLeaf {
    var classes = refined(start, &progress)
    while !progress.isSpent, let members = firstTiedClass(of: classes) {
      path.append(Level(classes: classes, members: members))
      classes = refined(fixed(members[0], in: classes, &progress), &progress)
    }
    return leaf(classes, &progress)
  }

  /// `start` with its classes split by their neighbours until none splits
  /// further, or until the work is spent.
  func refined(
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

  /// `classes` with `phase` ranked ahead of the rest of its class.
  private func fixed(
    _ phase: Int, in classes: DiagramPhaseClasses, _ progress: inout DiagramNumberingProgress
  ) -> DiagramPhaseClasses {
    progress.work += classes.ranks.count
    return DiagramPhaseClasses(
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

  /// The order and edge certificate of `classes`. Phases that the work limit
  /// left in one class keep the order in which they were given.
  private func leaf(
    _ classes: DiagramPhaseClasses, _ progress: inout DiagramNumberingProgress
  ) -> DiagramNumberingLeaf {
    progress.work += passCost
    if classes.count < classes.ranks.count { progress.isComplete = false }
    let order = classes.ranks.indices.sorted {
      (classes.ranks[$0], $0) < (classes.ranks[$1], $1)
    }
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
