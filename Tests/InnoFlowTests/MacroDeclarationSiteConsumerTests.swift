// MARK: - MacroDeclarationSiteConsumerTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import InnoFlow
import Testing

// These features are compiled by the real compiler, not the macro test
// harness. Each declaration below failed to compile before `Action` path
// synthesis followed the declaration site (conditional compilation,
// availability, local payload names, manual paths), before the extension
// macro honored an already-stated conformance, and before phase-map
// detection was limited to the feature's own domain. That they compile is
// the evidence; the tests then exercise what was generated.

/// A type named like the runtime module, visible from every feature in this
/// file, as a type of the feature's module or of another imported library
/// would be. 6.0.x compiled features next to such a type; generated code
/// names runtime types through the module selector `InnoFlowCore::`, which
/// it does not capture (`InnoFlowCore.CasePath` would resolve to it).
///
/// Swift 6.2 cannot parse the selector, so there generated code spells
/// `InnoFlowCore.CasePath` and such a type captures it. This type and the
/// features below that declare the name exist on Swift 6.3 and later only.
#if compiler(>=6.3)
  private enum InnoFlowCore {}
#endif

@InnoFlow
struct DeclarationSiteChild {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case done
    }

    var phase: Phase = .idle
    var instanceID = 0
  }

  enum Action: Equatable, Sendable {
    case finish
  }

  static var phaseMap: PhaseMap<State, Action, State.Phase> {
    PhaseMap(\.phase) {
      From(.idle) {
        On(.finish, to: .done)
      }
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

/// States `Reducer` conformance in its own inheritance clause.
@InnoFlow
struct StatedConformanceFeature: Reducer {
  struct State: Equatable, Sendable, DefaultInitializable {
    var count = 0
  }

  enum Action: Equatable, Sendable {
    case increment
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .increment:
        state.count += 1
        return .none
      }
    }
  }
}

