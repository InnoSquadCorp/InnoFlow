"""Offline source/provenance transcripts for the trusted Pages publisher.

The transcript is derived from the real workflow files: a run is named by the
evaluated `run-name`, and every proof job reports the steps its workflow declares
with the conclusion the event gives each `if:`. A publisher that drifts from
ci.yml or docs.yml fails here instead of never publishing in production.
"""
import copy
import importlib.util
import io
from pathlib import Path
import re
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
    """What the REST API returns for one source run of the real workflow files."""

    def __init__(self, name='CI', event='push', ref='refs/heads/main', recovery=None):
        file = SOURCES[name]
        source = (WORKFLOW_FILES / file).read_text()
        # Contexts GitHub leaves unset for a push or dispatch evaluate as empty.
        context = {'github.workflow': name, 'github.event_name': event, 'github.ref': ref,
                   'inputs.dependabot_merge_pr': '' if recovery is None else str(recovery),
                   'inputs.publish_pages': False, 'github.sha': HEAD, 'github.workflow_sha': HEAD,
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
        self.run = dict(id=RUN, run_attempt=ATTEMPT, name=title, display_title=shown, path=self.workflow['path'],
                        workflow_id=self.workflow['id'], check_suite_id=20, head_sha=HEAD,
                        head_branch=ref.split('/', 2)[2], event=event, status='completed', conclusion='success',
                        repository=self.repo, head_repository=self.repo)
        self.notice = dict(repository=self.repo, workflow_run=copy.deepcopy(self.run))
        self.main = dict(object=dict(type='commit', sha=HEAD))
        self.tag = dict(object=dict(type='commit', sha=HEAD))
        self.tag_object = dict(object=dict(type='commit', sha=HEAD))
        self.pr = dict(number=PR, state='closed', merged=True, merge_commit_sha=HEAD,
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
        self.artifact = dict(id=30, name=f'github-pages-{RUN}-{ATTEMPT}-{HEAD}', expired=False,
                             size_in_bytes=256, digest='sha256:' + 'c' * 64,
                             workflow_run=dict(id=RUN, repository_id=100, head_repository_id=100,
                                               head_branch=self.run['head_branch'], head_sha=HEAD))
        # A skipped upload step leaves no Pages artifact behind.
        uploaded = self.step(DOCS if name == 'CI' else STANDALONE, UPLOAD)['conclusion'] == 'success'
        self.artifacts = [self.artifact] if uploaded else []
        self.page = dict(build_type='workflow', html_url='https://innosquadcorp.github.io/InnoFlow/')
        self.deployment = dict(id=HEAD, page_url=self.page['html_url'])
        self.statuses = ['succeed']
        self.reads, self.mutations = [], []
        self.oidc_hook = None
        self.proof_run_reads = 0
        self.fail_create = False

    def add_job(self, name, steps):
        index = len(self.jobs)
        job_id, check_id = 200 + index, 300 + index
        self.jobs.append(dict(id=job_id, name=name, status='completed', conclusion='success',
                             check_run_url=f'https://api.github.com/repos/{p.REPOSITORY}/check-runs/{check_id}',
                             steps=steps))
        self.checks[str(check_id)] = dict(id=check_id, name=name, status='completed', conclusion='success',
                                        app=dict(id=p.APP), check_suite=dict(id=20), head_sha=HEAD,
                                        details_url=f'https://github.com/{p.REPOSITORY}/actions/runs/{RUN}/job/{job_id}')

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
        if not suffix: value = self.repo
        elif suffix == f'actions/runs/{RUN}':
            self.proof_run_reads += 1
            value = self.run
        elif suffix.startswith('actions/workflows/'):
            value = self.workflows.get(suffix.rsplit('/', 1)[1])
            if value is None: raise AssertionError('Unexpected workflow read ' + route)
        elif suffix.startswith('check-runs/'): value = self.checks[suffix.rsplit('/', 1)[1]]
        elif suffix == 'git/ref/heads/main': value = self.main
        elif suffix.startswith('git/ref/tags/'): value = self.tag
        elif suffix.startswith('git/tags/'): value = self.tag_object
        elif suffix == f'pulls/{PR}': value = self.pr
        elif suffix == 'pages': value = self.page
        elif suffix == f'pages/deployments/{HEAD}':
            value = self.statuses[0]
            if len(self.statuses) > 1: self.statuses.pop(0)
            if isinstance(value, Exception): raise value
            if not isinstance(value, dict): value = dict(status=value)
        else: raise AssertionError('Unexpected read ' + route)
        return copy.deepcopy(value)

    def pages(self, route, key):
        self.reads.append(route)
        if route == p.route(f'actions/runs/{RUN}/attempts/{ATTEMPT}/jobs'):
            assert key == 'jobs'
            return copy.deepcopy(self.jobs)
        if route == p.route(f'actions/runs/{RUN}/artifacts'):
            assert key == 'artifacts'
            return copy.deepcopy(self.artifacts)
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
        values = {'github.repository': p.REPOSITORY, 'github.ref': 'refs/heads/main',
                  'github.workflow_ref': f'{p.REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/main',
                  'github.event.workflow_run.repository.full_name': run['repository']['full_name']}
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
                self.assertTrue(self.admitted(api))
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
        for source in [MAIN_PUSH, RECOVERY, TAG_PUSH, *MANUAL_DOCS]:
            with self.subTest(source=source):
                self.assertTrue(self.admitted(Transcript(**source)))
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
                   # Another workflow cannot be admitted by calling its runs "CI" or "Documentation".
                   {run + 'path': '.github/workflows/coverage.yml', run + 'name': 'CI', run + 'display_title': 'CI'},
                   {run + 'path': '.github/workflows/dependabot-auto-merge.yml', run + 'name': 'Documentation'}]
        for source in [MAIN_PUSH, RECOVERY, TAG_PUSH]:
            for change in refused:
                with self.subTest(source=source, change=change):
                    self.assertFalse(self.admitted(Transcript(**source), **change))
        for source in [MAIN_PUSH, RECOVERY]:
            self.assertFalse(self.admitted(Transcript(**source), **{run + 'head_branch': 'develop'}))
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
                   GITHUB_WORKFLOW_REF=f'{p.REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/main', GITHUB_WORKFLOW_SHA=HEAD)
        p.environment(env)
        for key, value in [('GITHUB_REPOSITORY', 'fork/InnoFlow'), ('GITHUB_EVENT_NAME', 'pull_request_target'),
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
        # deployment_queued is not in the official schema; do not guess that a
        # similar-looking or undocumented value is success or safe to poll.
        for state in ['deployment_queued', 'success', 'SUCCEED', 'succeed ',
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
        for state in ['syncing_files', 'finished_file_sync', 'updating_pages', 'purging_cdn']:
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


if __name__ == '__main__':
    unittest.main()
