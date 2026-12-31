// MARK: - PhaseMap.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation

/// What a `PhaseMap` reports when the base reducer broke its phase ownership.
public enum PhaseMapViolation<Action: Sendable, Phase: Hashable & Sendable>: Sendable {
  /// The base reducer returned with another phase than it started with at
  /// the key path that `PhaseMap` owns. A write that leaves the phase equal
  /// is not detected. In a debug build an assertion then stops the program,
  /// except while a `TestStore` reduces the action, which records a test
  /// failure instead. Wherever the reduction continues, the phase layer
  /// discards it: it restores the state from before the base reducer ran,
  /// drops what the base reducer returned (its effect and any output), and
  /// then applies the declared transition for `previousPhase` to the
  /// restored state. The restore copies the `State` value back: changes
  /// made inside objects it references remain.
  case directPhaseMutation(action: Action, previousPhase: Phase, postReducePhase: Phase)
  /// An `On(...)` rule resolved to a phase other than its source phase that
  /// its declared targets do not list. The phase layer keeps the source
  /// phase and the base reducer's other work, and reports the violation as
  /// it reports a direct phase mutation: an assertion in a debug build, a
  /// test failure while a `TestStore` reduces the action.
  /// A resolution to the source phase is never an undeclared target: the
  /// rule's ``SelfTransitionPolicy`` decides it.
  case undeclaredTarget(
    action: Action,
    sourcePhase: Phase,
    target: Phase,
    declaredTargets: Set<Phase>
  )
  /// An `On(...)` rule resolved to the source phase while its
  /// `selfTransitionPolicy` was `.forbid`. The phase layer makes no state
  /// change and reports the violation the same way.
  case illegalSelfTransition(action: Action, phase: Phase)
}

/// Controls how a single `On(...)` transition handles a resolution that lands
/// on the same phase the reducer started in.
///
/// Same-phase resolutions occur whenever a dynamic resolver returns the
/// source phase. The historical behavior is to silently treat that as a
/// runtime no-op (the phase keypath is not rewritten and no diagnostics are
/// reported). That stays the default to preserve source compatibility, but
/// authors can now opt into stricter or more permissive contracts per
/// transition.
///
/// The policy decides every resolution to the source phase, whether or not
/// the rule's declared targets list that phase, so such a resolution is
/// never reported as an undeclared target. `PhaseMap.derivedGraph` and phase
/// coverage contain the self edge only when the rule declares the source
/// phase as a target.
public enum SelfTransitionPolicy: Sendable, Hashable {
  /// Same-phase resolution is silently ignored: the phase layer changes
  /// nothing and, as for a `nil` resolution, consults no later rule. This is
  /// the default and preserves the historical behavior from before the
  /// explicit policy parameter was introduced.
  case ignore
  /// Same-phase resolution is reported as a `PhaseMapViolation` and asserts
  /// in debug builds. Use this when the declared transition is meant to
  /// always move off the source phase and a same-phase resolution indicates
  /// a logic error in the resolver.
  case forbid
  /// Same-phase resolution is accepted as a declared transition, also when
  /// the rule's `targets:` do not list the source phase. The phase keypath is
  /// rewritten with the resolved value even though it equals the previous
  /// phase. Use this when "tick on the same phase" carries observable meaning
  /// (e.g. observers that key off identity rather than value).
  case allow
}

public struct PhaseMapDiagnostics<Action: Sendable, Phase: Hashable & Sendable>: Sendable {
  public let report: @Sendable (PhaseMapViolation<Action, Phase>) -> Void

  public init(
    report: @escaping @Sendable (PhaseMapViolation<Action, Phase>) -> Void
  ) {
    self.report = report
  }

  public static var disabled: Self {
    .init { _ in }
  }
}