@InnoFlow
struct DeclarationSiteFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    var child = DeclarationSiteChild.State()
  }

  enum Action: Sendable {
    case plain(DeclarationSiteChild.Action)
    #if canImport(Swift)
      case conditional(DeclarationSiteChild.Action)
    #else
      case unreachable(DeclarationSiteChild.Action)
    #endif
    case named(_ action: DeclarationSiteChild.Action)
    @available(*, deprecated, message: "Use plain")
    case legacy(DeclarationSiteChild.Action)
    @available(*, unavailable)
    case removed(DeclarationSiteChild.Action)
    // The comment stands before a leading comma on purpose: dropping
    // `renamed:` from the copied attribute must not let the comment swallow
    // the closing parenthesis.
    // swift-format-ignore
    @available(*, deprecated  // superseded
      , renamed: "plain")
    case previous(DeclarationSiteChild.Action)
    @available(*, renamed: "plain")
    case renamedOnly(DeclarationSiteChild.Action)
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

/// Declares by hand the paths that 6.0.x could not synthesize. Each manual
/// path stands next to a case the macro now synthesizes and must replace that
/// synthesis instead of redeclaring it.
@InnoFlow
struct ManualPathPrecedenceFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Sendable {
    case named(_ action: DeclarationSiteChild.Action)
    case row(id: Int, action: DeclarationSiteChild.Action)
    case child(DeclarationSiteChild.Action)
    #if canImport(Swift)
      case conditional(DeclarationSiteChild.Action)
      static let conditionalCasePath = CasePath<Self, DeclarationSiteChild.Action>(
        embed: { .conditional($0) },
        extract: { if case .conditional(let action) = $0 { action } else { nil } }
      )
    #endif

    static let namedCasePath = CasePath<Self, DeclarationSiteChild.Action>(
      embed: { .named($0) },
      extract: { if case .named(let action) = $0 { action } else { nil } }
    )
    static let rowActionPath = CollectionActionPath<Self, Int, DeclarationSiteChild.Action>(
      embed: { .row(id: $0, action: $1) },
      extract: { if case .row(let id, let action) = $0 { (id, action) } else { nil } }
    )
    // Inactive, so the macro synthesizes `childCasePath` under the complement.
    #if INNOFLOW_UNDEFINED_LEGACY_PATHS
      static let childCasePath = CasePath<Self, DeclarationSiteChild.Action>(
        embed: { .child($0) },
        extract: { if case .child(let action) = $0 { action } else { nil } }
      )
    #endif
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

/// Repeats one case name under conditions the macro cannot prove exclusive.
/// The compiler rejects the enum if both are ever active, so each helper
/// belongs inside its own clause and the two never collide.
@InnoFlow
struct RepeatedCaseNameFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Sendable {
    #if canImport(Swift)
      case twin(DeclarationSiteChild.Action)
    #endif
    #if INNOFLOW_UNDEFINED_TWIN_CONDITION
      case twin(Int)
    #endif
  }

  enum Output: Equatable, Sendable {
    #if canImport(Swift)
      case twin(Int)
    #endif
    #if INNOFLOW_UNDEFINED_TWIN_CONDITION
      case twin(String)
    #endif
    case finished(_ result: Int)
    case paired(_ id: Int, _ name: String)
    case mixed(code: Int, _ detail: String)
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

/// Deprecates a case of each enum with a multi-line message. Copying the
/// attribute without the literal's line breaks made both generated helpers
/// fail to compile.
@InnoFlow
struct MultilineMessageFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case plain(DeclarationSiteChild.Action)
    @available(
      *, deprecated,
      message: """
        Use plain instead.
          Indentation and line breaks belong to the message.
        """
    )
    case legacy(DeclarationSiteChild.Action)
  }

  enum Output: Equatable, Sendable {
    case finished
    @available(
      *, deprecated,
      message: """
        Use finished instead.
        """
    )
    case legacyFinished
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

/// Declarations the macro accepted without a warning before its synthesis
/// followed the declaration site: unsupported shapes inside `#if`, in active
/// and inactive clauses, and an optional payload with a local name. The
/// supported shapes among them now have paths, still without a warning; CI
/// compiles this file with warnings treated as errors.
@InnoFlow
struct WarningFreeCompatibilityFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case go
    case select(_ index: Int?)
    #if canImport(Swift)
      case log(message: String)
      case trace(Int, String)
      case maybe(Int?)
    #endif
    #if INNOFLOW_UNDEFINED_COMPATIBILITY_CONDITION
      case hidden(label: Int)
      case hiddenPair(Int, String)
    #endif
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

/// Declarations that compiled with 6.0.x, which synthesized no path for an
/// `Action` case inside `#if` or written `(_ name: Payload)`, nor for an
/// `Output` case with a `_ name:` payload. The paths added since are left out
/// wherever they would not compile: a name already taken, availability that
/// depends on the language mode, or an `@autoclosure` payload. Each of these
/// declarations failed to compile when the paths were added unconditionally.
@InnoFlow
struct SixZeroCompatibleFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Sendable {
    case plain(Int)
    #if canImport(Swift)
      case _plain(String)
    #endif
    case named(_ value: Int)
    #if canImport(Swift)
      @available(swift, introduced: 99)
      case future(Int)
    #endif
    @available(swift, introduced: 99)
    case futureNamed(_ value: Int)
    case deferred(_ value: @autoclosure @Sendable () -> Int)

    static func namedCasePath() -> String { "declared by the author" }
  }

  enum Output: Sendable {
    case done
    @available(swift, introduced: 99)
    case future(_ value: Int)
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

/// Members 6.0.x compiled next to the paths it synthesized: members inside
/// `#if` that Swift accepts next to a `static let` of the same base name
/// (a function with parameters, a case with a payload), a member inside an
/// inactive `#if` that would conflict, and a static property bound in a
/// tuple pattern. The macro once reported a collision for the first group in
/// every configuration, and the paths added since redeclared the last.
@InnoFlow
struct SixZeroMemberFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case child(Int)
    case rows(id: Int, action: Int)
    case named(_ value: Int)
    #if canImport(Swift)
      case conditional(Int)
      case childCasePath(String)
      case rowsActionPath(Int)
      static func childCasePath(prefix: String) -> String { prefix + "child" }
    #endif
    #if INNOFLOW_UNDEFINED_CONFLICTING_MEMBER
      static func childCasePath() {}
    #endif
    static let (namedCasePath, namedCount) = ("declared by the author", 1)
  }

  enum Output: Equatable, Sendable {
    case done
    case value(_ value: Int)
    static let (other, valueCasePath) = (0, "declared by the author")
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

/// Declares types named like the runtime types generated code uses. The
/// generated code names them through the module selector `InnoFlowCore::`, so
/// the nested types do not capture it, for the paths 6.0.x synthesized, the
/// paths added since, and the `reduce(into:action:)` witness.
@InnoFlow
struct RuntimeNameShadowingFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case child(Int)
    case rows(id: Int, action: Int)
    case named(_ value: Int)
    #if canImport(Swift)
      case conditional(Int)
    #endif
  }

  enum Output: Equatable, Sendable {
    case done
    case value(_ value: Int)
  }

  enum CasePath {}
  enum CollectionActionPath {}
  enum EffectTask {}
  enum ReducerEffect {}

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

// Swift 6.2: see the file-scope `InnoFlowCore` above.
#if compiler(>=6.3)
  /// Declares a type, `Action` cases and `Output` cases named like the runtime
  /// module, in addition to the file-scope `InnoFlowCore` above. Generated code
  /// names runtime types through the module selector, so none of them captures
  /// it: not the paths 6.0.x synthesized, the paths added since, or the
  /// `reduce(into:action:)` witness.
  @InnoFlow
  struct ModuleNamedMembersFeature {
    enum InnoFlowCore {}

    struct State: Equatable, Sendable, DefaultInitializable {
      var total = 0
    }

    enum Action: Equatable, Sendable {
      // swift-format-ignore: AlwaysUseLowerCamelCase
      case InnoFlowCore
      case child(Int)
      case rows(id: Int, action: Int)
      case named(_ value: Int)
      #if canImport(Swift)
        case conditional(Int)
      #endif
    }

    enum Output: Equatable, Sendable {
      // swift-format-ignore: AlwaysUseLowerCamelCase
      case InnoFlowCore
      case value(Int)
    }

    var body: some Reducer<State, Action, Output> {
      Reduce { state, action in
        if case .child(let value) = action {
          state.total += value
        }
        return .none
      }
    }
  }

  /// A type named like the runtime module that encloses the feature.
  enum ModuleNamedNamespace {
    enum InnoFlowCore {}

    /// Generic, so its paths are computed properties.
    @InnoFlow
    struct Feature<Value: Equatable & Sendable> {
      struct State: Equatable, Sendable, DefaultInitializable {}

      enum Action: Equatable, Sendable {
        case child(Value)
        case rows(id: Int, action: Value)
      }

      var body: some Reducer<State, Action, Never> {
        Reduce { _, _ in .none }
      }
    }
  }
#endif

/// Compilation conditions that span lines and carry comments. The macro
/// writes conditions derived from them into generated code, which must parse
/// in every configuration. Joining such a condition onto one line with its
/// line comment made the generated exclusion unparsable.
@InnoFlow
struct CommentedConditionFeature {
  struct State: Equatable, Sendable, DefaultInitializable {}

  enum Action: Equatable, Sendable {
    case manual(Int)
    case kept(Int)
    #if (canImport(Swift)  // active: the manual path replaces the helper
      || INNOFLOW_UNDEFINED_COMMENTED_CONDITION)
      static let manualCasePath = CasePath<Self, Int>(
        embed: { .manual($0) },
        extract: { if case .manual(let value) = $0 { value } else { nil } }
      )
      case conditional(Int)
    #endif
    #if (INNOFLOW_UNDEFINED_COMMENTED_CONDITION  // inactive: the helper stays
      || INNOFLOW_OTHER_UNDEFINED_COMMENTED_CONDITION)
      @InnoFlowCasePathIgnored
    #endif
    case unignored(Int)
  }

  enum Output: Equatable, Sendable {
    case manual(Int)
    #if (canImport(Swift)  // active: the manual path replaces the helper
      || INNOFLOW_UNDEFINED_COMMENTED_CONDITION)
      static let manualCasePath = CasePath<Self, Int>(
        embed: { .manual($0) },
        extract: { if case .manual(let value) = $0 { value } else { nil } }
      )
      case conditional(Int)
    #endif
    #if (INNOFLOW_UNDEFINED_COMMENTED_CONDITION  // inactive: the helper stays
      || INNOFLOW_OTHER_UNDEFINED_COMMENTED_CONDITION)
      @InnoFlowCasePathIgnored
    #endif
    case unignored(Int)
  }

  var body: some Reducer<State, Action, Output> {
    Reduce { _, _ in .none }
  }
}

