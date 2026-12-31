// MARK: - InnoFlowMacro+MemberTypeResolution.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftSyntax

/// A nominal type the feature declares, the feature itself or a type nested
/// in it, with the member blocks in which a name written inside it is looked
/// up: its own first, then those of the types around it, the feature's last.
struct FeatureDeclaredType {
  let declaration: Syntax
  let scopes: [MemberBlockSyntax]
}

extension InnoFlowMacro {
  /// How many typealiases and qualifiers a resolution follows before it
  /// gives up, which also ends a cycle of typealiases.
  private static let maximumResolutionDepth = 32

  /// Whether `type` names the feature's member type `name`: `Name`,
  /// `Self.Name` or `Feature.Name`, compared by logical name, or a
  /// typealias the feature declares directly that leads there
  /// (`typealias S = State`, also through other such typealiases).
  ///
  /// When the feature declares `name` itself as such a typealias
  /// (`typealias State = Model`), the type it stands for names it too, written
  /// as the typealias writes it (`Model`, `Self.Model`), as do the typealiases
  /// that lead to that type. Parentheses around a type do not change it:
  /// `(State)` is `State`.
  ///
  /// The macro cannot see a typealias declared outside the feature, and does
  /// not follow one declared inside `#if` or with generic parameters.
  static func namesFeatureMember(
    _ name: String,
    _ type: TypeSyntax,
    of feature: StructDeclSyntax
  ) -> Bool {
    let spellings = typealiasChain(from: type, of: feature)
    if spellings.contains(where: { spelledFeatureMember($0, of: feature) == name }) {
      return true
    }
    guard let alias = directTypealias(named: name, in: feature.memberBlock) else {
      return false
    }
    let targets = typealiasChain(from: alias.initializer.value, of: feature)
    return spellings.contains { spelling in
      targets.contains { spellSameType(spelling, $0, of: feature) }
    }
  }

  /// `type` and the types the feature's direct typealiases lead to from it,
  /// each without the parentheses around it. A cycle of typealiases ends the
  /// chain.
  private static func typealiasChain(
    from type: TypeSyntax,
    of feature: StructDeclSyntax
  ) -> [TypeSyntax] {
    var chain = [unparenthesized(type)]
    var followed: Set<String> = []
    while chain.count <= maximumResolutionDepth,
      let member = spelledFeatureMember(chain[chain.count - 1], of: feature),
      followed.insert(member).inserted,
      let alias = directTypealias(named: member, in: feature.memberBlock)
    {
      chain.append(unparenthesized(alias.initializer.value))
    }
    return chain
  }

  /// `type` without parentheses around it: `((State))` is `State`. A tuple
  /// with a label, or with more or fewer than one element, is another type.
  static func unparenthesized(_ type: TypeSyntax) -> TypeSyntax {
    var current = type
    while let tuple = current.as(TupleTypeSyntax.self), tuple.elements.count == 1,
      let element = tuple.elements.first,
      element.firstName == nil, element.secondName == nil, element.inoutKeyword == nil,
      element.ellipsis == nil
    {
      current = element.type
    }
    return current
  }

  /// Whether two types written in the feature spell the same type: the same
  /// member of the feature (`Model`, `Self.Model`, `Feature.Model`), or the
  /// same tokens, compared by logical name.
  private static func spellSameType(
    _ first: TypeSyntax,
    _ second: TypeSyntax,
    of feature: StructDeclSyntax
  ) -> Bool {
    if let firstMember = spelledFeatureMember(first, of: feature),
      let secondMember = spelledFeatureMember(second, of: feature)
    {
      return firstMember == secondMember
    }
    func spelling(_ type: TypeSyntax) -> [String] {
      type.tokens(viewMode: .sourceAccurate).map { logicalIdentifier($0) }
    }
    return spelling(first) == spelling(second)
  }

