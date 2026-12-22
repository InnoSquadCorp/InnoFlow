// MARK: - InnoFlowMacro+CasePathSynthesis.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

extension InnoFlowMacro {
  static func synthesizedActionPathDeclarations(
    in actionEnum: EnumDeclSyntax,
    context: some MacroExpansionContext
  ) -> [DeclSyntax] {
    let accessPrefix = synthesizedMemberAccessPrefix(
      from: actionEnum.modifiers,
      declaration: actionEnum,
      in: context
    )
    let requiresComputedProperty = actionPathRequiresComputedProperty(
      actionEnum: actionEnum,
      context: context
    )
    // Attached macros cannot resolve the semantic type of an existing member.
    // Treat the canonical static variable name as the author's explicit
    // manual-path signal so aliases and factory-built paths remain supported;
    // normal Swift type checking still validates consumers of that member.
    let existingNames = outputExistingMemberNames(in: actionEnum)
    let bodyMemberNames = existingNames.declaredOutsideConditionalCompilation
    let manualPathNames = outputManualPathNames(in: actionEnum)
    var seenGeneratedNames = OutputNameTable()

    // Helpers 6.0.x synthesized are known before any helper is emitted, so a
    // helper 6.0.x did not synthesize yields to them wherever it is declared.
    // Every case's path name is known as well, so a generic feature's identity
    // marker never takes one, whichever of the two is declared first.
    var legacyHelperNames = OutputNameTable()
    var casePathNames = OutputNameTable()
    forEachCasePathElementSite(in: actionEnum.memberBlock.members) { site in
      guard let shape = actionPathShape(of: site.element), synthesizesHelper(shape) else {
        return
      }
      let helperName = actionPathMemberName(for: site.element, shape: shape)
      casePathNames.insert(helperName, context: site.conditionalContext)
      guard !isNewlySynthesizedActionShape(shape, at: site) else { return }
      let manualConditions = manualPathNames.contexts(
        helperName,
        overlapping: site.conditionalContext
      )
      guard let scope = casePathGenerationScope(at: site, manualContexts: manualConditions)
      else { return }
      legacyHelperNames.insert(
        helperName,
        context: scope.generationContext,
        sourceCase: CaseDeclarationName(site.element)
      )
    }

    // Action and Output cases share one traversal, so a case inside `#if`,
    // a case carrying `@available`, `@InnoFlowCasePathIgnored`, and a manual
    // path mean the same thing for both enums.
    return synthesizedConditionalCasePathSources(
      in: actionEnum.memberBlock.members,
      conditionalContext: .init()
    ) { site in
      synthesizedActionElementSources(
        at: site,
        accessPrefix: accessPrefix,
        requiresComputedProperty: requiresComputedProperty,
        existingNames: existingNames,
        bodyMemberNames: bodyMemberNames,
        manualPathNames: manualPathNames,
        legacyHelperNames: legacyHelperNames,
        casePathNames: casePathNames,
        seenGeneratedNames: &seenGeneratedNames,
        context: context
      )
    }.map(DeclSyntax.init(stringLiteral:))
  }

  /// The payload shapes `Action` path synthesis distinguishes.
  private enum ActionPathShape {
    /// `case child(ChildAction)` or `case child(_ action: ChildAction)`.
    case singlePayload(EnumCaseParameterSyntax)
    /// `case todo(id: ID, action: ChildAction)`.
    case collection(id: EnumCaseParameterSyntax, action: EnumCaseParameterSyntax)
    /// `case child(label: ChildAction)`; no path is synthesized.
    case labeledPayload(label: String)
    /// Any other multi-payload case; no path is synthesized.
    case multiplePayloads
  }