/// Owns its phase through `phaseManaged` while composing a child that applies
/// a phase map of its own.
@InnoFlow(phaseManaged: true)
struct DeclarationSiteParent {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
    }

    var phase: Phase = .idle
    var child = DeclarationSiteChild.State()
  }

  enum Action: Equatable, Sendable {
    case load
    case child(DeclarationSiteChild.Action)
  }

  static var phaseMap: PhaseMap<State, Action, State.Phase> {
    PhaseMap(\.phase) {
      From(.idle) {
        On(.load, to: .loading)
      }
    }
  }

  var body: some Reducer<State, Action, Never> {
    CombineReducers {
      Reduce<State, Action, Never> { _, _ in .none }
      Scope(
        state: \.child,
        action: Action.childCasePath,
        reducer: DeclarationSiteChild().phaseMap(DeclarationSiteChild.phaseMap)
      )
    }
  }
}

/// The same composition as `DeclarationSiteParent`, spelled with the
/// `OptionalChildLifetime` initializer: `parent:` is this feature's domain and
/// `reducer:` is the child's.
@InnoFlow(phaseManaged: true)
struct DeclarationSiteOptionalParent {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
    }

    var phase: Phase = .idle
    var child: DeclarationSiteChild.State?
  }

  enum Action: Equatable, Sendable {
    case load
    case child(DeclarationSiteChild.Action)
  }

  static var phaseMap: PhaseMap<State, Action, State.Phase> {
    PhaseMap(\.phase) {
      From(.idle) {
        On(.load, to: .loading)
      }
    }
  }

  var body: some Reducer<State, Action, Never> {
    OptionalChildLifetime(
      parent: Reduce<State, Action, Never> { state, action in
        if case .load = action {
          state.child = DeclarationSiteChild.State()
        }
        return .none
      },
      state: \.child,
      action: Action.childCasePath,
      instanceID: { $0.instanceID },
      reducer: DeclarationSiteChild().phaseMap(DeclarationSiteChild.phaseMap)
    )
  }
}

