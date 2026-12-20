// MARK: - InnoFlowMacro+MemberTypeResolution.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftSyntax

extension InnoFlowMacro {
  /// Whether `type` names the feature's member type `name`: `Name`,
  /// `Self.Name` or `Feature.Name`, compared by logical name, or a
  /// typealias the feature declares directly that leads there
  /// (`typealias S = State`, also through other such typealiases). The macro
  /// cannot see a typealias declared outside the feature, and does not follow
  /// one declared inside `#if` or with generic parameters.
  static func namesFeatureMember(
    _ name: String,
    _ type: TypeSyntax,
    of feature: StructDeclSyntax
  ) -> Bool {
    var followed: Set<String> = []
    var current = type
    while let member = spelledFeatureMember(current, of: feature) {
      if member == name {
        return true
      }
      guard followed.insert(member).inserted,
        let alias = directTypealias(named: member, in: feature.memberBlock)
      else {
        return false
      }
      current = alias.initializer.value
    }
    return false
  }

  /// The member of the feature `type` spells, if it spells one: `Name`,
  /// `Self.Name` or `Feature.Name`.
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