/// A declarative phase transition specification applied after a base reducer runs.
///
/// ## Build it once
///
/// Declare a feature's map as a stored property, `static let phaseMap = ...`.
/// Building a map walks every rule; a computed `static var phaseMap` builds a
/// new map each time it is read, and `@InnoFlow(phaseManaged: true)` reads it
/// for every action. Measured in a release build, building a 4-phase map
/// costs about 45 µs and a 64-phase map with 5 transitions per phase about
/// 2 ms, against under one microsecond to apply a map that already exists.
/// `PhaseMap` is `Sendable`, so a stored static map compiles in the Swift 6
/// language mode.
///
/// ## Resolution complexity
///
/// Per dispatched action, the post-reduce decorator does:
///
/// 1. An `O(1)` lookup of the source phase's rule list via the precomputed
///    `rulesBySourcePhase` dictionary.
/// 2. A linear walk over the declared transitions for that source phase
///    until a matcher returns a payload. Walk length is bounded by the number
///    of `On(...)` declarations under the corresponding `From(...)`.
///
/// Total work per action is therefore `O(transitions in matched phase)`, not
/// `O(total transitions)`. Adding more phases does not increase per-action
/// cost; only adding more `On(...)` rules under a single `From(...)` does.
/// A future per-phase transition index that collapses the linear walk
/// to a single hash lookup would require a `Hashable` constraint on `Action`
/// and an explicit opt-in `PhaseMap` shape; it is intentionally deferred until
/// real workloads show the linear walk is on the hot path.
public struct PhaseMap<State: Sendable, Action: Sendable, Phase: Hashable & Sendable> {
  package let observationID: String
  package let phaseKeyPath: any WritableKeyPath<State, Phase> & Sendable
  package let rules: [PhaseRule<State, Action, Phase>]
  package let rulesBySourcePhase: [Phase: [PhaseRule<State, Action, Phase>]]
  package let diagnostics: PhaseMapDiagnostics<Action, Phase>
  /// Source phases that appear in more than one `From(...)` block. Each entry
  /// is reported at most once and preserves the order the duplicate was first
  /// observed. Surfaced through `validationReport(...)`.
  package let duplicateSourcePhases: [Phase]
  /// Adjacency view precomputed at construction time. `PhaseMap` is immutable
  /// after init, so the graph never changes; callers (notably the test
  /// reachability validator) can hit `derivedGraph` repeatedly without
  /// recomputing the rule walk.
  private let cachedDerivedGraph: PhaseTransitionGraph<Phase>

  public init(
    _ phaseKeyPath: any WritableKeyPath<State, Phase> & Sendable,
    diagnostics: PhaseMapDiagnostics<Action, Phase> = .disabled,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @PhaseRuleBuilder<State, Action, Phase> _ rules: () -> [PhaseRule<State, Action, Phase>]
  ) {
    self.observationID = "\(fileID):\(line):\(column)"
    self.phaseKeyPath = phaseKeyPath
    self.diagnostics = diagnostics
    var nextDeclarationIndex = 0
    let declaredRules = rules().map { rule in
      PhaseRule<State, Action, Phase>(
        sourcePhase: rule.sourcePhase,
        transitions: rule.transitions.map { transition in
          var indexed = transition
          indexed.declarationIndex = nextDeclarationIndex
          nextDeclarationIndex += 1
          return indexed
        }
      )
    }
    self.rules = declaredRules
    self.rulesBySourcePhase = Self.makeRulesBySourcePhase(from: declaredRules)
    self.duplicateSourcePhases = Self.findDuplicateSourcePhases(in: declaredRules)
    self.cachedDerivedGraph = Self.makeDerivedGraph(from: declaredRules)
  }

  /// The transition topology declared by this map's rules.
  ///
  /// When exactly one declared source phase never appears as a transition
  /// target, that phase is carried as the graph's suggested root, so the
  /// root-inferring `validate` / `validationReport` overloads work directly.
  /// Cyclic maps (for example a `failed → idle` reset edge) have no
  /// unambiguous entry phase; pass the entry explicitly through
  /// `derivedGraph(root:)` for those.
  public var derivedGraph: PhaseTransitionGraph<Phase> {
    cachedDerivedGraph
  }

  /// The transition topology declared by this map's rules, with `root` as
  /// the suggested root for the root-inferring validation overloads.
  ///
  /// Use this when the map's topology is cyclic and the entry phase cannot
  /// be inferred from in-degrees alone.
  public func derivedGraph(root: Phase) -> PhaseTransitionGraph<Phase> {
    cachedDerivedGraph.withSuggestedRoot(root)
  }

