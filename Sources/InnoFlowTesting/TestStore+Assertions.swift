import Foundation
package import InnoFlowCore

#if canImport(Testing)
  import Testing
#endif
#if canImport(XCTest)
  import XCTest
#endif

/// The complete user call site, passed as one value through assertion stepping
/// and asynchronous effect origins. This never records a framework call site;
/// where no user call site exists, ``unattributed()`` names the running test.
package struct TestStoreSourceLocation: Sendable {
  package let fileID: StaticString
  package let filePath: StaticString
  package let line: UInt
  package let column: UInt
  #if canImport(Testing)
    /// The running test's declaration, used instead of the static fields when
    /// a failure has no user call site of its own.
    private var runningTestLocation: SourceLocation?
  #endif
  /// Which generated step this location was built for, if any. An
  /// exploration numbers the steps of an attempt and gives each one a
  /// location that carries its number, so it can tell which step a failure
  /// is attributed to, also when an effect the step started reports it
  /// later. It changes nothing a report shows.
  package var generatedStep: Int?

  package init(
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.fileID = fileID
    self.filePath = filePath
    self.line = line
    self.column = column
  }

  /// The location an effect origin was created from, including the running
  /// test an unattributed location names.
  package init(_ origin: EffectOrigin) {
    self.init(
      fileID: origin.fileID, filePath: origin.file, line: origin.line, column: origin.column)
    let carried = origin.attribution as? TestStoreOriginAttribution
    #if canImport(Testing)
      runningTestLocation = carried?.runningTestLocation
    #endif
    generatedStep = carried?.generatedStep
  }

  /// What an effect origin carries beyond the static coordinates, so a
  /// failure of the effect names the same place, and the same generated
  /// step, as this location.
  var originAttribution: (any Sendable)? {
    var carried = TestStoreOriginAttribution(generatedStep: generatedStep)
    #if canImport(Testing)
      carried.runningTestLocation = runningTestLocation
    #endif
    return carried.isEmpty ? nil : carried
  }

  /// The coordinates a report names: the running test for an unattributed
  /// location under Swift Testing, otherwise the static coordinates.
  package var reportedCoordinates: (fileID: String, filePath: String, line: UInt, column: UInt) {
    #if canImport(Testing)
      if let runningTestLocation {
        // Swift 6.2's Swift Testing has the path only as `_filePath`.
        #if compiler(>=6.3)
          let filePath = runningTestLocation.filePath
        #else
          let filePath = runningTestLocation._filePath
        #endif
        return (
          runningTestLocation.fileID, filePath,
          UInt(clamping: runningTestLocation.line), UInt(clamping: runningTestLocation.column)
        )
      }
    #endif
    return (fileID.description, filePath.description, line, column)
  }

  /// A location for a failure that no user call site led to, such as a
  /// scenario step that has no call-site parameters and runs before any
  /// assertion on its store. Swift Testing attributes it to the running test;
  /// XCTest, which exposes no running test location, keeps the static fields.
  package static func unattributed(
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) -> Self {
    var location = Self(fileID: fileID, filePath: filePath, line: line, column: column)
    #if canImport(Testing)
      location.runningTestLocation = Test.current?.sourceLocation
    #endif
    return location
  }

  /// ``unattributed()`` for a store's failure. A task that does not inherit
  /// the test's task-local values (a detached task, a task created in a
  /// callback) cannot observe the running test, so there the location names
  /// the test `owner` was built in: the store passes the location it built at
  /// initialization.
  package static func unattributed(
    ownedBy owner: TestStoreSourceLocation,
    fileID: StaticString = #fileID,
    filePath: StaticString = #filePath,
    line: UInt = #line,
    column: UInt = #column
  ) -> Self {
    var location = unattributed(fileID: fileID, filePath: filePath, line: line, column: column)
    #if canImport(Testing)
      if location.runningTestLocation == nil {
        location.runningTestLocation = owner.runningTestLocation
      }
    #endif
    return location
  }

  #if canImport(Testing)
    /// Where Swift Testing records an issue reported at this location.
    package var testingFileIDAndLine: (fileID: String, line: Int) {
      let location = testingLocation
      return (location.fileID, location.line)
    }

    var testingLocation: SourceLocation {
      if let runningTestLocation { return runningTestLocation }
      return SourceLocation(
        fileID: fileID.description,
        filePath: filePath.description,
        line: Int(clamping: line),
        column: Int(clamping: column)
      )
    }
  #endif
}

/// What a `TestStoreSourceLocation` keeps through an `EffectOrigin` beyond its
/// static coordinates.
private struct TestStoreOriginAttribution: Sendable {
  var generatedStep: Int?
  #if canImport(Testing)
    var runningTestLocation: SourceLocation?
  #endif

