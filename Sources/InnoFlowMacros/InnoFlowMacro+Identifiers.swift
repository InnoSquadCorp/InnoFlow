// MARK: - InnoFlowMacro+Identifiers.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import SwiftSyntax

extension InnoFlowMacro {
  /// Comparisons use the identifier's meaning, never its optional source backticks.
  ///
  /// Every name the macro compares — a type, case, member, argument label,
  /// attribute argument, availability domain or compilation condition — goes
  /// through this normalization, so `` `phaseManaged` `` and `phaseManaged`
  /// mean the same thing everywhere.
  static func logicalIdentifier(_ token: TokenSyntax) -> String {
    Identifier(token)?.name ?? logicalIdentifier(token.text)
  }

  static func logicalIdentifier(_ spelling: String) -> String {
    if spelling.hasPrefix("`"), spelling.hasSuffix("`"), spelling.count >= 2 {
      return String(spelling.dropFirst().dropLast())
    }
    return spelling
  }

  /// The spelling generated code uses for a runtime type: the module selector
  /// `InnoFlowCore::` (SE-0491) names the module that declares it.
  ///
  /// The selector looks the name up in that module alone, so no other
  /// declaration the feature can see captures it: neither one of the same
  /// name (a nested `CasePath`, another library's `CasePath`) nor anything
  /// named `InnoFlowCore` — a type of the feature's module or of another
  /// imported library, a type enclosing or nested in the feature, or an
  /// `Action` or `Output` case. The member-style spelling
  /// `InnoFlowCore.CasePath` would resolve `InnoFlowCore` to such a
  /// declaration first. `InnoFlow`, which declares `@InnoFlow`, re-exports
  /// `InnoFlowCore`, so the module is imported wherever the macro can be
  /// used. Swift 6.3 and later, and the SwiftSyntax lines the package accepts
  /// (603 and 604), parse module selectors in the Swift 5 and Swift 6 language
  /// modes without a feature flag.
  ///
  /// Swift 6.2 cannot parse a module selector, so there the generated code
  /// uses the member-style spelling: a type of the same name still does not
  /// capture it, but a visible declaration named `InnoFlowCore` does. The
  /// compiler that builds this plugin also compiles the code it generates, so
  /// its version decides the spelling.
  static func runtimeTypeSource(_ name: String) -> String {
    #if compiler(>=6.3)
      "InnoFlowCore::\(name)"
    #else
      "InnoFlowCore.\(name)"
    #endif
  }

  /// Whether a parameter name is the wildcard `_`, which declares no label.
  ///
  /// The token kind decides, not the logical name: the escaped `` `_` `` is
  /// an ordinary label named `_`, and a call must spell it.
  static func isWildcard(_ token: TokenSyntax?) -> Bool {
    token?.tokenKind == .wildcard
  }

  /// Preserve the public naming rule: strip exactly one leading underscore.
  /// In particular, spaces and punctuation are not replaced or collapsed.
  static func generatedPathBaseName(from caseName: TokenSyntax) -> String {
    generatedPathBaseName(from: logicalIdentifier(caseName))
  }

  static func generatedPathBaseName(from caseName: String) -> String {
    let name = logicalIdentifier(caseName)
    return name.hasPrefix("_") && name.count > 1 ? String(name.dropFirst()) : name
  }

  /// A source token already carries any escaping required by its spelling,
  /// including keywords, raw identifiers, and associated-value labels.
  static func identifierSource(_ token: TokenSyntax, asArgumentLabel: Bool = false) -> String {
    // Argument labels admit keywords unescaped. Retaining redundant keyword
    // backticks there introduces compiler warnings into otherwise valid input.
    // `inout` is the exception: unescaped, the parser reads it as the
    // parameter specifier, in a call and in a tuple type alike, so a label
    // named `inout` keeps its backticks.
    if asArgumentLabel {
      let name = logicalIdentifier(token)
      return name == "inout" ? "`inout`" : generatedIdentifierSource(name)
    }
    return token.text
  }

  /// Generated names have a non-keyword prefix or suffix; argument labels also
  /// admit keywords. Keep the historical
  /// spelling of simple ASCII names, and quote everything else conservatively.
  /// This also handles an underscore-stripped name beginning with a digit.
  static func generatedIdentifierSource(_ logicalName: String) -> String {
    func isHead(_ byte: UInt8) -> Bool {
      byte == 95 || (65...90).contains(byte) || (97...122).contains(byte)
    }
    let bytes = logicalName.utf8
    // A lone underscore is the wildcard, not a name; only `` `_` `` names it.
    if logicalName != "_", let first = bytes.first, isHead(first),
      bytes.dropFirst().allSatisfy({ isHead($0) || (48...57).contains($0) })
    {
      return logicalName
    }
    return "`\(logicalName)`"
  }
}
