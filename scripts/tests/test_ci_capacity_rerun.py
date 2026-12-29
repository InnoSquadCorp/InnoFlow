"""Jobs GitHub never gave a hosted runner are rerun a bounded number of times, and nothing else is."""
import copy
from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest import mock
import urllib.error

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('capacity_rerun', ROOT / 'scripts/ci-capacity-rerun.py')
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
operations_spec = importlib.util.spec_from_file_location('operations', ROOT / 'scripts/check-public-operations.py')
operations = importlib.util.module_from_spec(operations_spec)
operations_spec.loader.exec_module(operations)
policy_spec = importlib.util.spec_from_file_location('ci_policy', ROOT / 'scripts/ci-policy.py')
policy = importlib.util.module_from_spec(policy_spec)
policy_spec.loader.exec_module(policy)
P = r.P

REPO = dict(id=100, full_name=P.REPOSITORY)
HEAD, TIP, BASE, MERGE = 'a' * 40, 'b' * 40, 'd' * 40, 'e' * 40
PR = 77
NOTICE = 'Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.'
WORKFLOW_IDS = {r.CI: 10, r.MINIMUM: 20, **{path: 30 + index for index, path in enumerate(r.RELEASES)}}
TRUSTED = dict(GITHUB_REPOSITORY=P.REPOSITORY, GITHUB_REF='refs/heads/main', GITHUB_JOB=r.JOB,
               GITHUB_WORKFLOW_REF=f'{P.REPOSITORY}/{r.WORKFLOW}@refs/heads/main', GH_TOKEN='token')
SMOKE = 'Canonical Sample UI Smoke Tests'
DOCS = 'Documentation / Build Documentation'
LANE = 'Core and Sample Packages (Swift 6.2, advisory)'
# The ci.yml job ids of the fake's jobs, which the gates compare.
NEEDS_IDS = {'CI Plan': 'ci-plan', 'Lint': 'lint', 'Package Tests (Core)': 'tests', SMOKE: 'sample-ui-tests',
             'Coverage Gate / coverage': 'coverage', DOCS: 'documentation', 'Build Documentation': 'docs-required'}
FULL_PLAN = policy.make_plan('workflow_dispatch', {}, [])
STALE = 'source verification is stale or from the future'
# More reads than any test needs: a loop that never ends fails its test.
READ_LIMIT = 500


def annotate(command):
    """The annotation GitHub makes of the `::error title=…::…` command ci-policy.py prints."""
    found = re.fullmatch(r'::error title=([^:\r\n]*)::(.*)', command)
    assert found, command
    def unescape(text):
        return text.replace('%0D', '\r').replace('%0A', '\n').replace('%25', '%')
    return dict(annotation_level='failure', title=unescape(found[1]), message=unescape(found[2]))


