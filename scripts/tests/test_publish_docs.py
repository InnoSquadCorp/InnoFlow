"""Offline source/provenance transcripts for the trusted Pages publisher.

The transcript is derived from the real workflow files: a run is named by the
evaluated `run-name`, and every proof job reports the steps its workflow declares
with the conclusion the event gives each `if:`. A publisher that drifts from
ci.yml or docs.yml fails here instead of never publishing in production.

A transcript can hold several source runs of one repository, as the scheduled
selection finds them: the runs API lists them by commit, no notification involved.
"""
import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_FILES = ROOT / '.github/workflows'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


p = load('publish_docs', ROOT / 'scripts/publish-docs.py')
# The expression model the CI routing tests apply to the same workflow files.
routing = load('publish_docs_routing', Path(__file__).with_name('test_ci_event_routing.py'))
HEAD, OLD = 'a' * 40, 'b' * 40
RUN, ATTEMPT, PR = 91, 2, 45
SOURCES = {'CI': 'ci.yml', 'Documentation': 'docs.yml'}
COMMIT_TITLE = 'docs: describe the published release (#1)'
DOCS, STANDALONE = 'Documentation / Build Documentation', 'Build Documentation'
UPLOAD, METADATA = 'Upload Documentation Artifact', 'Verify prior validation for metadata'
PUBLISHER = f'{p.REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/main'
TRUSTED = {'github.repository': p.REPOSITORY, 'github.ref': 'refs/heads/main', 'github.workflow_ref': PUBLISHER}
# A scheduled run has no notification: the runner names the repository it was started for.
CONTEXT = dict(id=100, full_name=p.REPOSITORY)


def evaluated(expression, context):
    # The shared model already maps `false`; docs.yml also compares with `true`.
    return routing.expression_value(re.sub(r'\btrue\b', 'True', expression), context)


def job_blocks(file):
    """Job key -> YAML block of a workflow file."""
    body = (WORKFLOW_FILES / file).read_text().split('\njobs:\n', 1)[1]
    return {found[1]: found[2] for found in re.finditer(r'(?ms)^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)', body)}


def job_name(block):
    return re.search(r'(?m)^    name: (.+)$', block)[1]


def reported_steps(block, context):
    """A job's steps as the jobs API reports them, without the `Post` steps of its actions."""
    steps = ['Set up job']
    skipped = set()
    for text in re.split(r'(?m)^      - ', block.split('\n    steps:\n', 1)[1])[1:]:
        text = '        ' + text
        name, uses = (re.search(rf'(?m)^        {key}: (\S.*?)(?: #.*)?$', text) for key in ('name', 'uses'))
        found = re.search(r'(?m)^        if: (.+)$', text)
        assert len(re.findall(r'(?m)^ +(?:- )?if:', text)) == int(found is not None), 'unparsed step condition'
        steps.append(name[1] if name else 'Run ' + uses[1])
        if found is None:
            continue
        expression = found[1]
        if expression == '>-':
            expression = ' '.join(re.match(r'(?:          .*\n)+', text[found.end() + 1:])[0].split())
        if not evaluated(expression.removeprefix('${{ ').removesuffix(' }}'), context):
            skipped.add(steps[-1])
    return [dict(name=name, status='completed', conclusion='skipped' if name in skipped else 'success')
            for name in steps + ['Complete job']]


class Transcript:
    """What the REST API returns for one source run of the real workflow files.

    `also` adds further source runs of the same repository; the first transcript
    answers for the repository, its refs and Pages.
    """

    def __init__(self, name='CI', event='push', ref='refs/heads/main', recovery=None, run=RUN, head=HEAD):
        file = SOURCES[name]
        self.id, self.head, offset = run, head, (run - RUN) * 1000
        self.suite, self.first_job, self.first_check = 20 + offset, 200 + offset, 300 + offset
        source = (WORKFLOW_FILES / file).read_text()
        # Contexts GitHub leaves unset for a push or dispatch evaluate as empty.
        context = {'github.workflow': name, 'github.event_name': event, 'github.ref': ref,
                   'inputs.dependabot_merge_pr': '' if recovery is None else str(recovery),
                   'inputs.publish_pages': False, 'github.sha': head, 'github.workflow_sha': head,
                   'github.event.action': '', 'github.event.label.name': '', 'github.event.changes.base': '',
                   'github.event.pull_request.number': '', 'github.event.pull_request.head.sha': '',
                   'github.event.pull_request.base.sha': '', 'github.event.pull_request.labels.*.name': []}
        # The runs API and the workflow_run notification report the run-name as both
        # `name` and `display_title`; only a workflow without one keeps its own name.
        title = shown = name
        if '\nrun-name: >-\n' in source:
            declared = source.split('\nrun-name: >-\n', 1)[1].split('\n\non:\n', 1)[0].strip()
            title = shown = evaluated(declared.removeprefix('${{ ').removesuffix(' }}'), context)
        elif event == 'push':
            shown = COMMIT_TITLE
        self.repo = dict(id=100, full_name=p.REPOSITORY, default_branch='main')
        self.workflows = {other: dict(id=10 + index, path='.github/workflows/' + other, state='active',
                                      name=re.match(r'name: (.+)\n', (WORKFLOW_FILES / other).read_text())[1])
                          for index, other in enumerate(SOURCES.values())}
        self.workflow = self.workflows[file]
        self.run = dict(id=run, run_attempt=ATTEMPT, name=title, display_title=shown, path=self.workflow['path'],
                        workflow_id=self.workflow['id'], check_suite_id=self.suite, head_sha=head,
                        head_branch=ref.split('/', 2)[2], event=event, status='completed', conclusion='success',
                        repository=self.repo, head_repository=self.repo)
        self.notice = dict(repository=self.repo, workflow_run=copy.deepcopy(self.run))
        self.main = dict(object=dict(type='commit', sha=head))
        self.tag = dict(object=dict(type='commit', sha=head))
        self.tag_object = dict(object=dict(type='commit', sha=head))
        self.pr = dict(number=recovery or PR, state='closed', merged=True, merge_commit_sha=head,
                       user=dict(p.BOT), base=dict(ref='main', repo=self.repo), head=dict(repo=self.repo))
        self.jobs, self.checks = [], {}
        if name == 'CI':
            # A push or dispatch plans the full lane, so the reusable documentation job
            # always runs; it uploads only what ci-plan declares a post-merge build.
            jobs = job_blocks(file)
            caller = jobs['documentation']
            assert "      publish_pages: ${{ needs.ci-plan.outputs.post_merge == 'true' }}\n" in caller
            post_merge = re.search(r'(?m)^      post_merge: \$\{\{ (.+) \}\}$', jobs['ci-plan'])[1]
            called = dict(context, **{'inputs.publish_pages': evaluated(post_merge, context) is True})
            reusable = re.search(r'(?m)^    uses: \./\.github/workflows/(.+)$', caller)[1]
            self.add_job(job_name(jobs['ci-plan']), reported_steps(jobs['ci-plan'], context))
            for child in job_blocks(reusable).values():
                self.add_job(job_name(caller) + ' / ' + job_name(child), reported_steps(child, called))
            for key in ['docs-required', 'ci-required']:
                self.add_job(job_name(jobs[key]), reported_steps(jobs[key], context))
        else:
            for child in job_blocks(file).values():
                self.add_job(job_name(child), reported_steps(child, context))
        self.artifact = dict(id=30 + offset, name=f'github-pages-{run}-{ATTEMPT}-{head}', expired=False,
                             size_in_bytes=256, digest='sha256:' + 'c' * 64,
                             workflow_run=dict(id=run, repository_id=100, head_repository_id=100,
                                               head_branch=self.run['head_branch'], head_sha=head))
        # A skipped upload step leaves no Pages artifact behind.
        uploaded = self.step(DOCS if name == 'CI' else STANDALONE, UPLOAD)['conclusion'] == 'success'
        self.artifacts = [self.artifact] if uploaded else []
        self.page = dict(build_type='workflow', html_url='https://innosquadcorp.github.io/InnoFlow/')
        self.deployment = dict(id=head, page_url=self.page['html_url'])
        self.statuses = ['succeed']
        # Until this publisher creates a deployment, Pages reports `succeed` for the
        # commit it serves and an empty status for any other (read 2026-12-06).
        self.live, self.reported = OLD, None
        self.sources, self.unfiltered = [self], False
        self.reads, self.mutations = [], []
        self.oidc_hook = None
        self.proof_run_reads = 0
        self.fail_create = False

    def also(self, *others):
        self.sources.extend(others)
        return self

    def source(self, run):
        (found,) = [source for source in self.sources if source.id == run]
        return found

    def add_job(self, name, steps):
        index = len(self.jobs)
        job_id, check_id = self.first_job + index, self.first_check + index
        self.jobs.append(dict(id=job_id, name=name, status='completed', conclusion='success',
                             check_run_url=f'https://api.github.com/repos/{p.REPOSITORY}/check-runs/{check_id}',
                             steps=steps))
        self.checks[str(check_id)] = dict(id=check_id, name=name, status='completed', conclusion='success',
                                        app=dict(id=p.APP), check_suite=dict(id=self.suite), head_sha=self.head,
                                        details_url=f'https://github.com/{p.REPOSITORY}/actions/runs/{self.id}/job/{job_id}')

    def job(self, name):
        (found,) = [job for job in self.jobs if job['name'] == name]
        return found

    def step(self, job, name):
        (found,) = [step for step in self.job(job)['steps'] if step['name'] == name]
        return found

    def check(self, job):
        return self.checks[self.job(job)['check_run_url'].rsplit('/', 1)[1]]

    def report(self, **fields):
        """Change run fields the way GitHub would: in the API and in its notification alike."""
        self.run.update(fields)
        self.notice['workflow_run'].update(fields)

    def get(self, route):
        self.reads.append(route)
        suffix = route.removeprefix(f'repos/{p.REPOSITORY}').lstrip('/')
        last = suffix.rsplit('/', 1)[-1]
        if not suffix: value = self.repo
        elif re.fullmatch(r'actions/runs/[0-9]+', suffix):
            source = self.source(int(last))
            source.proof_run_reads += 1
            value = source.run
        elif suffix.startswith('actions/workflows/'):
            value = self.workflows.get(last)
            if value is None: raise AssertionError('Unexpected workflow read ' + route)
        elif suffix.startswith('check-runs/'):
            (value,) = [source.checks[last] for source in self.sources if last in source.checks]
        elif suffix == 'git/ref/heads/main': value = self.main
        elif suffix.startswith('git/ref/tags/'): value = self.tag
        elif suffix.startswith('git/tags/'): value = self.tag_object
        elif re.fullmatch(r'pulls/[0-9]+', suffix):
            value = [source.pr for source in self.sources if source.pr['number'] == int(last)][0]
        elif suffix == 'pages': value = self.page
        elif suffix.startswith('pages/deployments/') and not any(
                path == p.route('pages/deployments') for path, _ in self.mutations):
            value = dict(status='succeed' if last == self.live else '') if self.reported is None else self.reported
        elif suffix == f'pages/deployments/{self.head}':
            value = self.statuses[0]
            if len(self.statuses) > 1: self.statuses.pop(0)
            if isinstance(value, Exception): raise value
            if not isinstance(value, dict): value = dict(status=value)
        else: raise AssertionError('Unexpected read ' + route)
        # A ref set to an error is a read the API refuses.
        if isinstance(value, Exception): raise value
        return copy.deepcopy(value)

    def pages(self, route, key):
        self.reads.append(route)
        suffix = route.removeprefix(p.route() + '/')
        found = re.fullmatch(rf'actions/runs/([0-9]+)/attempts/{ATTEMPT}/jobs', suffix)
        if found:
            assert key == 'jobs'
            return copy.deepcopy(self.source(int(found[1])).jobs)
        found = re.fullmatch(r'actions/runs/([0-9]+)/artifacts', suffix)
        if found:
            assert key == 'artifacts'
            return copy.deepcopy(self.source(int(found[1])).artifacts)
        found = re.fullmatch(r'actions/workflows/([\w.-]+)/runs\?head_sha=([0-9a-f]{40})&status=success', suffix)
        if found:
            # The runs of one workflow file that succeeded for one commit.
            assert key == 'workflow_runs'
            return [copy.deepcopy(source.run) for source in self.sources
                    if source.run['path'] == '.github/workflows/' + found[1] and
                    (self.unfiltered or (source.run['head_sha'] == found[2] and
                                         source.run['status'] == 'completed' and source.run['conclusion'] == 'success'))]
        raise AssertionError('Unexpected page read ' + route)

    def id_token(self):
        if self.oidc_hook: self.oidc_hook(self)
        return 'not-a-real-token'

    def mutate(self, route, data):
        self.mutations.append((route, copy.deepcopy(data)))
        if route.endswith('/cancel'): return None
        if self.fail_create: raise OSError('ambiguous create response')
        assert route == p.route('pages/deployments')
        return copy.deepcopy(self.deployment)


