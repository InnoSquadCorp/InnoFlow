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
  let lines = StateDiffWalk.lines(expected: expected, actual: actual, limit: probe)
  guard !lines.isEmpty else { return nil }
  guard lines.count > lineLimit else { return lines.joined(separator: "\n") }
  let mark =
    "… more differences not shown (limit \(lineLimit); raise it with "
    + "TestStore(diffLineLimit:) or \(testStoreDiffLineLimitEnvironmentKey))"
  return (lines.prefix(lineLimit) + [mark]).joined(separator: "\n")
}

/// One diff of two states, walked depth first.
///
/// The walk keeps the values it is inside on a stack of its own instead of
/// recursing: a recursive walk takes a stack frame per level of the state, and
/// in a sanitizer build those frames overflow the 512 KiB stack of a secondary
/// thread long before the depth limit.
///
/// A state that shares objects, or cycles through them, is walked once per
/// pair of objects and depth instead of once per path. A pair is compared from
/// the shortest path that reaches it so far: a path at least as long, or a
/// cycle back to the pair, adds nothing. A shorter path reaches further before
/// the depth limit, so the pair is compared again from it, and only lines about
/// children of the pair that no line was shown about before are added: a
/// difference that several paths reach is shown once. A child is told apart by
/// the positions the walk takes from the pair to it, not by its line, so
/// children with the same label are separate differences.
private struct StateDiffWalk {
  private struct ObjectPair: Hashable {
    let expected: ObjectIdentifier
    let actual: ObjectIdentifier
  }

  private struct PairRecord {
    /// The depth of the shortest path the pair was compared from.
    var depth: Int
    /// Where the lines shown from the pair are, from the pair.
    var shown: Set<[Int]>
    /// Whether comparing the pair found a difference, shown or not.
    var found: Bool
    var isOpen = true
  }

  /// A comparison of an object pair that has not ended.
  private struct PairVisit {
    let pair: ObjectPair
    /// How many lines the pair may add.
    let remaining: Int
    var shown: Set<[Int]>
  }

  /// A line of the diff and the value it is about.
  private struct Line {
    let text: String
    /// The positions of the children the walk took from the root to the value.
    let location: [Int]
  }

  /// The children of two values that the walk compares one by one.
  private struct Children {
    enum Kind {
      /// Stored properties, compared by label.
      case properties
      /// Associated values, compared by label.
      case associatedValues
      /// Elements, compared by position; an extra one is shown as missing.
      case elements
      /// The value an optional wraps, compared at the optional's path.
      case wrapped
    }

    let kind: Kind
    let expected: [Mirror.Child]
    let actual: [Mirror.Child]

    var count: Int { kind == .elements ? max(expected.count, actual.count) : expected.count }
  }

  /// A value the walk is inside: its children are being compared.
  private struct OpenValue {
    /// The index of the value's first line.
    let start: Int
    /// How many lines the comparison of the value may find.
    let budget: Int
    let path: String
    /// The positions of the children the walk took from the root to the value.
    let location: [Int]
    /// The values, when their own `==` says they differ.
    let differing: (expected: Any, actual: Any)?
    let pair: PairVisit?
    var children: Children?
    var next = 0
    /// Whether comparing the value's children found a difference, even one
    /// whose line was shown before.
    var found = false
    /// A wrapper on the way back to a pair still being compared must
    /// leave any fallback to that pair, after all its fields were visited.
    var suppressFallback = false
  }

  /// What comparing two values finds before their children are compared.
  private enum Expansion {
    case lines([String])
    case children(Children)
  }

  /// The lines found so far, in the order the walk reaches them.
  private var lines: [Line] = []
  private var open: [OpenValue] = []
  private var records: [ObjectPair: PairRecord] = [:]

  /// At most `limit` lines that tell `expected` and `actual` apart.
  static func lines(expected: Any, actual: Any, limit: Int) -> [String] {
    var walk = StateDiffWalk()
    walk.enter(expected: expected, actual: actual, path: "", location: [], remaining: limit)
    while !walk.open.isEmpty {
      walk.step()
    }
    return walk.lines.map(\.text)
  }

