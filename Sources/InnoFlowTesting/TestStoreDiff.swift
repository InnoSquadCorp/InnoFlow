import Foundation

let defaultStateDiffLineLimit = 12
let testStoreDiffLineLimitEnvironmentKey = "INNOFLOW_TESTSTORE_DIFF_LINE_LIMIT"

func resolveDiffLineLimit(explicit: Int?, environment: [String: String]) -> Int {
  if let explicit {
    if explicit == 0 {
      return 0
    }
    if explicit > 0 {
      return explicit
    }
  }

  if let rawValue = environment[testStoreDiffLineLimitEnvironmentKey],
    let parsed = Int(rawValue)
  {
    if parsed == 0 {
      return 0
    }
    if parsed > 0 {
      return parsed
    }
  }

  return defaultStateDiffLineLimit
}

func renderStateDiff(
  expected: Any,
  actual: Any,
  lineLimit: Int = defaultStateDiffLineLimit
) -> String? {
  guard lineLimit > 0 else { return nil }
  // Collect one line more than the limit to learn whether lines were cut.
  let probe = lineLimit < Int.max ? lineLimit + 1 : lineLimit
  let lines = diffLines(
    expected: expected, actual: actual, path: "", remaining: probe, depth: 0,
    walk: StateDiffWalk())
  guard !lines.isEmpty else { return nil }
  guard lines.count > lineLimit else { return lines.joined(separator: "\n") }
  let mark =
    "… more differences not shown (limit \(lineLimit); raise it with "
    + "TestStore(diffLineLimit:) or \(testStoreDiffLineLimitEnvironmentKey))"
  return (lines.prefix(lineLimit) + [mark]).joined(separator: "\n")
}

private func diffLines(
  expected: Any, actual: Any, path: String, remaining: Int, depth: Int, walk: StateDiffWalk
) -> [String] {
  guard remaining > 0 else { return [] }

  // An object cannot differ from itself, and a state that shares objects, or
  // cycles through them, is walked once per pair of objects and depth instead
  // of once per path.
  if type(of: expected) is AnyObject.Type, type(of: actual) is AnyObject.Type {
    let pair = StateDiffWalk.ObjectPair(
      expected: ObjectIdentifier(expected as AnyObject),
      actual: ObjectIdentifier(actual as AnyObject))
    if pair.expected == pair.actual { return [] }
    return walk.compare(pair, depth: depth, path: path, remaining: remaining) { budget in
      valueDiffLines(
        expected: expected, actual: actual, path: path, remaining: budget, depth: depth,
        walk: walk)
    }
  }
  return valueDiffLines(
    expected: expected, actual: actual, path: path, remaining: remaining, depth: depth,
    walk: walk)
}

private func valueDiffLines(
  expected: Any, actual: Any, path: String, remaining: Int, depth: Int, walk: StateDiffWalk
) -> [String] {
  // Values equal by their own `==` have no difference to show, even when their
  // reflection differs (a storage address, a cache).
  let equality = equalityIfEquatable(expected, actual)
  if equality == true { return [] }

  // `Data` reflects its storage address, not its bytes.
  if let expectedData = expected as? Data, let actualData = actual as? Data {
    return [formatDataDiff(path: path, expected: expectedData, actual: actualData)]
  }

  let lines = structuralDiffLines(
    expected: expected, actual: actual, path: path, remaining: remaining, depth: depth,
    walk: walk)
  guard lines.isEmpty, equality == false else { return lines }
  // `==` says the values differ, but neither their structure nor their
  // descriptions show where: name the path rather than show nothing.
  return [
    formatDiff(
      path: path, expected: String(reflecting: expected), actual: String(reflecting: actual))
      + " (the values differ but render identically)"
  ]
}