  private static func actionPathShape(of element: EnumCaseElementSyntax) -> ActionPathShape? {
    guard let parameters = element.parameterClause?.parameters, !parameters.isEmpty else {
      return nil
    }

    if parameters.count == 1, let parameter = parameters.first {
      // `_ name: Payload` declares a local documentation name only; the case
      // is still constructed and matched without an argument label.
      guard let label = parameter.firstName, !isWildcard(label) else {
        return .singlePayload(parameter)
      }
      return .labeledPayload(label: logicalIdentifier(label))
    }

    if parameters.count == 2,
      let idParameter = parameters.first,
      let actionParameter = parameters.last,
      idParameter.firstName.map(logicalIdentifier) == "id",
      actionParameter.firstName.map(logicalIdentifier) == "action"
    {
      return .collection(id: idParameter, action: actionParameter)
    }

    return .multiplePayloads
  }

  /// Whether 6.0.x synthesized no helper for this case. It synthesized one
  /// only for a case declared directly in the enum body whose payload is
  /// `(Payload)`, `(_: Payload)` or `(id: ID, action: Payload)`; it never
  /// looked inside `#if` and skipped `(_ name: Payload)` silently.
  private static func isNewlySynthesizedActionShape(
    _ shape: ActionPathShape,
    at site: CasePathElementSite
  ) -> Bool {
    if site.isInConditionalCompilationBlock { return true }
    if case .singlePayload(let parameter) = shape { return parameter.secondName != nil }
    return false
  }

  /// The canonical path name of a case: the helper the macro synthesizes,
  /// and the name of a manual path that replaces it.
  private static func actionPathMemberName(
    for element: EnumCaseElementSyntax,
    shape: ActionPathShape
  ) -> String {
    let baseName = generatedPathBaseName(from: element.name)
    if case .collection = shape {
      return "\(baseName)ActionPath"
    }
    return "\(baseName)CasePath"
  }

  private static func synthesizesHelper(_ shape: ActionPathShape) -> Bool {
    switch shape {
    case .singlePayload, .collection: true
    case .labeledPayload, .multiplePayloads: false
    }
  }

