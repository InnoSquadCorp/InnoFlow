#!/usr/bin/env python3
"""Static complements to executable Testing/dispatch/FlowScope contracts."""
from pathlib import Path
import re
import sys

root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
failures = []
for path in (root / 'Sources/InnoFlowTesting').glob('*.swift'):
    source = path.read_text()
    for match in re.finditer(r'public\s+(?:(?:static|convenience)\s+)?(?:func\s+[^\n(]+|init)\(', source):
        start = source.index('(', match.start())
        depth = 0
        end = start
        for end in range(start, len(source)):
            if source[end] == '(':
                depth += 1
            elif source[end] == ')':
                depth -= 1
                if depth == 0:
                    break
        parameters = source[start:end]
        if 'fileID: StaticString' in parameters:
            for name, default in [('fileID', '#fileID'), ('filePath', '#filePath'), ('line', '#line'), ('column', '#column')]:
                if not re.search(r'\b' + name + r':\s*(?:StaticString|UInt)\s*=\s*' + default + r'\b', parameters):
                    failures.append(f'{path.name}: canonical location lacks {name} caller default')
        if re.search(r'\bfile:\s*StaticString\s*=', parameters):
            failures.append(f'{path.name}: legacy file overload must require explicit file to avoid ambiguity')

assertions = (root / 'Sources/InnoFlowTesting/TestStore+Assertions.swift').read_text()
if assertions.count('if TestStoreReportingContext.reportsThroughSwiftTesting') != 2:
    failures.append('Both failure and warning routing must inspect the owning test framework')
for contract in [
    'return Test.current != nil',
    'isSwiftTestingCurrent || ownerUsesSwiftTesting',
    '@TaskLocal package static var ownerUsesSwiftTesting = false',
    '$ownerUsesSwiftTesting.withValue(owner || ownerUsesSwiftTesting)',
    'sourceLocation: location.testingLocation',
    'XCTFail(message, file: location.filePath, line: location.line)',
]:
    if contract not in assertions:
        failures.append('Testing/XCTest reporting contract missing: ' + contract)
# An isolated deinitializer, and a task that does not inherit the test's
# task-locals, cannot see `Test.current`, so the store must record its owning
# framework at initialization and bind every reporter to it.
test_store = (root / 'Sources/InnoFlowTesting/TestStore.swift').read_text()
for contract in [
    'package let ownerUsesSwiftTesting = TestStoreReportingContext.isSwiftTestingCurrent',
    'TestStoreReportingContext.bound(issueReporterStorage, owner: ownerUsesSwiftTesting)',
    'TestStoreReportingContext.bound(warningReporterStorage, owner: ownerUsesSwiftTesting)',
]:
    if contract not in test_store:
        failures.append('TestStore deinit reporting contract missing: ' + contract)
scope = (root / 'Sources/InnoFlowCore/FlowScope.swift').read_text()
if re.search(r'\b(?:public|package|internal)\s+init\(', scope):
    failures.append('FlowScope construction must remain private to its lexical owner file')
if 'fileprivate init()' not in scope and 'private init()' not in scope:
    failures.append('FlowScope must explicitly restrict its initializer')
selection = (root / 'Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift').read_text()
if re.search(r'Task\.sleep\(for:\s*\.milliseconds\(20\)\)', selection):
    failures.append('Selection fixtures must await dispatch completion instead of fixed 20ms sleeps')
runtime = (root / 'Tests/InnoFlowTestingTests/StoreEffectRuntimeTests.swift').read_text()
combinator = runtime.split('func storeCombinatorComposition()', 1)[-1].split('\n  @Test', 1)[0]
if 'Task.sleep' in combinator or 'waitForNowReads' not in combinator or 'waitForSleepRegistrations' not in combinator:
    failures.append('Combinator fixture must synchronize clock reads and sleeper registration')