private protocol DeprecatedPathExercise {
  static func legacyPathRoundTrips() -> Bool
  static func previousPathRoundTrips() -> Bool
  static func multilineActionPathRoundTrips() -> Bool
  static func multilineOutputPathRoundTrips() -> Bool
}

private enum LegacyPathExercise: DeprecatedPathExercise {
  @available(*, deprecated, message: "Exercises a deprecated path on purpose")
  static func legacyPathRoundTrips() -> Bool {
    let path = DeclarationSiteFeature.Action.legacyCasePath
    return path.extract(path.embed(.finish)) == .finish
  }

  @available(*, deprecated, message: "Exercises a deprecated path on purpose")
  static func previousPathRoundTrips() -> Bool {
    let path = DeclarationSiteFeature.Action.previousCasePath
    return path.extract(path.embed(.finish)) == .finish
  }

  @available(*, deprecated, message: "Exercises a deprecated path on purpose")
  static func multilineActionPathRoundTrips() -> Bool {
    let path = MultilineMessageFeature.Action.legacyCasePath
    return path.extract(path.embed(.finish)) == .finish
      && path.extract(.plain(.finish)) == nil
  }

  @available(*, deprecated, message: "Exercises a deprecated path on purpose")
  static func multilineOutputPathRoundTrips() -> Bool {
    let path = MultilineMessageFeature.Output.legacyFinishedCasePath
    return path.embed(()) == .legacyFinished && path.extract(.finished) == nil
  }
}