  private static func synthesizedActionElementSources(
    at site: CasePathElementSite,
    accessPrefix: String,
    requiresComputedProperty: Bool,
    existingNames: OutputNameTable,
    bodyMemberNames: OutputNameTable,
    manualPathNames: OutputNameTable,
    legacyHelperNames: OutputNameTable,
    casePathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable,
    context: some MacroExpansionContext
  ) -> [String] {
    let element = site.element
    guard let shape = actionPathShape(of: element) else { return [] }

    let caseName = logicalIdentifier(element.name)
    let caseSource = identifierSource(element.name)
    let actionPathBaseName = generatedPathBaseName(from: element.name)
    let memberName = actionPathMemberName(for: element, shape: shape)

    // A canonical manual path takes precedence for every shape, exactly as
    // it does for `Output`: it stands in for a shape the macro cannot
    // synthesize and replaces the path of one it can. Synthesis continues
    // only under the compiler conditions the manual declaration leaves open.
    let manualContexts = manualPathNames.contexts(
      memberName,
      overlapping: site.conditionalContext
    )
    guard let scope = casePathGenerationScope(at: site, manualContexts: manualContexts) else {
      return []
    }

    // The shape warnings below keep the reach they had before synthesis
    // followed the declaration site: cases declared directly in the enum
    // body and, for an optional payload, one written without a local name.
    // A case inside `#if` or a `_ name:` payload compiled without a warning
    // then, and a new warning breaks builds that treat warnings as errors.
    let reportsShapeWarnings = !site.isInConditionalCompilationBlock

    let pathDeclaration: (type: String, embed: String, extract: String)
    switch shape {
    case .labeledPayload(let label):
      if reportsShapeWarnings {
        context.diagnose(
          Diagnostic(
            node: Syntax(element.name),
            message: InnoFlowActionPathsMessage.labeledPayloadNote(
              caseName: caseName,
              label: label,
              actionPathBaseName: actionPathBaseName
            )
          )
        )
      }
      return []

    case .multiplePayloads:
      if reportsShapeWarnings {
        context.diagnose(
          Diagnostic(
            node: Syntax(element.name),
            message: InnoFlowActionPathsMessage.multiPayloadNote(
              caseName: caseName,
              actionPathBaseName: actionPathBaseName
            )
          )
        )
      }
      return []

    case .singlePayload(let parameter):
      // Optional payloads still synthesize a CasePath for backward
      // compatibility, but emit a note because the resulting `extract` returns
      // the outer extraction optional around the optional payload. `.case(nil)`
      // therefore extracts as `.some(nil)`, which is rarely what feature
      // authors intend.
      if reportsShapeWarnings, parameter.secondName == nil, isOptionalPayloadType(parameter.type) {
        context.diagnose(
          Diagnostic(
            node: Syntax(element.name),
            message: InnoFlowActionPathsMessage.optionalPayloadNote(caseName: caseName)
          )
        )
      }
      let childActionType = parameter.type.trimmedDescription
      pathDeclaration = (
        type: "\(runtimeTypeSource("CasePath"))<Self, \(childActionType)>",
        embed: """
        embed: { childAction in
          .\(caseSource)(childAction)
        },
        """,
        extract: """
        extract: { action in
          guard case .\(caseSource)(let childAction) = action else { return nil }
          return childAction
        }
        """
      )

    case .collection(let idParameter, let actionParameter):
      let idType = idParameter.type.trimmedDescription
      let childActionType = actionParameter.type.trimmedDescription
      pathDeclaration = (
        type: "\(runtimeTypeSource("CollectionActionPath"))<Self, \(idType), \(childActionType)>",
        embed: """
        embed: { id, action in
          .\(caseSource)(id: id, action: action)
        },
        """,
        extract: """
        extract: { action in
          guard case let .\(caseSource)(id, childAction) = action else { return nil }
          return (id, childAction)
        }
        """
      )
    }

    // 6.0.x synthesized nothing for a case inside `#if` or with a local
    // payload name, and compiled such declarations. Their helper is therefore
    // skipped silently wherever it could add a compile error: when the case's
    // availability or payload may keep the helper from compiling, or when its
    // name is taken — by a member, by a helper 6.0.x synthesized (declared
    // before or after this case), or by a helper emitted before it.
    let isNewlySynthesized = isNewlySynthesizedActionShape(shape, at: site)
    if isNewlySynthesized {
      guard !site.helperMayFailToCompile,
        !legacyHelperNames.contains(
          memberName,
          overlapping: scope.generationContext,
          coexistingWith: CaseDeclarationName(element)
        )
      else { return [] }
    }

    // 6.0.x checked the helper of a shape it synthesized only against the
    // members declared directly in the enum body. A member declared inside
    // `#if` still does not block it: where that member really conflicts, the
    // compiler reports the redeclaration in the configuration where both
    // exist, as it did for 6.0.x. A canonical manual path inside `#if` keeps
    // taking precedence through the generation scope above.
    guard
      reserveGeneratedCasePathName(
        memberName,
        for: element,
        in: scope.generationContext,
        existingNames: isNewlySynthesized ? existingNames : bodyMemberNames,
        manualPathNames: manualPathNames,
        seenGeneratedNames: &seenGeneratedNames
      )
    else {
      if !isNewlySynthesized {
        context.diagnose(
          Diagnostic(
            node: Syntax(element.name),
            message: InnoFlowActionPathsMessage.leadingUnderscoreCollision(memberName: memberName)
          )
        )
      }
      return []
    }

    func indented(_ source: String, by width: Int) -> String {
      let padding = String(repeating: " ", count: width)
      return source.split(separator: "\n", omittingEmptySubsequences: false)
        .map { padding + $0 }
        .joined(separator: "\n")
    }

    if requiresComputedProperty {
      let markerName = generatedActionPathIdentityMarkerName(
        for: memberName,
        conditionalContext: scope.generationContext,
        existingNames: existingNames,
        casePathNames: casePathNames,
        seenGeneratedNames: &seenGeneratedNames
      )
      let declaration =
        """
        \(accessPrefix)static var \(generatedIdentifierSource(memberName)): \(pathDeclaration.type) {
          \(pathDeclaration.type)._innoFlowGenerated(
            marker: \(generatedIdentifierSource(markerName)).self,
        \(indented(pathDeclaration.embed, by: 4))
        \(indented(pathDeclaration.extract, by: 4))
          )
        }
        """
      return scope.wrapping([
        "private enum \(generatedIdentifierSource(markerName)) {}",
        site.availabilityPrefix + declaration,
      ])
    }

    let declaration =
      """
      \(accessPrefix)static let \(generatedIdentifierSource(memberName)) = \(pathDeclaration.type)(
      \(indented(pathDeclaration.embed, by: 2))
      \(indented(pathDeclaration.extract, by: 2))
      )
      """
    return scope.wrapping([site.availabilityPrefix + declaration])
  }

