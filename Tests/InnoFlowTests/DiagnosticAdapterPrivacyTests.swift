// MARK: - DiagnosticAdapterPrivacyTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

/// The OSLog and signpost adapters decide what a capture shows through their
/// opt-in flags (`includeActions`, `includeActionPayload`, ...), rendering a
/// redacted placeholder otherwise. An interpolation without a privacy
/// argument would let OSLog's default redact the value again, so an opted-in
/// payload would never reach a captured trace.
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