  private static func makeDerivedGraph(
    from rules: [PhaseRule<State, Action, Phase>]
  ) -> PhaseTransitionGraph<Phase> {
    var adjacency: [Phase: Set<Phase>] = [:]
    var seenSources: Set<Phase> = []
    var sourceOrder: [Phase] = []
    for rule in rules {
      if seenSources.insert(rule.sourcePhase).inserted {
        sourceOrder.append(rule.sourcePhase)
      }
      for transition in rule.transitions {
        adjacency[rule.sourcePhase, default: []].formUnion(transition.declaredTargets)
      }
    }

    // A single source phase that never appears as a target is an
    // unambiguous entry point; carry it so root-inferring validation works
    // without an explicit root. Anything else (cycles back into every
    // source, or several independent entry phases) stays nil rather than
    // guessing.
    let allTargets = adjacency.values.reduce(into: Set<Phase>()) { $0.formUnion($1) }
    let rootCandidates = sourceOrder.filter { !allTargets.contains($0) }
    let suggestedRoot = rootCandidates.count == 1 ? rootCandidates.first : nil
    return .init(adjacency, suggestedRoot: suggestedRoot)
  }

  /// Returns a lightweight report describing which explicitly expected phase triggers
  /// are not covered by the current `PhaseMap` declaration, plus any source phases
  /// that were split across more than one `From(...)` block.
  ///
  /// This helper is intentionally opt-in. `PhaseMap` remains partial by default and
  /// unmatched actions are still legal runtime no-ops. Pass an empty dictionary to
  /// only surface duplicate-`From` diagnostics.
  ///
  /// Missing triggers are ordered by the description of their source phase,
  /// and within one phase in the order its expected triggers are given.
  /// Source phases that print alike, such as a case whose payload hides its
  /// value in its description, are ordered by their stored values as `dump`
  /// prints them. Phases that still read the same there keep no particular
  /// order among themselves, and neither do phases whose stored values print
  /// in hash order, such as a `Set` payload.
  public func validationReport(
    expectedTriggersByPhase: [Phase: [PhaseMapExpectedTrigger<Action>]] = [:]
  ) -> PhaseMapValidationReport<Phase> {
    var missingTriggers: [PhaseMapValidationReport<Phase>.MissingTrigger] = []

    for phase in Self.reproducibleOrder(of: expectedTriggersByPhase.keys) {
      let expectedTriggers = expectedTriggersByPhase[phase] ?? []
      let declaredTransitions = (rulesBySourcePhase[phase] ?? []).flatMap(\.transitions)

      for expectedTrigger in expectedTriggers {
        let isCovered = declaredTransitions.contains(where: { transition in
          transition.matches(expectedTrigger.sampleAction)
        })

        guard !isCovered else { continue }
        missingTriggers.append(.init(sourcePhase: phase, trigger: expectedTrigger.label))
      }
    }

    return .init(
      missingTriggers: missingTriggers,
      duplicateSourcePhases: duplicateSourcePhases
    )
  }

  /// `phases` in an order that does not depend on the layout of the
  /// dictionary they come from, whose iteration order changes between
  /// processes: by description, then by reflection.
  ///
  /// Two phases can share both, for example the cases `.loading(token)` of a
  /// token whose description hides its value. Such phases are ordered by
  /// their stored values, which `dump` prints whatever a description says.
  /// The dump is taken only for phases that tie, so a map whose phases print
  /// differently pays nothing for it.
  private static func reproducibleOrder(of phases: some Collection<Phase>) -> [Phase] {
    let described =
      phases
      .map { (phase: $0, description: String(describing: $0), detail: String(reflecting: $0)) }
      .sorted { ($0.description, $0.detail) < ($1.description, $1.detail) }

    var ordered: [Phase] = []
    ordered.reserveCapacity(described.count)
    var start = described.startIndex
    while start < described.endIndex {
      var end = described.index(after: start)
      while end < described.endIndex,
        described[end].description == described[start].description,
        described[end].detail == described[start].detail
      {
        end = described.index(after: end)
      }
      if described.distance(from: start, to: end) == 1 {
        ordered.append(described[start].phase)
      } else {
        ordered +=
          described[start..<end]
          .map { entry -> (phase: Phase, storedValues: String) in
            var storedValues = ""
            dump(entry.phase, to: &storedValues)
            return (entry.phase, storedValues)
          }
          .sorted { $0.storedValues < $1.storedValues }
          .map(\.phase)
      }
      start = end
    }
    return ordered
  }