def ago(hours):
    return (datetime.now(timezone.utc) - timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%SZ')


def title(number=PR, head=HEAD):
    return (f'CI validation v2 pr:{number} head:{head} base:{BASE} source:{MERGE} '
            'release:false asan:false concurrency:false')


class FakeGitHub:
    """GitHub as the rerunner reads it: runs, jobs, annotations, pull requests and main."""

    def __init__(self):
        self.workflows = {path: dict(id=number, path=path, state='active') for path, number in WORKFLOW_IDS.items()}
        self.tip = TIP
        self.pulls = {PR: dict(number=PR, state='open', base=dict(ref='main', repo=REPO), head=dict(sha=HEAD, repo=REPO))}
        self.runs, self.jobs, self.annotations = {}, {}, {}
        self.posts, self.accept, self.broken, self.reads = [], True, set(), []
        self.next_check = 5000
        # A failed gate's reason as a test sets it (None: the gate gives none); by
        # default ci-policy.py itself gives it from the results of the run's jobs.
        self.reasons = {}
        # How many reads of a list GitHub answers with a count its pages disagree with.
        self.truncated = {}
        self.checks = {}
        # How many more times GitHub answers a read with a server error, and the
        # shared client's budget of GETs it sends again after one.
        self.server_errors = {}
        self.retries_left = P.GET_RETRY_BUDGET

    def read(self, route):
        """Record a read; a rerunner that never stops reading fails instead of hanging."""
        path = self.local(route)
        self.reads.append(path)
        assert len(self.reads) <= READ_LIMIT, 'the rerunner keeps reading'
        # As the shared client does, pause and send the GET again after a server error.
        pauses = iter(P.GET_RETRY_PAUSES)
        while self.server_errors.get(path, 0) > 0:
            self.server_errors[path] -= 1
            pause = next(pauses, None) if self.retries_left > 0 else None
            if pause is None:
                raise urllib.error.HTTPError('https://api.github.com/' + route, 503, 'Service Unavailable', {}, None)
            self.retries_left -= 1
            r.time.sleep(pause)
        return path

    def run(self, run_id, path=r.CI, number=30, hours=1, **fields):
        """A completed failed run of `path` whose first attempt lost the jobs named in `lost`."""
        lost = fields.pop('lost', [LANE] if path == r.MINIMUM else [SMOKE])
        run = dict(id=run_id, run_number=number, run_attempt=1, workflow_id=WORKFLOW_IDS[path], path=path,
                   repository=REPO, head_repository=REPO, status='completed', conclusion='failure',
                   created_at=ago(hours), head_sha=HEAD, head_branch='feature', event='pull_request',
                   display_title=title())
        if path == r.MINIMUM:
            run.update(event='push', head_branch='main', head_sha=TIP, display_title='Swift 6.2 (advisory)')
        run.update(fields)
        self.runs[run_id] = run
        names = [LANE] if path == r.MINIMUM else \
            ['CI Plan', 'Lint', 'Package Tests (Core)', SMOKE, 'Coverage Gate / coverage', DOCS, 'CI Required', 'Build Documentation']
        gates = r.COVERED.get(path, {})
        jobs = []
        for name in names:
            self.next_check += 1
            job = dict(id=self.next_check, name=name, status='completed', conclusion='success', runner_id=7,
                       runner_name='GitHub Actions 7', steps=[dict(name='Run', status='completed', conclusion='success')],
                       check_run_url=f'https://api.github.com/repos/{P.REPOSITORY}/check-runs/{self.next_check}')
            if name in gates:
                job['steps'] = [dict(name='Set up job', status='completed', conclusion='success'),
                                dict(name=gates[name], status='completed', conclusion='success'),
                                dict(name='Verify prior validation for metadata', status='completed', conclusion='skipped')]
            jobs.append(job)
            self.checks[job['id']] = (run_id, job)
        self.jobs[run_id] = jobs
        for name in lost:
            self.lose(run_id, name)
        return run

    def job(self, run_id, name):
        return next(job for job in self.jobs[run_id] if job['name'] == name)

    def lose(self, run_id, name, *messages):
        job = self.job(run_id, name)
        job.update(conclusion='cancelled', runner_id=0, runner_name='', steps=[])
        self.annotations[job['id']] = [dict(annotation_level='failure', message=m) for m in messages or [r.CAPACITY]]
        self.annotations[job['id']].append(dict(annotation_level='notice', message=NOTICE))
        # The aggregate gates report the lost job and fail in their aggregation step
        # only; Build Documentation needs only CI Plan and the documentation job.
        for gate, step in r.COVERED.get(self.runs[run_id]['path'], {}).items():
            if gate == 'CI Required' or name in (DOCS, 'CI Plan'):
                aggregate = self.job(run_id, gate)
                aggregate['conclusion'] = 'failure'
                next(s for s in aggregate['steps'] if s['name'] == step)['conclusion'] = 'failure'
        return job

    def result(self, job):
        """What a job reports to the gates that need it."""
        if job['conclusion'] in ('success', 'skipped'):
            # A skipped job is one the plan did not select, as the gates expect.
            return 'success'
        if job['conclusion'] == 'cancelled':
            failures = [a for a in self.annotations.get(job['id'], []) if a['annotation_level'] == 'failure']
            lost = job['steps'] == [] and failures and all(a['message'] == r.CAPACITY for a in failures)
            return 'abandoned' if lost else 'cancelled'
        return 'failure'

    def gate_annotations(self, run_id, gate):
        """The annotations of a failed gate: ci-policy.py's reason, as GitHub keeps it, and the exit."""
        if gate['id'] in self.reasons:
            reason = self.reasons[gate['id']]
        else:
            results = {NEEDS_IDS[job['name']]: dict(result=self.result(job))
                       for job in self.jobs[run_id] if job['name'] in NEEDS_IDS and job is not gate}
            names = ('ci-plan', *policy.JOBS) if gate['name'] == 'CI Required' else ('ci-plan', 'documentation')
            reason = gate_reason('evaluate' if gate['name'] == 'CI Required' else 'evaluate-documentation',
                                 {job: results.get(job, dict(result='success')) for job in names})
        exit_code = dict(annotation_level='failure', title='', message='Process completed with exit code 1.')
        return ([annotate(policy.rejection(reason))] if reason is not None else []) + [exit_code]

    def get(self, route):
        path = self.read(route)
        if path in self.broken:
            raise ConnectionError('GitHub API reply broken: IncompleteRead')
        if path == '':
            return copy.deepcopy(REPO)
        if path == 'git/ref/heads/main':
            return dict(ref='refs/heads/main', object=dict(type='commit', sha=self.tip))
        found = re.fullmatch(r'actions/workflows/([\w.-]+)', path)
        if found:
            return copy.deepcopy(self.workflows['.github/workflows/' + found[1]])
        found = re.fullmatch(r'actions/runs/([0-9]+)', path)
        if found:
            return copy.deepcopy(self.runs[int(found[1])])
        found = re.fullmatch(r'pulls/([0-9]+)', path)
        if found:
            return copy.deepcopy(self.pulls[int(found[1])])
        raise AssertionError('unexpected GET ' + route)

    def pages(self, route, key=None):
        path = self.read(route)
        if path in self.broken:
            raise ConnectionError('GitHub API reply broken: IncompleteRead')
        if self.truncated.get(path, 0) > 0:
            self.truncated[path] -= 1
            raise P.Rejected('truncated API pages')
        found = re.fullmatch(r'actions/workflows/([\w.-]+)/runs\?created=%3E%3D(\S+)', path)
        if found:
            assert key == 'workflow_runs'
            return [copy.deepcopy(run) for run in self.runs.values()
                    if run['path'] == '.github/workflows/' + found[1] and run['created_at'] >= found[2]]
        found = re.fullmatch(r'actions/runs/([0-9]+)/attempts/([0-9]+)/jobs', path)
        if found:
            assert key == 'jobs' and int(found[2]) == self.runs[int(found[1])]['run_attempt']
            return copy.deepcopy(self.jobs[int(found[1])])
        found = re.fullmatch(r'check-runs/([0-9]+)/annotations', path)
        if found:
            check = int(found[1])
            if check not in self.annotations and check in self.checks:
                run_id, job = self.checks[check]
                if job['name'] in r.COVERED.get(self.runs[run_id]['path'], {}) and job['conclusion'] == 'failure':
                    return self.gate_annotations(run_id, job)
            return copy.deepcopy(self.annotations.get(check, []))
        # Only each workflow's own run lists: the repository's lists are not read.
        found = re.fullmatch(r'actions/workflows/([\w.-]+)/runs\?status=(queued|in_progress)', path)
        if found:
            assert key == 'workflow_runs'
            return [copy.deepcopy(run) for run in self.runs.values()
                    if run['path'] == '.github/workflows/' + found[1] and run['status'] == found[2]]
        raise AssertionError('unexpected page read ' + route)

    def mutate(self, method, route, payload):
        self.posts.append((method, self.local(route), copy.deepcopy(payload)))
        found = re.fullmatch(r'actions/runs/([0-9]+)/rerun-failed-jobs', self.local(route))
        assert method == 'POST' and found and payload == {}
        if not self.accept:
            raise OSError('lost reply')
        self.runs[int(found[1])].update(run_attempt=self.runs[int(found[1])]['run_attempt'] + 1,
                                        status='queued', conclusion=None)

    @staticmethod
    def local(route):
        prefix = f'repos/{P.REPOSITORY}'
        assert route == prefix or route.startswith(prefix + '/'), route
        return route[len(prefix) + 1:]


def gate_reason(command, needs):
    """The reason ci-policy.py gives for a gate as ci.yml runs it, or None when it passes.

    CI Plan's outputs, the plan and the reuse proof, are empty unless it succeeded.
    """
    planned = needs['ci-plan']['result'] == 'success'
    environment = dict(CI_PLAN=json.dumps(FULL_PLAN) if planned else '', CI_REUSE='{}' if planned else '',
                       CI_NEEDS=json.dumps(needs))
    with mock.patch.dict(os.environ, environment), mock.patch.object(sys, 'argv', ['ci-policy.py', command]), \
            mock.patch('sys.stdout', new_callable=io.StringIO) as out, mock.patch('sys.stderr', new_callable=io.StringIO):
        status = policy.main()
    commands = [line for line in out.getvalue().splitlines() if line.startswith('::error')]
    assert status == (1 if commands else 0), out.getvalue()
    return annotate(commands[0])['message'] if commands else None


def plan(api, run_id, path=r.CI):
    return r.plan(api, path, run_id, REPO['id'])


class CapacityRerunTests(unittest.TestCase):
    def run_job(self, api, event='schedule', notified=None, **environment):
        """The rerun job's exit status and printed lines, as GitHub would start it."""
        with tempfile.TemporaryDirectory() as temp:
            event_path = Path(temp) / 'event.json'
            event_path.write_text(json.dumps({'workflow_run': {'id': notified}} if notified else {}))
            values = dict(TRUSTED, GITHUB_EVENT_NAME=event, GITHUB_EVENT_PATH=str(event_path), **environment)
            with mock.patch.object(P, 'GitHub', return_value=api), mock.patch.dict(os.environ, values, clear=True), \
                    mock.patch.object(r.time, 'sleep') as sleep, mock.patch('sys.stdout', new_callable=io.StringIO) as out, \
                    mock.patch('sys.stderr', new_callable=io.StringIO) as err:
                status = r.main()
        self.sleeps = [call.args[0] for call in sleep.call_args_list]
        return status, out.getvalue(), err.getvalue()

    def test_reruns_a_validation_whose_only_failures_are_lost_runners(self):
        api = FakeGitHub()
        api.run(901)
        label, target, reason = plan(api, 901)
        self.assertEqual((target, reason), (dict(path=r.CI, run=901, attempt=1, head=HEAD, queue=f'pr:{PR}'), None))
        status, out, _ = self.run_job(api, 'workflow_run', 901)
        self.assertEqual(status, 0)
        self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])
        self.assertIn(f'ci.yml run 901 (pr:{PR}) attempt 1: failed jobs rerun as attempt 2', out)
        # Several lost jobs, a skipped job and the documentation gate change nothing.
        api = FakeGitHub()
        api.run(902, lost=['Lint', 'Package Tests (Core)', SMOKE, DOCS])
        api.job(902, 'Coverage Gate / coverage').update(conclusion='skipped', steps=[])
        self.assertIsNotNone(plan(api, 902)[1])

    def test_reruns_main_ci_and_the_swift_6_2_lane(self):
        api = FakeGitHub()
        api.run(911, event='push', head_branch='main', head_sha=TIP, display_title='CI validation / push / refs/heads/main')
        api.run(921, r.MINIMUM, number=5)
        self.assertEqual(plan(api, 911)[1]['queue'], 'main')
        self.assertEqual(plan(api, 921, r.MINIMUM)[1]['queue'], 'main')
        status, out, _ = self.run_job(api)
        self.assertEqual(status, 0, out)
        self.assertEqual(sorted(route for _, route, _ in api.posts),
                         ['actions/runs/911/rerun-failed-jobs', 'actions/runs/921/rerun-failed-jobs'])
        # A Dependabot merge reaches main without a push; its recovery dispatch is main CI.
        api = FakeGitHub()
        api.run(912, event='workflow_dispatch', head_branch='main', head_sha=TIP, display_title='CI / Dependabot merge #45')
        self.assertEqual(plan(api, 912)[1]['queue'], 'dependabot:45')

    def test_a_dependabot_recovery_dispatch_has_its_own_queue(self):
        # ci.yml queues it by its PR (`…-dependabot-<N>`), apart from main's push and dispatch runs.
        main_run = dict(event='push', head_branch='main', head_sha=TIP, display_title='CI validation / push / refs/heads/main')
        recovery = dict(main_run, event='workflow_dispatch', display_title='CI / Dependabot merge #45')
        dispatch = dict(main_run, event='workflow_dispatch', display_title='CI validation / workflow_dispatch / refs/heads/main')
        waiting = dict(status='queued', conclusion=None, lost=[])
        # A newer ordinary dispatch supersedes main's push run, not the recovery run.
        api = FakeGitHub()
        api.run(911, number=35, hours=3, **main_run)
        api.run(912, number=36, hours=2, **recovery)
        api.run(913, number=37, hours=1, **waiting, **dispatch)
        self.assertEqual(plan(api, 911)[2], 'a newer run of its queue supersedes it')
        status, _, err = self.run_job(api)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/912/rerun-failed-jobs', {})])
        # A newer recovery run supersedes the older one of its PR, not main's push run.
        api = FakeGitHub()
        api.run(911, number=35, hours=3, **main_run)
        api.run(912, number=36, hours=2, **recovery)
        api.run(914, number=38, hours=1, **waiting, **recovery)
        api.run(915, number=39, hours=1, **waiting, **dict(recovery, display_title='CI / Dependabot merge #46'))
        self.assertEqual(plan(api, 912)[2], 'a newer run of its queue supersedes it')
        status, _, err = self.run_job(api)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/911/rerun-failed-jobs', {})])
        # Only a dispatch of ci.yml carries that queue: a push or a lane run of that title stays on main's.
        api = FakeGitHub()
        api.run(916, **dict(recovery, event='push'))
        api.run(921, r.MINIMUM, number=5, display_title='CI / Dependabot merge #45', event='workflow_dispatch')
        self.assertEqual(plan(api, 916)[1]['queue'], 'main')
        self.assertEqual(plan(api, 921, r.MINIMUM)[1]['queue'], 'main')

    def test_each_attempt_is_rerun_until_the_bound(self):
        for attempt in range(1, r.MAX_ATTEMPT + 2):
            api = FakeGitHub()
            api.run(901, run_attempt=attempt)
            with self.subTest(attempt=attempt):
                label, target, reason = plan(api, 901)
                if attempt < r.MAX_ATTEMPT:
                    self.assertEqual(target['attempt'], attempt)
                else:
                    self.assertIsNone(target)
                    self.assertEqual(reason, f'reached the bound of {r.MAX_ATTEMPT} attempts; a person decides')
        self.assertEqual(r.MAX_ATTEMPT, 8)

    def test_the_change_s_own_verdict_is_never_rerun(self):
        def job(name):
            return lambda a: a.job(901, name)
        main_run = dict(event='push', head_branch='main', head_sha=TIP, display_title='CI validation / push / refs/heads/main')
        cases = {
            'a real failure': lambda a: job('Lint')(a).update(conclusion='failure'),
            'a timeout': lambda a: job('Lint')(a).update(conclusion='timed_out'),
            'a job a runner took': lambda a: job(SMOKE)(a).update(runner_id=1000052823, runner_name='GitHub Actions 1000052823'),
            'a job whose steps ran': lambda a: job(SMOKE)(a).update(steps=[dict(name='Set up job', status='completed', conclusion='success')]),
            'a run a newer push cancelled': lambda a: a.lose(901, SMOKE, 'Canceling since a higher priority waiting request for ci-CI-77-validation exists'),
            'a run a person cancelled': lambda a: a.lose(901, SMOKE, 'The run was canceled by @someone.'),
            'a person cancelled what capacity left': lambda a: a.lose(901, 'Lint', 'The run was canceled by @someone.'),
            'capacity and another failure on one job': lambda a: a.lose(901, SMOKE, r.CAPACITY, 'The operation was canceled.'),
            'the capacity notice only': lambda a: a.annotations.update({job(SMOKE)(a)['id']: [dict(annotation_level='notice', message=NOTICE)]}),
            'the capacity text as a warning': lambda a: a.annotations.update({job(SMOKE)(a)['id']: [dict(annotation_level='warning', message=r.CAPACITY)]}),
            'an aggregate that failed outside its aggregation': lambda a: job('CI Required')(a)['steps'][0].update(conclusion='failure'),
            'an aggregate whose aggregation step did not fail': lambda a: job('CI Required')(a)['steps'][1].update(conclusion='cancelled'),
            'an aggregate without its aggregation step': lambda a: job('CI Required')(a)['steps'][1].update(name='Something else'),
            'an aggregate alone': lambda a: job(SMOKE)(a).update(conclusion='success', runner_id=7, runner_name='x', steps=[dict(name='Run', status='completed', conclusion='success')]),
            # A run cancelled while it waited for its concurrency group never had jobs.
            'an attempt cancelled before it had jobs': lambda a: (a.runs[901].update(conclusion='cancelled'), a.jobs.update({901: []})),
            'a run still running': lambda a: a.runs[901].update(status='in_progress', conclusion=None),
            'a run that succeeded': lambda a: a.runs[901].update(conclusion='success'),
            'a newer validation of the PR': lambda a: a.run(903, number=31, hours=0.5, status='queued', conclusion=None, lost=[]),
            'a newer validation of the PR that also failed': lambda a: a.run(903, number=31, hours=0.5),
            'a PR head that moved': lambda a: a.pulls[PR]['head'].update(sha=TIP),
            'a closed PR': lambda a: a.pulls[PR].update(state='closed'),
            'a PR into another base': lambda a: a.pulls[PR]['base'].update(ref='develop'),
            'a fork PR': lambda a: a.pulls[PR]['head'].update(repo=dict(id=999)),
            'a run from a fork': lambda a: a.runs[901].update(head_repository=dict(id=999)),
            'a metadata-only run': lambda a: a.runs[901].update(display_title=f'CI metadata-only v1 pr:{PR} head:{HEAD} base:{BASE} action:edited source:{MERGE}'),
            'a title naming another head': lambda a: a.runs[901].update(display_title=title(head=TIP)),
            'a forged title': lambda a: a.runs[901].update(display_title='CI validation v2 forged'),
            'a merge queue run': lambda a: a.runs[901].update(event='merge_group', head_branch='gh-readonly-queue/main/pr-77'),
            'a develop push': lambda a: a.runs[901].update(event='push', head_branch='develop'),
            'a main run main moved past': lambda a: (a.runs[901].update(main_run), setattr(a, 'tip', HEAD), a.runs[901].update(head_sha=TIP)),
            'a main run a newer main run supersedes': lambda a: (a.runs[901].update(main_run), a.run(904, number=32, hours=0.5, lost=[], status='completed', conclusion='success', **main_run)),
        }
        for name, change in cases.items():
            api = FakeGitHub()
            api.run(901)
            change(api)
            with self.subTest(name):
                label, target, reason = plan(api, 901)
                self.assertIsNone(target)
                self.assertTrue(reason, label)
                status, out, err = self.run_job(api, 'workflow_run', 901)
                self.assertEqual((status, api.posts), (0, []), out + err)

    def test_a_swift_6_2_run_off_main_or_superseded_is_left_alone(self):
        for name, fields, newer in [('a branch run', dict(head_branch='swift-6.2-fix'), False),
                                    ('a newer lane run', {}, True), ('a lost and a failed job', {}, False)]:
            api = FakeGitHub()
            api.run(921, r.MINIMUM, number=5, **fields)
            if newer:
                api.run(922, r.MINIMUM, number=6, hours=0.5, status='queued', conclusion=None, lost=[])
            if name == 'a lost and a failed job':
                api.jobs[921].append(dict(api.jobs[921][0], id=4999, name='Other', conclusion='failure', runner_id=7,
                                          runner_name='x', steps=[dict(name='Run', status='completed', conclusion='failure')]))
            with self.subTest(name):
                self.assertIsNone(plan(api, 921, r.MINIMUM)[1])
        # The lane has no aggregate gate: a job named like CI's is a failure like any other.
        api = FakeGitHub()
        api.run(921, r.MINIMUM, number=5)
        api.jobs[921].append(dict(api.jobs[921][0], id=4999, name='CI Required', conclusion='failure', runner_id=7, runner_name='x',
                                  steps=[dict(name=r.METADATA.GATES['CI Required'], status='completed', conclusion='failure')]))
        self.assertIsNone(plan(api, 921, r.MINIMUM)[1])

    def test_release_runs_are_never_rerun_and_defer_every_rerun_while_they_run(self):
        api = FakeGitHub()
        api.run(901)
        api.run(931, r.RELEASES[0], number=3, event='workflow_dispatch', head_branch='main', head_sha=TIP,
                display_title='Release Preflight', lost=[])
        api.jobs[931] = [dict(api.jobs[901][3], id=4900)]
        api.annotations[4900] = [dict(annotation_level='failure', message=r.CAPACITY)]
        # The completion of a release run is a wake-up for a scan; the release run itself is not followed.
        status, out, err = self.run_job(api, 'workflow_run', 931)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])
        self.assertNotIn('931', out)
        for running in ('queued', 'in_progress'):
            api = FakeGitHub()
            api.run(901)
            api.run(931, r.RELEASES[2], number=3, event='push', head_branch='6.2.0', head_sha=TIP,
                    display_title='Release Gate', status=running, conclusion=None, lost=[])
            with self.subTest(running=running):
                status, out, err = self.run_job(api, 'workflow_run', 901)
                self.assertEqual((status, api.posts), (0, []), err)
                self.assertIn(f'deferred while release run 931 of {r.RELEASES[2]} waits for or holds a runner', out)
        # The state of release runs is read again right before each request, so one that
        # starts while earlier runs are handled defers the rest, which are not read again.
        api = FakeGitHub()
        api.pulls[46] = dict(api.pulls[PR], number=46, head=dict(sha=TIP, repo=REPO))
        api.pulls[78] = dict(api.pulls[PR], number=78, head=dict(sha=BASE, repo=REPO))
        api.run(901, number=30, hours=2)
        api.run(902, number=31, hours=1, head_sha=TIP, display_title=title(46, TIP))
        api.run(903, number=32, hours=1, head_sha=BASE, display_title=title(78, BASE))
        rerun = api.mutate
        def mutate(method, route, payload):
            rerun(method, route, payload)
            api.run(931, r.RELEASES[1], number=3, event='workflow_dispatch', head_branch='main', head_sha=TIP,
                    display_title='Release Evidence Producer', status='queued', conclusion=None, lost=[])
        api.mutate = mutate
        status, out, err = self.run_job(api)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/902/rerun-failed-jobs', {})])
        self.assertIn(f'ci.yml run 901 (pr:{PR}) attempt 1: deferred while release run 931 of {r.RELEASES[1]}', out)
        self.assertIn('ci.yml run 903 (pr:78) attempt 1: deferred while release run 931', out)
        self.assertEqual(api.reads.count('actions/runs/903'), 1)
        # A release state that cannot be read keeps that run's checks; the next request reads it again.
        api = FakeGitHub()
        api.pulls[46] = dict(api.pulls[PR], number=46, head=dict(sha=TIP, repo=REPO))
        api.run(901, number=30, hours=2)
        api.run(902, number=31, hours=1, head_sha=TIP, display_title=title(46, TIP))
        read = api.pages
        reads = []
        def pages(route, key=None):
            if route.endswith(f'/actions/workflows/{Path(r.RELEASES[0]).name}/runs?status=queued'):
                reads.append(route)
                if len(reads) == 1:
                    raise ConnectionError('GitHub API reply broken: IncompleteRead')
            return read(route, key)
        api.pages = pages
        status, out, err = self.run_job(api)
        self.assertEqual(status, 1, out)
        self.assertIn('ci.yml run 902 (pr:46) attempt 1: no capacity rerun: GitHub API reply broken', err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])
        self.assertEqual(len(reads), 2)
        # A notification from any other workflow is refused.
        api = FakeGitHub()
        api.run(901)
        api.runs[901]['path'] = '.github/workflows/docs.yml'
        status, _, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts), (1, []))
        self.assertIn('notification from a workflow this job does not follow', err)

    def test_a_scan_considers_only_the_newest_run_of_each_queue_within_its_window(self):
        api = FakeGitHub()
        api.run(901, number=30, hours=5)
        api.run(902, number=31, hours=4)
        api.pulls[46] = dict(api.pulls[PR], number=46, head=dict(sha=TIP, repo=REPO))
        api.run(905, number=34, hours=24 * r.SCAN_DAYS + 1, head_sha=TIP, display_title=title(46, TIP))
        main_run = dict(event='push', head_branch='main', head_sha=TIP, display_title='CI validation / push / refs/heads/main')
        api.run(911, number=35, hours=3, **main_run)
        api.run(912, number=36, hours=2, status='completed', conclusion='success', lost=[], **main_run)
        with mock.patch.object(r, 'plan', wraps=r.plan) as planned:
            status, out, err = self.run_job(api)
        self.assertEqual(status, 0, err)
        # The older validation of PR 77 and main run 911 are superseded; PR 46's only run is too old for a scan.
        self.assertEqual([call.args[2] for call in planned.call_args_list], [902])
        self.assertEqual(api.posts, [('POST', 'actions/runs/902/rerun-failed-jobs', {})])
        # A notification reaches a run of any age.
        api = FakeGitHub()
        api.pulls[46] = dict(api.pulls[PR], number=46, head=dict(sha=TIP, repo=REPO))
        api.run(905, number=34, hours=24 * r.SCAN_DAYS + 1, head_sha=TIP, display_title=title(46, TIP))
        self.assertEqual(self.run_job(api, 'workflow_run', 905)[0], 0)
        self.assertEqual(api.posts, [('POST', 'actions/runs/905/rerun-failed-jobs', {})])

    def test_the_request_rechecks_the_run_right_before_posting(self):
        def newer(a):
            a.run(903, number=31, hours=0.5, status='queued', conclusion=None, lost=[])
        for name, change, expected in [
                ('another rerun started', lambda a: a.runs[901].update(run_attempt=2, status='queued', conclusion=None), 'changed meanwhile; left alone'),
                ('a newer validation arrived', newer, 'a newer run of its queue supersedes it'),
                ('the PR moved', lambda a: a.pulls[PR]['head'].update(sha=TIP), f'PR {PR} no longer awaits this head into main')]:
            api = FakeGitHub()
            api.run(901)
            label, target, _ = plan(api, 901)
            change(api)
            with self.subTest(name):
                self.assertEqual(r.request(r.Recounting(api), label, target, REPO['id']), f'{label}: {expected}')
                self.assertEqual(api.posts, [])

    def test_a_pause_among_the_reads_before_the_request_makes_them_all_again(self):
        # CodeRabbit on PR 127: while a list waits to be read again, a newer run of
        # the queue can start, and a rerun of the older run would cancel it.
        releases = [f'actions/workflows/{Path(path).name}/runs?status={status}'
                    for path in r.RELEASES for status in ('queued', 'in_progress')]

        def newer(a):
            a.run(903, number=31, hours=0.5, status='queued', conclusion=None, lost=[])

        def release(a):
            a.run(931, r.RELEASES[2], number=3, event='push', head_branch='6.2.0', head_sha=TIP,
                  display_title='Release Gate', status='queued', conclusion=None, lost=[])

        changes = [
            ('a newer validation arrived', newer, 'a newer run of its queue supersedes it'),
            ('the PR moved', lambda a: a.pulls[PR]['head'].update(sha=TIP), f'PR {PR} no longer awaits this head into main'),
            ('another rerun started', lambda a: a.runs[901].update(run_attempt=2, status='queued', conclusion=None),
             'changed meanwhile; left alone'),
            ('a release run started', release, r.Deferred),
            ('nothing changed', lambda a: None, 'failed jobs rerun as attempt 2; its jobs decide the checks'),
        ]
        # A pause before a list read again here, or before a GET the shared client
        # sends again after a server error, such as the pull request's after the queue.
        pauses = [('list read again', 'queue'), ('list read again', 0), ('list read again', -1),
                  ('GET sent again', 'pull'), ('GET sent again', -1)]
        for name, change, expected in changes:
            for kind, where in pauses:
                api = FakeGitHub()
                api.run(901)
                label, target, _ = plan(api, 901)
                queue = f"actions/workflows/ci.yml/runs?created=%3E%3D{api.runs[901]['created_at']}"
                paused = queue if where == 'queue' else f'pulls/{PR}' if where == 'pull' else releases[where]
                (api.truncated if kind == 'list read again' else api.server_errors)[paused] = 1
                start = len(api.reads)
                with self.subTest(name, pause=kind, where=paused), \
                        mock.patch.object(r.time, 'sleep', side_effect=lambda seconds: change(api)) as sleep, \
                        mock.patch('sys.stderr', new_callable=io.StringIO):
                    if expected is r.Deferred:
                        with self.assertRaises(r.Deferred):
                            r.request(r.Recounting(api), label, target, REPO['id'])
                    else:
                        self.assertEqual(r.request(r.Recounting(api), label, target, REPO['id']), f'{label}: {expected}')
                    self.assertEqual([call.args[0] for call in sleep.call_args_list], [5])
                    if name != 'nothing changed':
                        self.assertEqual(api.posts, [])
                        continue
                    # The request follows a whole round of reads without a pause.
                    reads = ['actions/runs/901', queue, f'pulls/{PR}', *releases]
                    # A list read again is read twice here; the shared client sends a GET again itself.
                    first = (reads[:reads.index(paused) + 1] + reads[reads.index(paused):]
                             if kind == 'list read again' else reads)
                    self.assertEqual(api.reads[start:], [*first, *reads, 'actions/runs/901'])
                    self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])
        # The pauses of one run of the job bound the rounds: when each round pauses
        # once, the fifth finds the budget spent and the target is refused.
        api = FakeGitHub()
        api.run(901)
        label, target, _ = plan(api, 901)
        read, sent = api.pages, []

        def pages(route, key=None):
            if api.local(route) == releases[0]:
                sent.append(route)
                assert len(sent) <= 2 * r.COUNT_RETRY_BUDGET + 1, 'the rounds never end'
                if len(sent) % 2:
                    raise P.Rejected(r.TRUNCATED)
            return read(route, key)

        api.pages = pages
        with mock.patch.object(r.time, 'sleep') as sleep, mock.patch('sys.stderr', new_callable=io.StringIO):
            with self.assertRaises(P.Rejected) as raised:
                r.request(r.Recounting(api), label, target, REPO['id'])
        self.assertEqual(str(raised.exception), f'{r.TRUNCATED}: repos/{P.REPOSITORY}/{releases[0]}')
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [5] * r.COUNT_RETRY_BUDGET)
        self.assertEqual((len(sent), api.posts), (2 * r.COUNT_RETRY_BUDGET + 1, []))
        # So does the shared client's budget: when the pull request's GET meets a
        # server error in every round, the fifth is not sent again and ends them.
        api = FakeGitHub()
        api.run(901)
        label, target, _ = plan(api, 901)
        get_once = api.get

        def get(route):
            if api.local(route) == f'pulls/{PR}':
                api.server_errors[f'pulls/{PR}'] = 1
            return get_once(route)

        api.get = get
        with mock.patch.object(r.time, 'sleep') as sleep, mock.patch('sys.stderr', new_callable=io.StringIO):
            with self.assertRaises(urllib.error.HTTPError):
                r.request(r.Recounting(api), label, target, REPO['id'])
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [5] * P.GET_RETRY_BUDGET)
        # plan() read the pull request once; then five rounds did.
        self.assertEqual((api.reads.count(f'pulls/{PR}'), api.posts), (1 + P.GET_RETRY_BUDGET + 1, []))

    def test_a_get_the_shared_client_sends_again_is_a_pause(self):
        # CodeRabbit on PR 127: the shared client pauses before it sends a GET again
        # after a server error, and Recounting reads that pause from the client's budget.
        rerunner = r.Recounting(P.GitHub(token='test'))
        replies = [urllib.error.HTTPError(f'https://api.github.com/repos/{P.REPOSITORY}', 503, 'Service Unavailable', {}, None),
                   (dict(REPO), {})]

        def send(method, path, payload):
            reply = replies.pop(0)
            if isinstance(reply, Exception):
                raise reply
            return reply

        rerunner.api.send = send
        with mock.patch.object(r.time, 'sleep') as sleep, mock.patch('sys.stderr', new_callable=io.StringIO):
            self.assertEqual(rerunner.paused, 0)
            self.assertEqual(r.repository(rerunner), REPO['id'])
        self.assertEqual(([call.args[0] for call in sleep.call_args_list], rerunner.paused, replies), ([5], 1, []))
        # docs/CI_GATES.md names these numbers.
        self.assertEqual((P.GET_RETRY_PAUSES, P.GET_RETRY_BUDGET, sorted(P.RETRYABLE_GET_STATUS)),
                         ((5, 15), 4, [500, 502, 503, 504]))

    def test_a_run_whose_ci_plan_lost_its_runner_is_rerun(self):
        # The gates then get no plan; they name CI Plan rather than the empty JSON
        # (CodeRabbit on PR 127), so the run is rerun as before gates gave reasons.
        api = FakeGitHub()
        api.run(901, lost=['CI Plan'])
        for job in api.jobs[901]:
            if job['name'] not in ('CI Plan', *r.COVERED[r.CI]):
                job.update(conclusion='skipped', runner_id=0, runner_name='', steps=[])
        for gate in r.COVERED[r.CI]:
            with self.subTest(gate):
                self.assertEqual(api.gate_annotations(901, api.job(901, gate))[0]['message'],
                                 "ci-plan: expected success, got 'abandoned'")
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])

    def test_an_unconfirmed_request_is_reported_without_a_second_post(self):
        api = FakeGitHub()
        api.run(901)
        api.accept = False
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual(status, 1)
        self.assertEqual(len(api.posts), 1)
        self.assertIn('rerun request raised OSError: lost reply', err)
        self.assertIn('rerun outcome unconfirmed; no automatic retry', err)

    def test_unreadable_evidence_rejects_one_run_and_leaves_the_others(self):
        for name, change in [('an inactive workflow', lambda a: a.workflows[r.CI].update(state='disabled_manually')),
                             ('a foreign check association', lambda a: a.job(901, SMOKE).update(check_run_url='https://example.com/1')),
                             ('a malformed creation time', lambda a: a.runs[901].update(created_at='yesterday')),
                             ('a broken reply', lambda a: a.broken.add('actions/runs/901/attempts/1/jobs'))]:
            api = FakeGitHub()
            api.run(901, hours=2)
            api.run(921, r.MINIMUM, number=5)
            change(api)
            with self.subTest(name):
                status, out, err = self.run_job(api)
                self.assertEqual(status, 1, out)
                self.assertIn('ci.yml run 901', err)
                self.assertEqual(api.posts, [('POST', 'actions/runs/921/rerun-failed-jobs', {})])
        # A scan follows only runs whose title binds their head; a notification names its run.
        api = FakeGitHub()
        api.run(901, head_sha='main')
        status, _, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts), (1, []))
        self.assertIn('ci.yml run 901: no capacity rerun: unverifiable run identity', err)

    def test_only_the_trusted_background_job_runs(self):
        for change in (dict(GITHUB_EVENT_NAME='pull_request_target'), dict(GITHUB_EVENT_NAME='push'),
                       dict(GITHUB_JOB='metadata-rerun'), dict(GITHUB_REF='refs/heads/unmerged'),
                       dict(GITHUB_REPOSITORY='someone/InnoFlow'),
                       dict(GITHUB_WORKFLOW_REF=f'{P.REPOSITORY}/.github/workflows/dependabot-auto-merge.yml@refs/heads/main'),
                       dict(GITHUB_WORKFLOW_REF=f'{P.REPOSITORY}/{r.WORKFLOW}@refs/heads/feature')):
            api = FakeGitHub()
            api.run(901)
            event = change.pop('GITHUB_EVENT_NAME', 'schedule')
            with self.subTest(change=change, event=event):
                status, _, err = self.run_job(api, event, **change)
                self.assertEqual((status, api.posts), (1, []))
                self.assertIn('Capacity rerun rejected', err)
        for event in ({}, {'workflow_run': {}}, {'workflow_run': {'id': '901'}}, {'workflow_run': {'id': -1}}, []):
            api = FakeGitHub()
            api.run(901)
            with tempfile.TemporaryDirectory() as temp, self.subTest(event=event):
                path = Path(temp) / 'event.json'
                path.write_text(json.dumps(event))
                values = dict(TRUSTED, GITHUB_EVENT_NAME='workflow_run', GITHUB_EVENT_PATH=str(path))
                with mock.patch.object(P, 'GitHub', return_value=api), mock.patch.dict(os.environ, values, clear=True), \
                        mock.patch('sys.stderr', new_callable=io.StringIO):
                    self.assertEqual(r.main(), 1)
                self.assertEqual(api.posts, [])

    def test_a_failed_gate_must_blame_only_lost_jobs(self):
        main_run = dict(event='push', head_branch='main', head_sha=TIP, display_title='CI validation / push / refs/heads/main')
        # ci-policy.py's own reasons: CI Required blames the lost job; with the documentation job
        # lost, it blames the documentation gate's failure, which that gate blames on the lost job.
        api = FakeGitHub()
        api.run(901)
        self.assertEqual(r.gate_reason(api, api.job(901, 'CI Required')), "sample-ui-tests: expected success, got 'abandoned'")
        self.assertIsNotNone(plan(api, 901)[1])
        api = FakeGitHub()
        api.run(901, lost=[DOCS])
        self.assertEqual(r.gate_reason(api, api.job(901, 'CI Required')), "docs-required: expected success, got 'failure'")
        self.assertEqual(r.gate_reason(api, api.job(901, 'Build Documentation')), "documentation: expected success, got 'abandoned'")
        self.assertIsNotNone(plan(api, 901)[1])
        # A gate may also see a lost job as cancelled.
        api = FakeGitHub()
        api.run(901, lost=['Lint'])
        api.reasons[api.job(901, 'CI Required')['id']] = "lint: expected success, got 'cancelled'"
        self.assertIsNotNone(plan(api, 901)[1])
        cases = {
            # Main run 51803175937, attempts 3 and 4 (2026-12-26): jobs lost their runners, and
            # the gate rejected a reuse proof older than 24 hours, which no rerun can freshen.
            'a stale reuse proof': ('CI Required', STALE, main_run, [SMOKE]),
            # Every gate that ran before ci-policy.py annotated its reason.
            'a gate that gives no reason': ('CI Required', None, {}, [SMOKE]),
            'a skipped planned job': ('CI Required', "lint: expected success, got 'skipped'", {}, [SMOKE]),
            'a missing result': ('CI Required', 'lint: expected success, got None', {}, [SMOKE]),
            'a job that should have been skipped': ('CI Required', "lint: expected skipped, got 'abandoned'", {}, [SMOKE]),
            'a failure no other gate explains': ('CI Required', "lint: expected success, got 'failure'", {}, [SMOKE]),
            'more than the blame': ('CI Required', "lint: expected success, got 'abandoned' and more", {}, [SMOKE]),
            'a documentation gate with another reason': ('Build Documentation', 'prose proof is not for the current PR base/head', {}, [DOCS]),
            'a documentation gate that gives no reason': ('Build Documentation', None, {}, [DOCS]),
            # Each gate blames the other's failure, and neither blames a lost job.
            'gates that only blame each other': ('Build Documentation', "documentation: expected success, got 'failure'", {}, [DOCS],
                                                 "gate 'CI Required' failed for another reason: \"docs-required: expected success, got 'failure'\""),
        }
        for name, (gate, reason, fields, lost, *refusal) in cases.items():
            api = FakeGitHub()
            api.run(901, lost=lost, **fields)
            api.reasons[api.job(901, gate)['id']] = reason
            expected = refusal[0] if refusal else (f'gate {gate!r} gave no reason' if reason is None else
                                                   f'gate {gate!r} failed for another reason: {reason!r}')
            with self.subTest(name):
                self.assertEqual(plan(api, 901)[1:], (None, expected))
                status, out, err = self.run_job(api, 'workflow_run', 901)
                self.assertEqual((status, api.posts), (0, []), err)
                self.assertIn(expected, out)
        # Several reasons, a reason that is not a failure, or another title give no reason.
        for name, annotations in {
                'two reasons': [annotate(policy.rejection("lint: expected success, got 'abandoned'"))] * 2,
                'a warning': [dict(annotate(policy.rejection("lint: expected success, got 'abandoned'")), annotation_level='warning')],
                'another title': [dict(annotate(policy.rejection("lint: expected success, got 'abandoned'")), title='Lint')]}.items():
            api = FakeGitHub()
            api.run(901)
            api.annotations[api.job(901, 'CI Required')['id']] = annotations
            with self.subTest(name):
                self.assertEqual(plan(api, 901)[2], "gate 'CI Required' gave no reason")
        # The reason is the run's own text: printed as one bounded line, never as a command.
        api = FakeGitHub()
        api.run(901)
        api.reasons[api.job(901, 'CI Required')['id']] = 'stale\n::error::forged ' + 'x' * 500
        status, out, _ = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts), (0, []))
        self.assertFalse([line for line in out.splitlines() if line.startswith('::') or len(line) > 400], out)
        # A gate's reason is read only when nothing else decides: a real failure costs no read.
        api = FakeGitHub()
        api.run(901)
        api.job(901, 'Lint').update(conclusion='failure')
        plan(api, 901)
        self.assertFalse([path for path in api.reads if path == f"check-runs/{api.job(901, 'CI Required')['id']}/annotations"])

    def test_the_gate_reasons_are_the_ones_ci_policy_gives(self):
        self.assertEqual(r.REJECTED, policy.REJECTED)
        needs = {job: dict(result='success') for job in ('ci-plan', *policy.JOBS)}
        for result, blamed in [('abandoned', True), ('cancelled', True), ('failure', True),
                               ('skipped', False), (None, False), ('neutral', False)]:
            bad = copy.deepcopy(needs)
            bad['lint']['result'] = result
            with self.subTest(result=result):
                with self.assertRaises(ValueError) as raised:
                    policy.evaluate(FULL_PLAN, bad)
                annotation = annotate(policy.rejection(raised.exception))
                self.assertEqual(annotation['title'], r.REJECTED)
                match = r.BLAME.fullmatch(annotation['message'])
                self.assertEqual(match.groups() if match else None, ('lint', result) if blamed else None)
        for result in r.LOST_RESULTS:
            with self.assertRaises(ValueError) as raised:
                policy.evaluate_documentation(FULL_PLAN, {'ci-plan': dict(result='success'), 'documentation': dict(result=result)})
            self.assertEqual(r.BLAME.fullmatch(str(raised.exception)).groups(), ('documentation', result))
        # CI Required compares the documentation gate before the documentation job, so a lost
        # documentation job makes it blame that gate's failure.
        with self.assertRaises(ValueError) as raised:
            policy.evaluate(FULL_PLAN, dict(needs, **{'docs-required': dict(result='failure'),
                                                    'documentation': dict(result='abandoned')}))
        self.assertEqual(str(raised.exception), "docs-required: expected success, got 'failure'")
        # Escaped as a workflow command and back as GitHub does.
        text = "100% sure\r\nnext: 'line'"
        self.assertEqual(policy.rejection(text), "::error title=CI policy rejected::100%25 sure%0D%0Anext: 'line'")
        self.assertEqual(annotate(policy.rejection(text))['message'], text)

    def test_a_list_whose_count_disagrees_is_read_again_a_bounded_number_of_times(self):
        lists = [f'actions/workflows/{Path(path).name}/runs?status={status}'
                 for path in r.RELEASES for status in ('queued', 'in_progress')]
        # 2026-12-27 06:02Z: a list's count disagreed with its pages once; read again, the rerun proceeds.
        api = FakeGitHub()
        api.run(901)
        api.truncated[lists[0]] = 1
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual(status, 0, err)
        self.assertEqual(api.posts, [('POST', 'actions/runs/901/rerun-failed-jobs', {})])
        self.assertIn(f'GitHub API repos/{P.REPOSITORY}/{lists[0]}: truncated API pages; reading it again in 5s', err)
        self.assertEqual(self.sleeps, [5])
        # Each release workflow's own lists are read, never the repository's; the
        # pause fell among the reads right before the request, so they are all made again.
        self.assertEqual([path for path in api.reads if '/runs?status=' in path], [lists[0], *lists, *lists])
        # One read is sent again after 5 and then 15 seconds; then the target is refused, naming the list.
        api = FakeGitHub()
        api.run(901)
        api.truncated[lists[0]] = 3
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts), (1, []))
        self.assertEqual(self.sleeps, list(r.COUNT_PAUSES))
        self.assertEqual(api.reads.count(lists[0]), 3)
        self.assertIn(f'ci.yml run 901 (pr:{PR}) attempt 1: no capacity rerun: '
                      f'truncated API pages: repos/{P.REPOSITORY}/{lists[0]}', err)
        # One run of the job sends lists again at most four times in all.
        api = FakeGitHub()
        api.run(901)
        api.truncated.update({path: 1 for path in lists})
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts), (1, []))
        self.assertEqual(self.sleeps, [5] * r.COUNT_RETRY_BUDGET)
        self.assertIn(f'truncated API pages: repos/{P.REPOSITORY}/{lists[r.COUNT_RETRY_BUDGET]}', err)
        self.assertEqual((r.COUNT_PAUSES, r.COUNT_RETRY_BUDGET), ((5, 15), 4))
        # Any other rejection of a list is not sent again.
        api = FakeGitHub()
        api.run(901)
        read = api.pages
        def pages(route, key=None):
            if route.endswith(lists[0]):
                raise P.Rejected('malformed paginated API result')
            return read(route, key)
        api.pages = pages
        status, out, err = self.run_job(api, 'workflow_run', 901)
        self.assertEqual((status, api.posts, self.sleeps), (1, [], []))
        self.assertIn('no capacity rerun: malformed paginated API result', err)

    def test_the_script_follows_exactly_the_workflows_the_reviewed_rerunner_admits(self):
        copy_text = operations.RERUNNER
        admitted = re.findall(r"github\.event\.workflow_run\.path == '([^']+)'", copy_text)
        self.assertEqual(admitted, list(r.COVERED) + list(r.RELEASES))
        self.assertIn(f"github.workflow_ref == '{P.REPOSITORY}/{r.WORKFLOW}@refs/heads/main'", copy_text)
        self.assertIn(f'\n  {r.JOB}:\n', copy_text)
        self.assertIn('\n        run: python3 -B scripts/ci-capacity-rerun.py\n', copy_text)
        self.assertEqual(r.COVERED, {r.CI: r.METADATA.GATES, r.MINIMUM: {}})


if __name__ == '__main__':
    unittest.main()
