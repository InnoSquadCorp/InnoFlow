"""Exercise the actual native admission expressions, including their negative paths."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


def condition(source, job):
    block = source.split('\n  ' + job + ':\n', 1)[1]
    block = re.split(r'\n  [\w-]+:\n', block, maxsplit=1)[0]
    found = re.search(r'^    if: (.+)(?:\n|$)', block, re.M)
    value = found[1]
    if value == '>-':
        value = ' '.join(re.match(r'(?:      .*\n)+', block[found.end():])[0].split())
    return value.removeprefix('${{ ').removesuffix(' }}')


class GitHubString(str):
    # GitHub compares strings case-insensitively. Use its documented semantics
    # for these string-only predicates, not Python's default string equality.
    def __eq__(self, other):
        if not isinstance(other, str):
            return NotImplemented
        return self.lower() == other.lower()

    def __ne__(self, other):
        equal = self.__eq__(other)
        return NotImplemented if equal is NotImplemented else not equal


def expression_value(expression, values):
    for key in sorted(values, key=len, reverse=True):
        value = repr(values[key])
        expression = expression.replace(key, 'string(' + value + ')' if isinstance(values[key], str) else value)
    expression = expression.replace('&&', ' and ').replace('||', ' or ')
    expression = re.sub(r'\bfalse\b', 'False', expression)
    expression = re.sub(r'!(?!=)', ' not ', expression).replace('always()', 'True')
    return eval(expression.strip(), {'__builtins__': {}, 'string': GitHubString,
                                    'format': lambda value, *args: value.format(*args),
                                    'contains': lambda values, item: any(str(value).lower() == item.lower() for value in values),
                                    'startsWith': lambda value, prefix: value.lower().startswith(prefix.lower())})


def evaluate(expression, values):
    return bool(expression_value(expression, values))


class PRMetadataAdmissionTests(unittest.TestCase):
    def test_metadata_queues_and_revalidates_a_fixed_required_context(self):
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        title = source.split('run-name: >-\n', 1)[1].split('\non:', 1)[0].strip()[3:-3]
        concurrency = source.split('  group: ci-${{ github.workflow }}-${{ ', 1)[1].split(' }}', 1)[0]
        required = source.split('  ci-required:\n', 1)[1]
        self.assertIn('    name: CI Required\n', required)
        cancel = source.split('  cancel-in-progress: ${{ ', 1)[1].split(' }}', 1)[0]
        queue = source.split('  queue: ${{ ', 1)[1].split(' }}', 1)[0]
        gate = required.split('      - name: Verify prior validation for metadata\n', 1)[1]
        gate_condition = gate.split('        if: ${{ ', 1)[1].split(' }}', 1)[0]
        for action, label, base, ignored in [
                ('opened', '', '', False), ('synchronize', '', '', False), ('reopened', '', '', False),
                ('labeled', 'release-validation', '', False), ('unlabeled', 'release-validation', '', False),
                ('labeled', 'Release-Validation', '', False), ('unlabeled', 'RELEASE-VALIDATION', '', False),
                ('labeled', 'run-asan', '', False), ('unlabeled', 'RUN-ASAN', '', False),
                ('labeled', 'documentation', '', True), ('unlabeled', 'bug', '', True),
                ('labeled', '', '', False), ('edited', '', '', True),
                ('edited', '', {'ref': {'from': 'develop'}}, False)]:
            values = {'github.event_name': 'pull_request', 'github.event.action': action,
                      'github.event.label.name': label, 'github.event.changes.base': base,
                      'github.event.pull_request.number': 45, 'github.event.pull_request.head.sha': 'a' * 40,
                      'github.event.pull_request.base.sha': 'b' * 40, 'github.workflow_sha': 'c' * 40,
                      'github.event.pull_request.labels.*.name': [], 'github.sha': 'c' * 40, 'github.run_id': 123, 'github.ref': 'refs/pull/45/merge', 'inputs.dependabot_merge_pr': ''}
            with self.subTest(action=action, label=label, base=base):
                self.assertEqual(evaluate(condition(source, 'ci-plan'), values), not ignored)
                self.assertTrue(evaluate(condition(source, 'ci-required'), values))
                self.assertEqual(evaluate(gate_condition, values), ignored)
                self.assertEqual(evaluate(cancel, values), not ignored)
                self.assertEqual(expression_value(queue, values), 'max' if ignored else 'single')
                self.assertEqual(expression_value(title, values).startswith('CI metadata-only v1 '), ignored)
                self.assertEqual(expression_value(concurrency, values), 45)
        for event in ['push', 'merge_group', 'workflow_dispatch']:
            values.update({'github.event_name': event, 'github.event.action': 'edited', 'github.event.changes.base': ''})
            self.assertTrue(evaluate(condition(source, 'ci-plan'), values))
            self.assertEqual(expression_value(queue, values), 'single')
            self.assertTrue(evaluate(cancel, values))
            self.assertTrue(evaluate(condition(source, 'ci-required'), values))

    def test_metadata_runs_allocate_no_other_runner(self):
        import test_dependabot_merge_policy as bot
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        jobs = bot.workflow_jobs(source)
        for key, job in jobs.items():
            if key in {'ci-plan', 'ci-required', 'docs-required'}:
                continue
            self.assertRegex(job['block'], r'    needs: (?:ci-plan|\[ci-plan[,\]])')
            self.assertNotIn('always()', job['block'].split('    steps:', 1)[0])
        self.assertEqual(condition(source, 'ci-required'), condition(source, 'docs-required'))
        self.assertEqual(jobs['docs-required']['name'], 'Build Documentation')


CI = '.github/workflows/ci.yml'
READY = '.github/workflows/dependabot-ready.yml'
NOTICE = '.github/workflows/dependabot-review-notice.yml'
ACTIONS = ['requested', 'in_progress', 'completed']
COORDINATOR = {'github.repository': 'InnoSquadCorp/InnoFlow', 'github.ref': 'refs/heads/main',
               'github.workflow_ref': 'InnoSquadCorp/InnoFlow/.github/workflows/dependabot-auto-merge.yml@refs/heads/main'}


class CoordinatorAdmissionTests(unittest.TestCase):
    def test_main_ci_notifications_are_filtered_without_losing_pr_invalidations(self):
        source = (ROOT / '.github/workflows/dependabot-auto-merge.yml').read_text()
        expr = condition(source, 'inspect')
        trusted = COORDINATOR
        for event in ['push', 'schedule', 'workflow_dispatch', 'pull_request_target', 'workflow_run']:
            for path in [CI, READY, NOTICE]:
                for original in ['pull_request', 'push', 'workflow_dispatch', 'merge_group', 'pull_request_target']:
                    for action in ACTIONS:
                        values = {**trusted, 'github.event_name': event, 'github.event.workflow_run.path': path,
                                  'github.event.workflow_run.event': original, 'github.event.action': action}
                        expected = not (event == 'workflow_run' and (
                            (path == CI and original != 'pull_request') or (path == NOTICE and action != 'completed')))
                        self.assertEqual(evaluate(expr, values), expected)
                        for key in trusted:
                            self.assertFalse(evaluate(expr, {**values, key: 'untrusted'}))

    def test_empty_ready_targets_do_not_suppress_post_merge_recovery(self):
        source = (ROOT / '.github/workflows/dependabot-auto-merge.yml').read_text()
        expr = condition(source, 'ready-plan')
        for result in ['success', 'failure', 'cancelled', 'skipped']:
            for bot_result in ['success', 'skipped', 'failure', 'cancelled']:
                for event in ['pull_request_target', 'workflow_run', 'push', 'schedule', 'workflow_dispatch']:
                    for targets in ['', '[]', '[45]']:
                        for bots in ['', '[]', '[45]']:
                            for path in [CI, READY, NOTICE]:
                                for action in ACTIONS:
                                    actual = evaluate(expr, {
                                        **COORDINATOR, 'needs.inspect.result': result,
                                        'needs.bot-ready.result': bot_result, 'github.event_name': event,
                                        'needs.inspect.outputs.prs': targets, 'needs.inspect.outputs.bot_prs': bots,
                                        'github.event.workflow_run.path': path, 'github.event.action': action})
                                    # A notification can only change the plan of a verified bot,
                                    # and only once the reporter it names is terminal.
                                    woken = event != 'workflow_run' or (
                                        bots == '[45]' and (path != READY or action == 'completed'))
                                    self.assertEqual(actual, result == 'success' and bot_result in {'success', 'skipped'} and
                                                     event != 'pull_request_target' and targets == '[45]' and woken)
        recovery = condition(source, 'post-merge-plan')
        self.assertNotIn('needs.inspect.outputs.prs', recovery)
        for event in ['push', 'schedule', 'workflow_dispatch']:
            self.assertIn("github.event_name == '" + event + "'", recovery)

    def test_each_notification_runs_only_the_jobs_it_can_change(self):
        # Written out by hand, not derived from the expressions: for every notification,
        # the API-calling jobs admitted when it targets a verified Dependabot PR and when
        # it targets human PRs only. bot-ready keeps every CI and Ready notification.
        every = {'inspect', 'bot-ready', 'ready-plan', 'metadata-rerun'}
        table = {
            (CI, 'requested'): ({'inspect', 'bot-ready', 'ready-plan'}, {'inspect'}),
            (CI, 'in_progress'): ({'inspect', 'bot-ready', 'ready-plan'}, {'inspect'}),
            (CI, 'completed'): (every, {'inspect', 'metadata-rerun'}),
            (READY, 'requested'): ({'inspect', 'bot-ready'}, {'inspect'}),
            (READY, 'in_progress'): ({'inspect', 'bot-ready'}, {'inspect'}),
            (READY, 'completed'): ({'inspect', 'bot-ready', 'ready-plan'}, {'inspect'}),
            (NOTICE, 'requested'): (set(), set()),
            (NOTICE, 'in_progress'): (set(), set()),
            (NOTICE, 'completed'): ({'inspect', 'bot-ready', 'ready-plan'}, {'inspect'}),
        }
        source = (ROOT / '.github/workflows/dependabot-auto-merge.yml').read_text()
        # Capacity reruns live in their own workflow (CapacityRerunAdmissionTests).
        self.assertNotIn('\n  capacity-rerun:\n', source)
        trigger = source.split('\non:\n', 1)[1].split('\npermissions:\n', 1)[0]
        self.assertIn('  workflow_run:\n    workflows: [CI, Dependabot Review Notice, Dependabot Ready]\n'
                      '    types: [requested, in_progress, completed]\n', trigger)

        def admitted(event, path, action, bots, original='pull_request'):
            values = {**COORDINATOR, 'github.event_name': event, 'github.event.workflow_run.path': path,
                      'github.event.workflow_run.event': original, 'github.event.action': action,
                      'needs.inspect.outputs.prs': '[45]', 'needs.inspect.outputs.bot_prs': '[45]' if bots else '[]'}
            jobs = set()
            if evaluate(condition(source, 'inspect'), values):
                jobs.add('inspect')
            values['needs.inspect.result'] = 'success' if jobs else 'skipped'
            if evaluate(condition(source, 'bot-ready'), values):
                jobs.add('bot-ready')
            values['needs.bot-ready.result'] = 'success' if 'bot-ready' in jobs else 'skipped'
            return jobs | {job for job in ('ready-plan', 'metadata-rerun')
                           if evaluate(condition(source, job), values)}

        for (path, action), (bot, human) in table.items():
            with self.subTest(path=path, action=action):
                self.assertEqual(admitted('workflow_run', path, action, True), bot)
                self.assertEqual(admitted('workflow_run', path, action, False), human)
        # Unchanged: periodic and main reconciliation run every job for every PR, a PR
        # lifecycle event runs no background writer, and non-PR CI wakes nothing.
        for path in [CI, READY, NOTICE]:
            for action in ACTIONS:
                for event in ['schedule', 'push', 'workflow_dispatch']:
                    self.assertEqual(admitted(event, path, action, True), every)
                    self.assertEqual(admitted(event, path, action, False), every - {'bot-ready'})
                self.assertEqual(admitted('pull_request_target', path, action, True), {'inspect', 'bot-ready'})
                self.assertEqual(admitted('pull_request_target', path, action, False), {'inspect'})
                for original in ['push', 'workflow_dispatch', 'merge_group']:
                    self.assertEqual(admitted('workflow_run', CI, action, True, original), set())


RERUNNER = {'github.repository': 'InnoSquadCorp/InnoFlow', 'github.ref': 'refs/heads/main',
            'github.workflow_ref': 'InnoSquadCorp/InnoFlow/.github/workflows/ci-capacity-rerun.yml@refs/heads/main'}
COVERED = ['.github/workflows/ci.yml', '.github/workflows/swift-6-2.yml']
RELEASES = ['.github/workflows/release-preflight.yml', '.github/workflows/release-evidence.yml', '.github/workflows/cd.yml']


class CapacityRerunAdmissionTests(unittest.TestCase):
    def test_only_a_failed_followed_run_or_an_ended_release_run_starts_the_rerunner(self):
        source = (ROOT / '.github/workflows/ci-capacity-rerun.yml').read_text()
        trigger = source.split('\non:\n', 1)[1].split('\npermissions:\n', 1)[0]
        self.assertEqual(trigger, "  workflow_run:\n"
                         "    workflows: [CI, Swift 6.2 (advisory), Release Preflight, Release Evidence Producer, Release Gate]\n"
                         "    types: [completed]\n  schedule:\n    - cron: '23 * * * *'\n  workflow_dispatch:\n")
        expr = condition(source, 'capacity-rerun')
        others = ['.github/workflows/docs.yml', '.github/workflows/coverage.yml', '.github/workflows/dependabot-ready.yml']
        conclusions = ['success', 'failure', 'cancelled', 'skipped', 'timed_out', 'action_required', 'startup_failure', '']
        for event in ['workflow_run', 'schedule', 'workflow_dispatch']:
            for path in COVERED + RELEASES + others:
                for conclusion in conclusions:
                    values = {**RERUNNER, 'github.event_name': event, 'github.event.workflow_run.path': path,
                              'github.event.workflow_run.conclusion': conclusion}
                    # A notification is only a wake-up: it starts the job only when the run
                    # can need a rerun, or when a release run ended and deferred ones may go.
                    expected = event != 'workflow_run' or path in RELEASES or (
                        path in COVERED and conclusion in {'failure', 'cancelled'})
                    with self.subTest(event=event, path=path, conclusion=conclusion):
                        self.assertEqual(evaluate(expr, values), expected)
                        for key in RERUNNER:
                            self.assertFalse(evaluate(expr, {**values, key: 'untrusted'}))