scenario = (root / 'Sources/InnoFlowTesting/TestStoreScenario.swift').read_text()
if re.search(r'onceSleepersReach count:\s*Int\?\s*=|onceSleepersReach count:\s*Int\s*=', scenario):
    failures.append('Scenario clock advance must require an explicit sleeper threshold')
# A clock step shares the store's one deadline and reports an unmet threshold;
# it must not fall back to the clock's own wait deadline or swallow the error.
if 'timeout: store.effectTimeout' not in scenario or 'store.issueReporter(' not in scenario:
    failures.append('Scenario clock advance must wait within the store deadline and report a miss')
explorer = (root / 'Sources/InnoFlowTesting/TestStoreExplorer.swift').read_text()
if 'clock.waitForSleepers(atLeast: sleepers, timeout: store.effectTimeout)' not in explorer or 'ContinuousClock().sleep(for: timeout)' in explorer:
    failures.append('Explorer clock registration must use the store deadline alone')
# TestStore accepts reducer-returned cancellation in the reduction turn through
# the traversal it shares with Store, at every site that starts an effect.
driver = (root / 'Sources/InnoFlowTesting/TestStore+EffectDriver.swift').read_text()
if 'extension TestStore: ReductionTurnCancellationAcceptor' not in driver:
    failures.append('TestStore must share reduction-turn cancellation acceptance with Store')
starts = sum(
    (root / 'Sources/InnoFlowTesting' / name).read_text().count('nextEffectContext(')
    for name in ['TestStore+Public.swift', 'TestStore+Exhaustivity.swift', 'TestStore+DeliveryOrder.swift'])
if starts:
    failures.append('TestStore must start reducer effects through reductionTurnContext(for:)')


def attribute_arguments(source, index):
    """Top-level arguments of the attribute argument clause at `index`; None if unterminated."""
    while index < len(source) and source[index] in ' \t':
        index += 1
    if index >= len(source) or source[index] != '(':
        return []
    arguments, depth, start, position = [], 0, index + 1, index
    while position < len(source):
        character = source[position]
        if character == '"':
            position += 1
            while position < len(source) and source[position] != '"':
                position += 2 if source[position] == '\\' else 1
        elif character in '([{':
            depth += 1
        elif character in ')]}':
            depth -= 1
            if depth == 0:
                return arguments + [source[start:position].strip()]
        elif character == ',' and depth == 1:
            arguments.append(source[start:position].strip())
            start = position + 1
        position += 1
    return None


# Every Swift Testing suite of the package test targets bounds its run time.
# Tests/Fixtures holds consumer packages, which are not package suites.
suites = 0
for directory in sorted(path for path in (root / 'Tests').iterdir() if path.is_dir() and path.name != 'Fixtures'):
    for path in sorted(directory.rglob('*.swift')):
        source = path.read_text()
        for match in re.finditer(r'@Suite\b', source):
            if '//' in source[source.rfind('\n', 0, match.start()) + 1:match.start()]:
                continue
            suites += 1
            arguments = attribute_arguments(source, match.end())
            if arguments is None or not any(argument.startswith('.timeLimit(') for argument in arguments):
                line = source.count('\n', 0, match.start()) + 1
                failures.append(f'{path.relative_to(root)}:{line}: @Suite must declare a .timeLimit trait')
if not suites:
    failures.append('No @Suite attribute found under Tests/<Target>; the time-limit check would be vacuous')


# A wall-clock deadline in a package test is a failure backstop. A parallel
# run on a loaded machine can starve a correct test past a fixed deadline, so
# every deadline follows INNOFLOW_TEST_WAIT_SCALE: it is written through
# `scaledTestDeadline(_:)` or `testWaitScale` (`consistencyWaitScale` in a
# suite that also compiles against a revision without the support module),
# or it is handed to a repository wait helper that scales its `timeout:`.
# A value the test itself depends on (one it expects to elapse, one it
# asserts on, or a bound of the product under test) is listed in
# `deliberate_deadlines` with its reason. The scan reads code only: comments
# and string literals are blanked first. It finds a duration or dispatch-time
# literal in a `timeout:`, `effectTimeout:` or `waitTimeout:` argument or
# parameter default, in a declaration whose name contains `deadline` or
# `timeout`, and in an instant computed from `now`.
def raw_string_at(source, index):
    hashes = len(source[index:]) - len(source[index:].lstrip('#'))
    return hashes > 0 and source[index + hashes:index + hashes + 1] == '"'