def refusal(code, suffix='git/ref/tags/6.0.0'):
    """The error the real client raises for an API answer with this status."""
    return p.urllib.error.HTTPError('https://api.github.com/' + p.route(suffix), code, 'refused', {}, None)


MAIN_PUSH = dict()
RECOVERY = dict(event='workflow_dispatch', recovery=PR)
TAG_PUSH = dict(name='Documentation', ref='refs/tags/6.0.0')
MANUAL_DOCS = [dict(name='Documentation', event='workflow_dispatch'),
               dict(name='Documentation', event='workflow_dispatch', ref='refs/tags/6.0.0')]


class PublisherProofTests(unittest.TestCase):
    def reject(self, reason, change=lambda api: None, **source):
        """The publisher refuses for exactly this reason, before any Pages mutation."""
        api = Transcript(**source)
        change(api)
        expected = (p.Rejected, '^' + re.escape(reason) + '$') if isinstance(reason, str) else (reason, '')
        with self.assertRaisesRegex(*expected):
            p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual(api.mutations, [])

    def assert_published_once(self, api):
        self.assertEqual(p.publish(api, api.notice), api.page['html_url'])
        self.assertEqual(len(api.mutations), 1)
        route, data = api.mutations[0]
        self.assertEqual(route, p.route('pages/deployments'))
        self.assertEqual(data['artifact_id'], api.artifact['id'])
        self.assertEqual(data['pages_build_version'], HEAD)

    def admitted(self, api, **context):
        """Evaluate the real deploy job condition for the notification of this run."""
        run = api.notice['workflow_run']
        # A notification run skips the select job, which only a scheduled run starts.
        values = dict(TRUSTED, **{'github.event_name': 'workflow_run', 'cancelled()': False,
                                  'needs.select-source.result': 'skipped', 'needs.select-source.outputs.source': '',
                                  'github.event.workflow_run.repository.full_name': run['repository']['full_name']})
        values.update({'github.event.workflow_run.' + key: run[key]
                       for key in ('conclusion', 'event', 'name', 'display_title', 'path', 'head_branch')})
        values.update(context)
        expression = routing.condition((WORKFLOW_FILES / 'docs-publish.yml').read_text(), 'deploy-docs')
        return routing.evaluate(expression, values)

    def test_current_main_push_and_verified_recovery_publish_once(self):
        for source in [MAIN_PUSH, RECOVERY]:
            with self.subTest(source=source):
                api = Transcript(**source)
                # ci.yml declares a run-name, so that is what GitHub calls the run.
                self.assertEqual(api.run['name'], api.run['display_title'])
                # A push run is admitted by its notification. A dispatched one is proven the
                # same way, but reaches the deploy job only through the scheduled selection.
                self.assertEqual(self.admitted(api), source == MAIN_PUSH)
                self.assert_published_once(api)
                self.assertEqual(api.reads.count(p.route('git/ref/heads/main')), 3)
                self.assertEqual(api.proof_run_reads, 2)
                self.assertFalse(any('/zip' in path or '/download' in path for path in api.reads))
        self.assertEqual(p.RECOVERY.fullmatch(Transcript(**RECOVERY).run['name'])[1], str(PR))

    def test_run_name_neither_selects_nor_rejects_the_source_workflow(self):
        # Regression: CI runs are named by run-name ("CI validation / push / refs/heads/main",
        # "CI / Dependabot merge #N"), never "CI", and matching that name skipped every main run.
        for name in ['CI', 'Documentation', 'CI validation / push / refs/heads/main', 'renamed by a later run-name']:
            with self.subTest(source='CI', name=name):
                api = Transcript(**MAIN_PUSH)
                api.report(name=name, display_title=name)
                self.assertTrue(self.admitted(api))
                self.assert_published_once(api)
            with self.subTest(source='Documentation', name=name):
                api = Transcript(**TAG_PUSH)
                api.report(name=name)
                self.assertTrue(self.admitted(api))
                self.assert_published_once(api)
        # The workflow file decides which proof applies: a main CI run titled like the
        # standalone workflow still needs every CI proof, and a standalone branch push
        # titled like CI still cannot publish.
        self.reject('missing or duplicate source job: CI Required',
                    lambda a: (a.report(name='Documentation'), a.jobs.remove(a.job('CI Required'))))
        self.reject('standalone branch pushes must be built by CI', lambda a: a.report(name='CI'), name='Documentation')

    def test_publisher_admits_sources_by_workflow_file_and_trusted_context(self):
        for source in [MAIN_PUSH, TAG_PUSH, *MANUAL_DOCS]:
            with self.subTest(source=source):
                self.assertTrue(self.admitted(Transcript(**source)))
        # A dispatched CI run never enters the Pages queue on its notification. Only its title
        # tells a recovery run from a manual one, which the publisher always refuses; the
        # schedule proves and publishes the recovery run.
        for source in [RECOVERY, dict(event='workflow_dispatch')]:
            with self.subTest(source=source):
                api = Transcript(**source)
                self.assertFalse(self.admitted(api))
                for title in ['CI', f'CI / Dependabot merge #{PR}', api.run['display_title']]:
                    self.assertFalse(self.admitted(api, **{'github.event.workflow_run.display_title': title,
                                                           'github.event.workflow_run.name': title}))
        expression = routing.condition((WORKFLOW_FILES / 'docs-publish.yml').read_text(), 'deploy-docs')
        for derived_from_run_name in ['workflow_run.name', 'workflow_run.display_title']:
            self.assertNotIn(derived_from_run_name, expression)
        run = 'github.event.workflow_run.'
        refused = [{run + 'conclusion': 'failure'}, {run + 'conclusion': 'cancelled'}, {run + 'conclusion': 'skipped'},
                   {run + 'event': 'pull_request'}, {run + 'event': 'pull_request_target'},
                   {run + 'event': 'merge_group'}, {run + 'event': 'schedule'},
                   {run + 'repository.full_name': 'fork/InnoFlow'}, {'github.repository': 'fork/InnoFlow'},
                   {'github.ref': 'refs/heads/develop'},
                   {'github.workflow_ref': f'{p.REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/develop'},
                   # A cancelled run starts no deployment, and no other event borrows a notification.
                   {'cancelled()': True}, {'github.event_name': 'schedule'}, {'github.event_name': 'workflow_dispatch'},
                   # Another workflow cannot be admitted by calling its runs "CI" or "Documentation".
                   {run + 'path': '.github/workflows/coverage.yml', run + 'name': 'CI', run + 'display_title': 'CI'},
                   {run + 'path': '.github/workflows/dependabot-auto-merge.yml', run + 'name': 'Documentation'}]
        for source in [MAIN_PUSH, TAG_PUSH, MANUAL_DOCS[0]]:
            for change in refused:
                with self.subTest(source=source, change=change):
                    self.assertFalse(self.admitted(Transcript(**source), **change))
        for change in [{run + 'head_branch': 'develop'}, {run + 'event': 'workflow_dispatch'}]:
            self.assertFalse(self.admitted(Transcript(**MAIN_PUSH), **change))
        self.assertFalse(self.admitted(Transcript(ref='refs/heads/develop')))

    def test_transcript_skips_exactly_what_real_main_runs_skip(self):
        # Conclusions the jobs API reported for the main push run 47537138429 and for the
        # Dependabot recovery dispatch 46367008180; the workflow files must still give them.
        def skipped(api):
            return {(job['name'], step['name']) for job in api.jobs for step in job['steps']
                    if step['conclusion'] == 'skipped'}
        # CI reports its own required documentation context as "Build Documentation" too.
        metadata = {('CI Required', METADATA), ('Build Documentation', METADATA)}
        self.assertEqual(skipped(Transcript(**MAIN_PUSH)), metadata | {('CI Plan', 'Verify actual post-merge main origin')})
        self.assertEqual(skipped(Transcript(**RECOVERY)), metadata)
        self.assertEqual(skipped(Transcript(**TAG_PUSH)), set())
        names = [step['name'] for step in Transcript().job('CI Required')['steps']]
        self.assertRegex(names.pop(1), r'^Run actions/checkout@[0-9a-f]{40}$')
        self.assertEqual(names, ['Set up job', 'Require every planned CI result', METADATA, 'Complete job'])
        # Ordinary branch and manual CI builds upload no Pages artifact at all.
        for source in [dict(ref='refs/heads/develop'), dict(event='workflow_dispatch'), dict(event='pull_request')]:
            with self.subTest(source=source):
                api = Transcript(**source)
                self.assertEqual(api.step(DOCS, UPLOAD)['conclusion'], 'skipped')
                self.assertEqual(api.artifacts, [])

    def test_publisher_names_the_source_workflows_as_their_files_declare(self):
        # The trigger filter and the API workflow carry the declared workflow name;
        # the deploy condition and the proof carry the file.
        publish = (WORKFLOW_FILES / 'docs-publish.yml').read_text()
        self.assertEqual(p.WORKFLOWS, {'.github/workflows/' + file: name for name, file in SOURCES.items()})
        self.assertIn(f"    workflows: [{', '.join(p.WORKFLOWS.values())}]\n", publish)
        for path, name in p.WORKFLOWS.items():
            self.assertTrue((ROOT / path).read_text().startswith(f'name: {name}\n'), path)
            self.assertIn(f"github.event.workflow_run.path == '{path}'", publish)

    def test_standalone_manual_and_numeric_current_tag(self):
        for source in [TAG_PUSH, *MANUAL_DOCS]:
            with self.subTest(source=source):
                self.assert_published_once(Transcript(**source))
        api = Transcript(**TAG_PUSH)
        api.tag['object'] = dict(type='tag', sha=OLD)
        p.publish(api, api.notice)
        self.assertIn(p.route('git/tags/' + OLD), api.reads)

    def test_publisher_requires_trusted_default_branch_execution(self):
        env = dict(GITHUB_REPOSITORY=p.REPOSITORY, GITHUB_EVENT_NAME='workflow_run', GITHUB_REF='refs/heads/main',
                   GITHUB_WORKFLOW_REF=PUBLISHER, GITHUB_WORKFLOW_SHA=HEAD)
        p.environment(env)
        p.environment(dict(env, GITHUB_EVENT_NAME='schedule'))
        for key, value in [('GITHUB_REPOSITORY', 'fork/InnoFlow'), ('GITHUB_EVENT_NAME', 'pull_request_target'),
                           ('GITHUB_EVENT_NAME', 'workflow_dispatch'), ('GITHUB_EVENT_NAME', 'push'),
                           ('GITHUB_EVENT_NAME', 'repository_dispatch'), ('GITHUB_EVENT_NAME', ''),
                           ('GITHUB_REF', 'refs/pull/45/merge'), ('GITHUB_WORKFLOW_REF', f'{p.REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/develop'),
                           ('GITHUB_WORKFLOW_SHA', 'main')]:
            with self.subTest(key=key), self.assertRaises(p.Rejected): p.environment(dict(env, **{key: value}))

    def test_wrong_repository_workflow_event_sha_and_latest_attempt(self):
        forged, foreign = 'source notification is stale or forged', 'unsuccessful or foreign source run'
        unsupported, identity = 'unsupported source workflow/event', 'wrong source workflow identity'
        changes = [('wrong repository/default branch', lambda a: a.repo.update(default_branch='develop')),
                   (foreign, lambda a: a.run.update(repository=dict(id=111, full_name=p.REPOSITORY))),
                   (foreign, lambda a: a.run.update(head_repository=dict(id=111, full_name=p.REPOSITORY))),
                   (foreign, lambda a: a.run.update(status='in_progress')),
                   (foreign, lambda a: a.run.update(conclusion='failure')),
                   # The API and the notification must describe one run...
                   (forged, lambda a: a.run.update(path='.github/workflows/else.yml')),
                   (forged, lambda a: a.run.update(workflow_id=11)),
                   (forged, lambda a: a.run.update(name='CI')),
                   (forged, lambda a: a.notice['workflow_run'].update(name='CI')),
                   (forged, lambda a: a.run.update(head_sha=OLD)), (forged, lambda a: a.run.update(run_attempt=1)),
                   (forged, lambda a: a.run.update(run_attempt=3)),
                   (forged, lambda a: a.notice['workflow_run'].update(run_attempt=1)),
                   # ...and that run must come from the active workflow of a publishing file.
                   (unsupported, lambda a: a.report(path='.github/workflows/else.yml')),
                   (unsupported, lambda a: a.report(path='.github/workflows/ci.yml@refs/heads/main')),
                   (unsupported, lambda a: a.report(path=None)),
                   (identity, lambda a: a.report(path='.github/workflows/docs.yml')),
                   (identity, lambda a: a.report(workflow_id=11)),
                   (identity, lambda a: a.workflow.update(id=12)),
                   (identity, lambda a: (a.report(workflow_id=None), a.workflow.pop('id'))),
                   (identity, lambda a: a.workflow.update(path='.github/workflows/else.yml')),
                   (identity, lambda a: a.workflow.update(name='Fake CI')),
                   (identity, lambda a: a.workflow.update(state='disabled_manually')),
                   # A consistently forged standalone identity is held to the standalone rules.
                   ('standalone branch pushes must be built by CI',
                    lambda a: a.report(path='.github/workflows/docs.yml', workflow_id=11))]
        for reason, change in changes:
            with self.subTest(reason=reason, change=change): self.reject(reason, change)
        for event in ['pull_request', 'pull_request_target', 'merge_group']:
            with self.subTest(event=event): self.reject(unsupported, event=event)
        self.reject('CI source is not main', ref='refs/heads/develop')

    def test_wrong_app_suite_head_job_and_incomplete_build_or_upload(self):
        proof, steps = 'wrong source app/suite/job/head proof: ' + DOCS, 'failed or unexpected skipped source step: '
        changes = [(proof, lambda a: a.check(DOCS)['app'].update(id=999)),
                   (proof, lambda a: a.check(DOCS)['check_suite'].update(id=999)),
                   (proof, lambda a: a.check(DOCS).update(head_sha=OLD)),
                   (proof, lambda a: a.check(DOCS).update(name=STANDALONE)),
                   (proof, lambda a: a.check(DOCS).update(details_url=f'https://github.com/{p.REPOSITORY}/actions/runs/{RUN}/job/999')),
                   ('invalid source job/check connection: ' + DOCS,
                    lambda a: a.job(DOCS).update(check_run_url='https://evil.test/check-runs/302')),
                   ('source job did not succeed: ' + DOCS, lambda a: a.job(DOCS).update(conclusion='skipped')),
                   ('missing or duplicate source job: ' + DOCS, lambda a: a.jobs.remove(a.job(DOCS))),
                   ('missing or duplicate source job: ' + DOCS, lambda a: a.jobs.append(dict(a.job(DOCS), id=999))),
                   ('duplicate source jobs', lambda a: a.jobs.append(copy.deepcopy(a.job(DOCS)))),
                   ('missing or duplicate proof step: ' + DOCS, lambda a: a.job(DOCS)['steps'].remove(a.step(DOCS, UPLOAD))),
                   ('missing or duplicate proof step: ' + DOCS, lambda a: a.job(DOCS)['steps'].append(dict(a.step(DOCS, UPLOAD)))),
                   (steps + DOCS, lambda a: a.step(DOCS, 'Build Documentation').update(conclusion='skipped')),
                   (steps + DOCS, lambda a: a.step(DOCS, UPLOAD).update(conclusion='skipped')),
                   (steps + DOCS, lambda a: a.step(DOCS, UPLOAD).update(status='in_progress')),
                   (steps + DOCS, lambda a: a.step(DOCS, UPLOAD).update(conclusion='failure')),
                   (steps + DOCS, lambda a: a.step(DOCS, 'Complete job').update(conclusion='failure')),
                   ('missing or duplicate proof step: CI Required', lambda a: a.job('CI Required')['steps'].clear()),
                   (steps + 'CI Plan', lambda a: a.step('CI Plan', 'Plan exact changed paths').update(conclusion='skipped')),
                   # Only the metadata verification is skipped next to the required CI result.
                   (steps + 'CI Required', lambda a: a.step('CI Required', 'Require every planned CI result').update(conclusion='skipped')),
                   (steps + 'CI Required', lambda a: a.step('CI Required', METADATA).update(conclusion='failure')),
                   (steps + 'CI Required', lambda a: a.step('CI Required', METADATA).update(name='Verify something else')),
                   (steps + 'CI Required', lambda a: a.step('CI Required', 'Set up job').update(conclusion='skipped')),
                   (steps + 'CI Plan', lambda a: a.job('CI Plan')['steps'].append(dict(a.step('CI Required', METADATA))))]
        for reason, change in changes:
            with self.subTest(reason=reason, change=change): self.reject(reason, change)

    def test_forged_recovery_marker_origin_and_skipped_validation(self):
        marker = 'unverified main CI dispatch marker'
        merge = 'dispatch is not the actual same-repository Dependabot merge'
        changes = [(marker, lambda a: a.run.update(display_title='CI')),
                   (marker, lambda a: a.run.update(display_title=f'CI / Dependabot merge #{PR} extra')),
                   (marker, lambda a: a.report(name='CI', display_title='CI')),
                   (merge, lambda a: a.pr.update(user=dict(login='dependabot[bot]', id=123, type='Bot'))),
                   (merge, lambda a: a.pr.update(merged=False)), (merge, lambda a: a.pr.update(state='open')),
                   (merge, lambda a: a.pr.update(merge_commit_sha=OLD)),
                   (merge, lambda a: a.pr['base'].update(ref='develop')),
                   (merge, lambda a: a.pr['head'].update(repo=dict(id=101, full_name=p.REPOSITORY))),
                   ('failed or unexpected skipped source step: CI Plan',
                    lambda a: a.step('CI Plan', 'Verify actual post-merge main origin').update(conclusion='skipped'))]
        for reason, change in changes:
            with self.subTest(reason=reason, change=change): self.reject(reason, change, **RECOVERY)
        # A manual main dispatch names no merged Dependabot update: CI neither verifies
        # an origin nor uploads an artifact, and the publisher refuses its title.
        self.reject(marker, event='workflow_dispatch')
        # A push that borrows the recovery title is still proven as the push it is.
        api = Transcript(**MAIN_PUSH)
        api.report(name=f'CI / Dependabot merge #{PR}', display_title=f'CI / Dependabot merge #{PR}')
        self.assert_published_once(api)
        self.assertNotIn(p.route(f'pulls/{PR}'), api.reads)

    def test_artifact_origin_attempt_digest_and_completeness(self):
        missing, incomplete = 'missing or duplicate exact-attempt Pages artifact', 'unverified or incomplete Pages artifact'
        changes = [(missing, lambda a: a.artifacts.clear()), (missing, lambda a: a.artifacts.append(copy.deepcopy(a.artifact))),
                   (missing, lambda a: a.artifact.update(name=f'github-pages-{RUN}-1-{HEAD}')),
                   (incomplete, lambda a: a.artifact.update(expired=True)), (incomplete, lambda a: a.artifact.update(size_in_bytes=0)),
                   (TypeError, lambda a: a.artifact.update(digest=None)), (incomplete, lambda a: a.artifact.update(digest='')),
                   (incomplete, lambda a: a.artifact.update(id=0)), (incomplete, lambda a: a.artifact.update(workflow_run={})),
                   (incomplete, lambda a: a.artifact['workflow_run'].update(id=RUN - 1)),
                   (incomplete, lambda a: a.artifact['workflow_run'].update(repository_id=101)),
                   (incomplete, lambda a: a.artifact['workflow_run'].update(head_repository_id=101)),
                   (incomplete, lambda a: a.artifact['workflow_run'].update(head_sha=OLD)),
                   (incomplete, lambda a: a.artifact['workflow_run'].update(head_branch='feature'))]
        for reason, change in changes:
            with self.subTest(reason=reason, change=change): self.reject(reason, change)

    def test_stale_main_moved_tag_and_branch_push_are_rejected(self):
        stale, branch_push = 'refusing stale documentation: source is not current main', 'standalone branch pushes must be built by CI'
        self.reject(stale, lambda a: a.main['object'].update(sha=OLD))
        self.reject('tag moved or did not resolve to source SHA', lambda a: a.tag['object'].update(sha=OLD), **TAG_PUSH)
        self.reject(stale, lambda a: a.main['object'].update(sha=OLD), **TAG_PUSH)
        # A deleted tag refuses its run by name. No other failure of that read is an answer
        # about the tag, and a missing main is never one about the source.
        self.reject('source tag no longer exists', lambda a: setattr(a, 'tag', refusal(404)), **TAG_PUSH)
        for code in [401, 403, 409, 429, 500, 503]:
            with self.subTest(code=code):
                self.reject(p.urllib.error.HTTPError, lambda a, code=code: setattr(a, 'tag', refusal(code)), **TAG_PUSH)
        self.reject(p.urllib.error.URLError, lambda a: setattr(a, 'tag', p.urllib.error.URLError('timed out')), **TAG_PUSH)
        for source in [MAIN_PUSH, TAG_PUSH]:
            with self.subTest(source=source):
                self.reject(p.urllib.error.HTTPError, lambda a: setattr(a, 'main', refusal(404, 'git/ref/heads/main')), **source)
        self.reject(p.urllib.error.HTTPError,
                    lambda a: (a.tag['object'].update(type='tag', sha=OLD), setattr(a, 'tag_object', refusal(404, 'git/tags/' + OLD))),
                    **TAG_PUSH)
        self.reject(branch_push, name='Documentation')
        self.reject(branch_push, name='Documentation', ref='refs/tags/v6.0.0')
        # docs.yml uploads nothing for a manual run on another branch, and the publisher
        # would refuse that ref even if an artifact existed.
        feature = dict(name='Documentation', event='workflow_dispatch', ref='refs/heads/feature')
        self.reject('failed or unexpected skipped source step: ' + STANDALONE, **feature)
        self.reject('unsupported documentation ref',
                    lambda a: (a.step(STANDALONE, UPLOAD).update(conclusion='success'), a.artifacts.append(a.artifact)), **feature)

    def test_ref_attempt_or_upload_race_before_mutation(self):
        for reason, hook in [('refusing stale documentation: source is not current main', lambda a: a.main['object'].update(sha=OLD)),
                             ('source notification is stale or forged', lambda a: a.run.update(run_attempt=3)),
                             ('source proof changed before publication', lambda a: a.artifact.update(id=31)),
                             ('failed or unexpected skipped source step: ' + DOCS, lambda a: a.step(DOCS, UPLOAD).update(conclusion='failure'))]:
            with self.subTest(reason=reason): self.reject(reason, lambda a, hook=hook: setattr(a, 'oidc_hook', hook))
        self.reject('Pages must already use workflow publishing; no settings are changed', lambda a: a.page.update(build_type='legacy'))

    def test_pages_poll_failure_and_timeout_never_create_twice(self):
        api = Transcript()
        api.statuses = ['deployment_attempt_error', 'deployment_in_progress', 'succeed']
        p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual(len(api.mutations), 1)
        api = Transcript()
        api.statuses = ['deployment_failed']
        with self.assertRaises(p.Rejected): p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual(len(api.mutations), 1)
        api = Transcript()
        api.statuses = ['deployment_in_progress']
        with self.assertRaises(p.Rejected): p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual([path.rsplit('/', 1)[1] for path, _ in api.mutations], ['deployments', 'cancel'])
        api = Transcript()
        api.fail_create = True
        with self.assertRaises(OSError): p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual(len(api.mutations), 1)

    def test_each_official_intermediate_status_waits_for_explicit_success(self):
        # Independent API-schema expectations, not imported from the publisher.
        # https://docs.github.com/en/rest/pages/pages#get-the-status-of-a-github-pages-deployment
        for state in ['deployment_in_progress', 'syncing_files', 'finished_file_sync',
                      'updating_pages', 'purging_cdn']:
            with self.subTest(state=state):
                api = Transcript()
                api.statuses = [state, state, 'succeed', 'deployment_failed']
                sleep = mock.Mock()
                self.assertEqual(p.publish(api, api.notice, sleep=sleep), api.page['html_url'])
                self.assertEqual(sleep.call_args_list, [mock.call(5), mock.call(5)])
                self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 3)
                self.assertEqual(len(api.mutations), 1)

    def test_observed_deployment_queued_waits_without_cancelling(self):
        # Outside the official schema, but the first status the live API returned after
        # a create: publish run 36887168389 (2026-10-01) cancelled its own deployment on it.
        api = Transcript()
        api.statuses = ['deployment_queued', 'deployment_queued', 'deployment_in_progress', 'succeed', 'deployment_failed']
        sleep = mock.Mock()
        self.assertEqual(p.publish(api, api.notice, sleep=sleep), api.page['html_url'])
        self.assertEqual(sleep.call_args_list, [mock.call(5)] * 3)
        self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 4)
        self.assertEqual([path for path, _ in api.mutations], [p.route('pages/deployments')])
        # Waiting is not success: the terminal state that follows still decides.
        for state in ['deployment_failed', 'deployment_content_failed', 'deployment_cancelled', 'deployment_lost']:
            with self.subTest(state=state):
                api = Transcript()
                api.statuses = ['deployment_queued', state, 'succeed']
                with self.assertRaisesRegex(p.Rejected, '^Pages deployment failed: ' + state + '$'):
                    p.publish(api, api.notice, sleep=lambda _: None)
                self.assertEqual([path for path, _ in api.mutations], [p.route('pages/deployments')])

    def test_official_lifecycle_and_existing_temporary_statuses_recover(self):
        api = Transcript()
        api.statuses = ['queued', 'pending', 'unknown_status', 'not_found',
                        'deployment_attempt_error', 'deployment_in_progress', 'syncing_files',
                        'finished_file_sync', 'updating_pages', 'purging_cdn', 'succeed']
        sleep = mock.Mock()
        self.assertEqual(p.publish(api, api.notice, sleep=sleep), api.page['html_url'])
        self.assertEqual(sleep.call_args_list, [mock.call(5)] * 10)
        self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 11)
        self.assertEqual(len(api.mutations), 1)

    def test_every_terminal_failure_stops_without_retry_or_cancellation(self):
        for state in ['deployment_failed', 'deployment_content_failed',
                      'deployment_cancelled', 'deployment_lost']:
            with self.subTest(state=state):
                api = Transcript()
                api.statuses = ['syncing_files', state, 'succeed']
                sleep = mock.Mock()
                with self.assertRaises(p.Rejected) as caught:
                    p.publish(api, api.notice, sleep=sleep)
                self.assertEqual(str(caught.exception), 'Pages deployment failed: ' + state)
                sleep.assert_called_once_with(5)
                self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 2)
                self.assertEqual(len(api.mutations), 1)

    def test_unknown_status_reports_exact_value_and_cancels_once(self):
        # Only the exact observed deployment_queued waits; do not guess that a
        # similar-looking or undocumented value is success or safe to poll.
        for state in ['deployment_queue', 'DEPLOYMENT_QUEUED', 'deployment_queued ', 'deployment_pending',
                      'success', 'SUCCEED', 'succeed ',
                      'new_status', '', None, False, 1, ['succeed'], {'state': 'succeed'},
                      'new\n::warning::status\r\t']:
            with self.subTest(state=state):
                api = Transcript()
                api.statuses = [{'status': state}, 'succeed']
                sleep = mock.Mock()
                with self.assertRaises(p.Rejected) as caught:
                    p.publish(api, api.notice, sleep=sleep)
                self.assertEqual(str(caught.exception),
                                 f'Unknown Pages status {state!r}; cancellation requested')
                self.assertNotIn('\n', str(caught.exception))
                sleep.assert_not_called()
                self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 1)
                self.assertEqual([path for path, _ in api.mutations],
                                 [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])
                self.assertEqual(api.mutations[-1][1], {})

    def test_missing_status_is_rejected_and_cancelled(self):
        api = Transcript()
        api.statuses = [{}, 'succeed']
        with self.assertRaisesRegex(p.Rejected, 'Unknown Pages status None; cancellation requested'):
            p.publish(api, api.notice, sleep=lambda _: None)
        self.assertEqual([path for path, _ in api.mutations],
                         [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])
        self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 1)

    def test_every_new_intermediate_state_remains_bounded_by_poll_limit(self):
        # A deployment that never leaves the queue is cancelled once, like any stalled state.
        for state in ['deployment_queued', 'syncing_files', 'finished_file_sync', 'updating_pages', 'purging_cdn']:
            with self.subTest(state=state), mock.patch.object(p.time, 'monotonic', return_value=0):
                api = Transcript()
                api.statuses = [state] * 120 + ['succeed']
                sleep = mock.Mock()
                with self.assertRaisesRegex(p.Rejected, 'timed out and cancellation was requested'):
                    p.publish(api, api.notice, sleep=sleep)
                self.assertEqual(sleep.call_args_list, [mock.call(5)] * 120)
                self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 120)
                self.assertEqual([path for path, _ in api.mutations],
                                 [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])

    def test_elapsed_deadline_cancels_before_reading_a_late_success(self):
        api = Transcript()
        api.statuses = ['syncing_files', 'succeed']
        sleep = mock.Mock()
        with mock.patch.object(p.time, 'monotonic', side_effect=[100, 100, 700]):
            with self.assertRaisesRegex(p.Rejected, 'timed out and cancellation was requested'):
                p.publish(api, api.notice, sleep=sleep)
        sleep.assert_called_once_with(5)
        self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 1)
        self.assertEqual([path for path, _ in api.mutations],
                         [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])
        api = Transcript()
        with mock.patch.object(p.time, 'monotonic', side_effect=[100, 699.999]):
            self.assertEqual(p.publish(api, api.notice), api.page['html_url'])
        self.assertEqual(len(api.mutations), 1)

    def test_status_request_error_budget_is_cumulative_and_never_recreates(self):
        for errors in [9, 10]:
            with self.subTest(errors=errors), mock.patch.object(p.time, 'monotonic', return_value=0):
                api = Transcript()
                api.statuses = []
                for _ in range(errors):
                    api.statuses.extend([p.urllib.error.URLError('status unavailable'), 'syncing_files'])
                api.statuses.append('succeed')
                sleep = mock.Mock()
                if errors == 9:
                    self.assertEqual(p.publish(api, api.notice, sleep=sleep), api.page['html_url'])
                    self.assertEqual(len(api.mutations), 1)
                else:
                    with self.assertRaisesRegex(p.Rejected, 'Pages status unavailable; cancellation requested'):
                        p.publish(api, api.notice, sleep=sleep)
                    self.assertEqual([path for path, _ in api.mutations],
                                     [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])
                self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 19)
                self.assertEqual(sleep.call_args_list, [mock.call(5)] * 18)

    def test_cancel_failure_does_not_retry_cancel_create_or_report_success(self):
        for states in [['new_status'], ['syncing_files'], [p.urllib.error.URLError('status unavailable')]]:
            with self.subTest(states=states), mock.patch.object(p.time, 'monotonic', return_value=0):
                api = Transcript()
                api.statuses = states
                mutate = api.mutate
                def failed_cancel(route, data):
                    result = mutate(route, data)
                    if route.endswith('/cancel'):
                        raise p.urllib.error.URLError('cancel unavailable')
                    return result
                api.mutate = failed_cancel
                with self.assertRaisesRegex(p.urllib.error.URLError, 'cancel unavailable'):
                    p.publish(api, api.notice, sleep=lambda _: None)
                self.assertEqual([path for path, _ in api.mutations],
                                 [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])

    def test_unknown_status_is_logged_before_an_unsuccessful_cancel(self):
        api = Transcript()
        api.statuses = ['new\n::warning::status\r\t', 'succeed']
        stderr = io.StringIO()
        expected = "Unknown Pages status 'new\\n::warning::status\\r\\t'; requesting cancellation\n"
        failure = p.urllib.error.URLError('cancel unavailable')
        mutate = api.mutate
        def failed_cancel(route, data):
            result = mutate(route, data)
            if route.endswith('/cancel'):
                self.assertEqual(stderr.getvalue(), expected)
                raise failure
            return result
        api.mutate = failed_cancel
        sleep = mock.Mock()
        with mock.patch.object(p.sys, 'stderr', stderr), self.assertRaises(p.urllib.error.URLError) as caught:
            p.publish(api, api.notice, sleep=sleep)
        self.assertIs(caught.exception, failure)
        self.assertEqual(stderr.getvalue(), expected)
        sleep.assert_not_called()
        self.assertEqual(api.reads.count(p.route('pages/deployments/' + HEAD)), 1)
        self.assertEqual([path for path, _ in api.mutations],
                         [p.route('pages/deployments'), p.route('pages/deployments/' + HEAD + '/cancel')])

    def test_last_main_read_and_status_read_errors_are_fail_closed(self):
        api = Transcript()
        api.statuses = ['syncing_files', 'succeed']
        original = api.get
        main_reads = 0
        def moved_on_final_read(route):
            nonlocal main_reads
            if route == p.route('git/ref/heads/main'):
                main_reads += 1
                if main_reads == 3: api.main['object']['sha'] = OLD
            return original(route)
        api.get = moved_on_final_read
        with self.assertRaisesRegex(p.Rejected, 'source is not current main'):
            p.publish(api, api.notice)
        self.assertEqual(api.mutations, [])
        self.assertNotIn(p.route('pages/deployments/' + HEAD), api.reads)
        for temporary in [True, False]:
            api = Transcript()
            original = api.get
            failures = 0
            def unavailable_status(route):
                nonlocal failures
                if '/pages/deployments/' in route and (not temporary or failures == 0):
                    failures += 1
                    raise p.urllib.error.URLError('temporary status outage')
                return original(route)
            api.get = unavailable_status
            if temporary:
                p.publish(api, api.notice, sleep=lambda _: None)
                self.assertEqual(len(api.mutations), 1)
            else:
                with self.assertRaises(p.Rejected): p.publish(api, api.notice, sleep=lambda _: None)
                self.assertEqual([path.rsplit('/', 1)[1] for path, _ in api.mutations], ['deployments', 'cancel'])

    def test_every_api_page_is_consumed_without_following_external_links(self):
        api = object.__new__(p.GitHub)
        calls = []
        def request(method, path):
            calls.append(path)
            if path.endswith('&page=1'): return {'jobs': [1]}, {'Link': '<https://evil.test/>; rel="next"'}
            return {'jobs': [2]}, {}
        api.request = request
        self.assertEqual(api.pages(p.route('actions/runs/91/attempts/2/jobs'), 'jobs'), [1, 2])
        self.assertTrue(all(path.startswith(p.route()) for path in calls))
        api.request = lambda method, path: ({'jobs': [1], 'total_count': 2}, {})
        with self.assertRaisesRegex(p.Rejected, 'truncated'):
            api.pages(p.route('actions/runs/91/attempts/2/jobs'), 'jobs')


    def test_workflow_split_is_read_only_build_and_trusted_api_publisher(self):
        build = (ROOT / '.github/workflows/docs.yml').read_text()
        publish = (ROOT / '.github/workflows/docs-publish.yml').read_text()
        self.assertIn('  workflow_call:', build)
        self.assertNotIn('  pull_request:', build)
        self.assertNotIn('    branches:', build)
        self.assertNotIn('write', '\n'.join(re.findall(r'^\s+(?:contents|actions|pages|id-token):.*$', build, re.M)))
        self.assertNotIn('deploy-pages@', build)
        self.assertNotIn('configure-pages@', build)
        self.assertNotIn('deploy-docs:', build)
        self.assertIn('github-pages-${{ github.run_id }}-${{ github.run_attempt }}-${{ github.sha }}', build)
        self.assertIn('Tools/generate-docc.sh docs-build InnoFlow InnoFlow', build)
        self.assertIn('    workflows: [CI, Documentation]', publish)
        self.assertIn("github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/docs-publish.yml@refs/heads/main'", publish)
        self.assertIn('ref: ${{ github.workflow_sha }}', publish)
        self.assertIn('sparse-checkout: scripts/publish-docs.py', publish)
        self.assertIn('persist-credentials: false', publish)
        self.assertIn('run: python3 -B scripts/publish-docs.py', publish)
        self.assertNotIn('\nconcurrency:', publish)  # Ineligible PR notifications cannot evict a queued deployment.
        for forbidden in ['workflow_run.head_sha }}', 'download-artifact', 'cache@', 'secrets.', 'continue-on-error']:
            self.assertNotIn(forbidden, publish)
        # The schedule adds one read-only job; its output is the deploy job's only scheduled input.
        select, deploy = job_blocks('docs-publish.yml').values()
        self.assertIn('      source: ${{ steps.select.outputs.source }}\n', select)
        self.assertIn('        id: select\n', select)
        self.assertIn('        run: python3 -B scripts/publish-docs.py select\n', select)
        self.assertIn('    needs: select-source\n', deploy)
        self.assertIn('          SELECTED_SOURCE: ${{ needs.select-source.outputs.source }}\n', deploy)
        self.assertTrue(deploy.endswith('        run: python3 -B scripts/publish-docs.py\n'))
        self.assertEqual(re.findall(r'(?m)^ +(?:environment|concurrency|needs):|: write$|id-token|SELECTED_SOURCE', select), [])
        # Deploy jobs run one at a time and a waiting one keeps its place: each proves its own
        # source, so a later arrival, which may be one the publisher refuses, replaces nothing.
        self.assertIn('    concurrency:\n      group: pages\n      cancel-in-progress: false\n      queue: max\n', deploy)


