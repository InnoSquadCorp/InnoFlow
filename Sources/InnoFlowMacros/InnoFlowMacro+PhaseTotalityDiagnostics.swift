// MARK: - InnoFlowMacro+PhaseTotalityDiagnostics.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftDiagnostics
import SwiftIfConfig
import SwiftSyntax
import SwiftSyntaxMacros

extension InnoFlowMacro {
  static func hasPhaseManagedContractIssue(
    in declaration: StructDeclSyntax,
    bodyProperty: VariableDeclSyntax
  ) -> Bool {
    phaseManagedContractIssue(in: declaration, bodyProperty: bodyProperty) != nil
  }

  static func diagnosePhaseManagedContractIssueIfNeeded(
    in declaration: StructDeclSyntax,
    bodyProperty: VariableDeclSyntax,
    anchoredAt anchor: some SyntaxProtocol,
    context: some MacroExpansionContext
  ) -> Bool {
    guard let issue = phaseManagedContractIssue(in: declaration, bodyProperty: bodyProperty) else {
      return false
    }

    context.diagnose(Diagnostic(node: anchor, message: issue))
    return true
  }

  /// Diagnoses cases of the phase enum that are never referenced inside the
  /// static `phaseMap` declaration. Catches the typo / forgotten-rule class
  /// of errors at macro-expansion time instead of leaving them for opt-in
  /// `validationReport(...)` calls in tests.
  ///
  /// Scope (deliberate, syntax-only — see `docs/MACRO_OPERATIONS.md`): the
  /// pass checks the enum the static `phaseMap` is typed over when its
  /// declaration names one the feature declares (`declaredPhaseEnum`), and
  /// otherwise, in strict mode only, the enum literally named `Phase`
  /// (`findPhaseEnum`), which is what 6.0.x checked for every map. It
  /// collects references only from `From(...)` / `On(to:)` / `On(targets:)`
  /// calls, in the spellings `calledName(of:)` reads. DSL wrapped in helper
  /// functions or dynamically built rules are invisible to this syntax pass.
  /// Missing direct references are warnings by default and errors when
  /// `strictPhaseTotality` is enabled; runtime coverage for those shapes
  /// belongs to `PhaseMap.validationReport(...)` in tests.
  ///
  /// Within 6.x the check of an enum other than `Phase` reports only where
  /// the check of `Phase` reports (and, in strict mode, where there is no
  /// `Phase`): it replaces diagnostics 6.0.x gave a declaration and adds
  /// none to one 6.0.x accepted.
  static func diagnosePhaseTotalityIfNeeded(
    in declaration: StructDeclSyntax,
    strict: Bool = false,
    context: some MacroExpansionContext
  ) {
    let phaseEnum = findPhaseEnum(in: declaration)
    let phaseEnumUnavailable = Diagnostic(
      node: Syntax(declaration.name),
      message: PhaseTotalityDiagnosticMessage.phaseEnumUnavailable
    )
    guard let phaseMapMember = findStaticPhaseMapVariable(in: declaration) else {
      if phaseEnum == nil, strict {
        context.diagnose(phaseEnumUnavailable)
      }
      return
    }

    // The check 6.0.x made of every phase map: the cases of the enum named
    // `Phase`.
    let phaseCheck =
      phaseEnum.map {
        unreferencedCaseDiagnostics(
          of: $0, phaseMap: phaseMapMember, strict: strict,
          configuration: context.buildConfiguration)
      } ?? (strict ? [phaseEnumUnavailable] : [])

    let diagnostics: [Diagnostic]
    if let mapEnum = declaredPhaseEnum(of: phaseMapMember, in: declaration) {
      if let phaseEnum, Syntax(mapEnum).id == Syntax(phaseEnum).id {
        diagnostics = phaseCheck
      } else if phaseCheck.isEmpty {
        // 6.0.x accepted the declaration, so 6.x does too.
        diagnostics = []
      } else {
        diagnostics = unreferencedCaseDiagnostics(
          of: mapEnum, phaseMap: phaseMapMember, strict: strict,
          configuration: context.buildConfiguration)
      }
    } else {
      // The map may be typed over a phase type the macro cannot see, so the
      // warning would be a guess. Strict mode does not fail open: it keeps
      // checking `Phase`.
      diagnostics = strict ? phaseCheck : []
    }
    for diagnostic in diagnostics {
      context.diagnose(diagnostic)
    }
  }

