// MARK: - DiagnosticAdapterPrivacyTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

/// The OSLog and signpost adapters decide what a capture shows through their
/// opt-in flags (`includeActions`, `includeActionPayload`, ...), rendering a
/// redacted placeholder otherwise. An interpolation without a privacy
/// argument would let OSLog's default redact the value again, so an opted-in
/// payload would never reach a captured trace. A signpost publishes nothing
/// else that 6.1.0 kept private.
@Suite("Diagnostic adapter log privacy", .timeLimit(.minutes(1)))
struct DiagnosticAdapterPrivacyTests {
  private static let adapterFiles = [
    "Sources/InnoFlowCore/StoreInstrumentation.swift",
    "Sources/InnoFlowCore/PhaseMapDiagnostics+Adapters.swift",
    "Sources/InnoFlowCore/PhaseValidationDiagnostics+Adapters.swift",
  ]

  @Test("every value a logger or signpost adapter renders declares its privacy")
  func everyRenderedValueDeclaresPrivacy() throws {
    for file in Self.adapterFiles {
      let source = try String(
        contentsOf: currentInnoFlowPackageRoot().appendingPathComponent(file),
        encoding: .utf8
      )
      for receiver in ["logger.", "signposter."] {
        let values = Self.interpolations(in: source, inCallsOn: receiver)
        #expect(!values.isEmpty, "\(file) renders nothing through \(receiver)")
        for value in values where !value.contains("privacy:") {
          Issue.record("\(file): \(receiver) renders \\(\(value)) without a privacy argument")
        }
      }
    }
  }

  /// What a signpost may publish: a payload the caller opts into, which renders
  /// a redacted placeholder otherwise, and the counters and flags OSLog
  /// published by default in 6.1.0. Everything else a signpost renders stays
  /// private as in 6.1.0: phase values, which can carry associated values,
  /// tokens, error types, drop reasons, sequence numbers rendered as text, and
  /// an error description even when opted into, as the `osLog` adapter keeps it.
  private static let publishedSignpostValues: Set<String> = [
    // Payloads the caller opts into.
    "renderedAction", "actionDescription", "renderedCancellationID",
    "renderedPrevious", "renderedNext", "renderedAllowed",
    // Scalars, which OSLog published by default.
    "event.subscriberCount", "event.enqueuedCount", "event.droppedCount",
    "event.terminatedCount", "event.wasSuppressedByCancellation",
    "event.processedActionCount", "event.pendingActionHighWaterMark",
    "event.storageHighWaterMark", "event.retainedByteEstimate",
    "event.didReleaseExcessCapacity", "event.sequence",
  ]

  @Test("a signpost publishes only opted-in payloads and the scalars 6.1.0 published")
  func signpostsPublishOnlyOptedInPayloadsAndScalars() throws {
    var published: Set<String> = []
    for file in Self.adapterFiles {
      let source = try String(
        contentsOf: currentInnoFlowPackageRoot().appendingPathComponent(file),
        encoding: .utf8
      )
      for value in Self.interpolations(in: source, inCallsOn: "signposter.") {
        guard let separator = value.range(of: ", privacy: ", options: .backwards) else {
          continue
        }
        let expression = String(value[..<separator.lowerBound])
        let privacy = String(value[separator.upperBound...])
        if Self.publishedSignpostValues.contains(expression) {
          published.insert(expression)
          #expect(privacy == ".public", "\(file): a signpost hides \\(\(value))")
        } else {
          #expect(privacy == ".private", "\(file): a signpost publishes \\(\(value))")
        }
      }
    }
    // Control: every allowed value is one an adapter renders.
    #expect(published == Self.publishedSignpostValues)
  }

  /// The interpolations inside the string literals of every call made on
  /// `receiver`, such as `signposter.emitEvent(...)`.
  private static func interpolations(in source: String, inCallsOn receiver: String) -> [String] {
    let bytes = Array(source.utf8)
    let needle = Array(receiver.utf8)
    let (open, close) = (UInt8(ascii: "("), UInt8(ascii: ")"))
    let (quote, backslash) = (UInt8(ascii: "\""), UInt8(ascii: "\\"))
    var values: [String] = []
    var cursor = 0
    while cursor + needle.count <= bytes.count {
      guard Array(bytes[cursor..<(cursor + needle.count)]) == needle else {
        cursor += 1
        continue
      }
      var index = cursor + needle.count
      while index < bytes.count, bytes[index] != open { index += 1 }
      var depth = 0
      var inString = false
      repeat {
        let byte = bytes[index]
        if inString {
          if byte == backslash, bytes[index + 1] == open {
            var end = index + 2
            var nesting = 1
            while nesting > 0 {
              if bytes[end] == open { nesting += 1 } else if bytes[end] == close { nesting -= 1 }
              end += 1
            }
            values.append(String(decoding: bytes[(index + 2)..<(end - 1)], as: UTF8.self))
            index = end
            continue
          }
          if byte == backslash {
            index += 2
            continue
          }
          if byte == quote { inString = false }
        } else if byte == quote {
          inString = true
        } else if byte == open {
          depth += 1
        } else if byte == close {
          depth -= 1
        }
        index += 1
      } while depth > 0 && index < bytes.count
      cursor += needle.count
    }
    return values
  }
}