  /// Starts comparing two values at `path`, which may add `remaining` lines.
  private mutating func enter(
    expected: Any, actual: Any, path: String, location: [Int], remaining: Int
  ) {
    guard remaining > 0 else { return }
    var budget = remaining
    var visit: PairVisit?
    if type(of: expected) is AnyObject.Type, type(of: actual) is AnyObject.Type {
      let pair = ObjectPair(
        expected: ObjectIdentifier(expected as AnyObject),
        actual: ObjectIdentifier(actual as AnyObject))
      // An object cannot differ from itself.
      if pair.expected == pair.actual { return }
      var shown: Set<[Int]> = []
      var found = false
      if let earlier = records[pair] {
        guard location.count < earlier.depth else {
          // What comparing the pair found is a difference of the value that
          // reaches it here too.
          if earlier.isOpen {
            // Only optionals wrapping the back reference duplicate the
            // pair's difference. An enclosing object can differ on its own.
            for index in open.indices.reversed() {
              guard case .wrapped? = open[index].children?.kind else { break }
              open[index].suppressFallback = true
            }
          }
          if earlier.found { noteFoundDifference() }
          return
        }
        shown = earlier.shown
        found = earlier.found
      }
      // Recorded before comparing, so that a cycle back to the pair stops.
      records[pair] = PairRecord(depth: location.count, shown: shown, found: found)
      // Lines shown before can come again: leave room for them.
      budget = shown.count > Int.max - remaining ? Int.max : remaining + shown.count
      visit = PairVisit(pair: pair, remaining: remaining, shown: shown)
    }

    // Values equal by their own `==` have no difference to show, even when
    // their reflection differs (a storage address, a cache).
    let equality = equalityIfEquatable(expected, actual)
    var value = OpenValue(
      start: lines.count, budget: budget, path: path, location: location,
      differing: equality == false ? (expected, actual) : nil, pair: visit)
    let expansion =
      equality == true
      ? .lines([])
      : Self.expand(expected: expected, actual: actual, path: path, depth: location.count)
    switch expansion {
    case .lines(let found):
      lines += found.map { Line(text: $0, location: location) }
      close(value)
    case .children(let children):
      value.children = children
      open.append(value)
    }
  }

  /// Compares the next child of the innermost open value, or closes it.
  private mutating func step() {
    let index = open.count - 1
    let value = open[index]
    let found = lines.count - value.start
    guard let children = value.children, value.next < children.count, found < value.budget
    else {
      open.removeLast()
      close(value)
      return
    }
    let child = value.next
    open[index].next += 1
    let remaining = value.budget - found
    let location = value.location + [child]
    switch children.kind {
    case .properties, .associatedValues:
      let label =
        children.expected[child].label ?? children.actual[child].label
        ?? (children.kind == .properties ? "\(child)" : "associatedValue\(child)")
      enter(
        expected: children.expected[child].value, actual: children.actual[child].value,
        path: value.path.isEmpty ? label : "\(value.path).\(label)", location: location,
        remaining: remaining)
    case .elements:
      let path = value.path.isEmpty ? "[\(child)]" : "\(value.path)[\(child)]"
      if child >= children.expected.count {
        lines.append(
          Line(
            text: formatDiff(
              path: path, expected: "<missing>",
              actual: String(reflecting: children.actual[child].value)),
            location: location))
      } else if child >= children.actual.count {
        lines.append(
          Line(
            text: formatDiff(
              path: path, expected: String(reflecting: children.expected[child].value),
              actual: "<missing>"),
            location: location))
      } else {
        enter(
          expected: children.expected[child].value, actual: children.actual[child].value,
          path: path, location: location, remaining: remaining)
      }
    case .wrapped:
      enter(
        expected: children.expected[child].value, actual: children.actual[child].value,
        path: value.path, location: location, remaining: remaining)
    }
  }

  /// Ends the comparison of `value`, whose lines are the last ones found.
  private mutating func close(_ value: OpenValue) {
    var found = value.found || lines.count > value.start
    if lines.count - value.start > value.budget {
      lines.removeSubrange((value.start + value.budget)...)
    }
    // `==` says the values differ, but their structure does not show where:
    // name the path with both descriptions rather than show nothing, and say
    // so when the descriptions read the same too.
    if !found, !value.suppressFallback, let differing = value.differing {
      let expected = fallbackDescription(differing.expected)
      let actual = fallbackDescription(differing.actual)
      lines.append(
        Line(
          text: formatDiff(path: value.path, expected: expected, actual: actual)
            + (expected == actual ? " (the values differ but render identically)" : ""),
          location: value.location))
      found = true
    }
    if var visit = value.pair {
      // Keep only the lines about children no line was shown about before.
      var kept: [Line] = []
      for line in lines[value.start...] {
        guard kept.count < visit.remaining else { break }
        if visit.shown.insert(Array(line.location.dropFirst(value.location.count))).inserted {
          kept.append(line)
        }
      }
      lines.replaceSubrange(value.start..., with: kept)
      records[visit.pair]?.shown = visit.shown
      records[visit.pair]?.isOpen = false
      if found { records[visit.pair]?.found = true }
    }
    if found { noteFoundDifference() }
  }

  /// Notes that the innermost open value has a difference, shown or not.
  private mutating func noteFoundDifference() {
    guard !open.isEmpty else { return }
    open[open.count - 1].found = true
  }