  /// One diagnostic for each case of `phaseEnum` that the rules of
  /// `phaseMap` never reference, or one for a conditional declaration that
  /// cannot be evaluated.
  private static func unreferencedCaseDiagnostics(
    of phaseEnum: EnumDeclSyntax,
    phaseMap: VariableDeclSyntax,
    strict: Bool,
    configuration: (any BuildConfiguration)?
  ) -> [Diagnostic] {
    let enumName = logicalIdentifier(phaseEnum.name)
    var unresolvedConditional: Syntax?
    let phaseElements = phaseCaseElements(
      in: phaseEnum.memberBlock.members,
      configuration: configuration,
      unresolvedConditional: &unresolvedConditional
    )
    var referencedNames: Set<String> = []
    collectPhaseMapDSLPhaseReferences(
      in: Syntax(phaseMap),
      configuration: configuration,
      unresolvedConditional: &unresolvedConditional,
      into: &referencedNames
    )
    if let unresolvedConditional {
      return [
        Diagnostic(
          node: unresolvedConditional,
          message: PhaseTotalityDiagnosticMessage.conditionalConfigurationUnavailable(
            enumName: enumName, strict: strict)
        )
      ]
    }

    return
      phaseElements
      .filter { !referencedNames.contains(logicalIdentifier($0.name)) }
      .map { element in
        Diagnostic(
          node: Syntax(element.name),
          message: PhaseTotalityDiagnosticMessage.unreferencedCase(
            enumName: enumName,
            caseName: logicalIdentifier(element.name),
            strict: strict
          )
        )
      }
  }

  /// The enum the static `phaseMap` is typed over, when its declaration names
  /// one the feature declares: the third generic argument of the
  /// `PhaseMap<State, Action, Phase>` its type annotation names (also through
  /// a typealias the feature declares), or, without an annotation, of the
  /// `PhaseMap` its initializer calls, or the type of the property its key
  /// path (`PhaseMap(\State.phase)`) names.
  private static func declaredPhaseEnum(
    of phaseMap: VariableDeclSyntax,
    in feature: StructDeclSyntax
  ) -> EnumDeclSyntax? {
    guard
      let binding = phaseMap.bindings.first(where: {
        $0.pattern.as(IdentifierPatternSyntax.self).map { logicalIdentifier($0.identifier) }
          == "phaseMap"
      })
    else {
      return nil
    }
    let declared: FeatureDeclaredType?
    if let annotation = binding.typeAnnotation?.type {
      declared = phaseArgument(ofMapType: annotation, in: feature).flatMap {
        resolveFeatureType($0, in: [feature.memberBlock], of: feature)
      }
    } else if let initializer = binding.initializer?.value.as(FunctionCallExprSyntax.self) {
      declared = phaseType(ofMapInitializer: initializer, in: feature)
    } else {
      declared = nil
    }
    return declared?.declaration.as(EnumDeclSyntax.self)
  }

  /// The phase argument of `PhaseMap<State, Action, Phase>`, written with or
  /// without a module qualifier, or behind typealiases the feature declares.
  private static func phaseArgument(
    ofMapType type: TypeSyntax,
    in feature: StructDeclSyntax
  ) -> TypeSyntax? {
    var followed: Set<String> = []
    var current = type
    while true {
      if let arguments = phaseMapGenericArguments(of: current) {
        return arguments.count == 3 ? arguments[2] : nil
      }
      guard let member = spelledFeatureMember(current, of: feature),
        followed.insert(member).inserted,
        let alias = directTypealias(named: member, in: feature.memberBlock)
      else {
        return nil
      }
      current = alias.initializer.value
    }
  }

  /// The generic arguments of a type written `PhaseMap<...>`,
  /// `InnoFlow.PhaseMap<...>` or `InnoFlowCore.PhaseMap<...>`.
  private static func phaseMapGenericArguments(of type: TypeSyntax) -> [TypeSyntax]? {
    let clause: GenericArgumentClauseSyntax?
    if let identifier = type.as(IdentifierTypeSyntax.self),
      logicalIdentifier(identifier.name) == "PhaseMap"
    {
      clause = identifier.genericArgumentClause
    } else if let member = type.as(MemberTypeSyntax.self),
      logicalIdentifier(member.name) == "PhaseMap",
      let module = member.baseType.as(IdentifierTypeSyntax.self),
      module.genericArgumentClause == nil,
      phaseMapModules.contains(logicalIdentifier(module.name))
    {
      clause = member.genericArgumentClause
    } else {
      return nil
    }
    return clause.map { $0.arguments.compactMap { $0.argument.as(TypeSyntax.self) } }
  }

