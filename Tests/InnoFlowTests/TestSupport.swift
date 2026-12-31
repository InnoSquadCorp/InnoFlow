// MARK: - TestSupport.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore
@testable import InnoFlowTesting

// MARK: - Compile Contract Helpers
struct TypecheckResult {
  let status: Int32
  let output: String
}

extension TypecheckResult {
  var normalizedOutput: String {
    output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct CapturedProcessResult: Sendable {
  let terminationStatus: Int32
  let stdout: String
  let stderr: String
}

#if os(macOS)
  let hostProcessTestsSupported = true
#else
  let hostProcessTestsSupported = false
#endif

enum CapturedProcessError: Error {
  case unsupportedPlatform
}

func runCapturedProcess(
  executableURL: URL,
  arguments: [String],
  environment: [String: String] = [:],
  currentDirectoryURL: URL? = nil
) throws -> CapturedProcessResult {
  // Tests consume output only after exit. Regular files avoid pipe backpressure
  // and the end-of-file races of callback-based pipe draining.
  let captureDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("innoflow-process-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(
    at: captureDirectory,
    withIntermediateDirectories: true
  )
  defer { try? FileManager.default.removeItem(at: captureDirectory) }

  let stdoutURL = captureDirectory.appendingPathComponent("stdout")
  let stderrURL = captureDirectory.appendingPathComponent("stderr")
  try Data().write(to: stdoutURL)
  try Data().write(to: stderrURL)

  let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
  let stderrHandle = try FileHandle(forWritingTo: stderrURL)
  var captureHandlesAreClosed = false
  defer {
    if !captureHandlesAreClosed {
      try? stdoutHandle.close()
      try? stderrHandle.close()
    }
  }

  #if os(macOS)
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectoryURL
    process.standardOutput = stdoutHandle
    process.standardError = stderrHandle

    if !environment.isEmpty {
      var mergedEnvironment = ProcessInfo.processInfo.environment
      for (key, value) in environment {
        mergedEnvironment[key] = value
      }
      process.environment = mergedEnvironment
    }

    try process.run()
    process.waitUntilExit()

    try stdoutHandle.close()
    try stderrHandle.close()
    captureHandlesAreClosed = true

    return CapturedProcessResult(
      terminationStatus: process.terminationStatus,
      stdout: String(decoding: try Data(contentsOf: stdoutURL), as: UTF8.self),
      stderr: String(decoding: try Data(contentsOf: stderrURL), as: UTF8.self)
    )
  #else
    throw CapturedProcessError.unsupportedPlatform
  #endif
}

enum CompileContractError: Error, CustomStringConvertible {
  case moduleNotFound(attemptedPaths: [String])

  var description: String {
    switch self {
    case .moduleNotFound(let attemptedPaths):
      let formattedPaths =
        attemptedPaths
        .map { "- \($0)" }
        .joined(separator: "\n")
      return """
        Failed to locate InnoFlow.swiftmodule.
        Attempted search locations:
        \(formattedPaths)
        """
    }
  }
}

func findBuiltModuleDirectory(
  named moduleName: String,
  in packageRoot: URL,
  configuration: String? = nil,
  additionalSearchRoots: [URL] = []
) throws -> URL {
  let fileManager = FileManager.default
  let buildDirectory = packageRoot.appendingPathComponent(".build", isDirectory: true)
  var attemptedPaths: [String] = []

  func appendCandidate(_ url: URL) {
    attemptedPaths.append(url.path)
    attemptedPaths.append(url.appendingPathComponent("Modules", isDirectory: true).path)
    attemptedPaths.append(url.appendingPathComponent("Modules-tool", isDirectory: true).path)
    attemptedPaths.append(url.appendingPathComponent("debug", isDirectory: true).path)
    attemptedPaths.append(url.appendingPathComponent("release", isDirectory: true).path)
  }

  func appendCandidateAndAncestors(from url: URL, limit: Int = 8) {
    var current = url
    for _ in 0..<limit {
      appendCandidate(current)
      let parent = current.deletingLastPathComponent()
      if parent.path == current.path { break }
      current = parent
    }
  }

  for root in additionalSearchRoots {
    appendCandidateAndAncestors(from: root)
  }
  // SwiftPM can launch this test bundle through swiftpm-testing-helper, in
  // which case Bundle.main/argv[0] point at the helper rather than the
  // current toolchain's built test product. A type in this module resolves
  // the loaded test bundle itself and keeps its sibling Modules first.
  appendCandidateAndAncestors(from: Bundle(for: TestBundleLocationToken.self).bundleURL)
  if let executableURL = Bundle.main.executableURL {
    appendCandidateAndAncestors(from: executableURL.deletingLastPathComponent())
  }
  if let executablePath = CommandLine.arguments.first, !executablePath.isEmpty {
    appendCandidateAndAncestors(
      from: URL(fileURLWithPath: executablePath).deletingLastPathComponent()
    )
  }
  appendCandidate(packageRoot)
  appendCandidate(buildDirectory)
  appendCandidate(buildDirectory.appendingPathComponent("arm64-apple-macosx", isDirectory: true))
  appendCandidate(buildDirectory.appendingPathComponent("x86_64-apple-macosx", isDirectory: true))

  if let buildChildren = try? fileManager.contentsOfDirectory(
    at: buildDirectory,
    includingPropertiesForKeys: [.isDirectoryKey],
    options: [.skipsHiddenFiles]
  ) {
    for child in buildChildren {
      appendCandidate(child)
    }
  }

  var seenPaths: Set<String> = []
  let orderedAttemptedPaths = attemptedPaths.filter { seenPaths.insert($0).inserted }
  attemptedPaths = orderedAttemptedPaths

  func containsModule(at directory: URL) -> Bool {
    let moduleURL = directory.appendingPathComponent("\(moduleName).swiftmodule")
    return fileManager.fileExists(atPath: moduleURL.path)
  }

  for attemptedPath in orderedAttemptedPaths {
    if let configuration,
      !URL(fileURLWithPath: attemptedPath).pathComponents.contains(configuration)
    {
      continue
    }

    let directory = URL(fileURLWithPath: attemptedPath, isDirectory: true)
    if containsModule(at: directory) {
      return directory
    }
  }

  guard
    let enumerator = fileManager.enumerator(
      at: buildDirectory,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
  else {
    throw CompileContractError.moduleNotFound(attemptedPaths: attemptedPaths)
  }

  var hostMatches: [(directory: URL, modificationDate: Date)] = []
  for case let fileURL as URL in enumerator
  where fileURL.lastPathComponent == "\(moduleName).swiftmodule" {
    if let configuration,
      !fileURL.path.contains("/\(configuration)/")
    {
      continue
    }
    let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey])
    if values?.isDirectory == true {
      let slices = (try? fileManager.contentsOfDirectory(atPath: fileURL.path)) ?? []
      let supportsHost = slices.contains {
        $0.hasSuffix(".swiftmodule") && $0.contains("-apple-macos")
          && !$0.contains("-apple-ios-macabi")
      }
      if !supportsHost { continue }
    } else {
      let pathComponents = fileURL.pathComponents
      let supportsHost = pathComponents.contains {
        $0.contains("apple-macosx") || $0 == "debug" || $0 == "release"
      }
      if !supportsHost { continue }
    }
    let resourceValues = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
    let modificationDate = resourceValues?.contentModificationDate ?? .distantPast
    hostMatches.append((fileURL.deletingLastPathComponent(), modificationDate))
  }

  if let newest = hostMatches.max(by: { $0.modificationDate < $1.modificationDate }) {
    return newest.directory
  }

  throw CompileContractError.moduleNotFound(attemptedPaths: attemptedPaths)
}

private final class TestBundleLocationToken {}

func findBuiltInnoFlowModuleDirectory(
  in packageRoot: URL,
  configuration: String? = nil
) throws -> URL {
  try findBuiltModuleDirectory(
    named: "InnoFlow",
    in: packageRoot,
    configuration: configuration
  )
}

func typecheckSource(
  _ source: String,
  moduleDirectory: URL
) throws -> TypecheckResult {
  let temporaryDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

  let sourceFile = temporaryDirectory.appendingPathComponent("CompileContract.swift")
  try source.write(to: sourceFile, atomically: true, encoding: .utf8)

  let compilerLookup = try runCapturedProcess(
    executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
    arguments: ["--find", "swiftc"]
  )
  var compilerArguments = [
    "swiftc",
    "-typecheck",
    sourceFile.path,
    "-I",
    moduleDirectory.path,
  ]
  if compilerLookup.terminationStatus == 0 {
    let compilerPath = compilerLookup.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let toolchainUsr = URL(fileURLWithPath: compilerPath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let testingModules = toolchainUsr.appendingPathComponent(
      "lib/swift/macosx/testing", isDirectory: true
    )
    if FileManager.default.fileExists(
      atPath: testingModules.appendingPathComponent("Testing.swiftmodule").path
    ) {
      compilerArguments += ["-I", testingModules.path]
    }
  }
  // Swift Testing is provided as a developer framework on some Xcode
  // toolchains. A direct swiftc invocation does not inherit SwiftPM's
  // framework search path, so importing InnoFlowTesting can otherwise fail
  // while resolving its transitive _Testing_Foundation module.
  let platformLookup = try runCapturedProcess(
    executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
    arguments: ["--sdk", "macosx", "--show-sdk-platform-path"]
  )
  if platformLookup.terminationStatus == 0 {
    let platformPath = platformLookup.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let testingFrameworks = URL(fileURLWithPath: platformPath)
      .appendingPathComponent("Developer/Library/Frameworks", isDirectory: true)
    if FileManager.default.fileExists(
      atPath: testingFrameworks.appendingPathComponent("_Testing_Foundation.framework").path
    ) {
      compilerArguments += ["-F", testingFrameworks.path]
    }
  }
  let result = try runCapturedProcess(
    executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
    arguments: compilerArguments
  )

  return TypecheckResult(
    status: result.terminationStatus,
    output: result.stdout + "\n" + result.stderr
  )
}

struct ProcessResult {
  let status: Int32
  let output: String
}

extension ProcessResult {
  var normalizedOutput: String {
    output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

enum StaleScopedStoreScenario: String {
  case parentReleased = "parent-released"
  case parentReleasedSend = "parent-released-send"
  case collectionEntryRemovedSend = "collection-entry-removed-send"
  case selectedParentReleased = "selected-parent-released"
  case selectedDynamicMemberParentReleased = "selected-dynamic-member-parent-released"
  case selectedDynamicMemberSourceInactive = "selected-dynamic-member-source-inactive"
  case collectionEntryRemovedRead = "collection-entry-removed-read"
  case collectionEntryRemovedAfterReadValueChange =
    "collection-entry-removed-after-read-value-change"
  case collectionEntryRemovedAfterUnreadValueChange =
    "collection-entry-removed-after-unread-value-change"
  case collectionEntryRemovedAfterOptionalRead = "collection-entry-removed-after-optional-read"
  case collectionEntryRemovedAfterReadRequireAlive =
    "collection-entry-removed-after-read-require-alive"
  case selectedDynamicMemberSourceRemovedAfterViewRead =
    "selected-dynamic-member-source-removed-after-view-read"
  case selectedDynamicMemberSourceRemovedAfterOptionalRead =
    "selected-dynamic-member-source-removed-after-optional-read"
  case selectedRequireAliveSourceRemovedAfterViewRead =
    "selected-require-alive-source-removed-after-view-read"
  case selectedDynamicMemberViewedRowReleased = "selected-dynamic-member-viewed-row-released"
  case selectedDynamicMemberViewedRowDropped = "selected-dynamic-member-viewed-row-dropped"
  case selectedDynamicMemberUnviewedRowDropped = "selected-dynamic-member-unviewed-row-dropped"
  case selectedDynamicMemberViewedRowStoreReleased =
    "selected-dynamic-member-viewed-row-store-released"
}

enum StaleScopeHarnessError: Error, CustomStringConvertible {
  case objectFilesNotFound(buildDirectory: String)
  case compileFailed(output: String)

  var description: String {
    switch self {
    case .objectFilesNotFound(let buildDirectory):
      return "Failed to locate compiled InnoFlow object files in \(buildDirectory)"
    case .compileFailed(let output):
      return "Failed to compile stale scope harness.\n\(output)"
    }
  }
}

func currentInnoFlowPackageRoot() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
}

func findBuiltObjectFiles(
  for targetName: String,
  in packageRoot: URL,
  configuration: String? = nil
) throws -> [URL] {
  let buildDirectory = packageRoot.appendingPathComponent(".build", isDirectory: true)
  guard
    let enumerator = FileManager.default.enumerator(
      at: buildDirectory,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
  else {
    throw StaleScopeHarnessError.objectFilesNotFound(buildDirectory: buildDirectory.path)
  }

  let objectFiles =
    (enumerator.compactMap { $0 as? URL })
    .filter {
      $0.pathExtension == "o"
        && $0.deletingLastPathComponent().lastPathComponent == "\(targetName).build"
        && (configuration == nil || $0.path.contains("/\(configuration!)/"))
    }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

  guard !objectFiles.isEmpty else {
    throw StaleScopeHarnessError.objectFilesNotFound(buildDirectory: buildDirectory.path)
  }

  return objectFiles
}

func findBuiltInnoFlowObjectFiles(
  in packageRoot: URL,
  configuration: String? = nil
) throws -> [URL] {
  try findBuiltObjectFiles(
    for: "InnoFlow",
    in: packageRoot,
    configuration: configuration
  )
}

func runProcess(
  executableURL: URL,
  arguments: [String],
  environment: [String: String] = [:],
  currentDirectoryURL: URL? = nil
) throws -> ProcessResult {
  let result = try runCapturedProcess(
    executableURL: executableURL,
    arguments: arguments,
    environment: environment,
    currentDirectoryURL: currentDirectoryURL
  )

  return ProcessResult(
    status: result.terminationStatus,
    output: result.stdout + "\n" + result.stderr
  )
}

// Compiler inputs are stable during a test run; this cache never survives it.
// Register normal-exit cleanup because process-wide Swift globals are not
// guaranteed to be deinitialized when the test runner exits.
private let compiledContractHarnesses: CompiledHarnessCache = {
  let cache = CompiledHarnessCache()
  atexit { compiledContractHarnesses.removeAll() }
  return cache
}()

private func compiledContractHarness(
  name: String,
  source: String,
  optimization: String,
  compileFailure: (String) -> any Error
) throws -> URL {
  let sourcePaths = try innoFlowCoreSourcePaths(in: currentInnoFlowPackageRoot())
  let arguments = ["swiftc", optimization, "-parse-as-library", "-package-name", "InnoFlow"]
  let environment = ProcessInfo.processInfo.environment
  let key = CompiledHarnessCache.Key(
    name: name,
    source: source,
    compilerArguments: arguments,
    inputSources: try sourcePaths.map {
      .init(path: $0, contents: try Data(contentsOf: URL(fileURLWithPath: $0)))
    },
    toolchainEnvironment: ["DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT"].map {
      "\($0)=\(environment[$0] ?? "")"
    }
  )
  return try compiledContractHarnesses.executable(for: key) { sourceFile, executable in
    // Keep source-built, explicitly optimized probes independent of the outer
    // swift test configuration. Linking arbitrary .build objects previously
    // mixed debug and release artifacts and produced duplicate symbols.
    let result = try runProcess(
      executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
      arguments: arguments + [sourceFile.path] + sourcePaths + ["-o", executable.path]
    )
    guard result.status == 0 else {
      throw compileFailure(result.normalizedOutput)
    }
  }
}

func runStaleScopedStoreHarness(
  scenario: StaleScopedStoreScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "StaleScopeProbe",
    source: staleScopedStoreHarnessSource,
    optimization: "-Onone",
    compileFailure: { StaleScopeHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_STALE_SCOPE_SCENARIO": scenario.rawValue]
  )
}

enum ConditionalReducerReleaseScenario: String {
  case ifLetAbsentState = "iflet-absent-state"
  case ifCaseLetMismatchedState = "ifcase-mismatched-state"
}

enum StaleScopedStoreReleaseScenario: String {
  case parentReleased = "parent-released"
  case collectionEntryRemoved = "collection-entry-removed"
  case selectedParentReleased = "selected-parent-released"
  case scopedRequireAliveParentReleased = "scoped-require-alive-parent-released"
  case scopedRequireAliveCollectionEntryRemoved =
    "scoped-require-alive-collection-entry-removed"
}

func runStaleScopedStoreReleaseHarness(
  scenario: StaleScopedStoreReleaseScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "StaleScopeReleaseProbe",
    source: staleScopedStoreReleaseHarnessSource,
    optimization: "-O",
    compileFailure: { StaleScopeHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_STALE_SCOPE_RELEASE_SCENARIO": scenario.rawValue]
  )
}

enum PhaseMapCrashScenario: String {
  case directMutationCrash = "direct-mutation-crash"
  case undeclaredTargetCrash = "undeclared-target-crash"
}

enum PhaseMapReleaseScenario: String {
  case directMutationRestore = "direct-mutation-restore"
  case undeclaredTargetNoOp = "undeclared-target-noop"
}

enum ConditionalReducerHarnessError: Error, CustomStringConvertible {
  case compileFailed(output: String)

  var description: String {
    switch self {
    case .compileFailed(let output):
      return "Failed to compile conditional reducer release harness.\n\(output)"
    }
  }
}

enum PhaseMapHarnessError: Error, CustomStringConvertible {
  case compileFailed(output: String)

  var description: String {
    switch self {
    case .compileFailed(let output):
      return "Failed to compile PhaseMap harness.\n\(output)"
    }
  }
}

func runConditionalReducerReleaseHarness(
  scenario: ConditionalReducerReleaseScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "ConditionalReducerProbe",
    source: conditionalReducerReleaseHarnessSource,
    optimization: "-O",
    compileFailure: { ConditionalReducerHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_CONDITIONAL_REDUCER_SCENARIO": scenario.rawValue]
  )
}

func innoFlowCoreSourcePaths(in packageRoot: URL) throws -> [String] {
  try FileManager.default
    .contentsOfDirectory(
      at: packageRoot.appendingPathComponent("Sources/InnoFlowCore", isDirectory: true),
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )
    .filter { $0.pathExtension == "swift" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    .map(\.path)
}

func runPhaseMapCrashHarness(
  scenario: PhaseMapCrashScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "PhaseMapCrashProbe",
    source: phaseMapCrashHarnessSource,
    optimization: "-Onone",
    compileFailure: { PhaseMapHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_PHASEMAP_CRASH_SCENARIO": scenario.rawValue]
  )
}

func runPhaseMapReleaseHarness(
  scenario: PhaseMapReleaseScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "PhaseMapReleaseProbe",
    source: phaseMapReleaseHarnessSource,
    optimization: "-O",
    compileFailure: { PhaseMapHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_PHASEMAP_RELEASE_SCENARIO": scenario.rawValue]
  )
}

enum IdentifiedArrayModifyScenario: String {
  case keepsID = "modify-keeps-id"
  case changesID = "modify-changes-id"
}

enum IdentifiedArrayModifyHarnessError: Error, CustomStringConvertible {
  case compileFailed(output: String)

  var description: String {
    switch self {
    case .compileFailed(let output):
      return "Failed to compile IdentifiedArray modify harness.\n\(output)"
    }
  }
}

/// Runs `IdentifiedArray.modify(id:_:)` in an optimized subprocess, where
/// only a `precondition` (not an assertion) still stops the program.
func runIdentifiedArrayModifyHarness(
  scenario: IdentifiedArrayModifyScenario
) throws -> ProcessResult {
  let executableURL = try compiledContractHarness(
    name: "IdentifiedArrayModifyProbe",
    source: identifiedArrayModifyHarnessSource,
    optimization: "-O",
    compileFailure: { IdentifiedArrayModifyHarnessError.compileFailed(output: $0) }
  )

  return try runProcess(
    executableURL: executableURL,
    arguments: [],
    environment: ["INNOFLOW_IDENTIFIED_ARRAY_MODIFY_SCENARIO": scenario.rawValue]
  )
}

private let identifiedArrayModifyHarnessSource = #"""
  import Foundation

  struct ModifiedRow: Sendable {
    var id: Int
    var title: String
  }

  @main
  struct IdentifiedArrayModifyProbe {
    static func main() {
      var rows = IdentifiedArray<Int, ModifiedRow>(
        uniqueElements: [ModifiedRow(id: 1, title: "a"), ModifiedRow(id: 2, title: "b")],
        id: { $0.id }
      )
      switch ProcessInfo.processInfo.environment["INNOFLOW_IDENTIFIED_ARRAY_MODIFY_SCENARIO"] {
      case "modify-keeps-id":
        let length = rows.modify(id: 2) { row -> Int in
          row.title += "!"
          return row.title.count
        }
        guard length == 2, rows[id: 2]?.title == "b!", rows.ids == [1, 2] else {
          print("unexpected result")
          Foundation.exit(1)
        }
        print("ok")
      case "modify-changes-id":
        rows.modify(id: 2) { $0.id = 3 }
        print("survived: \(rows.ids)")
      default:
        print("unknown scenario")
        Foundation.exit(2)
      }
    }
  }
  """#

private let conditionalReducerReleaseHarnessSource = #"""
  import Foundation
  import os

  struct ReleaseIfLetFeature: Reducer {
    struct ChildState: Equatable, Sendable {
      var count = 0
    }

    struct State: Equatable, Sendable {
      var child: ChildState?
      var untouched = 7
    }

    enum Action: Equatable, Sendable {
      case child(ChildAction)

      static let childCasePath = CasePath<Self, ChildAction>(
        embed: Action.child,
        extract: { action in
          guard case .child(let childAction) = action else { return nil }
          return childAction
        }
      )
    }

    enum ChildAction: Equatable, Sendable {
      case increment
    }

    struct ChildReducer: Reducer {
      func reduce(into state: inout ChildState, action: ChildAction) -> EffectTask<ChildAction> {
        switch action {
        case .increment:
          state.count += 1
          return .none
        }
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      CombineReducers<State, Action, Never> {
        Reduce { _, _ in .none }
        IfLet(
          state: \.child,
          action: Action.childCasePath,
          reducer: ChildReducer()
        )
      }
      .reduce(into: &state, action: action)
    }
  }

  struct ReleaseIfCaseLetFeature: Reducer {
    struct ChildState: Equatable, Sendable {
      var count = 0
    }

    enum State: Equatable, Sendable {
      case idle
      case child(ChildState)
    }

    enum Action: Equatable, Sendable {
      case child(ChildAction)

      static let childCasePath = CasePath<Self, ChildAction>(
        embed: Action.child,
        extract: { action in
          guard case .child(let childAction) = action else { return nil }
          return childAction
        }
      )
    }

    enum ChildAction: Equatable, Sendable {
      case increment
    }

    static let childStateCasePath = CasePath<State, ChildState>(
      embed: State.child,
      extract: { state in
        guard case .child(let childState) = state else { return nil }
        return childState
      }
    )

    struct ChildReducer: Reducer {
      func reduce(into state: inout ChildState, action: ChildAction) -> EffectTask<ChildAction> {
        switch action {
        case .increment:
          state.count += 1
          return .none
        }
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      CombineReducers<State, Action, Never> {
        Reduce { _, _ in .none }
        IfCaseLet(
          state: Self.childStateCasePath,
          action: Action.childCasePath,
          reducer: ChildReducer()
        )
      }
      .reduce(into: &state, action: action)
    }
  }

  final class DropRecorder: Sendable {
    private let storage = OSAllocatedUnfairLock<[String]>(initialState: [])
    var events: [String] {
      storage.withLock { $0 }
    }
    func record(_ event: String) {
      storage.withLock { $0.append(event) }
    }
  }

  @main
  struct ConditionalReducerProbe {
    @MainActor
    static func main() async {
      switch ProcessInfo.processInfo.environment["INNOFLOW_CONDITIONAL_REDUCER_SCENARIO"] {
      case "iflet-absent-state":
        let recorder = DropRecorder()
        let instrumentation = StoreInstrumentation<ReleaseIfLetFeature.Action>(
          didDropAction: { event in
            recorder.record("drop:\(event.reason)")
          }
        )
        let store = Store(
          reducer: ReleaseIfLetFeature(),
          initialState: .init(child: nil, untouched: 7),
          instrumentation: instrumentation
        )
        store.send(.child(.increment))
        for _ in 0..<256 {
          if recorder.events.contains("drop:missingChildState") { break }
          await Task.yield()
        }
        guard store.state == .init(child: nil, untouched: 7) else {
          fputs("IfLet mutated state unexpectedly\n", stderr)
          Foundation.exit(1)
        }
        guard recorder.events.contains("drop:missingChildState") else {
          fputs(
            "Expected didDropAction with .missingChildState, got \(recorder.events)\n",
            stderr)
          Foundation.exit(1)
        }
        print("ok")

      case "ifcase-mismatched-state":
        let recorder = DropRecorder()
        let instrumentation = StoreInstrumentation<ReleaseIfCaseLetFeature.Action>(
          didDropAction: { event in
            recorder.record("drop:\(event.reason)")
          }
        )
        let store = Store(
          reducer: ReleaseIfCaseLetFeature(),
          initialState: .idle,
          instrumentation: instrumentation
        )
        store.send(.child(.increment))
        for _ in 0..<256 {
          if recorder.events.contains("drop:missingChildState") { break }
          await Task.yield()
        }
        guard store.state == .idle else {
          fputs("IfCaseLet mutated state unexpectedly\n", stderr)
          Foundation.exit(1)
        }
        guard recorder.events.contains("drop:missingChildState") else {
          fputs(
            "Expected didDropAction with .missingChildState, got \(recorder.events)\n",
            stderr)
          Foundation.exit(1)
        }
        print("ok")

      default:
        fputs("Unknown conditional reducer scenario\n", stderr)
        Foundation.exit(2)
      }
    }
  }
  """#

private let staleScopedStoreHarnessSource = #"""
  import Foundation
  import os

  struct ParentReleasedFeature: Reducer {
    struct Child: Equatable, Sendable {
      var value = 1
    }

    struct State: Equatable, Sendable {
      var child = Child()
    }

    enum Action: Equatable, Sendable {
      case child(ChildAction)

      static let childCasePath = CasePath<Self, ChildAction>(
        embed: Action.child,
        extract: { action in
          guard case .child(let childAction) = action else { return nil }
          return childAction
        }
      )
    }

    enum ChildAction: Equatable, Sendable {
      case noop
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      .none
    }
  }

  struct CollectionRemovedFeature: Reducer {
    struct Todo: Identifiable, Equatable, Sendable {
      let id: UUID
      var title: String
    }

    struct State: Equatable, Sendable {
      var todos: [Todo] = [
        Todo(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, title: "One")
      ]
      var routedActions: [String] = []
    }

    enum Action: Equatable, Sendable {
      case todo(id: UUID, action: TodoAction)
      case remove(id: UUID)

      static let todoActionPath = CollectionActionPath<Self, UUID, TodoAction>(
        embed: Action.todo(id:action:),
        extract: { action in
          guard case let .todo(id, childAction) = action else { return nil }
          return (id, childAction)
        }
      )
    }

    enum TodoAction: Equatable, Sendable {
      case rename(String)
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      switch action {
      case .todo(let id, .rename(let title)):
        state.routedActions.append("todo:\(id)")
        guard let index = state.todos.firstIndex(where: { $0.id == id }) else {
          return .none
        }
        state.todos[index].title = title
        return .none

      case .remove(let id):
        state.todos.removeAll { $0.id == id }
        return .none
      }
    }
  }

  /// The drops a store reported, in order.
  final class DropLog: Sendable {
    private let storage = OSAllocatedUnfairLock<[String]>(initialState: [])

    func append(_ reason: ActionDropReason, _ action: CollectionRemovedFeature.Action?) {
      let entry = "\(reason) \(action.map { "\($0)" } ?? "nil")"
      storage.withLock { $0.append(entry) }
    }

    var entries: [String] {
      storage.withLock { $0 }
    }
  }

  @main
  struct StaleScopeProbe {
    @MainActor
    static func main() {
      switch ProcessInfo.processInfo.environment["INNOFLOW_STALE_SCOPE_SCENARIO"] {
      case "parent-released":
        let scoped:
          ScopedStore<ParentReleasedFeature, ParentReleasedFeature.Child, ParentReleasedFeature.ChildAction> =
            {
              let store = Store(reducer: ParentReleasedFeature(), initialState: .init())
              return store.scope(state: \.child, action: ParentReleasedFeature.Action.childCasePath)
            }()
        _ = scoped.state.value

      case "parent-released-send":
        let scoped:
          ScopedStore<ParentReleasedFeature, ParentReleasedFeature.Child, ParentReleasedFeature.ChildAction> =
            {
              let store = Store(reducer: ParentReleasedFeature(), initialState: .init())
              return store.scope(state: \.child, action: ParentReleasedFeature.Action.childCasePath)
            }()
        scoped.send(.noop)

      case "collection-entry-removed-send":
        // SwiftUI runs a removed row's onDisappear and a control's binding
        // setter after the removal: the send is dropped and reported.
        let drops = DropLog()
        let store = Store(
          reducer: CollectionRemovedFeature(),
          initialState: .init(),
          instrumentation: StoreInstrumentation(didDropAction: { event in
            drops.append(event.reason, event.action)
          })
        )
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.remove(id: targetID))
        let task = row.send(.rename("Updated"))
        guard task.isFinished, store.state.routedActions.isEmpty,
          drops.entries == [
            "missingChildState \(CollectionRemovedFeature.Action.todo(id: targetID, action: .rename("Updated")))"
          ]
        else {
          print("unexpected send through a removed row: \(drops.entries) \(store.state)")
          Foundation.exit(1)
        }
        print("ok")

      case "selected-parent-released":
        let selected: SelectedStore<Int> = {
          let store = Store(reducer: ParentReleasedFeature(), initialState: .init())
          return store.select(\.child.value)
        }()
        // requireAlive() crashes loudly (precondition) once the parent
        // store is released — the new contract after the legacy `value`
        // cached-fallback accessor was removed.
        _ = selected.requireAlive()

      case "selected-dynamic-member-parent-released":
        let selected: SelectedStore<ParentReleasedFeature.Child> = {
          let store = Store(reducer: ParentReleasedFeature(), initialState: .init())
          return store.select(\.child)
        }()
        // Dynamic-member reads keep a debug assertion for stale ownership,
        // while optimized builds use the cached snapshot for observer races.
        _ = selected[dynamicMember: \.value]

      case "selected-dynamic-member-source-inactive":
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        let selectedTitle = row.select(\.title)
        store.send(.remove(id: targetID))
        _ = selectedTitle[dynamicMember: \.count]

      case "collection-entry-removed-read":
        // Nothing read the row before its removal: it had no view readers,
        // so the read is a stale read.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.remove(id: targetID))
        _ = row.title

      case "collection-entry-removed-after-read-value-change":
        // A view read the row before its removal, so from then on its reads
        // get the last snapshot, as when SwiftUI evaluates a body that read
        // the row after dropping it.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.todo(id: targetID, action: .rename("Updated")))
        _ = row.title
        store.send(.remove(id: targetID))
        for _ in 0..<3 {
          guard row.title == "Updated", row.state.title == "Updated", !row.isAlive else {
            print("unexpected removed row \(row.title) alive=\(row.isAlive)")
            Foundation.exit(1)
          }
        }
        print("ok")

      case "collection-entry-removed-after-unread-value-change":
        // A value change notified the row, but nothing read the row before
        // its removal: it had no view readers, so the read is a stale read.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.todo(id: targetID, action: .rename("Updated")))
        store.send(.remove(id: targetID))
        _ = row.title

      case "collection-entry-removed-after-optional-read":
        // `optionalState` reads the row without making it a view reader's
        // row: it reports the removal itself, so a later state read is a
        // stale read.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        guard row.optionalState != nil else {
          print("unexpected missing row")
          Foundation.exit(1)
        }
        store.send(.remove(id: targetID))
        _ = row.title

      case "collection-entry-removed-after-read-require-alive":
        // A row that views read still traps on `requireAlive()`.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        _ = row.title
        store.send(.remove(id: targetID))
        _ = row.requireAlive()

      case "selected-dynamic-member-source-removed-after-view-read":
        // A view read the row through a selection created on it, or read the
        // row itself, before its removal: from then on every selection
        // created on the row, also one created after the removal, answers
        // dynamic-member reads with its last value, as when SwiftUI evaluates
        // a body that read the row after dropping it.
        for readsThroughSelection in [true, false] {
          let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
          let targetID = store.state.todos[0].id
          let row = store.scope(
            collection: \.todos,
            action: CollectionRemovedFeature.Action.todoActionPath
          )[0]
          let held = row.select(\.title)
          if readsThroughSelection {
            _ = held[dynamicMember: \.count]
          } else {
            _ = row.title
          }
          store.send(.todo(id: targetID, action: .rename("Updated")))
          store.send(.remove(id: targetID))
          let created: [SelectedStore<String>] = [
            row.select(\.title),
            row.select(dependingOn: \.title) { $0 },
            row.select(dependingOnAll: \.id, \.title) { _, title in title },
            row.select { $0.title },
            row.select(memoize: true) { $0.title },
            row.select(id: "title") { $0.title },
          ]
          for selection in [held] + created {
            guard selection[dynamicMember: \.self] == "Updated", selection.optionalValue == nil,
              !selection.isAlive
            else {
              print("unexpected selection of a removed row \(selection[dynamicMember: \.self])")
              Foundation.exit(1)
            }
          }
          guard row.title == "Updated" else {
            print("unexpected removed row \(row.title)")
            Foundation.exit(1)
          }
        }
        print("ok")

      case "selected-dynamic-member-source-removed-after-optional-read":
        // `optionalValue`, `isAlive` and `requireAlive()` read a selection
        // without making its row a view reader's row: a later dynamic-member
        // read is a stale read.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        let selectedTitle = row.select(\.title)
        guard selectedTitle.optionalValue == "One", selectedTitle.isAlive,
          selectedTitle.requireAlive() == "One"
        else {
          print("unexpected missing selection")
          Foundation.exit(1)
        }
        store.send(.remove(id: targetID))
        _ = selectedTitle[dynamicMember: \.count]

      case "selected-require-alive-source-removed-after-view-read":
        // A selection that views read still traps on `requireAlive()`.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: CollectionRemovedFeature.Action.todoActionPath
        )[0]
        let selectedTitle = row.select(\.title)
        _ = selectedTitle[dynamicMember: \.count]
        store.send(.remove(id: targetID))
        _ = selectedTitle.requireAlive()

      case "selected-dynamic-member-viewed-row-dropped":
        // The store drops a row with its element. A view that held only a
        // selection created on the row, and read it, can be evaluated once
        // more after that: while the store is alive the read gets the last
        // value, although the row object is gone.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let selectedTitle: SelectedStore<String> = {
          let targetID = store.state.todos[0].id
          let row = store.scope(
            collection: \.todos,
            action: CollectionRemovedFeature.Action.todoActionPath
          )[0]
          let selectedTitle = row.select(\.title)
          _ = selectedTitle[dynamicMember: \.count]
          store.send(.todo(id: targetID, action: .rename("Updated")))
          store.send(.remove(id: targetID))
          return selectedTitle
        }()
        guard selectedTitle[dynamicMember: \.self] == "Updated",
          selectedTitle.optionalValue == nil, !selectedTitle.isAlive
        else {
          print("unexpected read of a selection whose row was dropped")
          Foundation.exit(1)
        }
        withExtendedLifetime(store) {}
        print("ok")

      case "selected-dynamic-member-unviewed-row-dropped":
        // The same row without a view read before its removal keeps the
        // diagnostic, as the row's own state read does.
        let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
        let selectedTitle: SelectedStore<String> = {
          let targetID = store.state.todos[0].id
          let row = store.scope(
            collection: \.todos,
            action: CollectionRemovedFeature.Action.todoActionPath
          )[0]
          let selectedTitle = row.select(\.title)
          guard selectedTitle.optionalValue == "One" else {
            print("unexpected missing selection")
            Foundation.exit(1)
          }
          store.send(.remove(id: targetID))
          return selectedTitle
        }()
        withExtendedLifetime(store) {
          _ = selectedTitle[dynamicMember: \.count]
        }

      case "selected-dynamic-member-viewed-row-released":
        // Once the row's store is released with it, the parent-released
        // diagnostic applies, whatever read the row before.
        let selectedTitle: SelectedStore<String> = {
          let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
          let targetID = store.state.todos[0].id
          let row = store.scope(
            collection: \.todos,
            action: CollectionRemovedFeature.Action.todoActionPath
          )[0]
          let selectedTitle = row.select(\.title)
          _ = selectedTitle[dynamicMember: \.count]
          store.send(.remove(id: targetID))
          return selectedTitle
        }()
        _ = selectedTitle[dynamicMember: \.count]

      case "selected-dynamic-member-viewed-row-store-released":
        // A removed row that views read keeps the diagnostic for its
        // selections once its parent store is released, as its own state
        // read does.
        let (row, selectedTitle) = {
          () -> (
            ScopedStore<
              CollectionRemovedFeature, CollectionRemovedFeature.Todo,
              CollectionRemovedFeature.TodoAction
            >,
            SelectedStore<String>
          ) in
          let store = Store(reducer: CollectionRemovedFeature(), initialState: .init())
          let targetID = store.state.todos[0].id
          let row = store.scope(
            collection: \.todos,
            action: CollectionRemovedFeature.Action.todoActionPath
          )[0]
          let selectedTitle = row.select(\.title)
          _ = selectedTitle[dynamicMember: \.count]
          store.send(.remove(id: targetID))
          return (row, selectedTitle)
        }()
        withExtendedLifetime(row) {
          _ = selectedTitle[dynamicMember: \.count]
        }

      default:
        fatalError("Unknown stale scope scenario")
      }
    }
  }
  """#

private let phaseMapCrashHarnessSource = #"""
  import Foundation

  struct CrashPhaseMutationFeature: Reducer {
    struct State: Equatable, Sendable {
      enum Phase: Hashable, Sendable {
        case idle
        case loading
        case loaded
      }

      var phase: Phase = .idle
      var values: [Int] = []
    }

    enum Action: Equatable, Sendable {
      case load
      case loaded([Int])
    }

    static let loadedCasePath = CasePath<Action, [Int]>(
      embed: Action.loaded,
      extract: { action in
        guard case .loaded(let payload) = action else { return nil }
        return payload
      }
    )

    static let phaseMap = PhaseMap(\State.phase) {
      From(.idle) {
        On(Action.load, to: .loading)
      }
      From(.loading) {
        On(Self.loadedCasePath, to: .loaded)
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      let map: PhaseMap<State, Action, State.Phase> = Self.phaseMap

      return Reduce<State, Action, Never> { state, action in
        switch action {
        case .load:
          state.phase = .loaded
          return .none
        case .loaded(let values):
          state.values = values
          return .none
        }
      }
      .phaseMap(map)
      .reduce(into: &state, action: action)
    }
  }

  struct CrashInvalidTargetFeature: Reducer {
    struct State: Equatable, Sendable {
      enum Phase: Hashable, Sendable {
        case failed
        case idle
        case loaded
        case unexpected
      }

      var phase: Phase = .failed
      var log: [String] = []
    }

    enum Action: Equatable, Sendable {
      case attemptRecover(Bool)
    }

    static let attemptRecoverCasePath = CasePath<Action, Bool>(
      embed: Action.attemptRecover,
      extract: { action in
        guard case .attemptRecover(let payload) = action else { return nil }
        return payload
      }
    )

    static let phaseMap = PhaseMap(\State.phase) {
      From(.failed) {
        On(Self.attemptRecoverCasePath, targets: [.idle, .loaded]) { _, shouldRecover in
          shouldRecover ? .unexpected : nil
        }
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      let map: PhaseMap<State, Action, State.Phase> = Self.phaseMap

      return Reduce<State, Action, Never> { state, action in
        switch action {
        case .attemptRecover(let shouldRecover):
          state.log.append(shouldRecover ? "recover" : "skip")
          return .none
        }
      }
      .phaseMap(map)
      .reduce(into: &state, action: action)
    }
  }

  @main
  struct PhaseMapCrashProbe {
    @MainActor
    static func main() {
      switch ProcessInfo.processInfo.environment["INNOFLOW_PHASEMAP_CRASH_SCENARIO"] {
      case "direct-mutation-crash":
        let store = Store(reducer: CrashPhaseMutationFeature(), initialState: .init())
        store.send(.load)

      case "undeclared-target-crash":
        let store = Store(reducer: CrashInvalidTargetFeature(), initialState: .init())
        store.send(.attemptRecover(true))

      default:
        fputs("Unknown PhaseMap crash scenario\n", stderr)
        Foundation.exit(2)
      }
    }
  }
  """#

private let phaseMapReleaseHarnessSource = #"""
  import Foundation

  struct ReleasePhaseMutationFeature: Reducer {
    struct State: Equatable, Sendable {
      enum Phase: Hashable, Sendable {
        case idle
        case loading
        case loaded
      }

      var phase: Phase = .idle
      var values: [Int] = []
    }

    enum Action: Equatable, Sendable {
      case load
      case loaded([Int])
    }

    static let loadedCasePath = CasePath<Action, [Int]>(
      embed: Action.loaded,
      extract: { action in
        guard case .loaded(let payload) = action else { return nil }
        return payload
      }
    )

    static let phaseMap = PhaseMap(\State.phase) {
      From(.idle) {
        On(Action.load, to: .loading)
      }
      From(.loading) {
        On(Self.loadedCasePath, to: .loaded)
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      let map: PhaseMap<State, Action, State.Phase> = Self.phaseMap

      return Reduce<State, Action, Never> { state, action in
        switch action {
        case .load:
          state.phase = .loaded
          return .none
        case .loaded(let values):
          state.phase = .idle
          state.values = values
          return .none
        }
      }
      .phaseMap(map)
      .reduce(into: &state, action: action)
    }
  }

  struct ReleaseInvalidTargetFeature: Reducer {
    struct State: Equatable, Sendable {
      enum Phase: Hashable, Sendable {
        case failed
        case idle
        case loaded
        case unexpected
      }

      var phase: Phase = .failed
      var log: [String] = []
    }

    enum Action: Equatable, Sendable {
      case attemptRecover(Bool)
    }

    static let attemptRecoverCasePath = CasePath<Action, Bool>(
      embed: Action.attemptRecover,
      extract: { action in
        guard case .attemptRecover(let payload) = action else { return nil }
        return payload
      }
    )

    static let phaseMap = PhaseMap(\State.phase) {
      From(.failed) {
        On(Self.attemptRecoverCasePath, targets: [.idle, .loaded]) { _, shouldRecover in
          shouldRecover ? .unexpected : nil
        }
      }
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      let map: PhaseMap<State, Action, State.Phase> = Self.phaseMap

      return Reduce<State, Action, Never> { state, action in
        switch action {
        case .attemptRecover(let shouldRecover):
          state.log.append(shouldRecover ? "recover" : "skip")
          return .none
        }
      }
      .phaseMap(map)
      .reduce(into: &state, action: action)
    }
  }

  @main
  struct PhaseMapReleaseProbe {
    @MainActor
    static func main() {
      switch ProcessInfo.processInfo.environment["INNOFLOW_PHASEMAP_RELEASE_SCENARIO"] {
      case "direct-mutation-restore":
        let store = Store(reducer: ReleasePhaseMutationFeature(), initialState: .init())
        store.send(.load)
        guard store.state.phase == .loading else {
          fputs("Expected load to restore the previous phase and apply the declared loading transition\n", stderr)
          Foundation.exit(1)
        }

        store.send(.loaded([1, 2, 3]))
        // The base reducer sets `phase=.idle` (illegal) AND `values=[1,2,3]`
        // in the same call. The illegal phase mutation forces an atomic
        // full-state revert, which intentionally drops the `values` write
        // because we cannot distinguish legitimate mutations from those
        // coupled to the illegal phase transition. After revert, the
        // PhaseMap rule fires the declared `.loaded` transition.
        guard store.state.phase == .loaded, store.state.values == [] else {
          fputs("Expected atomic revert to drop the coupled values write and then transition to .loaded\n", stderr)
          Foundation.exit(1)
        }
        print("ok")

      case "undeclared-target-noop":
        let store = Store(reducer: ReleaseInvalidTargetFeature(), initialState: .init())
        store.send(.attemptRecover(true))
        guard store.state.phase == .failed, store.state.log == ["recover"] else {
          fputs("Expected undeclared dynamic target to keep the previous phase while preserving reducer work\n", stderr)
          Foundation.exit(1)
        }

        store.send(.attemptRecover(false))
        guard store.state.phase == .failed, store.state.log == ["recover", "skip"] else {
          fputs("Expected nil guard result to keep the previous phase and append reducer work\n", stderr)
          Foundation.exit(1)
        }
        print("ok")

      default:
        fputs("Unknown PhaseMap release scenario\n", stderr)
        Foundation.exit(2)
      }
    }
  }
  """#

private let staleScopedStoreReleaseHarnessSource = #"""
  import Foundation

  struct ReleaseParentReleasedFeature: Reducer {
    struct Child: Equatable, Sendable {
      var value = 42
    }

    struct State: Equatable, Sendable {
      var child = Child()
    }

    enum Action: Equatable, Sendable {
      case child(ChildAction)

      static let childCasePath = CasePath<Self, ChildAction>(
        embed: Action.child,
        extract: { action in
          guard case .child(let childAction) = action else { return nil }
          return childAction
        }
      )
    }

    enum ChildAction: Equatable, Sendable {
      case noop
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      .none
    }
  }

  struct ReleaseCollectionRemovedFeature: Reducer {
    struct Todo: Identifiable, Equatable, Sendable {
      let id: UUID
      var title: String
    }

    struct State: Equatable, Sendable {
      var todos: [Todo] = [
        Todo(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, title: "One")
      ]
      var routedActions: [String] = []
    }

    enum Action: Equatable, Sendable {
      case todo(id: UUID, action: TodoAction)
      case remove(id: UUID)

      static let todoActionPath = CollectionActionPath<Self, UUID, TodoAction>(
        embed: Action.todo(id:action:),
        extract: { action in
          guard case let .todo(id, childAction) = action else { return nil }
          return (id, childAction)
        }
      )
    }

    enum TodoAction: Equatable, Sendable {
      case rename(String)
    }

    func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
      switch action {
      case .todo(let id, .rename(let title)):
        state.routedActions.append("todo:\(id)")
        guard let index = state.todos.firstIndex(where: { $0.id == id }) else {
          return .none
        }
        state.todos[index].title = title
        return .none

      case .remove(let id):
        state.todos.removeAll { $0.id == id }
        return .none
      }
    }
  }

  @main
  struct StaleScopeReleaseProbe {
    @MainActor
    static func main() {
      switch ProcessInfo.processInfo.environment["INNOFLOW_STALE_SCOPE_RELEASE_SCENARIO"] {
      case "parent-released":
        let scoped:
          ScopedStore<
            ReleaseParentReleasedFeature,
            ReleaseParentReleasedFeature.Child,
            ReleaseParentReleasedFeature.ChildAction
          > = {
            let store = Store(
              reducer: ReleaseParentReleasedFeature(), initialState: .init())
            return store.scope(
              state: \.child,
              action: ReleaseParentReleasedFeature.Action.childCasePath
            )
          }()
        // Parent store is now released. Release builds must return the
        // cached child state instead of aborting the process.
        let cached = scoped.state
        guard cached.value == 42 else {
          fputs("Expected cached ScopedStore value 42, got \(cached.value)\n", stderr)
          Foundation.exit(1)
        }
        // Sending after parent release must be a silent no-op.
        scoped.send(.noop)
        print("ok")

      case "collection-entry-removed":
        let store = Store(
          reducer: ReleaseCollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: ReleaseCollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.remove(id: targetID))
        // Both read and write after the entry is removed must tolerate the
        // lifecycle race without aborting.
        row.send(.rename("Updated"))
        let cached = row.state
        guard cached.id == targetID, cached.title == "One" else {
          fputs("Expected cached removed row state, got \(cached)\n", stderr)
          Foundation.exit(1)
        }
        guard store.state.todos.isEmpty, store.state.routedActions.isEmpty else {
          fputs("Expected stale row send to be a no-op, got \(store.state)\n", stderr)
          Foundation.exit(1)
        }
        print("ok")

      case "selected-parent-released":
        let selected: SelectedStore<ReleaseParentReleasedFeature.Child> = {
          let store = Store(
            reducer: ReleaseParentReleasedFeature(), initialState: .init())
          return store.select(\.child)
        }()
        // The removed `value` property is not restored: lifecycle-aware reads
        // use `optionalValue`, while observer-facing dynamic-member reads keep
        // the optimized cached-snapshot fallback.
        guard selected.isAlive == false else {
          fputs("Expected selected.isAlive == false after parent release\n", stderr)
          Foundation.exit(1)
        }
        guard selected.optionalValue == nil else {
          fputs(
            "Expected selected.optionalValue == nil after parent release, got \(String(describing: selected.optionalValue))\n",
            stderr)
          Foundation.exit(1)
        }
        guard selected[dynamicMember: \.value] == 42 else {
          fputs("Expected cached SelectedStore dynamic-member value 42\n", stderr)
          Foundation.exit(1)
        }

        let collectionStore = Store(
          reducer: ReleaseCollectionRemovedFeature(), initialState: .init())
        let targetID = collectionStore.state.todos[0].id
        let row = collectionStore.scope(
          collection: \.todos,
          action: ReleaseCollectionRemovedFeature.Action.todoActionPath
        )[0]
        let selectedTitle = row.select(\.title)
        collectionStore.send(.remove(id: targetID))
        guard selectedTitle.optionalValue == nil else {
          fputs("Expected removed-row selection to expose nil optionalValue\n", stderr)
          Foundation.exit(1)
        }
        guard selectedTitle[dynamicMember: \.count] == 3 else {
          fputs("Expected cached removed-row title count 3\n", stderr)
          Foundation.exit(1)
        }
        print("ok")

      case "scoped-require-alive-parent-released":
        let scoped:
          ScopedStore<
            ReleaseParentReleasedFeature,
            ReleaseParentReleasedFeature.Child,
            ReleaseParentReleasedFeature.ChildAction
          > = {
            let store = Store(
              reducer: ReleaseParentReleasedFeature(), initialState: .init())
            return store.scope(
              state: \.child,
              action: ReleaseParentReleasedFeature.Action.childCasePath
            )
          }()
        _ = scoped.requireAlive()

      case "scoped-require-alive-collection-entry-removed":
        let store = Store(
          reducer: ReleaseCollectionRemovedFeature(), initialState: .init())
        let targetID = store.state.todos[0].id
        let row = store.scope(
          collection: \.todos,
          action: ReleaseCollectionRemovedFeature.Action.todoActionPath
        )[0]
        store.send(.remove(id: targetID))
        _ = row.requireAlive()

      default:
        fputs("Unknown stale scope release scenario\n", stderr)
        Foundation.exit(2)
      }
    }
  }
  """#