@MainActor
@Suite("Macro output follows the declaration site in a real consumer", .timeLimit(.minutes(5)))
struct MacroDeclarationSiteConsumerTests {
  @Test("A feature that states Reducer conformance itself still reduces through its body")
  func statedConformanceFeatureReduces() {
    let store = Store(reducer: StatedConformanceFeature())
    store.send(.increment)
    #expect(store.state.count == 1)
  }

  @Test("Conditional and locally named Action cases have working paths")
  func conditionalAndLocallyNamedCasesHavePaths() {
    typealias Action = DeclarationSiteFeature.Action

    func roundTrips(
      _ path: CasePath<Action, DeclarationSiteChild.Action>
    ) -> Bool {
      path.extract(path.embed(.finish)) == .finish
    }

    #expect(roundTrips(Action.plainCasePath))
    #expect(roundTrips(Action.conditionalCasePath))
    #expect(roundTrips(Action.namedCasePath))
    #expect(Action.plainCasePath.extract(.named(.finish)) == nil)
    #expect(Action.namedCasePath.extract(.plain(.finish)) == nil)
  }

  @Test("A deprecated Action case keeps a path that carries the same deprecation")
  func deprecatedCaseKeepsItsPath() {
    // Reached through the protocol so this test does not itself need an
    // availability attribute to use a deprecated member without a warning.
    let exercise: any DeprecatedPathExercise.Type = LegacyPathExercise.self
    let roundTrips = exercise.legacyPathRoundTrips()
    #expect(roundTrips)
  }

  @Test("A commented or rename-only availability attribute still yields a working path")
  func availabilityLayoutDoesNotBreakThePath() {
    let exercise: any DeprecatedPathExercise.Type = LegacyPathExercise.self
    let previousRoundTrips = exercise.previousPathRoundTrips()
    #expect(previousRoundTrips)

    // The rename was the attribute's only content, so nothing is copied and
    // the path carries no availability of its own.
    let path = DeclarationSiteFeature.Action.renamedOnlyCasePath
    #expect(path.extract(path.embed(.finish)) == .finish)
  }

  @Test("A multi-line deprecation message leaves working Action and Output paths")
  func multilineMessageKeepsPaths() {
    let exercise: any DeprecatedPathExercise.Type = LegacyPathExercise.self
    let actionRoundTrips = exercise.multilineActionPathRoundTrips()
    let outputRoundTrips = exercise.multilineOutputPathRoundTrips()
    #expect(actionRoundTrips)
    #expect(outputRoundTrips)
  }

  @Test("Declarations that compiled without a warning keep compiling without one")
  func warningFreeCompatibilityDeclarationsHavePaths() {
    typealias Action = WarningFreeCompatibilityFeature.Action

    let select: CasePath<Action, Int?> = Action.selectCasePath
    #expect(select.embed(4) == .select(4))
    #expect(select.extract(.select(nil)) == .some(nil))
    #expect(select.extract(.go) == nil)

    let maybe: CasePath<Action, Int?> = Action.maybeCasePath
    #expect(maybe.embed(nil) == .maybe(nil))
    #expect(maybe.extract(.maybe(5)) == .some(5))
    #expect(maybe.extract(.select(5)) == nil)
  }

  @Test("Manual Action paths replace synthesis; an inactive one leaves it in place")
  func manualActionPathsReplaceSynthesis() {
    typealias Action = ManualPathPrecedenceFeature.Action

    func roundTrips(
      _ path: CasePath<Action, DeclarationSiteChild.Action>
    ) -> Bool {
      path.extract(path.embed(.finish)) == .finish
    }

    #expect(roundTrips(Action.namedCasePath))
    #expect(roundTrips(Action.conditionalCasePath))
    #expect(roundTrips(Action.childCasePath))
    #expect(Action.childCasePath.extract(.named(.finish)) == nil)

    let row = Action.rowActionPath.extract(Action.rowActionPath.embed(7, .finish))
    #expect(row?.0 == 7)
    #expect(row?.1 == .finish)
  }