  private static let phaseMapModules: Set<String> = ["InnoFlow", "InnoFlowCore"]

  /// The phase type a `PhaseMap` initializer names: its generic arguments
  /// (`PhaseMap<State, Action, State.Phase>(\.phase)`), or the type of the
  /// property its key path names (`PhaseMap(\State.phase)`).
  private static func phaseType(
    ofMapInitializer call: FunctionCallExprSyntax,
    in feature: StructDeclSyntax
  ) -> FeatureDeclaredType? {
    var callee = call.calledExpression
    if let initializer = callee.as(MemberAccessExprSyntax.self),
      initializer.declName.baseName.tokenKind == .keyword(.`init`),
      let base = initializer.base
    {
      callee = base
    }
    var genericArguments: GenericArgumentClauseSyntax?
    if let specialization = callee.as(GenericSpecializationExprSyntax.self) {
      genericArguments = specialization.genericArgumentClause
      callee = specialization.expression
    }
    guard namesPhaseMap(callee) else { return nil }

    if let genericArguments {
      let arguments = genericArguments.arguments.compactMap { $0.argument.as(TypeSyntax.self) }
      guard arguments.count == 3 else { return nil }
      return resolveFeatureType(arguments[2], in: [feature.memberBlock], of: feature)
    }
    guard let first = call.arguments.first, first.label == nil,
      let keyPath = first.expression.as(KeyPathExprSyntax.self)
    else {
      return nil
    }
    return valueType(of: keyPath, in: feature)
  }

  /// Whether `callee` is `PhaseMap`, `InnoFlow.PhaseMap` or
  /// `InnoFlowCore.PhaseMap`.
  private static func namesPhaseMap(_ callee: ExprSyntax) -> Bool {
    if let reference = callee.as(DeclReferenceExprSyntax.self) {
      return reference.argumentNames == nil && logicalIdentifier(reference.baseName) == "PhaseMap"
    }
    guard let member = callee.as(MemberAccessExprSyntax.self),
      logicalIdentifier(member.declName.baseName) == "PhaseMap",
      let module = member.base?.as(DeclReferenceExprSyntax.self)
    else {
      return false
    }
    return phaseMapModules.contains(logicalIdentifier(module.baseName))
  }

  /// The type of the value a key path such as `\State.phase` leads to, when
  /// its root and every property on the way are declared in the feature with
  /// a type annotation. The parser ends the root at its first period, so a
  /// root such as `Self.State` arrives as `Self` and a `State` component,
  /// which names a type.
  private static func valueType(
    of keyPath: KeyPathExprSyntax,
    in feature: StructDeclSyntax
  ) -> FeatureDeclaredType? {
    guard let root = keyPath.root, !keyPath.components.isEmpty,
      var current = resolveFeatureType(root, in: [feature.memberBlock], of: feature)
    else {
      return nil
    }
    for component in keyPath.components {
      guard case .property(let property) = component.component,
        property.genericArgumentClause == nil,
        property.declName.argumentNames == nil
      else {
        return nil
      }
      let name = logicalIdentifier(property.declName.baseName)
      let next: FeatureDeclaredType?
      if let propertyType = declaredPropertyType(named: name, in: current.scopes[0]) {
        next = resolveFeatureType(propertyType, in: current.scopes, of: feature)
      } else {
        next = memberType(named: name, of: current, in: feature)
      }
      guard let next else { return nil }
      current = next
    }
    return current
  }

