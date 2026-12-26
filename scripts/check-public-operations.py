#!/usr/bin/env python3
"""Repository-local dependency coherence and privileged workflow boundaries (offline)."""
import argparse
import difflib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
SAMPLE = 'Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage'
LOCKS = ['Package.resolved', SAMPLE + '/Package.resolved',
         'Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved',
         'Tools/docc-package.resolved']
PERMISSIONS = {
    'inspect': {'contents': 'read', 'actions': 'read', 'checks': 'read', 'pull-requests': 'read'},
    'ready-plan': {'contents': 'read', 'actions': 'read', 'checks': 'read', 'pull-requests': 'read'},
    'ready-refresh': {'contents': 'read', 'actions': 'write', 'checks': 'read', 'pull-requests': 'read'},
    'bot-ready': {'contents': 'write', 'actions': 'read', 'checks': 'read', 'pull-requests': 'write'},
    'post-merge-plan': {'contents': 'read', 'actions': 'read', 'pull-requests': 'read'},
    'post-merge': {'contents': 'read', 'actions': 'write', 'pull-requests': 'read'},
    'metadata-rerun': {'contents': 'read', 'actions': 'write', 'pull-requests': 'read'},
}
# The only workflow holding a non-GITHUB_TOKEN credential: background events
# only, read-only job token, one secret in one step, immutable trusted source.
REBASE_TRIGGERS = """on:
  push:
    branches: [main]
  workflow_run:
    workflows: [CI]
    types: [requested]
    branches: [main]
  schedule:
    - cron: '47 * * * *'
  workflow_dispatch:
"""
REBASE_SECRET = '          DEPENDABOT_REBASE_TOKEN: ${{ secrets.DEPENDABOT_REBASE_TOKEN }}\n'
# Dependabot moves the pin of the publisher's one action: any full commit of actions/checkout
# with its release reads as the same line, and nothing else does.
CHECKOUT = re.compile(r'^(        uses: actions/checkout@)[0-9a-f]{40} # v[0-9]+(?:\.[0-9]+){0,2}$')
ANY_PIN, OPEN_PIN = '<any full commit with its release>', '0' * 40 + ' # v0'
# The Pages publisher as reviewed: every line of docs-publish.yml outside comments, in order.
# It starts on source notifications and on one reconcile schedule, never on an event a person
# or a pull request controls; only its deploy job writes, and a scheduled run reaches that job
# only with the source its select job proved. Deploy jobs run one at a time, and one that waits
# for its turn is not cancelled for a later arrival. The workflow changes only together with
# this copy, because rules about single lines did not see a step condition, a second step,
# another runner or a permission behind a comment.
PUBLISHER = """\
name: Publish Documentation
on:
  workflow_run:
    workflows: [CI, Documentation]
    types: [completed]
  schedule:
    - cron: '37 */3 * * *'
permissions:
  contents: read
jobs:
  select-source:
    name: Select Unpublished Main Documentation
    if: >-
      github.event_name == 'schedule' &&
      github.repository == 'InnoSquadCorp/InnoFlow' &&
      github.ref == 'refs/heads/main' &&
      github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/docs-publish.yml@refs/heads/main'
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
      actions: read
      checks: read
      pull-requests: read
      pages: read
    outputs:
      source: ${{ steps.select.outputs.source }}
    steps:
      - name: Checkout trusted publisher only
        uses: actions/checkout@<any full commit with its release>
        with:
          ref: ${{ github.workflow_sha }}
          persist-credentials: false
          sparse-checkout: scripts/publish-docs.py
          sparse-checkout-cone-mode: false
      - name: Select a verified source for unpublished current main
        id: select
        env:
          GH_TOKEN: ${{ github.token }}
        run: python3 -B scripts/publish-docs.py select
  deploy-docs:
    name: Deploy Documentation
    needs: select-source
    if: >-
      !cancelled() &&
      github.repository == 'InnoSquadCorp/InnoFlow' &&
      github.ref == 'refs/heads/main' &&
      github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/docs-publish.yml@refs/heads/main' &&
      ((github.event_name == 'workflow_run' &&
        github.event.workflow_run.conclusion == 'success' &&
        github.event.workflow_run.repository.full_name == github.repository &&
        ((github.event.workflow_run.path == '.github/workflows/ci.yml' && github.event.workflow_run.head_branch == 'main' &&
          github.event.workflow_run.event == 'push') ||
         (github.event.workflow_run.path == '.github/workflows/docs.yml' &&
          (github.event.workflow_run.event == 'push' || github.event.workflow_run.event == 'workflow_dispatch')))) ||
       (github.event_name == 'schedule' && needs.select-source.result == 'success' && needs.select-source.outputs.source != ''))
    runs-on: ubuntu-latest
    timeout-minutes: 15
    concurrency:
      group: pages
      cancel-in-progress: false
      queue: max
    permissions:
      contents: read
      actions: read
      checks: read
      pull-requests: read
      pages: write
      id-token: write
    environment:
      name: github-pages
      url: ${{ steps.deployment.outputs.page_url }}
    steps:
      - name: Checkout trusted publisher only
        uses: actions/checkout@<any full commit with its release>
        with:
          ref: ${{ github.workflow_sha }}
          persist-credentials: false
          sparse-checkout: scripts/publish-docs.py
          sparse-checkout-cone-mode: false
      - name: Verify origin and publish current-main documentation
        id: deployment
        env:
          GH_TOKEN: ${{ github.token }}
          SELECTED_SOURCE: ${{ needs.select-source.outputs.source }}
        run: python3 -B scripts/publish-docs.py
""".replace(ANY_PIN, OPEN_PIN)
# The capacity rerunner as reviewed: every line of ci-capacity-rerun.yml outside comments, in
# order. Its one job may rerun the failed jobs of a run, so it starts only on background events
# (the completion of a run it follows, its hourly scan, a dispatch on main), never on an event a
# pull request controls. Its condition reads only the workflow file and conclusion of the run
# that woke it, and its script only that run's id: everything else comes from the API. It checks
# out no pull request code, holds no secret, and decides one wake-up at a time without dropping
# one. The workflow changes only together with this copy.
RERUNNER = """\
name: CI capacity rerun
on:
  workflow_run:
    workflows: [CI, Swift 6.2 (advisory), Release Preflight, Release Evidence Producer, Release Gate]
    types: [completed]
  schedule:
    - cron: '23 * * * *'
  workflow_dispatch:
permissions:
  contents: read
jobs:
  capacity-rerun:
    name: Rerun Jobs Without A Hosted Runner
    if: >-
      github.repository == 'InnoSquadCorp/InnoFlow' &&
      github.ref == 'refs/heads/main' &&
      github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/ci-capacity-rerun.yml@refs/heads/main' &&
      (github.event_name != 'workflow_run' ||
       ((github.event.workflow_run.path == '.github/workflows/ci.yml' ||
         github.event.workflow_run.path == '.github/workflows/swift-6-2.yml') &&
        (github.event.workflow_run.conclusion == 'failure' || github.event.workflow_run.conclusion == 'cancelled')) ||
       github.event.workflow_run.path == '.github/workflows/release-preflight.yml' ||
       github.event.workflow_run.path == '.github/workflows/release-evidence.yml' ||
       github.event.workflow_run.path == '.github/workflows/cd.yml')
    runs-on: ubuntu-latest
    timeout-minutes: 5
    concurrency:
      group: ci-capacity-rerun
      cancel-in-progress: false
      queue: max
    permissions:
      contents: read
      actions: write
      checks: read
      pull-requests: read
    steps:
      - name: Checkout trusted rerunner only
        uses: actions/checkout@<any full commit with its release>
        with:
          ref: ${{ github.workflow_sha }}
          persist-credentials: false
          sparse-checkout: scripts
      - name: Rerun jobs that never got a hosted runner
        env:
          GH_TOKEN: ${{ github.token }}
        run: python3 -B scripts/ci-capacity-rerun.py
""".replace(ANY_PIN, OPEN_PIN)
# Some YAML readers end a line at these as well, where a comment line could carry a live one.
OTHER_LINE_ENDINGS = re.compile('[\x85\u2028\u2029]')
# `workflow_run.name`, `workflow_run['name']` and `['workflow_run'].name` read one field.
RUN_NAME = re.compile(r"""workflow_run['"]?\s*\]?\s*(?:\.\s*|\[\s*['"])(?:name|display_title)\b""")