  @Test("One case name repeated across conditions has a path in the active one")
  func repeatedCaseNameHasAPathInTheActiveCondition() {
    let actionPath: CasePath<RepeatedCaseNameFeature.Action, DeclarationSiteChild.Action> =
      RepeatedCaseNameFeature.Action.twinCasePath
    #expect(actionPath.extract(actionPath.embed(.finish)) == .finish)

    let outputPath: CasePath<RepeatedCaseNameFeature.Output, Int> =
      RepeatedCaseNameFeature.Output.twinCasePath
    #expect(outputPath.embed(3) == .twin(3))
    #expect(outputPath.extract(.twin(3)) == 3)
  }

  @Test("Output payloads with a local name synthesize like unlabeled payloads")
  func outputLocalPayloadNamesHavePaths() {
    typealias Output = RepeatedCaseNameFeature.Output

    let finished: CasePath<Output, Int> = Output.finishedCasePath
    #expect(finished.embed(5) == .finished(5))
    #expect(finished.extract(.finished(5)) == 5)

    let paired: CasePath<Output, (Int, String)> = Output.pairedCasePath
    #expect(paired.embed((1, "one")) == .paired(1, "one"))
    #expect(paired.extract(.paired(1, "one"))?.1 == "one")

    let mixed: CasePath<Output, (code: Int, String)> = Output.mixedCasePath
    #expect(mixed.embed((code: 404, "missing")) == .mixed(code: 404, "missing"))
    #expect(mixed.extract(.mixed(code: 404, "missing"))?.code == 404)
    #expect(mixed.extract(.finished(5)) == nil)
  }

  @Test("Declarations 6.0.x compiled keep compiling, with the paths 6.0.x provided")
  func sixZeroDeclarationsKeepCompiling() {
    typealias Action = SixZeroCompatibleFeature.Action

    // The case declared in the enum body keeps its path; the case inside
    // `#if` whose path would take the same name has none.
    let plain: CasePath<Action, Int> = Action.plainCasePath
    guard case .plain(let value) = plain.embed(3) else {
      Issue.record("plainCasePath must embed .plain")
      return
    }
    #expect(value == 3)
    #expect(plain.extract(._plain("other")) == nil)

    // The author's member keeps the name a path would have taken.
    let declared: String = Action.namedCasePath()
    #expect(declared == "declared by the author")

    let done: CasePath<SixZeroCompatibleFeature.Output, Void> =
      SixZeroCompatibleFeature.Output.doneCasePath
    #expect(done.extract(.done) != nil)
  }

  @Test("Members 6.0.x compiled next to its paths keep compiling, with the same paths")
  func sixZeroMembersKeepCompiling() {
    typealias Action = SixZeroMemberFeature.Action
    typealias Output = SixZeroMemberFeature.Output

    let child: CasePath<Action, Int> = Action.childCasePath
    #expect(child.extract(child.embed(3)) == 3)
    #expect(child.extract(.conditional(3)) == nil)
    #expect(Action.childCasePath(prefix: "a ") == "a child")
    #expect(Action.childCasePath("payload") != .child(1))

    let rows: CollectionActionPath<Action, Int, Int> = Action.rowsActionPath
    let extracted = rows.extract(rows.embed(4, 5))
    #expect(extracted?.0 == 4)
    #expect(extracted?.1 == 5)

    // The tuple-bound properties are the author's: no path was generated.
    #expect(Action.namedCasePath == "declared by the author")
    #expect(Action.namedCount == 1)
    #expect(Output.valueCasePath == "declared by the author")
    #expect(Output.doneCasePath.extract(.done) != nil)
  }

  @Test("Nested types named like runtime types do not capture generated code")
  func nestedRuntimeNamesDoNotCaptureGeneratedCode() {
    typealias Action = RuntimeNameShadowingFeature.Action
    typealias Output = RuntimeNameShadowingFeature.Output

    let child: CasePath<Action, Int> = Action.childCasePath
    #expect(child.extract(child.embed(1)) == 1)
    let named: CasePath<Action, Int> = Action.namedCasePath
    #expect(named.extract(.named(2)) == 2)
    let conditional: CasePath<Action, Int> = Action.conditionalCasePath
    #expect(conditional.extract(.conditional(3)) == 3)
    let rows: CollectionActionPath<Action, Int, Int> = Action.rowsActionPath
    #expect(rows.extract(rows.embed(4, 5))?.1 == 5)

    let value: CasePath<Output, Int> = Output.valueCasePath
    #expect(value.extract(.value(6)) == 6)

    let store = Store(reducer: RuntimeNameShadowingFeature())
    store.send(.child(1))
    #expect(store.state == RuntimeNameShadowingFeature.State())
  }