  /// The type annotation of the instance property `name` declared directly
  /// in `members`.
  private static func declaredPropertyType(
    named name: String,
    in members: MemberBlockSyntax
  ) -> TypeSyntax? {
    for item in members.members {
      guard let variable = item.decl.as(VariableDeclSyntax.self),
        !variable.modifiers.contains(where: {
          $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class)
        })
      else {
        continue
      }
      for binding in variable.bindings
      where binding.pattern.as(IdentifierPatternSyntax.self).map({
        logicalIdentifier($0.identifier)
      }) == name {
        return binding.typeAnnotation?.type
      }
    }
    return nil
  }

  private static func phaseManagedContractIssue(
    in declaration: StructDeclSyntax,
    bodyProperty: VariableDeclSyntax
  ) -> PhaseManagedContractDiagnosticMessage? {
    guard findStaticPhaseMapVariable(in: declaration) != nil else {
      return .missingStaticPhaseMap
    }

    if containsPhaseMapCall(in: bodyProperty) {
      return .bodyAlreadyAppliesPhaseMap
    }

    return nil
  }

  private static func findPhaseEnum(in declaration: StructDeclSyntax) -> EnumDeclSyntax? {
    if let phaseEnum = findNestedEnum(named: "Phase", in: declaration) {
      return phaseEnum
    }
    if let stateStruct = findNestedStruct(named: "State", in: declaration),
      let phaseEnum = findNestedEnumInDeclGroup(named: "Phase", in: stateStruct.memberBlock)
    {
      return phaseEnum
    }
    if let stateEnum = findNestedEnum(named: "State", in: declaration),
      let phaseEnum = findNestedEnumInDeclGroup(named: "Phase", in: stateEnum.memberBlock)
    {
      return phaseEnum
    }
    return nil
  }

  private static func findNestedEnumInDeclGroup(
    named typeName: String,
    in memberBlock: MemberBlockSyntax
  ) -> EnumDeclSyntax? {
    memberBlock.members
      .compactMap { $0.decl.as(EnumDeclSyntax.self) }
      .first(where: { logicalIdentifier($0.name) == typeName })
  }

  private static func findStaticPhaseMapVariable(in declaration: StructDeclSyntax)
    -> VariableDeclSyntax?
  {
    declaration.memberBlock.members
      .compactMap { $0.decl.as(VariableDeclSyntax.self) }
      .first { variable in
        guard variable.modifiers.contains(where: { $0.name.tokenKind == .keyword(.static) })
        else { return false }
        return variable.bindings.contains { binding in
          binding.pattern.as(IdentifierPatternSyntax.self).map { logicalIdentifier($0.identifier) }
            == "phaseMap"
        }
      }
  }

  private static func phaseCaseElements(
    in members: MemberBlockItemListSyntax,
    configuration: (any BuildConfiguration)?,
    unresolvedConditional: inout Syntax?
  ) -> [EnumCaseElementSyntax] {
    var elements: [EnumCaseElementSyntax] = []
    for member in members {
      if let enumCase = member.decl.as(EnumCaseDeclSyntax.self) {
        elements.append(contentsOf: enumCase.elements)
      } else if let conditional = member.decl.as(IfConfigDeclSyntax.self) {
        guard let configuration else {
          unresolvedConditional = unresolvedConditional ?? Syntax(conditional)
          continue
        }
        if let clause = conditional.activeClause(in: configuration).clause,
          let activeMembers = clause.elements?.as(MemberBlockItemListSyntax.self)
        {
          elements.append(
            contentsOf: phaseCaseElements(
              in: activeMembers,
              configuration: configuration,
              unresolvedConditional: &unresolvedConditional
            ))
        }
      }
    }
    return elements
  }

  private static func collectPhaseMapDSLPhaseReferences(
    in node: Syntax,
    configuration: (any BuildConfiguration)?,
    unresolvedConditional: inout Syntax?,
    into names: inout Set<String>
  ) {
    if let conditional = node.as(IfConfigDeclSyntax.self) {
      guard let configuration else {
        unresolvedConditional = unresolvedConditional ?? node
        return
      }
      if let clause = conditional.activeClause(in: configuration).clause {
        collectPhaseMapDSLPhaseReferences(
          in: Syntax(clause),
          configuration: configuration,
          unresolvedConditional: &unresolvedConditional,
          into: &names
        )
      }
      return
    }
    if let call = node.as(FunctionCallExprSyntax.self) {
      collectPhaseReferences(from: call, into: &names)
    }
    for child in node.children(viewMode: .sourceAccurate) {
      collectPhaseMapDSLPhaseReferences(
        in: child,
        configuration: configuration,
        unresolvedConditional: &unresolvedConditional,
        into: &names
      )
    }
  }

  private static func collectPhaseReferences(
    from call: FunctionCallExprSyntax,
    into names: inout Set<String>
  ) {
    let callee = calledName(of: call)?.name

    if callee == "From", let firstArgument = call.arguments.first {
      collectMemberAccessNames(in: Syntax(firstArgument.expression), into: &names)
      return
    }

    guard callee == "On" else { return }
    for argument in call.arguments {
      guard let label = argument.label.map(logicalIdentifier), label == "to" || label == "targets"
      else {
        continue
      }
      collectMemberAccessNames(in: Syntax(argument.expression), into: &names)
    }
  }

  private static func collectMemberAccessNames(in node: some SyntaxProtocol) -> Set<String> {
    var names: Set<String> = []
    collectMemberAccessNames(in: Syntax(node), into: &names)
    return names
  }

  private static func collectMemberAccessNames(in node: Syntax, into names: inout Set<String>) {
    if let memberAccess = node.as(MemberAccessExprSyntax.self) {
      names.insert(logicalIdentifier(memberAccess.declName.baseName))
    }

    for child in node.children(viewMode: .sourceAccurate) {
      collectMemberAccessNames(in: child, into: &names)
    }
  }

  /// Reducer types whose initializer arguments run in a child's state/action
  /// domain. A `.phaseMap(...)` inside them belongs to that child reducer,
  /// not to the phase-managed feature whose `body` is being inspected.
  private static let childDomainReducerTypes: Set<String> = [
    "Scope", "IfLet", "IfCaseLet", "ForEachReducer", "ForEachIdentifiedReducer",
  ]

  private static func containsPhaseMapCall(in node: some SyntaxProtocol) -> Bool {
    containsPhaseMapCall(in: Syntax(node))
  }

  /// Whether `body` applies a phase map in the feature's own domain.
  ///
  /// Any `.phaseMap(...)` call counts, except one written inside the child
  /// part of a call that composes a child reducer: a child may own a phase
  /// of its own and apply its map where it is composed.
  ///
  /// This is a syntax pass. It recognizes the composing call by the name
  /// written at the call site and the child by its position in that call, so
  /// a child reducer hoisted into a local constant, or a combinator reached
  /// through a typealias, is still read as the feature's own domain. Write
  /// the child's `.phaseMap(...)` inside the combinator's arguments, or build
  /// the child reducer outside `body` (see `docs/MACRO_OPERATIONS.md`).
  private static func containsPhaseMapCall(in node: Syntax) -> Bool {
    if let call = node.as(FunctionCallExprSyntax.self) {
      if let memberAccess = call.calledExpression.as(MemberAccessExprSyntax.self),
        logicalIdentifier(memberAccess.declName.baseName) == "phaseMap"
      {
        return true
      }
      if let ownDomain = ownDomainExpressions(inChildComposingCall: call) {
        return ownDomain.contains { containsPhaseMapCall(in: Syntax($0)) }
      }
    }

    for child in node.children(viewMode: .sourceAccurate) where containsPhaseMapCall(in: child) {
      return true
    }
    return false
  }

  /// The expressions of a child-composing call that still run in the
  /// feature's own domain, or `nil` when `call` does not compose a child.
  ///
  /// - `Scope`, `IfLet`, `IfCaseLet`, `ForEachReducer` and
  ///   `ForEachIdentifiedReducer` take only child-domain arguments.
  /// - `parent.optionalChild(...)` keeps its receiver in the feature's
  ///   domain, for example `Reduce { ... }.phaseMap(map).optionalChild(...)`.
  /// - `OptionalChildLifetime(parent:state:action:instanceID:reducer:)` is
  ///   the same composition spelled as an initializer: `parent:` is the
  ///   feature's domain and `reducer:` is the child's.
  ///
  /// A type may be written `Name(...)`, `Name<...>(...)`, `Name.init(...)`
  /// or with a module qualifier.
  private static func ownDomainExpressions(
    inChildComposingCall call: FunctionCallExprSyntax
  ) -> [ExprSyntax]? {
    guard let callee = calledName(of: call) else { return nil }

    // Whatever stands left of the call is outside the child's arguments.
    var ownDomain = callee.receiver.map { [$0] } ?? []
    switch callee.name {
    case "optionalChild":
      return ownDomain
    case "OptionalChildLifetime":
      ownDomain.append(
        contentsOf: call.arguments
          .filter { $0.label.map(logicalIdentifier) == "parent" }
          .map(\.expression)
      )
      return ownDomain
    case let name where childDomainReducerTypes.contains(name):
      return ownDomain
    default:
      return nil
    }
  }

  /// The name a call is read by, and the receiver of a method call.
  ///
  /// Both syntax rules of this file, the phase-map DSL (`From`, `On`) and
  /// the child-composing calls, read a type the same way: `Name(...)`,
  /// `Name<...>(...)`, `Name.init(...)` and a module-qualified
  /// `Module.Name(...)` all call `Name`. `base.name(...)` calls `name` with
  /// `base` as its receiver, which for a module qualifier is the module.
  private static func calledName(of call: FunctionCallExprSyntax)
    -> (name: String, receiver: ExprSyntax?)?
  {
    var callee = call.calledExpression
    if let specialization = callee.as(GenericSpecializationExprSyntax.self) {
      callee = specialization.expression
    }
    if let reference = callee.as(DeclReferenceExprSyntax.self) {
      return (logicalIdentifier(reference.baseName), nil)
    }
    guard let memberAccess = callee.as(MemberAccessExprSyntax.self) else { return nil }
    if memberAccess.declName.baseName.tokenKind == .keyword(.`init`) {
      return memberAccess.base.flatMap(rightmostTypeName).map { ($0, nil) }
    }
    return (logicalIdentifier(memberAccess.declName.baseName), memberAccess.base)
  }

  /// The rightmost name of a type written as an expression: `Scope`,
  /// `Scope<...>`, `Module.Scope`.
  private static func rightmostTypeName(of expression: ExprSyntax) -> String? {
    var expression = expression
    if let specialization = expression.as(GenericSpecializationExprSyntax.self) {
      expression = specialization.expression
    }
    if let reference = expression.as(DeclReferenceExprSyntax.self) {
      return logicalIdentifier(reference.baseName)
    }
    if let memberAccess = expression.as(MemberAccessExprSyntax.self) {
      return logicalIdentifier(memberAccess.declName.baseName)
    }
    return nil
  }
}

