#!/usr/bin/env python3
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent.parent
checker = root / 'scripts/check-testing-contracts.py'
paths = ['Sources/InnoFlowTesting', 'Sources/InnoFlowCore/FlowScope.swift', 'Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift', 'Tests/InnoFlowTestingTests/StoreEffectRuntimeTests.swift']
paths += [str(path.relative_to(root)) for path in sorted((root / 'scripts').glob('*-selftest.sh'))]
paths += ['Tests/InnoFlowCoreTestSupport', 'Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
          'Tests/InnoFlowTests/Support/EffectTimingBaselineSupport.swift']
mutations = [
    ('source-column', 'Sources/InnoFlowTesting/TestStore+Public.swift', 'column: UInt = #column', 'column: UInt = 1'),
    ('test-framework-routing', 'Sources/InnoFlowTesting/TestStore+Assertions.swift', 'if TestStoreReportingContext.reportsThroughSwiftTesting', 'if false'),
    ('deinit-owner-framework', 'Sources/InnoFlowTesting/TestStore.swift', 'get { TestStoreReportingContext.bound(issueReporterStorage, owner: ownerUsesSwiftTesting) }', 'get { issueReporterStorage }'),
    ('scope-construction', 'Sources/InnoFlowCore/FlowScope.swift', 'fileprivate init()', 'public init()'),
    ('selection-fixed-sleep', 'Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift', None, '\n// Task.sleep(for: .milliseconds(20))\n'),
    ('scenario-threshold', 'Sources/InnoFlowTesting/TestStoreScenario.swift', 'onceSleepersReach count: Int,', 'onceSleepersReach count: Int = 1,'),
    ('scenario-store-deadline', 'Sources/InnoFlowTesting/TestStoreScenario.swift', 'timeout: store.effectTimeout', 'timeout: ManualTestClock.defaultWaitTimeout'),
    ('scenario-reports-miss', 'Sources/InnoFlowTesting/TestStoreScenario.swift', 'store.issueReporter(', 'ignore('),
    ('explorer-store-deadline', 'Sources/InnoFlowTesting/TestStoreExplorer.swift', 'clock.waitForSleepers(atLeast: sleepers, timeout: store.effectTimeout)', 'clock.waitForSleepers(atLeast: sleepers)'),
    ('teststore-reduction-turn-acceptance', 'Sources/InnoFlowTesting/TestStore+EffectDriver.swift', 'extension TestStore: ReductionTurnCancellationAcceptor', 'extension TestStore'),
    ('teststore-effect-start-site', 'Sources/InnoFlowTesting/TestStore+DeliveryOrder.swift', 'let context = reductionTurnContext(', 'let context = nextEffectContext('),
    ('suite-time-limit', 'Tests/InnoFlowTestingTests/StoreEffectRuntimeTests.swift', '.serialized, .timeLimit(.minutes(5)))', '.serialized)'),
    # A time limit on a test inside the suite does not bound the suite attribute.
    ('suite-time-limit-outside-attribute', 'Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift', None,
     '\n@Suite(.enabled(if: true, "nested (call)"))\nstruct UnboundedSuite {\n  @Test(.timeLimit(.minutes(1))) func bounded() {}\n}\n'),
    ('selftest-bare-check', 'scripts/verify-github-evidence-run-selftest.sh',
     '[[ "$1" == api ]] || { echo "fake gh: unexpected command: $*" >&2; exit 64; }', '[[ "$1" == api ]]'),
]
# Fixed deadlines in test sources: each rejected snippet bypasses
# INNOFLOW_TEST_WAIT_SCALE, and each accepted one follows it or is no deadline.
deadline_target = 'Tests/InnoFlowTestingTests/StoreEffectRuntimeTests.swift'
mutations += [(name, deadline_target, None, snippet) for name, snippet in [
    ('deadline-literal-argument', '\nfunc unscaled() async {\n  await store.finish(timeout: .seconds(1))\n}\n'),
    ('deadline-literal-store', '\nlet store = TestStore(\n  reducer: Feature(),\n  effectTimeout: .milliseconds(300)\n)\n'),
    ('deadline-literal-clock', '\nlet clock = ManualTestClock(waitTimeout: .seconds(2))\n'),
    ('deadline-literal-instant', '\nlet end = ContinuousClock.now.advanced(by: .seconds(30))\n'),
    ('deadline-named-constant', '\nprivate static let storeDeadline: Duration = .seconds(2)\n'),
    ('deadline-named-declaration', '\nlet deadline =\n  Duration.milliseconds(500)\n'),
    ('deadline-dispatch-time', '\n_ = semaphore.wait(timeout: .now() + 10)\n'),
    ('deadline-parameter-default', '\nfunc poll(timeout: Duration = .seconds(5)) async {}\n'),
    ('deadline-unscaled-helper-name',
     '\nfunc waitUntil(timeout: Duration = .seconds(2)) async {\n  let end = clock.now.advanced(by: timeout)\n}\n'),
    ('deadline-deliberate-entry-exceeded', '\nlet clock = ManualTestClock(waitTimeout: .milliseconds(50))\n'),
]]
mutations += [
    ('deadline-helper-unscaled', 'Tests/InnoFlowCoreTestSupport/AsyncAndEffectSupport.swift',
     'clock.now.advanced(by: scaledTestDeadline(timeout))', 'clock.now.advanced(by: timeout)'),
    ('deadline-timing-helper-unscaled', 'Tests/InnoFlowTests/Support/EffectTimingBaselineSupport.swift',
     'clock.now + scaledTestDeadline(timeout)', 'clock.now + timeout'),
    ('deadline-deliberate-entry-stale', 'Tests/InnoFlowTestingTests/ManualTestClockDeadlineTests.swift',
     'let clock = ManualTestClock(waitTimeout: .milliseconds(50))',
     'let clock = ManualTestClock(waitTimeout: scaledTestDeadline(.milliseconds(50)))'),
]
accepted_deadlines = [
    ('scaled argument', '\nawait store.finish(timeout: scaledTestDeadline(.seconds(1)))\n'),
    ('scaled store and clock', '\nlet store = TestStore(\n  reducer: Feature(),\n  effectTimeout: scaledTestDeadline(.milliseconds(300))\n)\n'
     'let clock = ManualTestClock(waitTimeout: scaledTestDeadline(.seconds(2)))\n'),
    ('scaled instant', '\nlet deadline = ContinuousClock.now.advanced(by: .seconds(5) * testWaitScale)\n'),
    ('scaled dispatch time',
     '\n_ = semaphore.wait(timeout: .now() + Double(scaledTestDeadline(.seconds(10)).components.seconds))\n'),
    ('repository wait helper', '\nawait waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(1)) { true }\n'
     'let ok = await waitUntilAsync(timeout: .seconds(60)) { true }\n'),
    ('no deadline', '\nawait store.finish(timeout: .zero)\ntry await Task.sleep(for: .seconds(60))\n'
     'await clock.advance(by: .seconds(1))\n#expect(await clock.now == start.advanced(by: .seconds(1)))\n'),
    ('comments and strings', '\n// await store.finish(timeout: .seconds(1))\n/* let deadline = .seconds(1) */\n'
     '@Test("A receive with timeout: .seconds(1) waits") func named() {}\n'
     'let text = """\n  effectTimeout: .milliseconds(5)\n  """\nlet raw = #"timeout: .seconds(1)"#\n'),
]
# Bash selftest statements appended to one selftest: each rejected snippet must
# be reported at the line of the statement it ends with an unconsumed check
# (offset within the snippet), and each accepted snippet must pass.
shell_target = 'scripts/verify-github-evidence-run-selftest.sh'
rejected_shell = [
    ('bare [[ ]]', '[[ "$a" == b ]]\n', 0),
    ('bare [[ ]] with a comment', '[[ -f ready ]]  # ready\n', 0),
    ('multi-line [[ ]]', '[[ "$a" == b &&\n  "$c" == d ]]\n', 0),
    ('[[ ]] ending an && list', 'true &&\n  [[ "$a" == b ]]\n', 0),
    ('[[ ]] ending an || list', 'false || [[ "$a" == b ]]\n', 0),
    ('[[ ]] before another command', '[[ "$a" == b ]]; echo done\n', 0),
    ('[[ ]] after then', 'if true; then [[ "$a" == b ]]; fi\n', 0),
    ('[[ ]] ending an if body', 'if true; then\n  [[ "$a" == b ]]\nfi\n', 1),
    ('[[ ]] in a brace group', '{ [[ "$a" == b ]]; } >/dev/null\n', 0),
    ('[[ ]] in a case arm', 'case "$1" in\n  --path) [[ -n "$2" ]] ;;\nesac\n', 1),
    ('[[ ]] ending a function', 'probe() {\n  [[ -s log ]]\n}\n', 1),
    ('[[ ]] in a heredoc stub', "cat >stub <<'SH'\n[[ \"$1\" == api ]]\necho ok\nSH\n", 1),
    ('[[ ]] in a bash -c body', "bash -c '\n  [[ \"$1\" == x ]]\n  echo ok\n' bash y\n", 1),
    ('[[ ]] inside a one-line bash -c script', "bash -c 'set -e; [[ \"$1\" == x ]]; echo ok' bash y\n", 0),
    ('[[ ]] ending a one-line bash -c script', "bash -c 'set -e; [[ \"$PWD\" == /tmp ]]' bash\n", 0),
    ('[[ ]] inside a one-line sh -c script', 'sh -c "set -e; [[ \\"$1\\" == x ]]; echo ok" sh y\n', 0),
    ('[[ ]] inside a one-line function', 'probe() { [[ -s log ]]; echo ok; }\n', 0),
    ('[[ ]] inside a function keyword body', 'function probe { [[ -s log ]]; echo ok; }\n', 0),
    ('redirected [[ ]]', '[[ "$a" == b ]] >/dev/null\necho after\n', 0),
    ('redirected (( ))', '(( count == 2 )) 2>/dev/null\necho after\n', 0),
    ('[[ ]] in the body of a condition on its own lines', 'if\n  [[ "$a" == b ]]\nthen\n  [[ "$c" == d ]]\nfi\n', 3),
    ('bare (( ))', '(( count == 2 ))\n', 0),
    ('negated command', '! grep -q x file\n', 0),
    ('negated pipeline in a loop', 'for x in a; do\n  ! printf x | grep -q y\ndone\n', 1),
    ('negated command after an escaped pipe', "printf '%s\\n' \\|\n! true\n", 1),
    ('negated command after an escaped backslash', 'echo \\\\\n! true\n', 1),
    ('negated command in a subshell without a space', '(! true; echo survived)\n', 0),
]
accepted_shell = [
    ('consumed on the same line', '[[ "$a" == b ]] || { echo "a is $a" >&2; exit 1; }\n'),
    ('consumed on the next line', '[[ "$a" == b &&\n  "$c" == d ]] ||\n  { echo "a is $a" >&2; exit 1; }\n'),
    ('consumed by a multi-line group', '[[ "$a" == b ]] || {\n  echo "a is $a" >&2\n  exit 1\n}\n'),
    ('function status', 'probe() {\n  [[ -s log ]] || return 1\n}\n'),
    ('conditional action', '[[ -f ready ]] && break\n[[ -z "$d" ]] || options=(--derived-data "$d")\n'),
    ('conditions', 'if [[ "$a" == b ]] ||\n    ! grep -q x file; then\n  echo hit\nelif (( n > 1 )); then\n  :\nfi\n'
                   'while [[ $# -gt 0 ]]; do shift; done\nuntil ! pgrep -q x; do sleep 1; done\n'),
    ('conditions on their own lines', 'if\n  [[ "$a" == b ]]\nthen\n  :\nelif\n  ! grep -q x file\nthen\n  :\nfi\n'
                                      'while\n  (( n > 0 ))\ndo\n  n=0\ndone\n'),
    ('a later command of a condition', 'if grep -q x file; [[ "$a" == b ]]; then :; fi\n'),
    ('consumed after a redirection', '[[ "$a" == b ]] >/dev/null || { echo "a is $a" >&2; exit 1; }\n'),
    ('consumed after a line continuation', '[[ "$a" == b ]] \\\n  || { echo "a is $a" >&2; exit 1; }\n'),
    ('consumed negation', '! grep -q x file || { echo "x found" >&2; exit 1; }\n'),
    ('consumed in a one-line bash -c script', "bash -c 'set -e; [[ \"$PWD\" == /tmp ]] || exit 1; ! false || exit 1' bash\n"),
    ('consumed in a one-line function', 'probe() { [[ -s log ]] || return 1; }\n'),
    ('arithmetic in a subshell', '( (( n > 0 )) || exit 1 )\n((n)) || true\n'),
    ('substitutions and arithmetic', 'value="$( [[ -n "$a" ]] && echo "$(( n + 1 ))" || echo no )"\ncount=$(( count + 1 ))\n'),
    ('comments and strings', '# [[ "$a" == b ]]\necho "[[ quoted ]] ! (( x ))"  # ! not a command\n'),
]
with tempfile.TemporaryDirectory(prefix='innoflow-testing-contracts-') as directory:
    target = Path(directory)
    for relative in paths:
        source = root / relative
        destination = target / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        if source.is_dir():
            shutil.copytree(source, destination)
        else:
            shutil.copy2(source, destination)
    def run():
        return subprocess.run([sys.executable, str(checker), str(target)], capture_output=True, text=True)
    baseline = run()
    if baseline.returncode:
        raise SystemExit('Baseline contract check failed: ' + baseline.stdout)
    for name, relative, before, after in mutations:
        path = target / relative
        original = path.read_text()
        if before is not None and before not in original:
            raise SystemExit('Mutation anchor missing: ' + name)
        path.write_text(original + after if before is None else original.replace(before, after, 1))
        result = run()
        path.write_text(original)
        if result.returncode == 0:
            raise SystemExit('Negative control unexpectedly passed: ' + name)
        print('PASS negative control:', name)
    path = target / shell_target
    original = path.read_text()
    if not original.endswith('\n'):
        raise SystemExit('Shell control target must end with a newline: ' + shell_target)
    first_line = original.count('\n') + 1
    for name, snippet, offset in rejected_shell:
        path.write_text(original + snippet)
        result = run()
        path.write_text(original)
        reported = [line for line in result.stdout.splitlines() if line.startswith('FAIL: scripts/')]
        expected = f'FAIL: {shell_target}:{first_line + offset}: '
        if result.returncode == 0 or len(reported) != 1 or not reported[0].startswith(expected):
            raise SystemExit(f'Shell negative control not reported at {expected!r}: {name}\n{result.stdout}')
        print('PASS negative control: selftest check,', name)
    for name, snippet in accepted_shell:
        path.write_text(original + snippet)
        result = run()
        path.write_text(original)
        if result.returncode:
            raise SystemExit(f'Consumed shell check was rejected: {name}\n{result.stdout}')
        print('PASS control: consumed selftest check,', name)
    path = target / deadline_target
    original = path.read_text()
    for name, snippet in accepted_deadlines:
        path.write_text(original + snippet)
        result = run()
        path.write_text(original)
        if result.returncode:
            raise SystemExit(f'Deadline that follows the wait scale was rejected: {name}\n{result.stdout}')
        print('PASS control: test deadline,', name)
print('PASS: baseline and all testing-contract negative controls')