private func structuralDiffLines(
  expected: Any, actual: Any, path: String, remaining: Int, depth: Int, walk: StateDiffWalk
) -> [String] {
  let expectedMirror = Mirror(reflecting: expected)
  let actualMirror = Mirror(reflecting: actual)

  guard type(of: expected) == type(of: actual),
    expectedMirror.displayStyle == actualMirror.displayStyle
  else {
    let expectedDescription = String(reflecting: expected)
    let actualDescription = String(reflecting: actual)
    return [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
  }

  let expectedDescription = String(reflecting: expected)
  let actualDescription = String(reflecting: actual)

  // Descriptions can intentionally hide fields (CustomDebugStringConvertible).
  // Compare structural children before using descriptions as a leaf fallback.
  guard depth < 64 else {
    return expectedDescription == actualDescription
      ? [] : [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
  }

  switch expectedMirror.displayStyle {
  case .struct, .tuple, .class:
    let expectedChildren = reflectedChildren(expectedMirror)
    let actualChildren = reflectedChildren(actualMirror)
    guard expectedChildren.count == actualChildren.count,
      expectedChildren.map(\.label) == actualChildren.map(\.label),
      !expectedChildren.isEmpty,
      !(expectedDescription != actualDescription
        && describesPrivateStorage(expected, children: expectedChildren))
    else {
      return expectedDescription == actualDescription
        ? [] : [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
    }

    var lines: [String] = []
    for index in expectedChildren.indices {
      guard lines.count < remaining else { break }
      let label = expectedChildren[index].label ?? actualChildren[index].label ?? "\(index)"
      let childPath = path.isEmpty ? label : "\(path).\(label)"
      lines += diffLines(
        expected: expectedChildren[index].value,
        actual: actualChildren[index].value,
        path: childPath,
        remaining: remaining - lines.count,
        depth: depth + 1,
        walk: walk
      )
    }
    let bounded = Array(lines.prefix(remaining))
    return bounded

  case .set:
    let expectedSetDescription = stableSetDescription(expectedMirror)
    let actualSetDescription = stableSetDescription(actualMirror)
    guard expectedSetDescription != actualSetDescription else {
      return []
    }
    return [formatDiff(path: path, expected: expectedSetDescription, actual: actualSetDescription)]

  case .collection:
    let expectedChildren = Array(expectedMirror.children)
    let actualChildren = Array(actualMirror.children)
    var lines: [String] = []
    for index in 0..<max(expectedChildren.count, actualChildren.count) {
      guard lines.count < remaining else { break }
      let childPath = path.isEmpty ? "[\(index)]" : "\(path)[\(index)]"
      if index >= expectedChildren.count {
        lines.append(
          formatDiff(
            path: childPath, expected: "<missing>",
            actual: String(reflecting: actualChildren[index].value)))
      } else if index >= actualChildren.count {
        lines.append(
          formatDiff(
            path: childPath, expected: String(reflecting: expectedChildren[index].value),
            actual: "<missing>"))
      } else {
        lines += diffLines(
          expected: expectedChildren[index].value, actual: actualChildren[index].value,
          path: childPath, remaining: remaining - lines.count, depth: depth + 1, walk: walk)
      }
    }
    return lines

  case .optional:
    let expectedChildren = Array(expectedMirror.children)
    let actualChildren = Array(actualMirror.children)
    switch (expectedChildren.first, actualChildren.first) {
    case (nil, nil):
      return []
    case (let lhs?, let rhs?):
      return diffLines(
        expected: lhs.value, actual: rhs.value, path: path, remaining: remaining,
        depth: depth + 1, walk: walk)
    default:
      return [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
    }

  case .enum:
    let expectedChildren = Array(expectedMirror.children)
    let actualChildren = Array(actualMirror.children)
    guard expectedChildren.count == actualChildren.count,
      expectedChildren.map(\.label) == actualChildren.map(\.label),
      !expectedChildren.isEmpty
    else {
      return expectedDescription == actualDescription
        ? [] : [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
    }

    var lines: [String] = []
    for index in expectedChildren.indices {
      guard lines.count < remaining else { break }
      let label =
        expectedChildren[index].label ?? actualChildren[index].label ?? "associatedValue\(index)"
      let childPath = path.isEmpty ? label : "\(path).\(label)"
      lines += diffLines(
        expected: expectedChildren[index].value,
        actual: actualChildren[index].value,
        path: childPath,
        remaining: remaining - lines.count,
        depth: depth + 1,
        walk: walk
      )
    }
    let bounded = Array(lines.prefix(remaining))
    return bounded

  case .dictionary:
    let expectedDictionaryDescription = stableDictionaryDescription(expectedMirror)
    let actualDictionaryDescription = stableDictionaryDescription(actualMirror)
    guard expectedDictionaryDescription != actualDictionaryDescription else {
      return []
    }
    return [
      formatDiff(
        path: path,
        expected: expectedDictionaryDescription,
        actual: actualDictionaryDescription
      )
    ]

  default:
    return expectedDescription == actualDescription
      ? [] : [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)]
  }
}

/// The pairs of objects one diff compared. A pair is compared from the
/// shortest path that reaches it so far: a path at least as long, or a cycle
/// back to the pair, adds nothing. A shorter path reaches further before the
/// depth limit, so the pair is compared again from it, and only lines not
/// shown from the pair before are added. A pair is compared at most once per
/// depth, and a difference that several paths reach is shown once.
private final class StateDiffWalk {
  struct ObjectPair: Hashable {
    let expected: ObjectIdentifier
    let actual: ObjectIdentifier
  }

  private struct Comparison {
    /// The depth of the shortest path the pair was compared from.
    var depth: Int
    /// The lines shown from the pair, without the pair's path.
    var shown: Set<String>
  }

  private var comparisons: [ObjectPair: Comparison] = [:]

  /// The lines that `lines` finds for `pair` at `path`, reached at `depth`,
  /// except those shown from the pair before. `lines` receives its line budget.
  func compare(
    _ pair: ObjectPair, depth: Int, path: String, remaining: Int,
    lines: (_ budget: Int) -> [String]
  ) -> [String] {
    var shown: Set<String> = []
    if let earlier = comparisons[pair] {
      guard depth < earlier.depth else { return [] }
      shown = earlier.shown
    }
    // Recorded before comparing, so that a cycle back to the pair stops.
    comparisons[pair] = Comparison(depth: depth, shown: shown)
    // Lines shown before can come again: leave room for them.
    let budget = shown.count > Int.max - remaining ? Int.max : remaining + shown.count
    var fresh: [String] = []
    for line in lines(budget) {
      guard fresh.count < remaining else { break }
      if shown.insert(String(line.dropFirst(path.count))).inserted {
        fresh.append(line)
      }
    }
    comparisons[pair]?.shown = shown
    return fresh
  }
}

/// Whether two values are equal by their own `==`, or `nil` when they are not
/// `Equatable` values of the same type.
private func equalityIfEquatable(_ expected: Any, _ actual: Any) -> Bool? {
  guard let expected = expected as? any Equatable else { return nil }
  return expected.isEqual(toAny: actual)
}

extension Equatable {
  fileprivate func isEqual(toAny other: Any) -> Bool? {
    guard let other = other as? Self else { return nil }
    return self == other
  }
}

/// The stored properties of a value, a class's inherited ones first.
private func reflectedChildren(_ mirror: Mirror) -> [Mirror.Child] {
  var children: [Mirror.Child] = []
  if let superclassMirror = mirror.superclassMirror {
    children += reflectedChildren(superclassMirror)
  }
  children += mirror.children
  return children
}

/// A value that describes itself and keeps every stored property private
/// (`Duration`, `Decimal`): its description is the readable value, and its
/// stored properties are an encoding of it.
private func describesPrivateStorage(_ value: Any, children: [Mirror.Child]) -> Bool {
  guard value is any CustomStringConvertible || value is any CustomDebugStringConvertible else {
    return false
  }
  return children.allSatisfy { $0.label?.hasPrefix("_") == true }
}

private func formatDataDiff(path: String, expected: Data, actual: Data) -> String {
  let expectedBytes = Array(expected)
  let actualBytes = Array(actual)
  let shared = min(expectedBytes.count, actualBytes.count)
  let detail: String
  if let offset = (0..<shared).first(where: { expectedBytes[$0] != actualBytes[$0] }) {
    detail =
      "first difference at offset \(offset): expected 0x\(hexByte(expectedBytes[offset])), "
      + "actual 0x\(hexByte(actualBytes[offset]))"
  } else {
    detail = "the first \(shared) bytes are equal"
  }
  return formatDiff(
    path: path, expected: "\(expectedBytes.count) bytes", actual: "\(actualBytes.count) bytes")
    + " (\(detail))"
}

private func hexByte(_ byte: UInt8) -> String {
  let digits = String(byte, radix: 16)
  return digits.count == 1 ? "0" + digits : digits
}

private func formatDiff(path: String, expected: String, actual: String) -> String {
  let renderedPath = path.isEmpty ? "state" : path
  return "\(renderedPath): expected \(expected), actual \(actual)"
}

private func stableSetDescription(_ mirror: Mirror) -> String {
  let elements = mirror.children
    .map { String(reflecting: $0.value) }
    .sorted()
  return "Set([\(elements.joined(separator: ", "))])"
}

private func stableDictionaryDescription(_ mirror: Mirror) -> String {
  let entries = mirror.children.compactMap { child -> (String, String)? in
    let tupleChildren = Array(Mirror(reflecting: child.value).children)
    guard tupleChildren.count == 2 else { return nil }
    let key = String(reflecting: tupleChildren[0].value)
    let value = String(reflecting: tupleChildren[1].value)
    return (key, value)
  }
  .sorted { lhs, rhs in
    if lhs.0 == rhs.0 {
      return lhs.1 < rhs.1
    }
    return lhs.0 < rhs.0
  }
  .map { key, value in
    "\(key): \(value)"
  }

  return "[\(entries.joined(separator: ", "))]"
}