  private static func makeRulesBySourcePhase(
    from rules: [PhaseRule<State, Action, Phase>]
  ) -> [Phase: [PhaseRule<State, Action, Phase>]] {
    var rulesBySourcePhase: [Phase: [PhaseRule<State, Action, Phase>]] = [:]
    for rule in rules {
      rulesBySourcePhase[rule.sourcePhase, default: []].append(rule)
    }
    return rulesBySourcePhase
  }

  /// Returns the source phases that appear in more than one `From(...)` block.
  /// Splitting transitions across separate `From(.x)` blocks for the same `.x`
  /// is supported at runtime (ordering is preserved) but is almost always a
  /// declaration mistake; surface it through `validationReport(...)` so authors
  /// can opt into a hard failure.
  private static func findDuplicateSourcePhases(
    in rules: [PhaseRule<State, Action, Phase>]
  ) -> [Phase] {
    var seen: Set<Phase> = []
    var duplicateSet: Set<Phase> = []
    var duplicateOrder: [Phase] = []
    for rule in rules {
      if !seen.insert(rule.sourcePhase).inserted {
        if duplicateSet.insert(rule.sourcePhase).inserted {
          duplicateOrder.append(rule.sourcePhase)
        }
      }
    }
    return duplicateOrder
  }
}

/// An opt-in expected trigger used to validate that a `PhaseMap` explicitly covers
/// the phase transitions a feature considers part of its contract.
public struct PhaseMapExpectedTrigger<Action: Sendable>: Sendable {
  public let label: String
  public let sampleAction: Action

  public init(
    _ label: String,
    sampleAction: Action
  ) {
    self.label = label
    self.sampleAction = sampleAction
  }
}

extension PhaseMapExpectedTrigger where Action: Equatable {
  public static func action(
    _ action: Action,
    label: String? = nil
  ) -> Self {
    .init(label ?? String(reflecting: action), sampleAction: action)
  }
}

extension PhaseMapExpectedTrigger {
  public static func casePath<Value: Sendable>(
    _ path: CasePath<Action, Value>,
    label: String,
    sample payload: Value
  ) -> Self {
    .init(label, sampleAction: path.embed(payload))
  }

  /// Deprecated spelling of the labeled-sample initializer.
  ///
  /// The name suggested a closure-based matcher, but the factory never took
  /// a predicate — coverage is always decided by running `sampleAction`
  /// through the declared transitions, exactly like `init(_:sampleAction:)`.
  @available(*, deprecated, renamed: "init(_:sampleAction:)")
  public static func predicate(
    _ label: String,
    sampleAction: Action
  ) -> Self {
    .init(label, sampleAction: sampleAction)
  }
}

public struct PhaseMapValidationReport<Phase: Hashable & Sendable>: Sendable, Equatable {
  public struct MissingTrigger: Sendable, Equatable, Hashable {
    public let sourcePhase: Phase
    public let trigger: String

    public init(sourcePhase: Phase, trigger: String) {
      self.sourcePhase = sourcePhase
      self.trigger = trigger
    }
  }

  public let missingTriggers: [MissingTrigger]
  /// Source phases that were declared via more than one `From(...)` block.
  /// Empty for the canonical "one `From(.x)` block per phase" layout.
  public let duplicateSourcePhases: [Phase]

  public init(
    missingTriggers: [MissingTrigger],
    duplicateSourcePhases: [Phase] = []
  ) {
    self.missingTriggers = missingTriggers
    self.duplicateSourcePhases = duplicateSourcePhases
  }

  public var isEmpty: Bool {
    missingTriggers.isEmpty && duplicateSourcePhases.isEmpty
  }
}