  var isEmpty: Bool {
    #if canImport(Testing)
      return generatedStep == nil && runningTestLocation == nil
    #else
      return generatedStep == nil
    #endif
  }
}

extension EffectOrigin {
  init(location: TestStoreSourceLocation) {
    self.init(
      file: location.filePath, line: location.line, fileID: location.fileID,
      column: location.column, attribution: location.originAttribution)
  }
}

/// Carries the owning test framework into contexts that cannot see task-local
/// values.
///
/// An isolated deinitializer runs with task-locals cleared, so `Test.current`
/// is `nil` there even when the store belongs to a Swift Testing test. The
/// store records which framework created it and re-establishes that fact
/// around diagnostics it reports while deinitializing.
package enum TestStoreReportingContext {
  @TaskLocal package static var ownerUsesSwiftTesting = false

  /// Whether a Swift Testing test is running in the current task.
  package static var isSwiftTestingCurrent: Bool {
    #if canImport(Testing)
      return Test.current != nil
    #else
      return false
    #endif
  }

  /// Whether a diagnostic must be recorded as a Swift Testing issue.
  package static var reportsThroughSwiftTesting: Bool {
    isSwiftTestingCurrent || ownerUsesSwiftTesting
  }

  /// `report`, run with the owner its store recorded at initialization.
  ///
  /// A report made where `Test.current` is visible keeps that channel; a
  /// report made where it is not — the deinitializer, a detached task, a task
  /// created in a callback — still reaches the framework that owns the store.
  /// Swift Testing records such an issue without a test, and the run fails.
  package static func bound(
    _ report: @escaping (String, TestStoreSourceLocation) -> Void,
    owner: Bool
  ) -> (String, TestStoreSourceLocation) -> Void {
    { message, location in
      $ownerUsesSwiftTesting.withValue(owner || ownerUsesSwiftTesting) {
        report(message, location)
      }
    }
  }
}

/// Records a test failure through the framework that owns the caller.
///
/// A `TestStore` binds its owner around this call (``TestStoreReportingContext``).
/// The assertion helpers that take no store have no owner to bind, so from a
/// task that does not inherit a Swift Testing test's task-local values their
/// failure goes to XCTest, which a Swift Testing run does not count as one.
func testStoreAssertionFailure(_ message: String, location: TestStoreSourceLocation) {
  #if DEBUG
    let coordinates = location.reportedCoordinates
    print(
      "❌ TestStore Assertion Failed:\n\(message)\nFile: \(coordinates.filePath), Line: \(coordinates.line), Column: \(coordinates.column)"
    )
  #endif
  #if canImport(Testing)
    if TestStoreReportingContext.reportsThroughSwiftTesting {
      Issue.record(
        TestStoreAssertionIssue(message: message), sourceLocation: location.testingLocation)
      return
    }
  #endif
  #if canImport(XCTest)
    XCTFail(message, file: location.filePath, line: location.line)
  #else
    Swift.assertionFailure(message, file: location.filePath, line: location.line)
  #endif
}

func testStoreAssertionWarning(_ message: String, location: TestStoreSourceLocation) {
  // Swift 6.2's Swift Testing has no issue severity, and an issue without one
  // would fail the test, so a warning is printed there.
  #if canImport(Testing) && compiler(>=6.3)
    if TestStoreReportingContext.reportsThroughSwiftTesting {
      Issue.record(
        Comment(rawValue: message), severity: .warning, sourceLocation: location.testingLocation)
      return
    }
  #endif
  let coordinates = location.reportedCoordinates
  print("⚠️ \(coordinates.filePath):\(coordinates.line):\(coordinates.column): \(message)")
}

// Legacy package hooks intentionally lack column information. Public canonical
// assertions always enter the complete-location path above.
func testStoreAssertionFailure(_ message: String, file: StaticString, line: UInt) {
  testStoreAssertionFailure(
    message, location: .init(fileID: file, filePath: file, line: line, column: 1))
}

func testStoreAssertionWarning(_ message: String, file: StaticString, line: UInt) {
  testStoreAssertionWarning(
    message, location: .init(fileID: file, filePath: file, line: line, column: 1))
}

func scopedTestStoreFailureContext(stableID: AnyHashable?) -> String? {
  guard let stableID else { return nil }
  return "Scoped collection element (id: \(String(describing: stableID)))"
}

func scopedTestStoreStateMismatchLabel(stableID: AnyHashable?) -> String {
  guard let failureContext = scopedTestStoreFailureContext(stableID: stableID) else {
    return "Scoped state"
  }
  return "\(failureContext) state"
}

#if canImport(Testing)
  private struct TestStoreAssertionIssue: Error, Sendable, CustomStringConvertible {
    let message: String
    var description: String { message }
  }
#endif
