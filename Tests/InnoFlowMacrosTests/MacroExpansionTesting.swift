import SwiftIfConfig
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosGenericTestSupport
import Testing

/// Expected generated code, in the spelling the macro uses with this compiler.
///
/// Expectations are written with the module selector `InnoFlowCore::`, which
/// the macro emits on Swift 6.3 and later. Swift 6.2 cannot parse a selector,
/// so there the macro emits `InnoFlowCore.` instead
/// (`InnoFlowMacro.runtimeTypeSource(_:)`).
func generatedSource(_ source: String) -> String {
  #if compiler(>=6.3)
    source
  #else
    source.replacing("InnoFlowCore::", with: "InnoFlowCore.")
  #endif
}

/// Runs SwiftSyntax macro assertions through Swift Testing's failure channel.
///
/// `SwiftSyntaxMacrosTestSupport.assertMacroExpansion` reports with `XCTFail`.
/// Calling that XCTest-only entry point from a Swift Testing test records an API
/// misuse warning instead of a reliable test failure, so this target uses the
/// generic assertion engine and bridges every mismatch to `Issue.record`.
func assertSwiftTestingMacroExpansion(
  _ originalSource: String,
  expandedSource expectedExpandedSource: String,
  diagnostics: [DiagnosticSpec] = [],
  macros: [String: any Macro.Type],
  missingConformances: [TypeSyntax] = ["Reducer"],
  applyFixIts: [String]? = nil,
  fixedSource expectedFixedSource: String? = nil,
  testModuleName: String = "TestModule",
  testFileName: String = "test.swift",
  indentationWidth: Trivia = .spaces(4),
  buildConfiguration: (any BuildConfiguration)? = nil,
  fileID: StaticString = #fileID,
  filePath: StaticString = #filePath,
  line: UInt = #line,
  column: UInt = #column
) {
  // The compiler passes an extension macro the declared conformances that the
  // attached type does not already state; `@InnoFlow` declares `Reducer`.
  // Tests of a feature that spells `: Reducer` out pass an empty list.
  let macroSpecs = macros.reduce(into: [String: MacroSpec]()) { specs, entry in
    specs[entry.key] =
      entry.key == "InnoFlow"
      ? MacroSpec(type: entry.value, conformances: missingConformances)
      : MacroSpec(type: entry.value)
  }
  SwiftSyntaxMacrosGenericTestSupport.assertMacroExpansion(
    originalSource,
    expandedSource: generatedSource(expectedExpandedSource),
    diagnostics: diagnostics,
    macroSpecs: macroSpecs,
    applyFixIts: applyFixIts,
    fixedSource: expectedFixedSource,
    testModuleName: testModuleName,
    testFileName: testFileName,
    indentationWidth: indentationWidth,
    buildConfiguration: buildConfiguration,
    failureHandler: { failure in
      Issue.record(
        Comment(rawValue: failure.message),
        sourceLocation: SourceLocation(
          fileID: failure.location.fileID,
          filePath: failure.location.filePath,
          line: failure.location.line,
          column: failure.location.column
        )
      )
    },
    fileID: fileID,
    filePath: filePath,
    line: line,
    column: column
  )
}