/// A strict validation failure for an opt-in PhaseMap completeness gate.
public struct PhaseMapValidationError<Phase: Hashable & Sendable>: Error, Sendable,
  CustomStringConvertible
{
  public let report: PhaseMapValidationReport<Phase>

  public init(report: PhaseMapValidationReport<Phase>) {
    self.report = report
  }

  public var description: String {
    let missing = report.missingTriggers.map {
      "\(String(reflecting: $0.sourcePhase)): \($0.trigger)"
    }
    let duplicates = report.duplicateSourcePhases.map {
      String(reflecting: $0)
    }
    return
      (missing.map { "missing trigger \($0)" }
      + duplicates.map { "duplicate source phase \($0)" })
      .joined(separator: "; ")
  }
}

extension PhaseMap {
  /// Enforces the opt-in complete trigger contract for tests and release gates.
  ///
  /// Runtime PhaseMap dispatch remains partial by default. Call this from a
  /// test when the feature intentionally declares an exhaustive transition
  /// surface and should fail if a trigger or source-phase declaration drifts.
  public func requireComplete(
    expectedTriggersByPhase: [Phase: [PhaseMapExpectedTrigger<Action>]]
  ) throws {
    let report = validationReport(expectedTriggersByPhase: expectedTriggersByPhase)
    guard report.isEmpty else {
      throw PhaseMapValidationError(report: report)
    }
  }
}

public struct From<State: Sendable, Action: Sendable, Phase: Hashable & Sendable>: Sendable {
  package let rule: PhaseRule<State, Action, Phase>

  public init(
    _ sourcePhase: Phase,
    @PhaseTransitionRuleBuilder<State, Action, Phase> _ transitions: () -> [AnyPhaseTransition<
      State, Action, Phase
    >]
  ) {
    self.rule = .init(sourcePhase: sourcePhase, transitions: transitions())
  }
}

public struct On<State: Sendable, Action: Sendable, Phase: Hashable & Sendable>: Sendable {
  package let transition: AnyPhaseTransition<State, Action, Phase>

  package init<Payload: Sendable>(
    matcher: ActionMatcher<Action, Payload>,
    declaredTargets: Set<Phase>,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore,
    resolve: @escaping @Sendable (State, Payload) -> Phase?
  ) {
    self.transition = .init(
      matches: { matcher.match($0) != nil },
      resolve: { state, action in
        guard let payload = matcher.match(action) else { return nil }
        return resolve(state, payload)
      },
      declaredTargets: declaredTargets,
      selfTransitionPolicy: selfTransitionPolicy
    )
  }
}

extension On where Action: Equatable {
  public init(
    _ action: Action,
    to target: Phase,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore
  ) {
    self.init(
      matcher: .action(action),
      declaredTargets: [target],
      selfTransitionPolicy: selfTransitionPolicy
    ) { _, _ in target }
  }

  public init(
    _ action: Action,
    targets: Set<Phase>,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore,
    resolve: @escaping @Sendable (State) -> Phase?
  ) {
    self.init(
      matcher: .action(action),
      declaredTargets: targets,
      selfTransitionPolicy: selfTransitionPolicy
    ) { state, _ in resolve(state) }
  }
}

extension On {
  public init<Value: Sendable>(
    _ path: CasePath<Action, Value>,
    to target: Phase,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore
  ) {
    self.init(
      matcher: .casePath(path),
      declaredTargets: [target],
      selfTransitionPolicy: selfTransitionPolicy
    ) { _, _ in target }
  }

  public init<Value: Sendable>(
    _ path: CasePath<Action, Value>,
    targets: Set<Phase>,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore,
    resolve: @escaping @Sendable (State, Value) -> Phase?
  ) {
    self.init(
      matcher: .casePath(path),
      declaredTargets: targets,
      selfTransitionPolicy: selfTransitionPolicy,
      resolve: resolve
    )
  }

  public init(
    where predicate: @escaping @Sendable (Action) -> Bool,
    to target: Phase,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore
  ) {
    self.init(
      matcher: .init { action in
        predicate(action) ? action : nil
      },
      declaredTargets: [target],
      selfTransitionPolicy: selfTransitionPolicy
    ) { _, _ in target }
  }