def string_end(source, index):
    """Index just past the string literal that starts at `index` (`#` or `"`)."""
    hashes = len(source[index:]) - len(source[index:].lstrip('#'))
    position = index + hashes
    quote = '"""' if source.startswith('"""', position) else '"'
    position += len(quote)
    closing, escape = quote + '#' * hashes, '\\' + '#' * hashes
    while position < len(source):
        if source.startswith(escape, position):
            position += len(escape)
            if source[position:position + 1] == '(':
                position = group_end(source, position)
            else:
                position += 1
        elif source.startswith(closing, position):
            return position + len(closing)
        elif quote == '"' and source[position] == '\n':
            return position
        else:
            position += 1
    return position


def group_end(source, index):
    """Index just past the parenthesized group that starts at `index`."""
    depth, position = 0, index
    while position < len(source):
        character = source[position]
        if character == '"' or (character == '#' and raw_string_at(source, position)):
            position = string_end(source, position)
            continue
        if character == '(':
            depth += 1
        elif character == ')':
            depth -= 1
            if depth == 0:
                return position + 1
        position += 1
    return position


def swift_code(source):
    """`source` with comments and string literals blanked; offsets and lines kept."""
    code, position = list(source), 0

    def blank(start, end):
        for index in range(start, end):
            if code[index] != '\n':
                code[index] = ' '
    while position < len(source):
        if source.startswith('//', position):
            end = source.find('\n', position)
            end = len(source) if end < 0 else end
        elif source.startswith('/*', position):
            depth, end = 1, position + 2
            while end < len(source) and depth:
                if source.startswith('/*', end):
                    depth, end = depth + 1, end + 2
                elif source.startswith('*/', end):
                    depth, end = depth - 1, end + 2
                else:
                    end += 1
        elif source[position] == '"' or (
                source[position] == '#' and raw_string_at(source, position)
                and not re.match(r'\w', source[position - 1:position])):
            end = string_end(source, position)
        else:
            position += 1
            continue
        blank(position, end)
        position = end
    return ''.join(code)


def expression_end(code, index):
    """End of the expression starting at `index`: a top-level `,`, closing
    bracket or line end. A line that ends inside brackets goes on."""
    depth, position = 0, index
    while position < len(code):
        character = code[position]
        if character in '([{':
            depth += 1
        elif character in ')]}':
            if depth == 0:
                break
            depth -= 1
        elif depth == 0 and (character == ',' or (character == '\n' and code[index:position].strip())):
            break
        position += 1
    return position


def enclosing_call(code, index):
    """Name before the innermost unclosed `(` ahead of `index`, or None."""
    depth = 0
    for position in range(index - 1, -1, -1):
        character = code[position]
        if character in ')]}':
            depth += 1
        elif character in '([{':
            if depth == 0:
                if character != '(':
                    return None
                name = re.search(r'(\w+)\s*(?:<[^<>()]*>)?\s*$', code[max(0, position - 200):position])
                return name[1] if name else None
            depth -= 1
    return None


deadline_literal = re.compile(
    r'\.(?:seconds|milliseconds|microseconds|nanoseconds)\(\s*\d[\d_]*(?:\.\d+)?\s*\)|\.now\(\)\s*\+\s*\d')