  /// The member of the feature `type` spells, if it spells one: `Name`,
  /// `Self.Name` or `Feature.Name`.
  ///
  /// What stands in front of the feature's name is not looked at
  /// (`App.Feature.Name`): it is the module or a type around the feature, and
  /// the macro cannot tell either from another type that also nests a
  /// `Feature`.
  static func spelledFeatureMember(
    _ type: TypeSyntax,
    of feature: StructDeclSyntax
  ) -> String? {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
      return identifier.genericArgumentClause == nil ? logicalIdentifier(identifier.name) : nil
    }
    guard let member = type.as(MemberTypeSyntax.self),
      member.genericArgumentClause == nil,
      let owner = member.baseType.as(IdentifierTypeSyntax.self)?.name
        ?? member.baseType.as(MemberTypeSyntax.self)?.name,
      logicalIdentifier(owner) == "Self"
        || logicalIdentifier(owner) == logicalIdentifier(feature.name)
    else {
      return nil
    }
    return logicalIdentifier(member.name)
  }

  /// The type the feature declares that `type`, written where the member
  /// blocks `scopes` are visible (innermost first), names. An unqualified
  /// name is looked up as Swift looks it up, from the innermost member block
  /// outwards; a qualified one among the members of the type it qualifies.
  /// Typealiases declared in these blocks are followed. A name the feature
  /// does not declare, a declaration inside `#if`, a generic typealias and a
  /// type with generic arguments are not resolved.
  static func resolveFeatureType(
    _ type: TypeSyntax,
    in scopes: [MemberBlockSyntax],
    of feature: StructDeclSyntax,
    depth: Int = 0
  ) -> FeatureDeclaredType? {
    guard depth < maximumResolutionDepth, !scopes.isEmpty else { return nil }
    if let identifier = type.as(IdentifierTypeSyntax.self) {
      guard identifier.genericArgumentClause == nil else { return nil }
      let name = logicalIdentifier(identifier.name)
      if name == "Self" {
        return scopes[0].parent.map { FeatureDeclaredType(declaration: $0, scopes: scopes) }
      }
      for index in scopes.indices {
        if case .declared(let found) = lookUpMemberType(
          named: name,
          in: Array(scopes[index...]),
          of: feature,
          depth: depth
        ) {
          return found
        }
      }
      guard name == logicalIdentifier(feature.name) else { return nil }
      return FeatureDeclaredType(declaration: Syntax(feature), scopes: [feature.memberBlock])
    }
    guard let member = type.as(MemberTypeSyntax.self),
      member.genericArgumentClause == nil,
      let base = resolveFeatureType(member.baseType, in: scopes, of: feature, depth: depth + 1),
      case .declared(let found) = lookUpMemberType(
        named: logicalIdentifier(member.name),
        in: base.scopes,
        of: feature,
        depth: depth
      )
    else {
      return nil
    }
    return found
  }

  /// The type named `name` among the members of `type`.
  static func memberType(
    named name: String,
    of type: FeatureDeclaredType,
    in feature: StructDeclSyntax
  ) -> FeatureDeclaredType? {
    guard
      case .declared(let found) = lookUpMemberType(
        named: name, in: type.scopes, of: feature, depth: 0)
    else {
      return nil
    }
    return found
  }

  private enum MemberTypeLookup {
    /// `scopes[0]` declares no type of that name.
    case notDeclared
    /// `scopes[0]` declares one, which hides any of that name around it;
    /// `nil` when it cannot be resolved.
    case declared(FeatureDeclaredType?)
  }

  /// The type named `name` among the members of `scopes[0]`, whose
  /// typealiases resolve in `scopes`.
  private static func lookUpMemberType(
    named name: String,
    in scopes: [MemberBlockSyntax],
    of feature: StructDeclSyntax,
    depth: Int
  ) -> MemberTypeLookup {
    for item in scopes[0].members {
      let decl = item.decl
      if let alias = decl.as(TypeAliasDeclSyntax.self) {
        guard logicalIdentifier(alias.name) == name else { continue }
        guard alias.genericParameterClause == nil else { return .declared(nil) }
        return .declared(
          resolveFeatureType(alias.initializer.value, in: scopes, of: feature, depth: depth + 1))
      }
      if let conditional = decl.as(IfConfigDeclSyntax.self) {
        guard declaresType(named: name, in: conditional) else { continue }
        return .declared(nil)
      }
      guard let (typeName, members) = nominalMembers(of: decl), typeName == name else { continue }
      return .declared(FeatureDeclaredType(declaration: Syntax(decl), scopes: [members] + scopes))
    }
    return .notDeclared
  }

  /// Whether a clause of `conditional` declares a type or typealias `name`.
  private static func declaresType(named name: String, in conditional: IfConfigDeclSyntax) -> Bool {
    conditional.clauses.contains { clause in
      guard let members = clause.elements?.as(MemberBlockItemListSyntax.self) else { return false }
      return members.contains { item in
        if let alias = item.decl.as(TypeAliasDeclSyntax.self) {
          return logicalIdentifier(alias.name) == name
        }
        if let nested = item.decl.as(IfConfigDeclSyntax.self) {
          return declaresType(named: name, in: nested)
        }
        return nominalMembers(of: item.decl)?.0 == name
      }
    }
  }

  private static func nominalMembers(of decl: DeclSyntax) -> (String, MemberBlockSyntax)? {
    if let structDecl = decl.as(StructDeclSyntax.self) {
      return (logicalIdentifier(structDecl.name), structDecl.memberBlock)
    }
    if let enumDecl = decl.as(EnumDeclSyntax.self) {
      return (logicalIdentifier(enumDecl.name), enumDecl.memberBlock)
    }
    if let classDecl = decl.as(ClassDeclSyntax.self) {
      return (logicalIdentifier(classDecl.name), classDecl.memberBlock)
    }
    if let actorDecl = decl.as(ActorDeclSyntax.self) {
      return (logicalIdentifier(actorDecl.name), actorDecl.memberBlock)
    }
    return nil
  }

  /// A non-generic typealias named `name` declared directly in `members`.
  static func directTypealias(
    named name: String,
    in members: MemberBlockSyntax
  ) -> TypeAliasDeclSyntax? {
    members.members.lazy
      .compactMap { $0.decl.as(TypeAliasDeclSyntax.self) }
      .first { logicalIdentifier($0.name) == name && $0.genericParameterClause == nil }
  }
}
