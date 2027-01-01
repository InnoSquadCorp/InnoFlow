// MARK: - FixItContentMacroTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

#if canImport(InnoFlowMacros)
  import InnoFlowMacros
#endif

/// An applied Fix-It keeps the content of the declaration it rewrites.
/// Property observers and the comments of a method body move over with the
/// rewrite; where a comment or an accessor of a property has no place in the
/// rewritten declaration, the warning stays and offers no Fix-It. The
/// explicit-reduce repair replaces the method's signature, with any comment
/// in it, by `body`.
@Suite("Fix-Its keep the content of the replaced declaration", .timeLimit(.minutes(5)))
struct FixItContentMacroTests {
  @Test("the BindableField repair keeps the property observers")
  func bindableFieldRepairKeepsObservers() throws {
    #if canImport(InnoFlowMacros)
      let repair = try #require(
        try repairs(
          state: """
            var changes = 0
            /// The step size.
            var step: BindableProperty<Int> = BindableProperty(1) {
              // Counts every write.
              didSet { changes += 1 }
            }
            """
        ).first ?? nil)
      #expect(
        repair
          == [
            "",
            "    /// The step size.",
            "    @BindableField var step: Int = 1 {",
            "      // Counts every write.",
            "      didSet { changes += 1 }",
            "    }",
          ].joined(separator: "\n"))
    #endif
  }

  @Test(
    "the BindableField repair is not offered where it would drop content",
    arguments: [
      // A comment inside the initializer the repair unwraps.
      "var step: BindableProperty<Int> = BindableProperty(/* the default */ 1)",
      "var step: BindableProperty<Int> = BindableProperty(1 /* the default */)",
      "var step: /* storage */ BindableProperty<Int> = BindableProperty(1)",
      // A computed property cannot take the wrapper.
      "var step: BindableProperty<Int> { BindableProperty(1) }",
      "var step: BindableProperty<Int> { get { BindableProperty(1) } set {} }",
    ])
  func bindableFieldRepairThatWouldDropContentIsWithheld(field: String) throws {
    #if canImport(InnoFlowMacros)
      // The warning stays; only its Fix-It is withheld.
      #expect(try repairs(state: field) == [nil])
    #endif
  }

  // The repair turns the property, and the value its observers are handed,
  // from a `BindableProperty` into the value it holds. It does not rewrite
  // the code that reads them, which would stop compiling or change meaning.
  @Test(
    "the BindableField repair is not offered where an observer reads the rewritten value",
    arguments: [
      "didSet { print(oldValue.value) }",
      "willSet { print(newValue.value) }",
      "didSet(previous) { print(previous.value) }",
      "willSet(next) { print(next) }",
      "didSet { print(step.value) }",
      "didSet { print(self.step.value) }",
      "willSet { changes += 1 }\n  didSet { print(`step`) }",
    ])
  func bindableFieldRepairWithObserverReadingValueIsWithheld(observers: String) throws {
    #if canImport(InnoFlowMacros)
      let field = """
        var changes = 0
        var step: BindableProperty<Int> = BindableProperty(1) {
          \(observers)
        }
        """
      // The warning stays; only its Fix-It is withheld.
      #expect(try repairs(state: field) == [nil])
    #endif
  }

  @Test(
    "the BindableField repair keeps observers that name the handed value without reading it",
    arguments: [
      "didSet(previous) { changes += 1 }",
      // The implicit name is not the handed value once the observer renames it.
      "willSet(next) { let newValue = 1; changes += newValue }",
    ])
  func bindableFieldRepairKeepsObserverThatDoesNotReadValue(observer: String) throws {
    #if canImport(InnoFlowMacros)
      let repair = try #require(
        try repairs(
          state: """
            var changes = 0
            var step: BindableProperty<Int> = BindableProperty(1) {
              \(observer)
            }
            """
        ).first ?? nil)
      #expect(repair.contains("@BindableField var step: Int = 1 {"))
      #expect(repair.contains(observer))
    #endif
  }

  @Test("the BindableField repair keeps a comment inside the value it keeps")
  func bindableFieldRepairKeepsCommentInsideValue() throws {
    #if canImport(InnoFlowMacros)
      let repair = try #require(
        try repairs(
          state: "var step: BindableProperty<Int> = BindableProperty(1 + /* one more */ 1)"
        ).first ?? nil)
      #expect(repair.contains("@BindableField var step: Int = 1 + /* one more */ 1"))
    #endif
  }

  @Test(
    "the repair copies only indentation from a leading comment",
    arguments: ["/* rationale\n */ ", "/// rationale\r\n  "])
  func explicitReduceIndentationExcludesComments(prefix: String) throws {
    #if canImport(InnoFlowMacros)
      let member =
        prefix
        + "func reduce(into state: inout State, action: Action) -> EffectTask<Action> { return .none }"
      let repair = try #require(try repairs(member: member).first ?? nil)
      #expect(!Parser.parse(source: repair).hasError)
      #expect(repair.split(separator: "rationale").count == 2)
      #expect(repair.contains("return .none"))
    #endif
  }

  @Test("The repair preserves Unicode line separators inside a single-line string")
  func explicitReduceKeepsLiteralSeparators() throws {
    #if canImport(InnoFlowMacros)
      let literal = "\"before\u{2028}between\u{2029}after\""
      let repair = try #require(
        try repairs(
          member: """
            func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
              state.count = \(literal).count
              return .none
            }
            """
        ).first ?? nil)
      #expect(repair.contains(literal))
      #expect(!Parser.parse(source: repair).hasError)
    #endif
  }

  @Test("the explicit-reduce repair keeps the comments of the method body")
  func explicitReduceRepairKeepsBodyComments() throws {
    #if canImport(InnoFlowMacros)
      let repair = try #require(
        try repairs(
          member: """
            func reduce(into state: inout State, action: Action) -> EffectTask<Action> { // opening
              // Counts.
              state.count += 1
              return .none
              // closing
            }
            """
        ).first ?? nil)
      #expect(
        String(repair.drop(while: \.isNewline))
          == [
            "  var body: some Reducer<State, Action, Never> {",
            "      Reduce { state, action in",
            "          // opening",
            "          // Counts.",
            "          state.count += 1",
            "          return .none",
            "          // closing",
            "      }",
            "  }",
          ].joined(separator: "\n"))
    #endif
  }

  #if canImport(InnoFlowMacros)
    /// For each diagnostic `@InnoFlow` reports for a feature with the given
    /// `State` members and feature member, the source its Fix-It puts in
    /// place of the declaration, or `nil` when it offers none.
    private func repairs(state: String = "var count = 0", member: String = "") throws -> [String?] {
      func indented(_ source: String, by prefix: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
          .map { prefix + $0 }
          .joined(separator: "\n")
      }
      // A feature that authors `reduce` declares no `body`: the repair adds it.
      let body =
        member.contains("func reduce")
        ? "" : "  var body: some Reducer<State, Action, Never> { Reduce { _, _ in .none } }"
      let source = """
        @InnoFlow
        struct Feature {
          struct State {
        \(indented(state, by: "    "))
          }
          enum Action { case go }
        \(body)
        \(indented(member, by: "  "))
        }
        """
      let declaration = try #require(
        Parser.parse(source: source).statements.lazy
          .compactMap { $0.item.as(StructDeclSyntax.self) }.first)
      let attribute = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
      let context = BasicMacroExpansionContext()
      _ = try InnoFlowMacro.expansion(
        of: attribute,
        attachedTo: declaration,
        providingExtensionsOf: IdentifierTypeSyntax(name: declaration.name),
        conformingTo: [],
        in: context
      )
      _ = try InnoFlowMacro.expansion(of: attribute, providingMembersOf: declaration, in: context)
      return context.diagnostics.map { diagnostic in
        diagnostic.fixIts.first?.changes.first.flatMap { change -> String? in
          guard case .replace(_, let replacement) = change else { return nil }
          return replacement.description
        }
      }
    }
  #endif
}