deadline_scaled = re.compile(r'\bscaledTestDeadline\(|\btestWaitScale\b|\bconsistencyWaitScale\b')
deadline_sites = [
    re.compile(r'\b(?:timeout|effectTimeout|waitTimeout)\s*:'),
    re.compile(r'\b(?:let|var)\s+\w*(?:[Dd]eadline|[Tt]imeout)\w*\b[^=\n]*='),
    re.compile(r'\.now(?:\(\))?\s*(?:\.advanced\(\s*by\s*:|\+)'),
]
# Repository wait helpers that scale their `timeout:`. Every definition of
# these names in the test targets must do so, or the exemption would hide an
# unscaled deadline.
scaling_wait_helpers = {
    'wait', 'waitForCompletedProbeRun', 'waitForEffectTimingCondition', 'waitForEmissionCount',
    'waitForProjectionObserverStats', 'waitForProjectionRefreshPass', 'waitForRecordedCancellation',
    'waitForRecordedProbeCycle', 'waitForRunStartedCount', 'waitUntil', 'waitUntilAsync',
}
# (test file, code line, occurrences, reason). An entry for a file that exists
# must match exactly that many sites, so the list stays reviewed.
expected_to_elapse = 'the test expects this deadline to elapse'
deliberate_deadlines = [
    ('Tests/InnoFlowSwiftUIIntegrationTests/TestStoreCoreTests.swift',
     'let timedOut = await queue.next(timeout: .milliseconds(1))', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ClockStepDeadlineTests.swift',
     'private static let clockDeadline = Duration.milliseconds(20)', 1,
     'the clock deadline a step must not fall back to, shorter than the store deadline'),
    ('Tests/InnoFlowTestingTests/ClockStepDeadlineTests.swift',
     'private static let storeDeadline = Duration.milliseconds(250)', 1,
     'the store deadline an unmet sleeper threshold uses up; the test measures it'),
    ('Tests/InnoFlowTestingTests/ExplorationFailureOriginTests.swift',
     'let first = makeOriginStore(effectTimeout: .milliseconds(30))', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ExplorationFailureOriginTests.swift',
     'return handedOut ? makeOriginStore(effectTimeout: .milliseconds(30)) : first', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ExplorationReplayAttributionTests.swift',
     'TestStore(reducer: ReplayFeature(), initialState: .init(), effectTimeout: .milliseconds(30))', 1,
     expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'try await clock.waitForSleepers(atLeast: 2, timeout: .milliseconds(50))', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift', 'timeout: .milliseconds(50)', 2, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'try await clock.waitForSleepRegistrations(toReach: 1, timeout: .milliseconds(50))', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'try await clock.waitForNowReads(toReach: 1, timeout: .milliseconds(50))', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     '#expect(ManualTestClock(waitTimeout: .milliseconds(40)).waitTimeout == .milliseconds(40))', 1,
     'the clock reports the deadline it was created with'),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     '#expect(ManualTestClock(waitTimeout: oneDay + .nanoseconds(1)).waitTimeout == oneDay)', 1,
     'a deadline above one day is clamped'),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'let clock = ManualTestClock(waitTimeout: .milliseconds(50))', 3, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'try await bounded { try await clock.waitForSleepers(atLeast: 1, timeout: .milliseconds(50)) }', 1,
     expected_to_elapse),
    ('Tests/InnoFlowTestingTests/TestStoreCompositeWaitTests.swift',
     'let end = ContinuousClock.now.advanced(by: .milliseconds(100))', 1,
     'a MainActor job that must outlast the 20 ms receive deadline'),
    ('Tests/InnoFlowTestingTests/TestStoreCompositeWaitTests.swift',
     'let result = await store.receiveResult(timeout: .milliseconds(20)) { action in', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/TestStoreExhaustivityTests.swift', 'effectTimeout: .milliseconds(5)', 1,
     'the drain of a recursively emitted action is expected to time out'),
    ('Tests/InnoFlowTestingTests/TestStoreReceiveTests.swift',
     'receiveResult = await store.receiveResult(timeout: .milliseconds(200)) { _ in', 1, expected_to_elapse),
    ('Tests/InnoFlowTestingTests/TestStoreStateDiffTests.swift',
     'expected: DiffState(timeout: .seconds(1)), actual: DiffState(timeout: .seconds(2))))', 1,
     'state values a diff renders, not deadlines'),
    ('Tests/InnoFlowTestingTests/TestStoreStateDiffTests.swift',
     'let expected = DiffState(blob: Data([1]), box: Box(1), timeout: .seconds(1), count: 1)', 1,
     'state values a diff renders, not deadlines'),
    ('Tests/InnoFlowTestingTests/TestStoreStateDiffTests.swift',
     'let actual = DiffState(blob: Data([2]), box: Box(2), timeout: .seconds(2), count: 2)', 1,
     'state values a diff renders, not deadlines'),
    ('Tests/InnoFlowTests/TestStoreFinishTests.swift',
     'guard case .timedOut = await store.finishResult(timeout: .milliseconds(5)) else {', 1, expected_to_elapse),
    ('Tests/InnoFlowTests/TestStoreFinishTests.swift', 'await store.finishResult(timeout: .milliseconds(20))', 7,
     expected_to_elapse),
]
deadline_violations, deliberate_seen, helper_definitions = [], {}, 0
for directory in sorted(path for path in (root / 'Tests').iterdir() if path.is_dir() and path.name != 'Fixtures'):
    for path in sorted(directory.rglob('*.swift')):
        relative = str(path.relative_to(root))
        code = swift_code(path.read_text())
        lines = code.split('\n')
        for definition in re.finditer(r'\bfunc\s+(\w+)\s*(?:<[^>]*>)?\s*\(', code):
            if definition[1] not in scaling_wait_helpers:
                continue
            parameters_end = group_end(code, definition.end() - 1)
            if not re.search(r'\btimeout\s*:', code[definition.end():parameters_end]):
                continue
            helper_definitions += 1
            body_start = code.find('{', parameters_end)
            body = code[body_start:group_end(code.replace('{', '(').replace('}', ')'), body_start)]
            delegates = r'\b(?:' + '|'.join(sorted(scaling_wait_helpers)) + r')\([^()]*\btimeout:\s*timeout\b'
            if 'scaledTestDeadline(timeout)' not in body and not re.search(delegates, body):
                line = code.count('\n', 0, definition.start()) + 1
                failures.append(f'{relative}:{line}: wait helper {definition[1]}(timeout:) must scale its timeout '
                                'with scaledTestDeadline(_:) or pass it to a helper that does')
        reported = set()
        for pattern in deadline_sites:
            for site in pattern.finditer(code):
                line = code.count('\n', 0, site.start()) + 1
                expression = code[site.start():expression_end(code, site.end())]
                if line in reported or not deadline_literal.search(expression) or deadline_scaled.search(expression):
                    continue
                if pattern is deadline_sites[0] and enclosing_call(code, site.start()) in scaling_wait_helpers:
                    continue
                reported.add(line)
                text = lines[line - 1].strip()
                key = (relative, text)
                if any(entry[:2] == key for entry in deliberate_deadlines):
                    deliberate_seen[key] = deliberate_seen.get(key, 0) + 1
                else:
                    deadline_violations.append(f'{relative}:{line}: {text}')