  /// What comparing two values unequal by `==`, or not `Equatable`, finds
  /// before their children are compared.
  private static func expand(expected: Any, actual: Any, path: String, depth: Int) -> Expansion {
    // A bindable field reflects the children of the value it stores, so the
    // checks by type below would not see that value: compare the stored
    // values themselves.
    if let expectedField = expected as? any BindableStorage,
      let actualField = actual as? any BindableStorage
    {
      return expand(
        expected: expectedField.storedValue, actual: actualField.storedValue, path: path,
        depth: depth)
    }

    // `Data` reflects its storage address, not its bytes.
    if let expectedData = expected as? Data, let actualData = actual as? Data {
      return .lines([formatDataDiff(path: path, expected: expectedData, actual: actualData)])
    }

    let expectedMirror = Mirror(reflecting: expected)
    let actualMirror = Mirror(reflecting: actual)

    guard type(of: expected) == type(of: actual),
      expectedMirror.displayStyle == actualMirror.displayStyle
    else {
      return .lines([
        formatDiff(
          path: path, expected: String(reflecting: expected), actual: String(reflecting: actual))
      ])
    }

    let unordered =
      expectedMirror.displayStyle == .set || expectedMirror.displayStyle == .dictionary
    let expectedDescription =
      unordered ? fallbackDescription(expected) : String(reflecting: expected)
    let actualDescription = unordered ? fallbackDescription(actual) : String(reflecting: actual)
    let descriptions: Expansion = .lines(
      expectedDescription == actualDescription
        ? [] : [formatDiff(path: path, expected: expectedDescription, actual: actualDescription)])

    // Descriptions can intentionally hide fields (CustomDebugStringConvertible).
    // Compare structural children before using descriptions as a leaf fallback.
    guard depth < 64 else { return descriptions }

    switch expectedMirror.displayStyle {
    case .struct, .tuple, .class:
      let expectedChildren = reflectedChildren(expectedMirror)
      let actualChildren = reflectedChildren(actualMirror)
      guard expectedChildren.count == actualChildren.count,
        expectedChildren.map(\.label) == actualChildren.map(\.label),
        !expectedChildren.isEmpty,
        !(expectedDescription != actualDescription
          && describesPrivateStorage(expected, children: expectedChildren))
      else { return descriptions }
      return .children(
        Children(kind: .properties, expected: expectedChildren, actual: actualChildren))

    case .collection:
      return .children(
        Children(
          kind: .elements, expected: Array(expectedMirror.children),
          actual: Array(actualMirror.children)))

    case .optional:
      let expectedChildren = Array(expectedMirror.children)
      let actualChildren = Array(actualMirror.children)
      switch (expectedChildren.isEmpty, actualChildren.isEmpty) {
      case (true, true):
        return .lines([])
      case (false, false):
        // A custom mirror can give an optional style more than one child:
        // an optional wraps one value.
        return .children(
          Children(
            kind: .wrapped, expected: Array(expectedChildren.prefix(1)),
            actual: Array(actualChildren.prefix(1))))
      default:
        return .lines([
          formatDiff(path: path, expected: expectedDescription, actual: actualDescription)
        ])
      }

    case .enum:
      let expectedChildren = Array(expectedMirror.children)
      let actualChildren = Array(actualMirror.children)
      guard expectedChildren.count == actualChildren.count,
        expectedChildren.map(\.label) == actualChildren.map(\.label),
        !expectedChildren.isEmpty
      else { return descriptions }
      return .children(
        Children(kind: .associatedValues, expected: expectedChildren, actual: actualChildren))

    default:
      return descriptions
    }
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

/// Only expand native containers. Custom mirrors may point back to
/// themselves, and a custom description may intentionally hide fields.
private protocol DiffContainer {}
extension Array: DiffContainer {}
extension Set: DiffContainer {}
extension Dictionary: DiffContainer {}
extension Optional: DiffContainer {}

/// Render unordered collections from the inside out, including when an
/// array or optional separates two of them. Keep sorting independent of
/// iteration order without recursing on the thread stack.
private func fallbackDescription(_ value: Any) -> String {
  enum Step {
    case describe(Any)
    case join(Mirror.DisplayStyle, Int)
  }
  guard value is any DiffContainer else { return String(reflecting: value) }
  var steps: [Step] = [.describe(value)]
  var parts: [String] = []
  while let step = steps.popLast() {
    switch step {
    case .describe(let item):
      guard item is any DiffContainer else {
        parts.append(String(reflecting: item))
        continue
      }
      let mirror = Mirror(reflecting: item)
      guard let style = mirror.displayStyle else {
        parts.append(String(reflecting: item))
        continue
      }
      steps.append(.join(style, parts.count))
      for child in mirror.children.reversed() {
        if style == .dictionary {
          for field in Mirror(reflecting: child.value).children.reversed() {
            steps.append(.describe(field.value))
          }
        } else {
          steps.append(.describe(child.value))
        }
      }
    case .join(let style, let start):
      let children = parts[start...]
      let text: String
      switch style {
      case .dictionary:
        var pairs: [(String, String)] = []
        for index in stride(from: start, to: parts.count, by: 2) {
          pairs.append((parts[index], parts[index + 1]))
        }
        pairs.sort { lhs, rhs in
          lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        let entries = pairs.map { "\($0.0): \($0.1)" }
        text = entries.isEmpty ? "[:]" : "[\(entries.joined(separator: ", "))]"
      case .set:
        text = "Set([\(children.sorted().joined(separator: ", "))])"
      case .optional:
        text = children.first.map { "Optional(\($0))" } ?? "nil"
      default:
        text = "[\(children.joined(separator: ", "))]"
      }
      parts.replaceSubrange(start..., with: [text])
    }
  }
  return parts[0]
}