private enum PhaseManagedContractDiagnosticMessage: DiagnosticMessage {
  case missingStaticPhaseMap
  case bodyAlreadyAppliesPhaseMap

  var message: String {
    switch self {
    case .missingStaticPhaseMap:
      return
        "@InnoFlow(phaseManaged: true) requires a static `phaseMap` property so the macro can synthesize `body.phaseMap(Self.phaseMap)`"
    case .bodyAlreadyAppliesPhaseMap:
      return
        "@InnoFlow(phaseManaged: true) synthesizes `body.phaseMap(Self.phaseMap)` automatically; remove the explicit `.phaseMap(...)` call from `body` or disable phaseManaged"
    }
  }

  var diagnosticID: MessageID {
    switch self {
    case .missingStaticPhaseMap:
      return .init(domain: "InnoFlowMacro", id: "PhaseManagedMissingStaticPhaseMap")
    case .bodyAlreadyAppliesPhaseMap:
      return .init(domain: "InnoFlowMacro", id: "PhaseManagedExplicitPhaseMap")
    }
  }

  var severity: DiagnosticSeverity {
    .error
  }
}

private enum PhaseTotalityDiagnosticMessage: DiagnosticMessage {
  case unreferencedCase(enumName: String, caseName: String, strict: Bool)
  case phaseEnumUnavailable
  case conditionalConfigurationUnavailable(enumName: String, strict: Bool)