for violation in deadline_violations:
    failures.append(violation + ' -- a fixed deadline bypasses INNOFLOW_TEST_WAIT_SCALE; write it through '
                    'scaledTestDeadline(_:), or list a value the test depends on in deliberate_deadlines')
for relative, text, occurrences, _ in deliberate_deadlines:
    if (root / relative).exists() and deliberate_seen.get((relative, text), 0) != occurrences:
        failures.append(f'{relative}: deliberate deadline {text!r} occurs {deliberate_seen.get((relative, text), 0)} '
                        f'times, not {occurrences}; review the deliberate_deadlines entry')
if (root / 'Tests/InnoFlowCoreTestSupport').exists() and not helper_definitions:
    failures.append('No scaling wait helper definition found; the deadline exemption would be unchecked')


# Bash 3.2, the /bin/bash of macOS and of the macOS runners that run the bash
# selftests, does not stop at a failed `[[ … ]]` or `(( … ))` under `set -e`,
# also when its output is redirected, and no bash stops at a failed
# `!`-negated command. A selftest check whose status nothing consumes
# therefore asserts nothing. The scan is textual: it reads every line,
# including heredoc stubs and quoted `bash -c` bodies, as shell code, and a
# `bash -c` or `sh -c` script quoted on one line as code of its own, so a
# check that is a script's, function's or subshell's own status is written
# `|| exit 1` or `|| return 1` as well. A condition, from `if`, `elif`,
# `while` or `until` to its `then` or `do`, consumes the statuses of its
# commands, also when the keyword stands alone on its line.
def shell_lex(text):
    """Split one logical shell line at `;`, `;;` and `&` into command lists, and
    each list at `&&` and `||` into its elements, outside quotes, substitutions,
    arithmetic and `[[ ]]`. Return the lists, the innermost context still open
    at the end, and the code before a trailing comment."""
    lists, elements, stack = [], [], []
    start = index = 0
    while index < len(text):
        character = text[index]
        top = stack[-1] if stack else None
        word_start = index == 0 or text[index - 1] in ' \t;&|()'
        if top == "'":
            if character == "'":
                stack.pop()
        elif top in ('"', '`'):
            if character == '\\':
                index += 1
            elif character == top:
                stack.pop()
            elif top == '"' and text.startswith(('$(', '${'), index):
                stack.append(text[index:index + 2])
                index += 1
            elif top == '"' and character == '`':
                stack.append('`')
        elif character == '\\':
            index += 1
        elif character == '#' and word_start:
            break
        elif character in '\'"`':
            stack.append(character)
        elif text.startswith('$((', index) or (word_start and text.startswith('((', index)):
            stack.append('((')
            index += 2 if character == '$' else 1
        elif top == '((' and text.startswith('))', index):
            stack.pop()
            index += 1
        elif text.startswith(('$(', '${'), index):
            stack.append(text[index:index + 2])
            index += 1
        elif character == '(' and stack:
            stack.append('(')
        elif character == ')' and top in ('(', '$('):
            stack.pop()
        elif character == '}' and top == '${':
            stack.pop()
        elif word_start and text.startswith('[[', index) and text[index + 2:index + 3] in ('', ' ', '\t'):
            stack.append('[[')
            index += 1
        elif top == '[[' and text.startswith(']]', index) and text[index - 1] in ' \t':
            stack.pop()
            index += 1
        elif not stack and text.startswith(('&&', '||'), index):
            elements.append(text[start:index])
            start = index + 2
            index += 1
        elif not stack and (character == ';' or (
                character == '&' and text[index - 1:index] not in ('>', '<') and text[index + 1:index + 2] != '>')):
            lists.append(elements + [text[start:index]])
            elements = []
            start = index + 1
        index += 1
    end = min(index, len(text))
    lists.append(elements + [text[start:end]])
    return lists, (stack[-1] if stack else None), text[:end].rstrip()