  private static func actionPathRequiresComputedProperty(
    actionEnum: EnumDeclSyntax,
    context: some MacroExpansionContext
  ) -> Bool {
    if actionEnum.genericParameterClause != nil {
      return true
    }

    return context.lexicalContext.contains { lexicalContext in
      // An extension's syntax does not reveal whether its extended nominal
      // type is generic. Nested declarations inherit that generic context, so
      // conservatively avoid stored properties in every extension context.
      if lexicalContext.is(ExtensionDeclSyntax.self) {
        return true
      }
      if let structDecl = lexicalContext.as(StructDeclSyntax.self) {
        return structDecl.genericParameterClause != nil
      }
      if let enumDecl = lexicalContext.as(EnumDeclSyntax.self) {
        return enumDecl.genericParameterClause != nil
      }
      if let classDecl = lexicalContext.as(ClassDeclSyntax.self) {
        return classDecl.genericParameterClause != nil
      }
      if let actorDecl = lexicalContext.as(ActorDeclSyntax.self) {
        return actorDecl.genericParameterClause != nil
      }
      return false
    }
  }

  /// Whether the optional-payload warning applies: the payload itself is
  /// optional, and it is spelled the way 6.0.x matched.
  ///
  /// The syntax tree decides the first, so a payload that only returns or
  /// contains an optional, such as `() -> Int?` or
  /// `[String: Swift.Optional<Int>]`, does not warn. 6.0.x matched the
  /// type's text (`T?`, `T!`, a type that starts with `Optional<` or
  /// contains `.Optional<`), and a declaration it accepted without the
  /// warning, such as `(Int?)` or `` `Optional`<Int> ``, stays silent within
  /// 6.x.
  private static func isOptionalPayloadType(_ type: TypeSyntax) -> Bool {
    let type = type.trimmed
    let description = type.description.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches60xSpelling =
      description.hasSuffix("?")
      || description.hasSuffix("!")
      || description.hasPrefix("Optional<")
      || description.contains(".Optional<")
    return matches60xSpelling && isOptionalType(type)
  }

  /// `T?`, `T!`, `Optional<T>` or `Swift.Optional<T>`, by logical name.
  private static func isOptionalType(_ type: TypeSyntax) -> Bool {
    if type.is(OptionalTypeSyntax.self) || type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
      return true
    }
    if let identifier = type.as(IdentifierTypeSyntax.self) {
      return logicalIdentifier(identifier.name) == "Optional"
        && identifier.genericArgumentClause?.arguments.count == 1
    }
    guard let member = type.as(MemberTypeSyntax.self),
      logicalIdentifier(member.name) == "Optional",
      member.genericArgumentClause?.arguments.count == 1,
      let module = member.baseType.as(IdentifierTypeSyntax.self)
    else {
      return false
    }
    return logicalIdentifier(module.name) == "Swift" && module.genericArgumentClause == nil
  }

  /// The name of the private type that gives a generic feature's path its
  /// identity. It takes no name a member, an earlier generated declaration or
  /// any case's path holds, so a path declared after it keeps its name.
  private static func generatedActionPathIdentityMarkerName(
    for memberName: String,
    conditionalContext: OutputConditionalContext,
    existingNames: OutputNameTable,
    casePathNames: OutputNameTable,
    seenGeneratedNames: inout OutputNameTable
  ) -> String {
    var markerName = "__InnoFlowGeneratedActionPathIdentity_\(memberName)"
    while existingNames.contains(markerName, overlapping: conditionalContext)
      || casePathNames.contains(markerName, overlapping: conditionalContext)
      || seenGeneratedNames.contains(markerName, overlapping: conditionalContext)
    {
      markerName.append("_")
    }
    seenGeneratedNames.insert(markerName, context: conditionalContext)
    return markerName
  }
}