  var message: String {
    switch self {
    case .unreferencedCase(let enumName, let caseName, _):
      let enumSource = InnoFlowMacro.generatedIdentifierSource(enumName)
      let source = InnoFlowMacro.generatedIdentifierSource(caseName)
      return
        "`\(enumSource).\(source)` is declared but never referenced from the static `phaseMap` — add a `From(.\(source)) { ... }` rule, an `On(..., to: .\(source))` target, or remove the case if it is unused"
    case .conditionalConfigurationUnavailable(let enumName, _):
      let enumSource = InnoFlowMacro.generatedIdentifierSource(enumName)
      return
        "phase totality cannot validate conditional `\(enumSource)` cases or `phaseMap` rules without the compiler’s build configuration; use a supported compiler that provides macro build configuration or make these declarations unconditional"
    case .phaseEnumUnavailable:
      return
        "strict phase totality requires the static `phaseMap` to be typed over an enum the feature declares (nested in it or in its nested types, directly or through a typealias declared there), or a directly nested `Phase` enum on the feature or its nested `State`; phase types declared elsewhere and dynamically built ones cannot be proven at macro-expansion time"
    }
  }

  var diagnosticID: MessageID {
    switch self {
    case .unreferencedCase(_, _, let strict):
      return .init(
        domain: "InnoFlowMacro",
        id: strict ? "StrictPhaseUnreferencedCase" : "PhaseUnreferencedCase"
      )
    case .conditionalConfigurationUnavailable:
      return .init(domain: "InnoFlowMacro", id: "PhaseConditionalConfigurationUnavailable")
    case .phaseEnumUnavailable:
      return .init(domain: "InnoFlowMacro", id: "StrictPhaseEnumUnavailable")
    }
  }

  var severity: DiagnosticSeverity {
    switch self {
    case .unreferencedCase(_, _, let strict), .conditionalConfigurationUnavailable(_, let strict):
      return strict ? .error : .warning
    case .phaseEnumUnavailable:
      return .error
    }
  }
}