def continuation(code):
    """How a logical line that ends with `code` goes on: '\\' for a
    line-continuation backslash, '|' for a trailing `|`, `||` or `&&`, and None
    when it ends there. An escaped character is a word, so `\\|` and `\\\\`
    end the line."""
    for operator in ('\\', '||', '|', '&&'):
        if code.endswith(operator):
            head = code[:-len(operator)]
            escaped = (len(head) - len(head.rstrip('\\'))) % 2 == 1
            if operator == '\\':
                return None if escaped else '\\'
            # In `\||` only the first `|` is escaped; the second one pipes.
            return '|' if not escaped or operator == '||' else None
    return None


def shell_statements(lines):
    """Yield (line number, code) of each logical line: a line joined with the
    lines that a line-continuation `\\`, a trailing `|`, `||` or `&&` or an
    unclosed `[[` continues."""
    pending, first = None, 0
    for number, line in enumerate(lines, 1):
        code = shell_lex(line.strip())[2]
        if not code:
            continue
        if pending is None:
            pending, first = code, number
        else:
            pending += ' ' + code
        _, context, joined = shell_lex(pending)
        goes_on = continuation(joined) if context in (None, '[[') else None
        if goes_on == '\\':
            pending = joined[:-1].rstrip()
        if goes_on or context == '[[':
            continue
        yield first, pending
        pending = None
    if pending is not None:
        yield first, pending