class ScheduledReconcileTests(unittest.TestCase):
    """The schedule publishes what no notification announced, through the same proof."""

    WAITING = f'::notice::Nothing to publish yet: current main {HEAD} has no successful push or dispatch source run'
    UNPROVEN = (f'::warning::Current main {HEAD} is not published and none of its successful source runs '
                'can be verified. Run the Documentation workflow on main to publish it')

    def selected(self, api, context=CONTEXT):
        """Select as the read-only job does: no Pages mutation, no OIDC token, no download."""
        api.oidc_hook = lambda _: self.fail('the selection requested an OIDC token')
        source, log = p.select(api, context)
        api.oidc_hook = None
        self.assertEqual(api.mutations, [])
        self.assertFalse(any('/zip' in path or '/download' in path for path in api.reads))
        return source, log

    def deploy(self, api, source, context=CONTEXT):
        return p.reconcile(api, dict(repository=context, workflow_run=source), sleep=lambda _: None)

    @staticmethod
    def refused(run, reason):
        return f'Run {run} cannot be published: {reason}'

    @staticmethod
    def chosen(file, run=RUN):
        return f'::notice::Selected run {run} attempt {ATTEMPT} of .github/workflows/{file} for unpublished current main {HEAD}'

    def test_a_run_no_notification_announced_is_selected_and_published_once(self):
        # Regression: GitHub started no publisher run for any of the six recovery runs that
        # GITHUB_TOKEN dispatched between 2026-10-15 and 2026-11-30, so nothing proved them.
        for source in [RECOVERY, MAIN_PUSH, TAG_PUSH, *MANUAL_DOCS]:
            with self.subTest(source=source):
                api = Transcript(**source)
                selected, log = self.selected(api)
                # Exactly what the notification would have told the proof about this run.
                sent = api.notice['workflow_run']
                expected = {key: sent[key] for key in p.IDENTITY + ('status', 'conclusion')}
                expected.update(repository=CONTEXT, head_repository=CONTEXT)
                self.assertEqual(selected, expected)
                self.assertEqual(log, [self.chosen(SOURCES[source.get('name', 'CI')])])
                self.assertEqual(self.deploy(api, selected), (api.page['html_url'], True))
                ((route, data),) = api.mutations
                self.assertEqual((route, data['artifact_id'], data['pages_build_version']),
                                 (p.route('pages/deployments'), api.artifact['id'], HEAD))

    def test_a_live_main_ends_the_selection_before_any_run_is_read(self):
        api = Transcript(**RECOVERY)
        api.live = HEAD
        self.assertEqual(self.selected(api),
                         (None, [f'::notice::Nothing to publish: current main {HEAD} is the live Pages deployment']))
        self.assertEqual(api.reads, [p.route('git/ref/heads/main'), p.route('pages/deployments/' + HEAD)])
        # Only the documented success of main's own commit is live; anything else is looked into.
        for reported in [dict(status=''), dict(status='deployment_in_progress'), dict(status='SUCCEED'),
                         dict(status='success'), dict(status='succeed '), dict(status=None), dict(status=['succeed']),
                         dict(state='succeed'), {}, [], 'succeed']:
            with self.subTest(reported=reported):
                api = Transcript(**RECOVERY)
                api.reported = reported
                self.assertEqual(self.selected(api)[0]['id'], RUN)
        for broken in [dict(type='tag', sha=HEAD), dict(type='commit', sha='main'), dict(type='commit', sha=HEAD.upper())]:
            with self.subTest(main=broken):
                api = Transcript()
                api.main['object'] = broken
                with self.assertRaisesRegex(p.Rejected, '^invalid main ref$'):
                    p.select(api, CONTEXT)
                self.assertEqual(api.reads, [p.route('git/ref/heads/main')])

    def test_an_unpublished_main_without_a_provable_source_selects_nothing(self):
        waiting = [lambda a: a.report(status='in_progress', conclusion=None), lambda a: a.report(conclusion='failure'),
                   lambda a: a.report(conclusion='cancelled'),
                   # An event that never publishes is no source, even at main's commit.
                   lambda a: a.report(event='pull_request'), lambda a: a.report(event='merge_group'),
                   lambda a: a.report(event='schedule'),
                   # The listing is for main's commit only.
                   lambda a: a.report(head_sha=OLD)]
        for change in waiting:
            with self.subTest(change=change):
                api = Transcript()
                change(api)
                self.assertEqual(self.selected(api), (None, [self.WAITING]))
        unproven = [('unverified or incomplete Pages artifact', lambda a: a.artifact.update(expired=True)),
                    ('missing or duplicate exact-attempt Pages artifact', lambda a: a.artifacts.clear()),
                    ('failed or unexpected skipped source step: ' + DOCS,
                     lambda a: a.step(DOCS, UPLOAD).update(conclusion='skipped')),
                    ('missing or duplicate source job: CI Required', lambda a: a.jobs.remove(a.job('CI Required'))),
                    ('wrong source workflow identity', lambda a: a.workflow.update(state='disabled_manually')),
                    ('CI source is not main', lambda a: a.report(head_branch='develop')),
                    ('wrong repository/default branch', lambda a: a.repo.update(default_branch='develop'))]
        for reason, change in unproven:
            with self.subTest(reason=reason):
                api = Transcript()
                change(api)
                self.assertEqual(self.selected(api), (None, [self.refused(RUN, reason), self.UNPROVEN]))
        # A manual dispatch of CI on main names no merged update and uploads no artifact.
        self.assertEqual(self.selected(Transcript(event='workflow_dispatch')),
                         (None, [self.refused(RUN, 'unverified main CI dispatch marker'), self.UNPROVEN]))
        # The runner's repository stands in for the notification's, and must be this one.
        self.assertEqual(self.selected(Transcript(), dict(id=101, full_name=p.REPOSITORY)),
                         (None, [self.refused(RUN, 'wrong repository/default branch'), self.UNPROVEN]))
        # Malformed API data refuses that run; it does not end the selection.
        api = Transcript()
        api.artifact.update(digest=None)
        selected, log = self.selected(api)
        self.assertIsNone(selected)
        self.assertRegex(log[0], rf'^Run {RUN} cannot be published: expected string or bytes-like object')
        self.assertEqual(log[1:], [self.UNPROVEN])
        # A reason can never start a line of its own, where the runner reads commands.
        with mock.patch.object(p, 'proof', side_effect=p.Rejected('first line\n::error::second\r\n third')):
            self.assertEqual(self.selected(Transcript())[1],
                             [self.refused(RUN, 'first line ::error::second third'), self.UNPROVEN])

    def test_the_newest_verified_run_wins_and_a_refused_run_does_not_hide_it(self):
        def both_orders(first, second):
            # The selection orders its candidates itself, however the API lists them.
            return [first().also(second()), second().also(first())]
        for api in both_orders(Transcript, lambda: Transcript(event='workflow_dispatch', run=RUN + 4)):
            selected, log = self.selected(api)
            self.assertEqual(selected['id'], RUN)
            self.assertEqual(log, [self.refused(RUN + 4, 'unverified main CI dispatch marker'), self.chosen('ci.yml')])
            self.deploy(api, selected)
            self.assertEqual([data['artifact_id'] for _, data in api.mutations], [api.source(RUN).artifact['id']])
        # Two verified sources of one commit: the newest, whose artifact expires last.
        for api in both_orders(Transcript, lambda: Transcript(run=RUN + 6, **TAG_PUSH)):
            selected, log = self.selected(api)
            self.assertEqual((selected['id'], selected['path'], log), (RUN + 6, p.DOCS_PATH, [self.chosen('docs.yml', RUN + 6)]))
            self.assertNotIn(p.route(f'actions/runs/{RUN}'), api.reads)
            self.deploy(api, selected)
            self.assertEqual([data['artifact_id'] for _, data in api.mutations], [api.source(RUN + 6).artifact['id']])

    def test_a_listed_run_is_only_a_hint_until_it_is_proven(self):
        # Were the API to ignore both listing filters, every run would still meet its proof.
        running, failed, older = Transcript(run=RUN + 1), Transcript(run=RUN + 2), Transcript(run=RUN + 3, head=OLD)
        running.report(status='in_progress', conclusion=None)
        failed.report(conclusion='failure')
        api = Transcript(event='workflow_dispatch').also(running, failed, older)
        api.unfiltered = True
        foreign = 'unsuccessful or foreign source run'
        self.assertEqual(self.selected(api), (None, [
            self.refused(RUN + 3, 'refusing stale documentation: source is not current main'),
            self.refused(RUN + 2, foreign), self.refused(RUN + 1, foreign),
            self.refused(RUN, 'unverified main CI dispatch marker'), self.UNPROVEN]))

    def test_only_the_newest_candidates_are_proven(self):
        manual = [Transcript(event='workflow_dispatch', run=RUN + number) for number in range(1, p.CANDIDATES + 2)]
        marker = 'unverified main CI dispatch marker'
        def unread(count):
            return (f'::warning::Current main {HEAD} is not published and none of its {p.CANDIDATES} newest successful source runs '
                    f'({count} older not examined) can be verified. Run the Documentation workflow on main to publish it')
        # A verified run behind the bound is not read, and the warning does not claim it was:
        # the same selection repeats until a newer source exists.
        api = Transcript().also(*manual)
        for _ in range(2):
            selected, log = self.selected(api)
            self.assertIsNone(selected)
            self.assertEqual(log, [self.refused(run.id, marker) for run in reversed(manual[1:])] + [unread(2)])
            self.assertNotIn(p.route(f'actions/runs/{RUN}'), api.reads)
            self.assertNotIn(p.route(f'actions/runs/{RUN + 1}'), api.reads)
        api = Transcript().also(*manual[:p.CANDIDATES])
        self.assertEqual(self.selected(api), (None, [self.refused(run.id, marker) for run in reversed(manual[:p.CANDIDATES])] + [unread(1)]))
        # Within the bound every run was read, and the warning says so.
        api = Transcript(event='workflow_dispatch').also(*manual[:p.CANDIDATES - 1])
        self.assertEqual(self.selected(api), (None, [self.refused(run.id, marker) for run in reversed(manual[:p.CANDIDATES - 1])] +
                                              [self.refused(RUN, marker), self.UNPROVEN]))
        api = Transcript().also(*manual[:p.CANDIDATES - 1])
        self.assertEqual(self.selected(api)[0]['id'], RUN)
        # The manual `Documentation` run the warning asks for is the newest candidate, and is proven first.
        api = Transcript().also(*manual, Transcript(run=RUN + 40, **MANUAL_DOCS[0]))
        selected, log = self.selected(api)
        self.assertEqual((selected['id'], log), (RUN + 40, [self.chosen('docs.yml', RUN + 40)]))

    def test_a_deleted_tag_refuses_its_run_and_the_selection_goes_on(self):
        # Regression: the tag lookup of the newest candidate answered 404, which ended the whole
        # selection, and would again at every schedule while that run stayed the newest.
        def tagged_then_pushed():
            return [Transcript().also(Transcript(run=RUN + 6, **TAG_PUSH)), Transcript(run=RUN + 6, **TAG_PUSH).also(Transcript())]
        for api in tagged_then_pushed():
            self.assertEqual(self.selected(api)[0]['id'], RUN + 6)  # The tag exists: its run is the newest verified source.
        for api in tagged_then_pushed():
            api.tag = refusal(404)
            selected, log = self.selected(api)
            self.assertEqual((selected['id'], selected['path']), (RUN, p.CI_PATH))
            self.assertEqual(log, [self.refused(RUN + 6, 'source tag no longer exists'), self.chosen('ci.yml')])
            self.assertEqual(self.deploy(api, selected), (api.page['html_url'], True))
            self.assertEqual([data['artifact_id'] for _, data in api.mutations], [api.source(RUN).artifact['id']])
        api = Transcript(**TAG_PUSH)
        api.tag = refusal(404)
        self.assertEqual(self.selected(api), (None, [self.refused(RUN, 'source tag no longer exists'), self.UNPROVEN]))
        # A refused or failed lookup says nothing about the tag: the selection fails, as before,
        # and reads no further candidate on a guess.
        for failure in [refusal(401), refusal(403), refusal(409), refusal(429), refusal(500), refusal(503),
                        p.urllib.error.URLError('timed out')]:
            for api in tagged_then_pushed():
                with self.subTest(failure=failure):
                    api.tag = failure
                    with self.assertRaises(p.urllib.error.URLError) as raised:
                        p.select(api, CONTEXT)
                    self.assertIs(raised.exception, failure)
                    self.assertNotIn(p.route(f'actions/runs/{RUN}'), api.reads)
                    self.assertEqual(api.mutations, [])
        # Only the tag lookup is read that way: a missing main or run is a failure of the selection.
        for api in tagged_then_pushed():
            api.main = refusal(404, 'git/ref/heads/main')
            with self.assertRaises(p.urllib.error.HTTPError):
                p.select(api, CONTEXT)
        # The deploy job reads the tag again: deleted after the selection, it publishes nothing.
        api = Transcript(**TAG_PUSH)
        selected, _ = self.selected(api)
        api.tag = refusal(404)
        with self.assertRaisesRegex(p.Rejected, '^source tag no longer exists$'):
            self.deploy(api, selected)
        self.assertEqual(api.mutations, [])

    def test_the_real_client_reports_a_missing_tag_by_its_status(self):
        # The transcript raises what urllib raises: an HTTP status reaches the proof as HTTPError.
        run = dict(head_branch='6.0.0', path=p.DOCS_PATH, head_sha=HEAD)
        for code, expected in [(404, p.Rejected), (403, p.urllib.error.HTTPError), (500, p.urllib.error.HTTPError)]:
            with self.subTest(code=code):
                api = object.__new__(p.GitHub)
                api.token = 'not-a-real-token'
                with mock.patch.object(p.urllib.request, 'urlopen', side_effect=refusal(code)) as sent, \
                        self.assertRaises(expected) as raised:
                    p.verify_ref(api, run)
                ((request,), _), = sent.call_args_list
                self.assertEqual((request.get_method(), request.full_url),
                                 ('GET', 'https://api.github.com/' + p.route('git/ref/tags/6.0.0')))
                self.assertEqual(str(raised.exception) == 'source tag no longer exists', code == 404)

    def test_the_deploy_job_proves_the_selected_source_again(self):
        stale, forged = 'refusing stale documentation: source is not current main', 'source notification is stale or forged'
        foreign = 'unsuccessful or foreign source run'
        changes = [(forged, lambda a, s: a.run.update(run_attempt=3)),  # A re-run started after the selection.
                   (stale, lambda a, s: a.main['object'].update(sha=OLD)),
                   ('unverified or incomplete Pages artifact', lambda a, s: a.artifact.update(expired=True)),
                   (foreign, lambda a, s: a.run.update(conclusion='failure')),
                   # The select job's output is a claim like any notification: edited, it no longer matches.
                   (forged, lambda a, s: s.update(run_attempt=1)), (forged, lambda a, s: s.update(name='CI')),
                   (forged, lambda a, s: s.update(head_sha=OLD)), (forged, lambda a, s: s.update(path=p.DOCS_PATH)),
                   (forged, lambda a, s: s.update(workflow_id=11)), (forged, lambda a, s: s.update(check_suite_id=1)),
                   (foreign, lambda a, s: s.update(conclusion='failure')),
                   (foreign, lambda a, s: s.update(repository=dict(id=101, full_name=p.REPOSITORY))),
                   (foreign, lambda a, s: s.update(head_repository=None)),
                   ('invalid source run/attempt', lambda a, s: s.update(id=str(RUN))),
                   ('invalid selected source', lambda a, s: s.update(head_sha='main')),
                   ('invalid selected source', lambda a, s: s.update(head_sha=None)),
                   ('invalid selected source', lambda a, s: s.pop('head_sha'))]
        for reason, change in changes:
            with self.subTest(reason=reason, change=change):
                api = Transcript(**RECOVERY)
                api.live = 'c' * 40
                selected, _ = self.selected(api)
                change(api, selected)
                with self.assertRaisesRegex(p.Rejected, '^' + re.escape(reason) + '$'):
                    self.deploy(api, selected)
                self.assertEqual(api.mutations, [])
        api = Transcript(**RECOVERY)
        selected, _ = self.selected(api)
        with self.assertRaisesRegex(p.Rejected, '^wrong repository/default branch$'):
            self.deploy(api, selected, dict(id=101, full_name=p.REPOSITORY))
        self.assertEqual(api.mutations, [])

    def test_a_commit_that_went_live_while_the_deploy_job_queued_is_not_deployed_again(self):
        api = Transcript(**RECOVERY)
        selected, _ = self.selected(api)
        api.live = HEAD  # The notification of another run of this commit was published meanwhile.
        api.oidc_hook = lambda _: self.fail('a no-op requested an OIDC token')
        before = len(api.reads)
        self.assertEqual(self.deploy(api, selected), (api.page['html_url'], False))
        self.assertEqual(api.mutations, [])
        self.assertEqual(api.reads[before:], [p.route('pages/deployments/' + HEAD), p.route('pages')])
        api.page.update(build_type='legacy')
        with self.assertRaisesRegex(p.Rejected, 'Pages must already use workflow publishing'):
            self.deploy(api, selected)
        # A notification is published as before, live or not: a tag run still deploys main's commit.
        api = Transcript(**TAG_PUSH)
        api.live = HEAD
        self.assertEqual(p.publish(api, api.notice), api.page['html_url'])
        self.assertEqual(len(api.mutations), 1)

    def test_the_selection_sends_only_get_requests_through_the_real_client(self):
        for source in [RECOVERY, dict(event='workflow_dispatch')]:
            with self.subTest(source=source):
                transcript, requests = Transcript(**source), []
                def request(method, path, payload=None):
                    requests.append((method, path))
                    self.assertEqual((method, payload), ('GET', None))
                    listed, paged = re.subn(r'[?&]per_page=100&page=1$', '', path)
                    if not paged:
                        return transcript.get(path), {}
                    key = 'workflow_runs' if '/runs?' in listed else listed.rsplit('/', 1)[1]
                    items = transcript.pages(listed, key)
                    return {key: items, 'total_count': len(items)}, {}
                api = object.__new__(p.GitHub)
                api.request = request
                selected, _ = p.select(api, CONTEXT)
                self.assertEqual(selected is not None, source == RECOVERY)
                self.assertTrue(all(path.startswith(p.route() + '/') or path == p.route() for _, path in requests))
                for file in SOURCES.values():
                    self.assertIn(('GET', p.route(f'actions/workflows/{file}/runs?head_sha={HEAD}&status=success'
                                                  '&per_page=100&page=1')), requests)

    def run_main(self, api, arguments, **env):
        """Run the script entry point as a job step would; returns its step outputs and its log."""
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            output.touch()
            if 'GITHUB_EVENT_PATH' in env:
                event = Path(directory) / 'event.json'
                event.write_text(json.dumps(env['GITHUB_EVENT_PATH']))
                env['GITHUB_EVENT_PATH'] = str(event)
            step = dict(GITHUB_REPOSITORY=p.REPOSITORY, GITHUB_REPOSITORY_ID=str(CONTEXT['id']), GITHUB_REF='refs/heads/main',
                        GITHUB_WORKFLOW_REF=PUBLISHER, GITHUB_WORKFLOW_SHA=HEAD, GITHUB_OUTPUT=str(output))
            step.update(env)
            log = io.StringIO()
            with mock.patch.dict(p.os.environ, step, clear=True), mock.patch.object(p, 'GitHub', lambda: api), \
                    mock.patch.object(p.time, 'sleep', lambda _: None), contextlib.redirect_stdout(log):
                p.main(arguments)
            return dict(line.split('=', 1) for line in output.read_text().splitlines()), log.getvalue()

    def scheduled(self, job, **context):
        """Evaluate a real job condition of the publisher for a scheduled run."""
        values = dict(TRUSTED, **{'github.event_name': 'schedule', 'cancelled()': False,
                                  'needs.select-source.result': 'success', 'needs.select-source.outputs.source': ''})
        # A scheduled run carries no notification: every such context is null.
        values.update({'github.event.workflow_run.' + key: None
                       for key in ('conclusion', 'event', 'path', 'head_branch', 'repository.full_name')})
        values.update(context)
        return routing.evaluate(routing.condition((WORKFLOW_FILES / 'docs-publish.yml').read_text(), job), values)

    def test_the_select_job_output_drives_the_scheduled_deploy_end_to_end(self):
        output = 'needs.select-source.outputs.source'
        for source in [RECOVERY, MAIN_PUSH, TAG_PUSH]:
            with self.subTest(source=source):
                api = Transcript(**source)
                outputs, log = self.run_main(api, ['select'], GITHUB_EVENT_NAME='schedule')
                self.assertEqual(api.mutations, [])
                self.assertEqual(list(outputs), ['source'])
                self.assertEqual(json.loads(outputs['source'])['id'], RUN)
                self.assertEqual(log, self.chosen(SOURCES[source.get('name', 'CI')]) + '\n')
                self.assertTrue(self.scheduled('deploy-docs', **{output: outputs['source']}))
                outputs, log = self.run_main(api, [], GITHUB_EVENT_NAME='schedule', SELECTED_SOURCE=outputs['source'])
                self.assertEqual(outputs, dict(page_url=api.page['html_url']))
                self.assertEqual(log, 'Published verified current-main documentation: ' + api.page['html_url'] + '\n')
                self.assertEqual([path for path, _ in api.mutations], [p.route('pages/deployments')])
        # Nothing to publish: an empty output, which the deploy job condition refuses.
        api = Transcript(**RECOVERY)
        api.live = HEAD
        outputs, log = self.run_main(api, ['select'], GITHUB_EVENT_NAME='schedule')
        self.assertEqual(outputs, dict(source=''))
        self.assertFalse(self.scheduled('deploy-docs', **{output: outputs['source']}))
        # Were the deploy job to start anyway, the script publishes nothing without a selection.
        for missing in [dict(), dict(SELECTED_SOURCE=''), dict(SELECTED_SOURCE='null'), dict(SELECTED_SOURCE='[]'),
                        dict(SELECTED_SOURCE=str(RUN)), dict(SELECTED_SOURCE='{')]:
            with self.subTest(missing=missing), self.assertRaises(ValueError):
                self.run_main(api, [], GITHUB_EVENT_NAME='schedule', **missing)
        with self.assertRaisesRegex(p.Rejected, '^missing repository context$'):
            self.run_main(Transcript(), ['select'], GITHUB_EVENT_NAME='schedule', GITHUB_REPOSITORY_ID='')
        self.assertEqual(api.mutations, [])
        # Both steps compare the API with the runner's repository, never with the selection's own claim.
        api = Transcript(**RECOVERY)
        selection = self.run_main(api, ['select'], GITHUB_EVENT_NAME='schedule')[0]['source']
        with self.assertRaisesRegex(p.Rejected, '^wrong repository/default branch$'):
            self.run_main(api, [], GITHUB_EVENT_NAME='schedule', SELECTED_SOURCE=selection, GITHUB_REPOSITORY_ID='101')
        self.assertEqual(api.mutations, [])
        outputs, log = self.run_main(api, ['select'], GITHUB_EVENT_NAME='schedule', GITHUB_REPOSITORY_ID='101')
        self.assertEqual((outputs, log), (dict(source=''), '\n'.join(
            [self.refused(RUN, 'wrong repository/default branch'), self.UNPROVEN]) + '\n'))
        # A selected commit that went live meanwhile reports that, and deploys nothing.
        api = Transcript(**RECOVERY)
        selection = self.run_main(api, ['select'], GITHUB_EVENT_NAME='schedule')[0]['source']
        api.live = HEAD
        outputs, log = self.run_main(api, [], GITHUB_EVENT_NAME='schedule', SELECTED_SOURCE=selection)
        self.assertEqual(outputs, dict(page_url=api.page['html_url']))
        self.assertEqual(log, 'The selected commit is already the live Pages deployment; nothing was deployed: '
                         + api.page['html_url'] + '\n')
        self.assertEqual(api.mutations, [])

    def test_a_notification_run_never_selects_and_ignores_a_selection(self):
        api = Transcript(**MAIN_PUSH)
        other = json.dumps(dict(Transcript(run=RUN + 1).notice['workflow_run']))
        outputs, log = self.run_main(api, [], GITHUB_EVENT_NAME='workflow_run', GITHUB_EVENT_PATH=api.notice,
                                     SELECTED_SOURCE=other)
        self.assertEqual(outputs, dict(page_url=api.page['html_url']))
        self.assertEqual([data['artifact_id'] for _, data in api.mutations], [api.artifact['id']])
        for arguments, reason in [(['select'], 'source selection belongs to the scheduled reconcile'),
                                  (['publish'], 'unsupported publisher arguments'),
                                  (['select', 'again'], 'unsupported publisher arguments')]:
            api = Transcript(**MAIN_PUSH)
            with self.subTest(arguments=arguments), self.assertRaisesRegex(p.Rejected, '^' + reason + '$'):
                self.run_main(api, arguments, GITHUB_EVENT_NAME='workflow_run', GITHUB_EVENT_PATH=api.notice)
            self.assertEqual(api.reads + api.mutations, [])
        with self.assertRaisesRegex(p.Rejected, '^unsupported publisher arguments$'):
            self.run_main(Transcript(), ['publish'], GITHUB_EVENT_NAME='schedule')
        for event in ['workflow_dispatch', 'push', 'pull_request_target']:
            with self.subTest(event=event), self.assertRaisesRegex(p.Rejected, 'not the trusted main workflow'):
                self.run_main(Transcript(), ['select'], GITHUB_EVENT_NAME=event)
        self.assertEqual(p.trigger(dict(GITHUB_REPOSITORY=p.REPOSITORY, GITHUB_REPOSITORY_ID='100')), CONTEXT)
        for identifier in ['', '0', '-100', '1e2', ' 100', '100\n', 'InnoFlow', None]:
            env = dict(GITHUB_REPOSITORY=p.REPOSITORY, **({} if identifier is None else dict(GITHUB_REPOSITORY_ID=identifier)))
            with self.subTest(identifier=identifier), self.assertRaisesRegex(p.Rejected, '^missing repository context$'):
                p.trigger(env)

    def test_a_scheduled_run_reaches_the_deploy_job_only_with_a_selected_source(self):
        publish = (WORKFLOW_FILES / 'docs-publish.yml').read_text()
        self.assertIn("  schedule:\n    - cron: '37 */3 * * *'\n", publish)
        output, result = 'needs.select-source.outputs.source', 'needs.select-source.result'
        selection = json.dumps(p.notification(Transcript(**RECOVERY).run), separators=(',', ':'))
        # Only the schedule starts the select job, and only as the trusted main workflow.
        for event in ['schedule', 'workflow_run', 'workflow_dispatch', 'push', 'pull_request_target']:
            self.assertEqual(self.scheduled('select-source', **{'github.event_name': event}), event == 'schedule')
        for key in TRUSTED:
            for job in ['select-source', 'deploy-docs']:
                with self.subTest(job=job, untrusted=key):
                    self.assertFalse(self.scheduled(job, **{key: 'untrusted', output: selection}))
        for outcome in ['success', 'failure', 'cancelled', 'skipped']:
            for source in ['', selection]:
                for cancelled in [False, True]:
                    with self.subTest(outcome=outcome, source=source, cancelled=cancelled):
                        self.assertEqual(self.scheduled('deploy-docs', **{result: outcome, output: source, 'cancelled()': cancelled}),
                                         outcome == 'success' and source != '' and not cancelled)
        # Neither path borrows the other's admission: a notification is not admitted on a
        # selection, and a scheduled run is not admitted on notification fields.
        run = 'github.event.workflow_run.'
        eligible = {run + 'conclusion': 'success', run + 'event': 'push', run + 'path': p.CI_PATH,
                    run + 'head_branch': 'main', run + 'repository.full_name': p.REPOSITORY}
        self.assertTrue(self.scheduled('deploy-docs', **{'github.event_name': 'workflow_run', result: 'skipped'}, **eligible))
        self.assertFalse(self.scheduled('deploy-docs', **{result: 'skipped'}, **eligible))
        self.assertFalse(self.scheduled('deploy-docs', **{result: 'success'}, **eligible))
        for ineligible in [{run + 'conclusion': 'failure'}, {run + 'event': 'pull_request'}, {run + 'path': '.github/workflows/coverage.yml'}]:
            with self.subTest(ineligible=ineligible):
                self.assertFalse(self.scheduled('deploy-docs', **{'github.event_name': 'workflow_run', output: selection},
                                                **dict(eligible, **ineligible)))


if __name__ == '__main__':
    unittest.main()