def require(value, reason):
    if not value:
        raise ValueError(reason)


def dependabot(root):
    config = json.loads((root / '.github/dependabot.yml').read_text())
    require(config.get('version') == 2, 'Dependabot schema version changed')
    updates = config.get('updates', [])
    require(len(updates) == 2, 'exact Actions and Swift update inventory required')
    by_kind = {u.get('package-ecosystem'): u for u in updates}
    require(set(by_kind) == {'github-actions', 'swift'}, 'wrong Dependabot ecosystem inventory')
    for ecosystem, minute, limit, prefix, group, label in [
        ('github-actions', '09:00', 5, 'chore(ci)', 'actions-minor-patch', 'github-actions'),
        ('swift', '09:30', 3, 'chore(deps)', 'swift-minor-patch', 'swift')]:
        item = by_kind[ecosystem]
        require(item.get('schedule') == {'interval': 'weekly', 'day': 'monday', 'time': minute, 'timezone': 'Asia/Seoul'}, 'weekly schedule drift')
        require(item.get('open-pull-requests-limit') == limit, 'version PR limit drift')
        require(item.get('commit-message') == {'prefix': prefix}, 'commit prefix drift')
        require(item.get('labels') == ['dependencies', label, 'release-validation'], 'dependency labels drift')
        groups = item.get('groups', {})
        require(set(groups) == {group}, 'low-risk group inventory drift')
        expected = {'patterns': ['*'], 'update-types': ['minor', 'patch']}
        if ecosystem == 'swift':
            expected['exclude-patterns'] = ['github.com/swiftlang/swift-syntax']
            require(item.get('directories') == ['/', '/' + SAMPLE] and 'directory' not in item, 'live Swift manifest inventory drift')
            live = sorted(str(p.parent.relative_to(root)) for p in (root / 'Examples').rglob('Package.swift'))
            require(live == [SAMPLE], 'new live example manifest needs explicit policy review')
        else:
            require(item.get('directory') == '/' and 'directories' not in item, 'Actions directory drift')
        require(groups[group] == expected, 'major/toolchain updates must remain individual, not ignored')
        require(not item.get('ignore') and not item.get('allow') and not item.get('exclude-paths'), 'dependency updates must not be silently excluded')