# Words that open a body, a subshell (`((` opens arithmetic instead), a
# function body or a case arm before its first command.
body_openers = re.compile(
    r'\A(?:(?:then|do|else|\{|[^\s()\'"]+\)|(?:function\s+)?[A-Za-z_][\w:.-]*\s*\(\s*\)\s*\{'
    r'|function\s+[A-Za-z_][\w:.-]*\s+\{)\s+|\((?!\()\s*)+')
# Redirections after a check do not consume its status.
redirections = r'(?:\s*(?:\d*(?:>>|>&|<&|>\||<>|>|<)|&>>?)\s*[^\s;&|<>]+)*'
unconsumed_checks = [
    (re.compile(r'\[\[\s.*\s\]\]' + redirections, re.S), 'a failed [[ ]] does not stop set -e in bash 3.2 (macOS /bin/bash); write '
     '`[[ … ]] || { echo "<what failed>" >&2; exit 1; }`, or `|| exit 1`/`|| return 1` for a script or function status'),
    (re.compile(r'\(\(.*\)\)' + redirections, re.S), 'a failed (( )) does not stop set -e in bash 3.2 (macOS /bin/bash); write '
     '`(( … )) || { echo "<what failed>" >&2; exit 1; }`, or `|| exit 1`/`|| return 1` for a script or function status'),
    (re.compile(r'!\s.*', re.S), 'no bash stops set -e at a failed !-negated command; write '
     '`if <command>; then echo "<what failed>" >&2; exit 1; fi`'),
]
# A `bash -c` or `sh -c` script quoted on one line.
shell_c_scripts = re.compile(
    r'''(?<![\w./-])(?:[\w./-]*/)?(?:ba)?sh(?:\s+-[A-Za-z]*o\s+[\w-]+|\s+--?[A-Za-z][\w-]*)*?\s+-[A-Za-z]*c\s+'''
    r'''(?:'([^']*)'|"((?:[^"\\]|\\.)*)")''')


def unconsumed(statements):
    """Yield (line number, remedy) of each check whose status nothing consumes."""
    condition = across = False
    for number, code in statements:
        for elements in shell_lex(code)[0]:
            head = elements[0].strip()
            if condition:
                if not re.match(r'(?:then|do)\b', head):
                    continue
                condition = False
            opener = body_openers.sub('', head)
            if re.match(r'(?:if|elif|while|until)\b', opener):
                condition, across = True, re.fullmatch(r'(?:if|elif|while|until)', opener) is not None
                continue
            last = body_openers.sub('', elements[-1].strip())
            for pattern, remedy in unconsumed_checks:
                if pattern.fullmatch(last):
                    yield number, remedy
                    break
        condition = condition and across
        for script in shell_c_scripts.finditer(code):
            body = script[1] if script[1] is not None else script[2]
            yield from ((number, remedy) for _, remedy in unconsumed([(number, body)]))


selftests = sorted((root / 'scripts').glob('*-selftest.sh'))
for path in selftests:
    for number, remedy in unconsumed(shell_statements(path.read_text().split('\n'))):
        failures.append(f'{path.relative_to(root)}:{number}: {remedy}')
if not selftests:
    failures.append('No scripts/*-selftest.sh found; the selftest errexit check would be vacuous')

if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)
print(f'PASS: testing source locations, framework routing, lexical scope, deterministic waits, '
      f'time limits of {suites} suites, scaled test deadlines ({len(deliberate_deadlines)} deliberate entries), '
      f'and consumed check statuses in {len(selftests)} bash selftests')