  public init(
    where predicate: @escaping @Sendable (Action) -> Bool,
    targets: Set<Phase>,
    selfTransitionPolicy: SelfTransitionPolicy = .ignore,
    resolve: @escaping @Sendable (State, Action) -> Phase?
  ) {
    self.init(
      matcher: .init { action in
        predicate(action) ? action : nil
      },
      declaredTargets: targets,
      selfTransitionPolicy: selfTransitionPolicy,
      resolve: resolve
    )
  }
}

@resultBuilder
public enum PhaseRuleBuilder<State: Sendable, Action: Sendable, Phase: Hashable & Sendable> {
  public static func buildBlock(
    _ components: [PhaseRule<State, Action, Phase>]...
  ) -> [PhaseRule<State, Action, Phase>] {
    components.flatMap { $0 }
  }

  public static func buildExpression(
    _ from: From<State, Action, Phase>
  ) -> [PhaseRule<State, Action, Phase>] {
    [from.rule]
  }

  public static func buildOptional(
    _ component: [PhaseRule<State, Action, Phase>]?
  ) -> [PhaseRule<State, Action, Phase>] {
    component ?? []
  }

  public static func buildEither(
    first component: [PhaseRule<State, Action, Phase>]
  ) -> [PhaseRule<State, Action, Phase>] {
    component
  }

  public static func buildEither(
    second component: [PhaseRule<State, Action, Phase>]
  ) -> [PhaseRule<State, Action, Phase>] {
    component
  }

  public static func buildArray(
    _ components: [[PhaseRule<State, Action, Phase>]]
  ) -> [PhaseRule<State, Action, Phase>] {
    components.flatMap { $0 }
  }
}

@resultBuilder
public enum PhaseTransitionRuleBuilder<
  State: Sendable, Action: Sendable, Phase: Hashable & Sendable
> {
  public static func buildBlock(
    _ components: [AnyPhaseTransition<State, Action, Phase>]...
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    components.flatMap { $0 }
  }

  public static func buildExpression(
    _ on: On<State, Action, Phase>
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    [on.transition]
  }

  public static func buildOptional(
    _ component: [AnyPhaseTransition<State, Action, Phase>]?
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    component ?? []
  }

  public static func buildEither(
    first component: [AnyPhaseTransition<State, Action, Phase>]
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    component
  }

  public static func buildEither(
    second component: [AnyPhaseTransition<State, Action, Phase>]
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    component
  }

  public static func buildArray(
    _ components: [[AnyPhaseTransition<State, Action, Phase>]]
  ) -> [AnyPhaseTransition<State, Action, Phase>] {
    components.flatMap { $0 }
  }
}

public struct PhaseRule<State: Sendable, Action: Sendable, Phase: Hashable & Sendable>: Sendable {
  package let sourcePhase: Phase
  package let transitions: [AnyPhaseTransition<State, Action, Phase>]
}

public struct AnyPhaseTransition<State: Sendable, Action: Sendable, Phase: Hashable & Sendable>:
  Sendable
{
  package var declarationIndex: Int = -1
  package let matches: @Sendable (Action) -> Bool
  package let resolve: @Sendable (State, Action) -> Phase?
  package let declaredTargets: Set<Phase>
  package let selfTransitionPolicy: SelfTransitionPolicy
}

private struct PhaseMappedReducer<Base: Reducer, Phase: Hashable & Sendable>: Reducer {
  typealias State = Base.State
  typealias Action = Base.Action
  typealias Output = Base.Output

  let base: Base
  let phaseMap: PhaseMap<State, Action, Phase>