  @Test("Declarations named like the runtime module do not capture generated code")
  func moduleNamedDeclarationsDoNotCaptureGeneratedCode() {
    // Swift 6.2 has no such feature to test: see the file-scope `InnoFlowCore`.
    #if compiler(>=6.3)
      typealias Action = ModuleNamedMembersFeature.Action
      typealias Output = ModuleNamedMembersFeature.Output

      let child: CasePath<Action, Int> = Action.childCasePath
      #expect(child.extract(child.embed(1)) == 1)
      #expect(child.extract(.InnoFlowCore) == nil)
      #expect(Action.namedCasePath.extract(.named(2)) == 2)
      #expect(Action.conditionalCasePath.extract(.conditional(3)) == 3)
      let rows: CollectionActionPath<Action, Int, Int> = Action.rowsActionPath
      #expect(rows.extract(rows.embed(4, 5))?.1 == 5)
      #expect(Output.InnoFlowCoreCasePath.extract(.InnoFlowCore) != nil)
      #expect(Output.valueCasePath.extract(.value(6)) == 6)

      let store = Store(reducer: ModuleNamedMembersFeature())
      store.send(.child(7))
      #expect(store.state.total == 7)

      typealias GenericAction = ModuleNamedNamespace.Feature<String>.Action
      let generic: CasePath<GenericAction, String> = GenericAction.childCasePath
      #expect(generic.extract(.child("a")) == "a")
      #expect(GenericAction.rowsActionPath.extract(.rows(id: 1, action: "b"))?.1 == "b")
      let genericStore = Store(reducer: ModuleNamedNamespace.Feature<String>())
      genericStore.send(.child("c"))
      #expect(genericStore.state == ModuleNamedNamespace.Feature<String>.State())
    #endif
  }

  @Test("Commented multi-line conditions leave working Action and Output paths")
  func commentedConditionsLeaveWorkingPaths() {
    typealias Action = CommentedConditionFeature.Action
    typealias Output = CommentedConditionFeature.Output

    #expect(Action.manualCasePath.extract(.manual(1)) == 1)
    #expect(Action.keptCasePath.extract(Action.keptCasePath.embed(2)) == 2)
    #expect(Action.conditionalCasePath.extract(.conditional(3)) == 3)
    #expect(Action.unignoredCasePath.extract(.unignored(4)) == 4)
    #expect(Action.unignoredCasePath.extract(.kept(4)) == nil)

    #expect(Output.manualCasePath.extract(.manual(1)) == 1)
    #expect(Output.conditionalCasePath.extract(.conditional(3)) == 3)
    #expect(Output.unignoredCasePath.extract(.unignored(4)) == 4)
  }

  @Test("Parent and child each apply their own phase map")
  func parentAndChildApplyTheirOwnPhaseMaps() {
    let store = Store(reducer: DeclarationSiteParent())

    store.send(.load)
    #expect(store.state.phase == .loading)
    #expect(store.state.child.phase == .idle)

    store.send(.child(.finish))
    #expect(store.state.phase == .loading)
    #expect(store.state.child.phase == .done)
  }

  @Test("The OptionalChildLifetime initializer keeps parent and child phase maps apart")
  func optionalChildInitializerKeepsPhaseMapsApart() {
    let store = Store(reducer: DeclarationSiteOptionalParent())

    store.send(.load)
    #expect(store.state.phase == .loading)
    #expect(store.state.child?.phase == .idle)

    store.send(.child(.finish))
    #expect(store.state.phase == .loading)
    #expect(store.state.child?.phase == .done)
  }
}