enum InnoFlowActionPathsMessage: DiagnosticMessage {
  case leadingUnderscoreCollision(memberName: String)
  case optionalPayloadNote(caseName: String)
  case labeledPayloadNote(caseName: String, label: String, actionPathBaseName: String)
  case multiPayloadNote(caseName: String, actionPathBaseName: String)

  var message: String {
    switch self {
    case .leadingUnderscoreCollision(let memberName):
      return
        "generated action path `\(memberName)` collides with another generated action path or existing static member; declare an explicit static alias or rename the case"
    case .optionalPayloadNote(let caseName):
      return
        "case `\(caseName)` has an optional payload; CasePath is still synthesized but `.\(caseName)(nil)` extracts as `.some(nil)`, which is rarely intended. Why: `CasePath.extract` already wraps the payload in an outer optional, so an inner optional collapses ambiguously. Fix: split into two cases (e.g. `.\(caseName)(value)` + `.\(caseName)Cleared`) or declare a custom CasePath that flattens the inner optional"
    case .labeledPayloadNote(let caseName, let label, let actionPathBaseName):
      return
        "case `\(caseName)` has a labeled payload (`\(label):`); no CasePath is synthesized for this case. Why: CasePath auto-synthesis only handles the canonical unlabeled single-payload shape so the embed/extract closures remain unambiguous. Fix: drop the label, declare `static let \(InnoFlowMacro.generatedIdentifierSource("\(actionPathBaseName)CasePath")) = CasePath<Self, …>(embed:extract:)` manually, or add `@InnoFlowCasePathIgnored` when no path is needed"
    case .multiPayloadNote(let caseName, let actionPathBaseName):
      return
        "case `\(caseName)` has multiple payload parameters; no CasePath is synthesized. Why: CasePath auto-synthesis only handles unlabeled single payloads and `id:action:` collection routes. Fix: collapse the payload into a single struct/tuple, declare `static let \(InnoFlowMacro.generatedIdentifierSource("\(actionPathBaseName)CasePath")) = CasePath<Self, …>(embed:extract:)` manually, or add `@InnoFlowCasePathIgnored` when no path is needed"
    }
  }

  var diagnosticID: MessageID {
    // The note→warning elevation keeps the same diagnostic IDs so existing
    // suppression configurations (e.g. `-Wno-…`-style pragmas, downstream
    // CI rules) keep targeting the same diagnostic identity.
    switch self {
    case .leadingUnderscoreCollision:
      return .init(domain: "InnoFlowMacro", id: "LeadingUnderscoreCollision")
    case .optionalPayloadNote:
      return .init(domain: "InnoFlowMacro", id: "OptionalPayloadActionPathNote")
    case .labeledPayloadNote:
      return .init(domain: "InnoFlowMacro", id: "LabeledPayloadActionPathNote")
    case .multiPayloadNote:
      return .init(domain: "InnoFlowMacro", id: "MultiPayloadActionPathNote")
    }
  }

  var severity: DiagnosticSeverity {
    switch self {
    case .leadingUnderscoreCollision:
      return .error
    case .optionalPayloadNote, .labeledPayloadNote, .multiPayloadNote:
      // Elevated from `.note` so the diagnostic surfaces next to the
      // downstream "unresolved identifier 'Action.fooCasePath'" error
      // a user sees at the Scope/IfLet callsite. Without this, the
      // root cause (CasePath was not synthesized) was easy to miss.
      return .warning
    }
  }
}