  func reduce(into state: inout State, action: Action) -> ReducerEffect<Action, Output> {
    // Snapshot the entire state, not just the phase keypath. If the base
    // reducer illegally mutates the phase, it has very likely also touched
    // coupled domain fields based on that (illegal) phase transition.
    // Reverting only the phase keypath leaves those domain fields in an
    // inconsistent state in release builds where the assertion does not
    // trap. Atomic full-state revert is the only sound fallback.
    let previousState = state
    let previousPhase = state[keyPath: phaseMap.phaseKeyPath]
    var effect = base.reduce(into: &state, action: action)

    let postReducePhase = state[keyPath: phaseMap.phaseKeyPath]
    if postReducePhase != previousPhase {
      phaseMap.diagnostics.report(
        .directPhaseMutation(
          action: action,
          previousPhase: previousPhase,
          postReducePhase: postReducePhase
        )
      )
      PhaseMapRuntimeObservation.violation(
        """
        Base reducer must not mutate phase directly when PhaseMap is active.
        The entire state has been reverted to its pre-reduce value to keep
        phase and coupled domain fields consistent.
        action: \(String(reflecting: action))
        previousPhase: \(String(reflecting: previousPhase))
        postReducePhase: \(String(reflecting: postReducePhase))
        phaseKeyPath: \(String(reflecting: phaseMap.phaseKeyPath))
        """,
        declaration: phaseMap.observationID
      )
      // Atomic revert: the base reducer's effect was contingent on the
      // mutation we are throwing away, so the only sound choice is to
      // drop it too. Keeping the effect would let work scheduled against
      // the rejected mutation continue running against the pre-reduce
      // state, exactly the inconsistency the revert exists to prevent.
      // We still fall through to the transition rules so a declared
      // PhaseMap transition for `previousPhase + action` can apply
      // cleanly on top of the reverted state.
      state = previousState
      effect = .none
    }

    for rule in phaseMap.rulesBySourcePhase[previousPhase] ?? [] {
      for transition in rule.transitions {
        guard transition.matches(action) else { continue }

        guard let target = transition.resolve(state, action) else {
          return effect
        }

        if target == previousPhase {
          switch transition.selfTransitionPolicy {
          case .ignore:
            return effect
          case .forbid:
            // Reported even when a prior `.directPhaseMutation` revert
            // already fired this tick: a dynamic resolver returning
            // `previousPhase` under `.forbid` is an independent
            // authoring defect of the rule, not a symptom of the base
            // reducer's illegal write, and deserves its own diagnostic.
            phaseMap.diagnostics.report(
              .illegalSelfTransition(action: action, phase: previousPhase)
            )
            PhaseMapRuntimeObservation.violation(
              """
              PhaseMap transition resolved to the source phase while \
              selfTransitionPolicy was `.forbid`.
              action: \(String(reflecting: action))
              phase: \(String(reflecting: previousPhase))
              """,
              declaration: phaseMap.observationID
            )
            return effect
          case .allow:
            state[keyPath: phaseMap.phaseKeyPath] = target
            PhaseMapRuntimeObservation.observer?.applied(
              map: phaseMap, declarationIndex: transition.declarationIndex,
              from: previousPhase, to: target
            )
            return effect
          }
        }

        guard transition.declaredTargets.contains(target) else {
          phaseMap.diagnostics.report(
            .undeclaredTarget(
              action: action,
              sourcePhase: previousPhase,
              target: target,
              declaredTargets: transition.declaredTargets
            )
          )
          PhaseMapRuntimeObservation.violation(
            """
            PhaseMap resolved a target outside the declared targets.
            action: \(String(reflecting: action))
            sourcePhase: \(String(reflecting: previousPhase))
            target: \(String(reflecting: target))
            declaredTargets: \(String(reflecting: transition.declaredTargets))
            """,
            declaration: phaseMap.observationID
          )
          return effect
        }

        state[keyPath: phaseMap.phaseKeyPath] = target
        PhaseMapRuntimeObservation.observer?.applied(
          map: phaseMap, declarationIndex: transition.declarationIndex,
          from: previousPhase, to: target
        )
        return effect
      }
    }

    return effect
  }
}

extension Reducer {
  /// Applies `map` after this reducer reduces each action.
  ///
  /// The phase is written once this reducer has returned, so a modifier
  /// inside it, such as `onChange(of: \.phase)`, does not see the
  /// transition; apply such a modifier to the result of `phaseMap(_:)`.
  /// `@InnoFlow(phaseManaged: true)` applies `Self.phaseMap` outside `body`
  /// in this way, so observe a managed feature's phase from its parent, or
  /// handle the action that causes the transition.
  public func phaseMap<Phase: Hashable & Sendable>(
    _ map: PhaseMap<State, Action, Phase>
  ) -> some Reducer<State, Action, Output> {
    PhaseMappedReducer(base: self, phaseMap: map)
  }
}

// Every stored property is immutable and `Sendable`: the key path is
// required to be, and the rules, diagnostics and derived graph are.
extension PhaseMap: Sendable {}
