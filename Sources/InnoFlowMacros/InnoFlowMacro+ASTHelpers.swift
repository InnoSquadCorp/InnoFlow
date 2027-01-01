// MARK: - InnoFlowMacro+ASTHelpers.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

extension InnoFlowMacro {
  /// Returns the explicit access required by a synthesized protocol witness or
  /// API member. Swift does not infer `public` or `package` for members emitted
  /// by an attached macro, even when the enclosing declaration has that access.
  static func synthesizedMemberAccessPrefix(
    from modifiers: DeclModifierListSyntax,
    declaration: some DeclGroupSyntax,
    in context: some MacroExpansionContext
  ) -> String {
    if let explicitPrefix = declaredAccessPrefix(from: modifiers) {
      return explicitPrefix
    }

    var lexicalContexts = context.lexicalContext[...]
    if let first = lexicalContexts.first,
      representsSameNominalDeclaration(first, as: declaration)
    {
      lexicalContexts = lexicalContexts.dropFirst()
    }

    guard let extensionDecl = lexicalContexts.first?.as(ExtensionDeclSyntax.self) else {
      return ""
    }
    return declaredAccessPrefix(from: extensionDecl.modifiers) ?? ""
  }

  private static func declaredAccessPrefix(
    from modifiers: DeclModifierListSyntax
  ) -> String? {
    for modifier in modifiers {
      switch modifier.name.tokenKind {
      case .keyword(.open), .keyword(.public):
        return "public "
      case .keyword(.package):
        return "package "
      case .keyword(.internal), .keyword(.fileprivate), .keyword(.private):
        return ""
      default:
        continue
      }
    }
    return nil
  }

  private static func representsSameNominalDeclaration(
    _ lexicalContext: Syntax,
    as declaration: some DeclGroupSyntax
  ) -> Bool {
    if let contextStruct = lexicalContext.as(StructDeclSyntax.self),
      let declarationStruct = declaration.as(StructDeclSyntax.self)
    {
      return logicalIdentifier(contextStruct.name) == logicalIdentifier(declarationStruct.name)
    }
    if let contextEnum = lexicalContext.as(EnumDeclSyntax.self),
      let declarationEnum = declaration.as(EnumDeclSyntax.self)
    {
      return logicalIdentifier(contextEnum.name) == logicalIdentifier(declarationEnum.name)
    }
    return false
  }

  static func emitMacroEntryDiagnostics(
    for declaration: StructDeclSyntax,
    context: some MacroExpansionContext
  ) {
    emitTypealiasInfoDiagnostics(in: declaration, context: context)
    diagnoseMissingBindableFieldSetters(in: declaration, context: context)
    diagnoseDirectBindablePropertyUses(in: declaration, context: context)
  }

  static func hasNestedType(named typeName: String, in declaration: StructDeclSyntax) -> Bool {
    declaration.memberBlock.members.contains { member in
      if let enumDecl = member.decl.as(EnumDeclSyntax.self) {
        return logicalIdentifier(enumDecl.name) == typeName
      }
      if let structDecl = member.decl.as(StructDeclSyntax.self) {
        return logicalIdentifier(structDecl.name) == typeName
      }
      if let classDecl = member.decl.as(ClassDeclSyntax.self) {
        return logicalIdentifier(classDecl.name) == typeName
      }
      if let typealiasDecl = member.decl.as(TypeAliasDeclSyntax.self) {
        return logicalIdentifier(typealiasDecl.name) == typeName
      }
      return false
    }
  }

  static func findNestedEnum(named typeName: String, in declaration: StructDeclSyntax)
    -> EnumDeclSyntax?
  {
    declaration.memberBlock.members
      .compactMap { $0.decl.as(EnumDeclSyntax.self) }
      .first(where: { logicalIdentifier($0.name) == typeName })
  }

  static func findNestedStruct(named typeName: String, in declaration: StructDeclSyntax)
    -> StructDeclSyntax?
  {
    declaration.memberBlock.members
      .compactMap { $0.decl.as(StructDeclSyntax.self) }
      .first(where: { logicalIdentifier($0.name) == typeName })
  }