def syntax_pin(root, path):
    document = json.loads((root / path).read_text())
    matches = [p for p in document['pins'] if p['identity'] == 'swift-syntax']
    require(len(matches) == 1, f'{path}: missing/duplicate SwiftSyntax pin')
    pin = matches[0]
    require(pin.get('kind') == 'remoteSourceControl' and pin.get('location') == 'https://github.com/swiftlang/swift-syntax.git', f'{path}: foreign SwiftSyntax source')
    state = pin['state']
    require(re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', state.get('version', '')) and re.fullmatch(r'[0-9a-f]{40}', state.get('revision', '')), f'{path}: immutable version/revision required')
    return state['version'], state['revision']


def coherence(root):
    states = [syntax_pin(root, path) for path in LOCKS]
    require(len(set(states)) == 1, 'root, sample, Xcode and DocC SwiftSyntax locks must agree')
    version, revision = states[0]
    manifest = (root / 'Package.swift').read_text()
    spans = re.findall(r'\.package\(url: "https://github.com/swiftlang/swift-syntax.git", "([0-9]+)\.0\.0"\.\.<"([0-9]+)\.0\.0"\)', manifest)
    require(len(spans) == 1, 'root manifest must retain one reviewed SwiftSyntax range')
    low, high = map(int, spans[0])
    require((low, high) == (603, 605), 'manifest must retain reviewed 603.0.0..<605.0.0 range')
    require(low <= int(version.split('.')[0]) < high, 'resolved SwiftSyntax is outside manifest toolchain range')
    for name, source in [('root', manifest), ('sample', (root / SAMPLE / 'Package.swift').read_text())]:
        require(source.startswith('// swift-tools-version: 6.2\n'), f'minimum Swift 6.2 contract changed: {name} manifest')
    generator = (root / 'Tools/generate-docc.sh').read_text()
    for key, value in [('DOCC_SWIFT_SYNTAX_VERSION', version), ('DOCC_SWIFT_SYNTAX_REVISION', revision)]:
        require(re.findall(r'^' + key + r'="([^"]+)"$', generator, re.M) == [value], 'DocC generator/lock mismatch: ' + key)
    require('--disable-automatic-resolution' in generator and 'cp "$DOCC_LOCKFILE" "$DOCS_PACKAGE_DIR/Package.resolved"' in generator, 'frozen DocC resolution required')


def job_blocks(source):
    jobs_text = source.split('\njobs:\n', 1)[1]
    return {m[1]: m[2] for m in re.finditer(r'^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)', jobs_text, re.M | re.S)}


def declared_permissions(job):
    """A job's whole `permissions` mapping, or None unless every line of it is `scope: level`.

    A comment or blank line does not end a YAML mapping, so the lines behind one count too.
    """
    lines = job.split('\n')
    declared = [index for index, line in enumerate(lines) if line.startswith('    permissions:')]
    if len(declared) != 1 or lines[declared[0]] != '    permissions:':
        return None
    found = {}
    for line in lines[declared[0] + 1:]:
        text = line.lstrip(' ')
        if OTHER_LINE_ENDINGS.search(line):
            return None
        if not text or text.startswith('#'):
            continue
        if re.match(r' {0,4}[\w-]+:', line):
            break
        entry = re.fullmatch(r'      ([\w-]+): (read|write|none)', line)
        if entry is None or entry[1] in found:
            return None
        found[entry[1]] = entry[2]
    return found or None


def reviewed(source):
    """A workflow's lines outside comments, in order, with every pin of actions/checkout read as one.

    Only spaces indent, and only a `#` behind them makes a line a comment. A block scalar is
    kept whole: every line deeper than its key is part of its value, a `#` line and a line of
    spaces included, and so is a blank line between two of them. That is every multi-line
    value the reviewed workflows have; a quoted or plain scalar running over lines is not
    followed, and the gate's tests hold the copy to the forms that are.
    """
    kept, scalar, held = [], None, []
    for line in source.split('\n'):
        text = line.lstrip(' ')
        indent = len(line) - len(text)
        ignorable = not text or text.startswith('#')
        if scalar is not None:
            if indent > scalar:
                kept += held + [line]
                held = []
                continue
            if ignorable:
                # Behind the scalar when a shallower line follows, inside it when one of its own does.
                held.append(line)
                continue
            scalar, held = None, []
        if ignorable:
            continue
        if re.search(r': [|>][-+0-9]*$', line):
            scalar = indent
        kept.append(CHECKOUT.sub(r'\g<1>' + OPEN_PIN, line))
    return '\n'.join(kept) + '\n'


def held_to_copy(root, label, name, copy):
    """A workflow that changes only together with its reviewed copy in this file."""
    source = (root / '.github/workflows' / name).read_text()
    require(not OTHER_LINE_ENDINGS.search(source), f'{label}: {name} may end a line only with a line feed')
    found = reviewed(source)
    if found != copy:
        changes = list(difflib.unified_diff(copy.splitlines(), found.splitlines(), lineterm='', n=2))[2:]
        raise ValueError(f'{label}: {name} differs from its reviewed copy in check-public-operations.py; '
                         'change both together:\n' + '\n'.join(changes).replace(OPEN_PIN, ANY_PIN))


def publisher_boundaries(root):
    held_to_copy(root, 'publisher', 'docs-publish.yml', PUBLISHER)


def rerunner_boundaries(root):
    held_to_copy(root, 'rerunner', 'ci-capacity-rerun.yml', RERUNNER)


def workflow_boundaries(root):
    source = (root / '.github/workflows/dependabot-auto-merge.yml').read_text()
    jobs = job_blocks(source)
    require(set(jobs) == set(PERMISSIONS), 'unexpected coordinator job')
    for name, expected in PERMISSIONS.items():
        job = jobs[name]
        if name in {'ready-refresh', 'bot-ready'}:
            require(re.search(r'^    strategy:\n      fail-fast: false\n      matrix:', job, re.M),
                    name + ': independent PR matrix must not fail fast')
        found = declared_permissions(job)
        require(found is not None, name + ': permissions must be one block of plain `scope: level` lines')
        require(found == expected, name + ': permissions expanded or missing')
        if name in {'ready-refresh', 'bot-ready', 'post-merge', 'metadata-rerun'}:
            require('      cancel-in-progress: false' in job and '      queue: max' in job,
                    name + ': serialized writers must retain pending work')
        trusted_ref = 'ref: refs/heads/main' if name in {'post-merge-plan', 'post-merge'} else 'ref: ${{ github.workflow_sha }}'
        require(job.count(trusted_ref) == 1 and job.count('persist-credentials: false') == 1 and job.count('sparse-checkout: scripts') == 1, name + ': trusted checkout contract missing')
        if name == 'inspect':
            require('name: Resolve authoritative API targets from ${{ github.workflow_sha }}' in job,
                    'inspector must expose immutable native source attribution')
        require("github.ref == 'refs/heads/main'" in job and "github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/dependabot-auto-merge.yml@refs/heads/main'" in job, name + ': trusted execution guard missing')
    require("needs: [inspect, bot-ready]" in jobs['ready-plan'] and "always()" in jobs['ready-plan'],
            'refresh plan must follow completed bot reconciliation')
    # One PR's plan rejection still fails the planner, but only after the other
    # PRs' verified targets are published for the writer to use.
    planner, refresh = jobs['ready-plan'], jobs['ready-refresh']
    require('rejected: ${{ steps.plan.outputs.rejected }}' in planner and
            planner.index('dependabot-ready-policy.py plan') < planner.find("if: steps.plan.outputs.rejected != '[]'") and
            "(needs.ready-plan.result == 'success' || (needs.ready-plan.result == 'failure' && "
            "needs.ready-plan.outputs.rejected != '' && needs.ready-plan.outputs.rejected != '[]'))" in refresh,
            'ready-plan must isolate and still report per-PR rejections')
    # Every step, checkout included, is bounded by its own timeout and all of
    # them fit inside the job timeout: slow checkout or verification is cut with
    # the request step skipped, and never shortens the POST-only request.
    steps = refresh.split('\n      - name: ')[1:]
    budgets = [re.findall(r'^        timeout-minutes: ([1-9][0-9]*)$', step, re.M) for step in steps]
    job_budget = re.findall(r'^    timeout-minutes: ([1-9][0-9]*)$', refresh, re.M)
    require([step.split('\n', 1)[0] for step in steps] ==
            ['Checkout trusted coordinator only', 'Preflight verified native Ready refresh',
             'Request verified native Ready refresh'] and
            all(len(budget) == 1 for budget in budgets) and len(job_budget) == 1 and
            sum(int(budget[0]) for budget in budgets) < int(job_budget[0]),
            'ready-refresh: every step needs its own budget inside the job timeout')
    require("id: gate" in jobs['bot-ready'] and "name: ${{ steps.gate.outputs.arm_receipt || 'No native arm receipt' }}" in jobs['bot-ready'] and
            "if: steps.gate.outputs.arm_receipt != ''" in jobs['bot-ready'], 'post-enable receipt publication missing')
    for unsafe in ['pull_request.head' , 'secrets.', 'download-artifact', 'cache@', 'gh pr merge', 'pip install', 'npm install', 'continue-on-error']:
        require(unsafe not in source, 'unsafe privileged coordinator input: ' + unsafe)
    reporter = (root / '.github/workflows/dependabot-ready.yml').read_text()
    require('group: dependabot-ready-${{ github.event.pull_request.number }}' in reporter and
            '  cancel-in-progress: false\n  queue: max' in reporter, 'native reporter must share serialized PR queue')
    require('pull_request_target:\n    branches: [main]'  in reporter and 'run-name:' in reporter and 'Ready v1 pr:' in reporter,
            'native reporter requires trusted event binding')
    require('ref: ${{ github.workflow_sha }}' in reporter and 'persist-credentials: false' in reporter and
            'sparse-checkout: scripts' in reporter, 'native reporter must checkout immutable trusted source')
    require(reporter.count('    name: Dependabot Merge Ready') == 1 and '\n    if:' not in reporter,
            'Ready must be exactly one unconditional native job')
    require('        if: always()' in reporter and 'run: test "$READY" = \'true\'' in reporter,
            'Ready must fail closed on an absent verdict')
    for unsafe in [': write', 'secrets.', 'download-artifact', 'cache@', 'pip install', 'npm install', 'continue-on-error']:
        require(unsafe not in reporter, 'unsafe native reporter input: ' + unsafe)
    notice = (root / '.github/workflows/dependabot-review-notice.yml').read_text()
    require('permissions: {}' in notice and 'uses:' not in notice and 'secrets.' not in notice and 'GH_TOKEN' not in notice, 'review notice must be inert and zero-permission')
    rebase = (root / '.github/workflows/dependabot-rebase.yml').read_text()
    require(re.search(r'^on:\n.*?(?=^\S)', rebase, re.M | re.S)[0].rstrip('\n') + '\n' == REBASE_TRIGGERS,
            'rebase requests must stay on trusted background events')
    jobs = job_blocks(rebase)
    require(list(jobs) == ['request'] and
            declared_permissions(jobs['request']) == {'contents': 'read', 'actions': 'read', 'pull-requests': 'read'},
            'rebase job token must remain read-only')
    require(rebase.count('secrets.') == 1 and rebase.count(REBASE_SECRET) == 1 and
            rebase.index(REBASE_SECRET) > rebase.index('      - name: Request one serialized Dependabot rebase\n'),
            'only the rebase request step may hold its one secret')
    require(rebase.count('ref: ${{ github.workflow_sha }}') == 1 and rebase.count('persist-credentials: false') == 1 and
            rebase.count('sparse-checkout: scripts') == 1 and 'run: python3 -B scripts/dependabot-rebase.py' in rebase,
            'rebase job must run only trusted immutable source')
    require("github.ref == 'refs/heads/main'" in rebase and "github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/dependabot-rebase.yml@refs/heads/main'" in rebase,
            'rebase job trusted execution guard missing')
    for unsafe in ['pull_request', 'github.event.', ': write', 'secrets: inherit', 'download-artifact', 'cache@',
                   'pip install', 'npm install', 'continue-on-error']:
        require(unsafe not in rebase, 'unsafe rebase workflow input: ' + unsafe)
    # A source run's name and title are its run-name, which ci.yml sets per event:
    # a consumer that matched them would skip every run named otherwise.
    for consumer in sorted((root / '.github/workflows').glob('*.y*ml')):
        require(not RUN_NAME.search(consumer.read_text()),
                consumer.name + ': select a workflow_run source by its workflow file, never by run name')
    for path in ['ci.yml', 'coverage.yml', 'docs.yml', 'asan.yml']:
        workflow = (root / '.github/workflows' / path).read_text()
        require(not re.search(r'^\s+(?:contents|actions|checks|pull-requests|pages|id-token):\s*write', workflow, re.M), path + ': validation token must remain read-only')
        require('secrets: inherit' not in workflow and 'persist-credentials: true' not in workflow, path + ': credential inheritance forbidden')


def validate(root):
    dependabot(root)
    coherence(root)
    workflow_boundaries(root)
    publisher_boundaries(root)
    rerunner_boundaries(root)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    args = parser.parse_args()
    try:
        validate(args.root)
    except (ValueError, KeyError, OSError, TypeError) as error:
        print('[public-operations] ' + str(error), file=sys.stderr)
        sys.exit(1)
    print('[public-operations] Dependency grouping, lock coherence and token boundaries passed')