  /// The feature's own `reduce(into:action:)` witness, which `@InnoFlow`
  /// synthesizes and therefore rejects when it is authored (contract 2).
  ///
  /// Only an instance method over the requirement's parameters, the
  /// feature's `inout State` and `Action`, is one; it would also redeclare
  /// the synthesized witness. The types may be spelled through typealiases
  /// the feature declares (`namesFeatureMember`). Any other function of that
  /// name, a static one or one over other types, is a helper, and the
  /// witness sits next to it. So is one whose state or action is a generic
  /// parameter of its own, whatever that parameter is called.
  static func findReduceFunction(in declaration: StructDeclSyntax) -> FunctionDeclSyntax? {
    declaration.memberBlock.members
      .compactMap { $0.decl.as(FunctionDeclSyntax.self) }
      .first { function in
        guard logicalIdentifier(function.name) == "reduce",
          !function.modifiers.contains(where: {
            $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class)
          })
        else { return false }
        let parameters = Array(function.signature.parameterClause.parameters)
        guard parameters.count == 2,
          // SwiftSyntax stores the variadic marker outside the type.
          parameters.allSatisfy({ $0.ellipsis == nil }),
          logicalIdentifier(parameters[0].firstName) == "into",
          logicalIdentifier(parameters[1].firstName) == "action",
          let state = parameterType(parameters[0].type, isInout: true),
          let action = parameterType(parameters[1].type, isInout: false),
          !namesGenericParameter(state, of: function),
          !namesGenericParameter(action, of: function)
        else {
          return false
        }
        return namesFeatureMember("State", state, of: declaration)
          && namesFeatureMember("Action", action, of: declaration)
      }
  }

  /// Whether `type` is one of `function`'s own generic parameters, which
  /// hides a member of the feature with the same name inside the method:
  /// in `func reduce<Model>(into state: inout Model, action: Action)` the
  /// state is any type the caller picks, not the feature's `Model`. A
  /// qualified name (`Self.Model`) still names the member.
  static func namesGenericParameter(_ type: TypeSyntax, of function: FunctionDeclSyntax) -> Bool {
    guard let parameters = function.genericParameterClause?.parameters,
      let identifier = unparenthesized(type).as(IdentifierTypeSyntax.self),
      identifier.genericArgumentClause == nil
    else { return false }
    let name = logicalIdentifier(identifier.name)
    return parameters.contains { logicalIdentifier($0.name) == name }
  }

  /// A parameter's type without its specifiers, when the parameter is
  /// `inout` exactly if `isInout` says so.
  static func parameterType(_ type: TypeSyntax, isInout: Bool) -> TypeSyntax? {
    guard let attributed = type.as(AttributedTypeSyntax.self) else {
      return isInout ? nil : type
    }
    let declaresInout = attributed.specifiers.contains {
      $0.as(SimpleTypeSpecifierSyntax.self)?.specifier.tokenKind == .keyword(.inout)
    }
    return declaresInout == isInout ? attributed.baseType : nil
  }

  /// How many comments `node` holds between its first and its last token. A
  /// Fix-It that replaces a declaration carries the trivia in front of it and
  /// behind it over, so only these are at stake when a property is rewritten:
  /// the `BindableProperty` repair is not offered where it would end with
  /// fewer of them.
  static func interiorCommentCount(_ node: some SyntaxProtocol) -> Int {
    func comments(in trivia: Trivia) -> Int {
      trivia.pieces.reduce(0) { count, piece in
        switch piece {
        case .lineComment, .blockComment, .docLineComment, .docBlockComment:
          return count + 1
        default:
          return count
        }
      }
    }
    let tokens = Array(node.tokens(viewMode: .sourceAccurate))
    return tokens.indices.reduce(0) { count, index in
      count
        + (index == tokens.startIndex ? 0 : comments(in: tokens[index].leadingTrivia))
        + (index == tokens.index(before: tokens.endIndex)
          ? 0 : comments(in: tokens[index].trailingTrivia))
    }
  }

  static func findBodyProperty(in declaration: StructDeclSyntax) -> VariableDeclSyntax? {
    declaration.memberBlock.members
      .compactMap { $0.decl.as(VariableDeclSyntax.self) }
      .first { variable in
        variable.bindings.contains { binding in
          binding.pattern.as(IdentifierPatternSyntax.self).map { logicalIdentifier($0.identifier) }
            == "body"
        }
      }
  }
}

enum MacroError: Error, CustomStringConvertible {
  case notAStruct
  case missingState
  case missingAction
  case missingBodyProperty(outputName: String)

  var description: String {
    switch self {
    case .notAStruct:
      return "@InnoFlow can only be applied to structs"
    case .missingState:
      return "@InnoFlow requires a nested 'State' type"
    case .missingAction:
      return "@InnoFlow requires a nested 'Action' type"
    case .missingBodyProperty(let outputName):
      return
        "@InnoFlow requires `var body: some Reducer<State, Action, \(outputName)>`"
    }
  }
}
