import importlib.util
import json
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('operations', ROOT / 'scripts/check-public-operations.py')
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)


class PublicOperationsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        files = p.LOCKS + ['Package.swift', p.SAMPLE + '/Package.swift', 'Tools/generate-docc.sh', '.github/dependabot.yml']
        files += ['.github/workflows/' + n for n in ['ci.yml', 'coverage.yml', 'docs.yml', 'docs-publish.yml', 'asan.yml', 'dependabot-auto-merge.yml', 'dependabot-review-notice.yml', 'dependabot-ready.yml', 'dependabot-rebase.yml', 'ci-capacity-rerun.yml']]
        for f in files:
            target = self.root / f
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / f, target)
        self.addCleanup(self.temp.cleanup)

    def edit(self, path, transform):
        f = self.root / path
        f.write_text(transform(f.read_text()))

    def reject(self, path, transform):
        original = (self.root / path).read_text()
        self.edit(path, transform)
        with self.assertRaises((ValueError, KeyError, TypeError)):
            p.validate(self.root)
        (self.root / path).write_text(original)

    def test_readiness_matrices_cannot_cancel_unrelated_prs(self):
        path = '.github/workflows/dependabot-auto-merge.yml'
        for job in ['ready-refresh', 'bot-ready']:
            marker = '\n  ' + job + ':\n'
            for replacement in ['      fail-fast: true\n', '']:
                def mutate(text, marker=marker, replacement=replacement):
                    before, after = text.split(marker, 1)
                    return before + marker + after.replace('      fail-fast: false\n', replacement, 1)
                with self.subTest(job=job, replacement=replacement):
                    self.reject(path, mutate)

    def test_refresh_budgets_and_plan_isolation_cannot_regress(self):
        coordinator = '.github/workflows/dependabot-auto-merge.yml'
        for before, after in [('        timeout-minutes: 6\n', ''), ('        timeout-minutes: 3\n', ''),
                              ('        timeout-minutes: 1\n', ''),
                              ('        timeout-minutes: 1\n', '        timeout-minutes: 2\n'),
                              ('        timeout-minutes: 6\n', '        timeout-minutes: 9\n'),
                              ('    timeout-minutes: 11\n', '    timeout-minutes: 10\n'),
                              ('    timeout-minutes: 11\n', '    timeout-minutes: 5\n'),
                              ('      - name: Request verified native Ready refresh\n',
                               '      - name: Unbudgeted extra step\n        run: true\n'
                               '      - name: Request verified native Ready refresh\n'),
                              ("      - name: Report PR-isolated Ready plan rejections\n        if: steps.plan.outputs.rejected != '[]'\n",
                               "      - name: Report PR-isolated Ready plan rejections\n        if: false\n"),
                              ("(needs.ready-plan.result == 'success' || (needs.ready-plan.result == 'failure' && needs.ready-plan.outputs.rejected != '' && needs.ready-plan.outputs.rejected != '[]'))",
                               "(needs.ready-plan.result == 'success' || needs.ready-plan.result == 'failure')")]:
            with self.subTest(before=before, after=after):
                self.assertEqual((self.root / coordinator).read_text().count(before), 1)
                self.reject(coordinator, lambda text, a=before, b=after: text.replace(a, b))
        p.validate(self.root)

    def test_native_reporter_and_serialized_writers_cannot_expand_or_bypass(self):
        reporter = '.github/workflows/dependabot-ready.yml'
        for before, after in [('actions: read', 'actions: write'),
                              ('ref: ${{ github.workflow_sha }}', 'ref: refs/heads/main'),
                              ('branches: [main]', 'branches: [develop]'),
                              ('if: always()', 'if: success()'),
                              ('    runs-on: ubuntu-latest', '    if: false\n    runs-on: ubuntu-latest')]:
            with self.subTest(before=before):
                self.reject(reporter, lambda text, a=before, b=after: text.replace(a, b))
        coordinator = '.github/workflows/dependabot-auto-merge.yml'
        self.reject(coordinator, lambda text: text.replace('ref: ${{ github.workflow_sha }}', 'ref: refs/heads/main', 1))
        self.reject(coordinator, lambda text: text.replace('name: Resolve authoritative API targets from ${{ github.workflow_sha }}', 'name: Resolve authoritative API targets', 1))
        self.reject(coordinator, lambda text: text.replace('      queue: max\n', '', 1))
        self.reject(coordinator, lambda text: text.replace('      cancel-in-progress: false', '      cancel-in-progress: true', 1))

    def test_documentation_contract_scripts_reject_missing_policy_text(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / 'InnoFlow'
            shutil.copytree(ROOT, root, ignore=shutil.ignore_patterns('.git', '.build*', '__pycache__'))
            cases = [
                ('scripts/check-macro-operations.sh', 'docs/MACRO_OPERATIONS.md', '-skipMacroValidation'),
                ('scripts/check-community-health.sh', 'SECURITY.md', 'initial acknowledgment within 7 calendar days'),
            ]
            for script, document, required in cases:
                with self.subTest(script=script):
                    result = subprocess.run(['bash', str(root / script)], cwd=root,
                        capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    path = root / document
                    original = path.read_text()
                    self.assertIn(required, original)
                    path.write_text(original.replace(required, 'removed-contract-marker'))
                    result = subprocess.run(['bash', str(root / script)], cwd=root,
                        capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    path.write_text(original)

    def test_current_contract(self):
        p.validate(self.root)

    def assert_macro_gate_rejects(self, mutations, failure):
        """Each mutation removes one thing the macro gate pins; the gate must then fail."""
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / 'InnoFlow'
            shutil.copytree(ROOT, root, ignore=shutil.ignore_patterns('.git', '.build*', '__pycache__'))
            command = ['bash', str(root / 'scripts/check-macro-operations.sh')]
            result = subprocess.run(command, cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for source, before, after in mutations:
                with self.subTest(source=source, before=before):
                    path = root / source
                    original = path.read_text()
                    self.assertEqual(original.count(before), 1, before)
                    path.write_text(original.replace(before, after))
                    result = subprocess.run(command, cwd=root, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(failure, result.stdout + result.stderr)
                    path.write_text(original)

    def test_macro_opt_out_gate_rejects_removed_logical_identity_or_dispatch(self):
        action = 'Sources/InnoFlowMacros/InnoFlowMacro+CasePathSynthesis.swift'
        shared = 'Sources/InnoFlowMacros/InnoFlowMacro+OutputPathSynthesis.swift'
        self.assert_macro_gate_rejects([
            # The marker is matched by its logical name, plain or module-qualified.
            (shared, 'return logicalIdentifier(identifier.name)', 'return identifier.name.text'),
            (shared, 'return logicalIdentifier(member.name)', 'return member.name.text'),
            (shared, 'if outputAttributeName(attribute) == expectedName {', 'if false {'),
            # The shared traversal finds the marker and hands it to the generation scope.
            (shared, 'named: "InnoFlowCasePathIgnored",', 'named: "InnoFlowCasePathIgnoredDisabled",'),
            (shared, 'ignoredContexts: ignoredContexts', 'ignoredContexts: []'),
            (shared, '(site.unavailableContexts + site.ignoredContexts).filter',
             'site.unavailableContexts.filter'),
            # Action synthesis walks that traversal and stops where the scope is empty.
            (action, 'return synthesizedConditionalCasePathSources(',
             'return unconditionalCasePathSources('),
            (action, 'casePathGenerationScope(at: site, manualContexts: manualContexts)',
             'casePathGenerationScope(at: site, manualContexts: [])'),
            (action, 'casePathGenerationScope(at: site, manualContexts: manualContexts) else {\n      return []',
             'casePathGenerationScope(at: site, manualContexts: manualContexts) else {\n      preconditionFailure()'),
        ], 'action-path synthesis must honor the per-case opt-out marker')

    def test_macro_path_gate_rejects_unshared_manual_path_or_collision_rule(self):
        action = 'Sources/InnoFlowMacros/InnoFlowMacro+CasePathSynthesis.swift'
        shared = 'Sources/InnoFlowMacros/InnoFlowMacro+OutputPathSynthesis.swift'
        self.assert_macro_gate_rejects([
            (action, 'let manualContexts = manualPathNames.contexts(\n      memberName,\n'
                     '      overlapping: site.conditionalContext\n    )',
             'let manualContexts: [OutputConditionalContext] = []'),
            (action, 'guard\n      reserveGeneratedCasePathName(', 'guard\n      reserveActionPathName('),
            (shared, 'manualContexts: manualPathNames.contexts(\n          memberName,\n'
                     '          overlapping: site.conditionalContext\n        )',
             'manualContexts: []'),
            (shared, 'guard\n      reserveGeneratedCasePathName(', 'guard\n      reserveOutputPathName('),
        ], 'must apply the shared manual-path and collision rule')

    def test_every_swift_syntax_lock_and_generator_requires_coherence(self):
        for f in p.LOCKS:
            doc = json.loads((self.root / f).read_text())
            pin = next(x for x in doc['pins'] if x['identity'] == 'swift-syntax')
            version = pin['state']['version']
            parts = version.split('.')
            changed = '.'.join(parts[:-1] + [str(int(parts[-1]) + 1)])
            self.reject(f, lambda t, a=version, b=changed: t.replace(a, b))
        self.reject('Tools/generate-docc.sh', lambda t: t.replace('DOCC_SWIFT_SYNTAX_VERSION="', 'DOCC_SWIFT_SYNTAX_VERSION="9'))
        def advance_range(text):
            return re.sub(r'"([0-9]+)\.0\.0"\.\.<"([0-9]+)\.0\.0"',
                          lambda m: f'"{int(m[1])+1}.0.0"..<"{int(m[2])+1}.0.0"', text)
        self.reject('Package.swift', advance_range)

    def test_individual_majors_and_toolchains_are_not_ignored(self):
        path = '.github/dependabot.yml'
        def mutate(text, action):
            d = json.loads(text)
            action(d)
            return json.dumps(d)
        for alter in [lambda d: d['updates'][0]['groups']['actions-minor-patch']['update-types'].append('major'),
                      lambda d: d['updates'][1]['groups']['swift-minor-patch'].pop('exclude-patterns'),
                      lambda d: d['updates'][1].update(ignore=[{'dependency-name': '*'}]),
                      lambda d: d['updates'][1]['directories'].pop(),
                      lambda d: d['updates'][1]['schedule'].update(interval='monthly'),
                      lambda d: d['updates'][1]['labels'].remove('release-validation')]:
            self.reject(path, lambda t: mutate(t, alter))

    def test_new_live_manifest_needs_inventory_update(self):
        f = self.root / 'Examples/NewExample/Package.swift'
        f.parent.mkdir(parents=True)
        f.write_text('// new live consumer')
        with self.assertRaisesRegex(ValueError, 'manifest'):
            p.validate(self.root)

    def test_rebase_secret_stays_in_one_trusted_background_step(self):
        path = '.github/workflows/dependabot-rebase.yml'
        for before, after in [('on:\n  push:\n', 'on:\n  pull_request_target:\n  push:\n'),
                              ('    types: [requested]\n', '    types: [completed]\n'),
                              ('      pull-requests: read\n', '      pull-requests: write\n'),
                              ('      actions: read\n', '      actions: read\n      issues: write\n'),
                              ('GH_TOKEN: ${{ github.token }}', 'GH_TOKEN: ${{ secrets.ADMIN_TOKEN }}'),
                              ('ref: ${{ github.workflow_sha }}', 'ref: ${{ github.event.workflow_run.head_sha }}'),
                              ('persist-credentials: false', 'persist-credentials: true'),
                              ("github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/dependabot-rebase.yml@refs/heads/main'", 'true'),
                              ('    timeout-minutes: 5\n', '    timeout-minutes: 5\n    continue-on-error: true\n'),
                              ('jobs:\n  request:\n', 'jobs:\n  extra:\n    runs-on: ubuntu-latest\n  request:\n')]:
            with self.subTest(before=before, after=after):
                self.assertEqual((self.root / path).read_text().count(before), 1)
                self.reject(path, lambda text, a=before, b=after: text.replace(a, b))
        # Moving the secret out of the request step, e.g. to the job, is rejected.
        def hoist(text):
            secret = '          DEPENDABOT_REBASE_TOKEN: ${{ secrets.DEPENDABOT_REBASE_TOKEN }}\n'
            return text.replace(secret, '').replace('    timeout-minutes: 5\n', '    timeout-minutes: 5\n    env:\n  ' + secret)
        self.reject(path, hoist)
        p.validate(self.root)

    def test_workflow_run_sources_are_never_selected_by_run_name(self):
        publisher, coordinator = '.github/workflows/docs-publish.yml', '.github/workflows/dependabot-auto-merge.yml'
        rerunner = '.github/workflows/ci-capacity-rerun.yml'
        for path, before, after in [
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event.workflow_run.name == 'CI'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/docs.yml'", "github.event.workflow_run.name == 'Documentation'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "startsWith(github.event.workflow_run.display_title, 'CI ')"),
                # Index access reads the same field as the dotted property.
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event.workflow_run['name'] == 'CI'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/docs.yml'", 'github.event.workflow_run["display_title"] == \'Documentation\''),
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event['workflow_run'].name == 'CI'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event['workflow_run'][ 'display_title' ] == 'CI'"),
                (coordinator, "github.event.workflow_run.path != '.github/workflows/ci.yml'", "github.event.workflow_run['name'] != 'CI'"),
                (coordinator, "github.event.workflow_run.path != '.github/workflows/ci.yml'", "github.event.workflow_run.name != 'CI'"),
                (rerunner, "github.event.workflow_run.path == '.github/workflows/cd.yml'", "github.event.workflow_run.name == 'Release Gate'"),
                (rerunner, "github.event.workflow_run.path == '.github/workflows/swift-6-2.yml'", "github.event.workflow_run['name'] == 'Swift 6.2 (advisory)'")]:
            with self.subTest(path=path, after=after):
                original = (self.root / path).read_text()
                self.assertEqual(original.count(before), 1)
                self.edit(path, lambda text, a=before, b=after: text.replace(a, b))
                with self.assertRaisesRegex(ValueError, Path(path).name + ': select a workflow_run source by its workflow file'):
                    p.validate(self.root)
                (self.root / path).write_text(original)
        p.validate(self.root)

    PUBLISHER = '.github/workflows/docs-publish.yml'
    DIFFERS = 'publisher: docs-publish.yml differs from its reviewed copy in check-public-operations.py'

    def publisher(self, text):
        """The publisher gate's verdict on this workflow text: None, or its rejection."""
        (self.root / self.PUBLISHER).write_text(text)
        try:
            p.publisher_boundaries(self.root)
        except ValueError as error:
            return str(error)
        return None

    def folded(self, lines):
        """Each folded `if:` -> the indices of its lines, where YAML reads a `#` line as part of the value."""
        blocks = {}
        for header in [index for index, line in enumerate(lines) if line == '    if: >-']:
            blocks[header] = []
            while lines[header + len(blocks[header]) + 1].startswith('     '):
                blocks[header].append(header + len(blocks[header]) + 1)
        # Both jobs carry one, and neither is empty.
        self.assertEqual((len(blocks), all(blocks.values())), (2, True))
        return blocks

    def test_publisher_changes_only_together_with_its_reviewed_copy(self):
        pushed = "          github.event.workflow_run.event == 'push') ||\n"
        trusted = "github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/docs-publish.yml@refs/heads/main'"
        selection = "needs.select-source.result == 'success' && needs.select-source.outputs.source != ''"
        succeeded = "        github.event.workflow_run.conclusion == 'success' &&\n"
        publish = '      - name: Verify origin and publish current-main documentation\n'
        # (text, replacement, which occurrence: the select job's comes first)
        cases = [
            # Only source notifications and the reconcile schedule start it.
            ('  schedule:\n', '  workflow_dispatch:\n  schedule:\n', 0),
            ('  schedule:\n', '  push:\n    branches: [main]\n  schedule:\n', 0),
            ("    - cron: '37 */3 * * *'\n", "    - cron: '*/5 * * * *'\n", 0),
            ("    - cron: '37 */3 * * *'\n", "    - cron: '37 */3 * * *'\n    - cron: '7 * * * *'\n", 0),
            ('    types: [completed]\n', '    types: [requested, completed]\n', 0),
            ('    workflows: [CI, Documentation]\n', '    workflows: [CI, Documentation, Coverage]\n', 0),
            ('permissions:\n  contents: read\n', 'permissions: write-all\n', 0),
            ('permissions:\n  contents: read\n', 'permissions:\n  contents: read\n\nconcurrency: pages\n', 0),
            ('permissions:\n  contents: read\n', 'permissions:\n  contents: read\n\nenv:\n  GH_TOKEN: ${{ github.token }}\n', 0),
            ('jobs:\n  select-source:\n', 'jobs:\n  extra:\n    runs-on: ubuntu-latest\n  select-source:\n', 0),
            ('  select-source:\n', '  select:\n', 0),
            # Each job holds exactly its reviewed permissions, also behind a comment or a blank line.
            ('      pages: read\n', '      pages: write\n', 0),
            ('      pages: read\n', '      pages: read\n      id-token: write\n', 0),
            ('      actions: read\n', '      actions: write\n', 0),
            ('      actions: read\n', '      actions: write\n', 1),
            ('      id-token: write\n', '      id-token: write\n      deployments: write\n', 0),
            ('      pages: read\n', '      pages: read\n      # reviewed\n      issues: read\n', 0),
            ('      pages: read\n', '      pages: read\n      # reviewed\n      id-token: write\n', 0),
            ('      pages: read\n', '      pages: read\n    # reviewed\n      contents: write\n', 0),
            ('      id-token: write\n', '      id-token: write\n\n      issues: write\n', 0),
            ('      id-token: write\n', '      id-token: write\n      issues: "write"\n', 0),
            ('      id-token: write\n', '      id-token: write # the token Pages asks for\n      issues: write\n', 0),
            ('      pages: read\n', '      pages: read # the live deployment\n', 0),
            ('    permissions:\n      contents: read\n', '    permissions: write-all\n', 0),
            ('    permissions:\n      contents: read\n', '    permissions: write-all\n', 1),
            # Both jobs run only the trusted publisher of the workflow's own commit, on a hosted runner.
            ('ref: ${{ github.workflow_sha }}', 'ref: refs/heads/main', 0),
            ('ref: ${{ github.workflow_sha }}', 'ref: ${{ github.event.workflow_run.head_sha || github.sha }}', 1),
            ('persist-credentials: false', 'persist-credentials: true', 0),
            ('sparse-checkout: scripts/publish-docs.py', 'sparse-checkout: scripts', 1),
            ('          persist-credentials: false\n', '          persist-credentials: false\n          repository: someone/else\n', 1),
            ('      - name: Select a verified source', '      - uses: actions/setup-python@v6\n      - name: Select a verified source', 0),
            (publish, '      - name: Anything\n        run: echo anything\n' + publish, 0),
            (publish, '      - run: echo "source={}" >> "$GITHUB_OUTPUT"\n' + publish, 0),
            ('    runs-on: ubuntu-latest\n    timeout-minutes: 15\n', '    runs-on: self-hosted\n    timeout-minutes: 15\n', 0),
            ('    runs-on: ubuntu-latest\n    timeout-minutes: 5\n', '    runs-on: [self-hosted, linux]\n    timeout-minutes: 5\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 15\n    container: someone/image\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 15\n    env:\n      GITHUB_API_URL: https://example.test\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 15\n    defaults:\n      run:\n        shell: bash -c "exit 0" {0}\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 15\n    strategy:\n      matrix:\n        again: [1, 2]\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 15\n    continue-on-error: true\n', 0),
            ('    timeout-minutes: 15\n', '    timeout-minutes: 1\n', 0),
            (trusted, 'true', 0), (trusted, 'true', 1),
            ("github.ref == 'refs/heads/main'", "github.ref != ''", 0),
            ("github.repository == 'InnoSquadCorp/InnoFlow'", 'true', 1),
            # The select job runs for the schedule alone, stays outside the queue and deploys nothing.
            ("      github.event_name == 'schedule' &&\n      github.repository", '      github.repository', 0),
            ("      github.event_name == 'schedule' &&\n      github.repository",
             "      (github.event_name == 'schedule' || github.event_name == 'workflow_run') &&\n      github.repository", 0),
            ('    outputs:\n', '    environment: github-pages\n    outputs:\n', 0),
            ('    outputs:\n', '    concurrency: pages\n    outputs:\n', 0),
            ('source: ${{ steps.select.outputs.source }}', 'source: ${{ steps.select.outputs.other }}', 0),
            ('run: python3 -B scripts/publish-docs.py select\n', 'run: python3 -B scripts/publish-docs.py\n', 0),
            ('        id: select\n', '        id: selection\n', 0),
            ('        id: select\n', '        id: select\n        if: false\n', 0),
            # A scheduled deploy needs the successful selection and its non-empty source.
            (selection, "needs.select-source.outputs.source != ''", 0),
            (selection, "needs.select-source.result == 'success'", 0),
            (selection, "needs.select-source.result != 'failure' && needs.select-source.outputs.source != ''", 0),
            ("(github.event_name == 'schedule' && " + selection + '))', "github.event_name == 'schedule')", 0),
            (selection + '))', selection + ") || github.event_name == 'push')", 0),
            ("      ((github.event_name == 'workflow_run' &&\n        github.event", '      ((github.event', 0),
            ('      !cancelled() &&\n', '      always() &&\n', 0),
            ('      !cancelled() &&\n', '', 0),
            ('    needs: select-source\n', '', 0),
            # A notification admits successful main push CI and standalone Documentation runs of this
            # repository only: the whole condition is held, so no clause can be added or dropped.
            (pushed, "          (github.event.workflow_run.event == 'push' || github.event.workflow_run.event == 'workflow_dispatch')) ||\n", 0),
            (pushed, "          github.event.workflow_run.event != 'pull_request') ||\n", 0),
            (" && github.event.workflow_run.head_branch == 'main' &&\n", ' &&\n', 0),
            ("         (github.event.workflow_run.path == '.github/workflows/docs.yml' &&\n", "         (github.event.workflow_run.path != '.github/workflows/ci.yml' &&\n", 0),
            ("         (github.event.workflow_run.path == '.github/workflows/docs.yml' &&\n",
             "         (github.event.workflow_run.path == '.github/workflows/coverage.yml' && github.event.workflow_run.event == 'push') ||\n"
             "         (github.event.workflow_run.path == '.github/workflows/docs.yml' &&\n", 0),
            (succeeded, succeeded + "        github.event.workflow_run.head_branch != '6.1.0' &&\n", 0),
            (succeeded, succeeded + '        github.event.workflow_run.run_attempt == 1 &&\n', 0),
            (succeeded, '', 0),
            ('        github.event.workflow_run.repository.full_name == github.repository &&\n', '', 0),
            # The deploy step runs unconditionally, with exactly the selected source.
            ('SELECTED_SOURCE: ${{ needs.select-source.outputs.source }}', 'SELECTED_SOURCE: ${{ toJSON(github.event) }}', 0),
            ('        run: python3 -B scripts/publish-docs.py\n', '        run: python3 -B scripts/publish-docs.py select\n', 0),
            ('        run: python3 -B scripts/publish-docs.py\n', '        run: python3 -B scripts/publish-docs.py || true\n', 0),
            ('        id: deployment\n', '        id: deployment\n        if: false\n', 0),
            ('        id: deployment\n', "        id: deployment\n        if: github.event_name == 'schedule'\n", 0),
            ('        id: deployment\n', '        id: deployment\n        continue-on-error: true\n', 0),
            ('        id: deployment\n', "        id: deployment\n        shell: bash -c 'exit 0' {0}\n", 0),
            ('        id: deployment\n', '        id: deployment\n        working-directory: /tmp\n', 0),
            ('        id: deployment\n', '        id: published\n', 0),
            ('          GH_TOKEN: ${{ github.token }}\n', '          GH_TOKEN: ${{ secrets.PAGES_TOKEN }}\n', 1),
            ('          GH_TOKEN: ${{ github.token }}\n', '          GH_TOKEN: ${{ github.token }}\n          PYTHONPATH: .\n', 1),
            # Only the deploy job enters the Pages queue and environment. One runs at a time, and
            # one that waits is not cancelled for a later arrival.
            ('      cancel-in-progress: false\n', '      cancel-in-progress: true\n', 0),
            ('      group: pages\n', '      group: pages-${{ github.run_id }}\n', 0),
            ('      queue: max\n', '', 0),
            ('      queue: max\n', '      queue: single\n', 0),
            ('      name: github-pages\n', '      name: preview\n', 0),
            ('      url: ${{ steps.deployment.outputs.page_url }}\n', '', 0),
        ]
        original = (self.root / self.PUBLISHER).read_text()
        for before, after, occurrence in cases:
            with self.subTest(before=before, after=after, occurrence=occurrence):
                parts = original.split(before)
                self.assertGreater(len(parts), occurrence + 1, before)
                changed = before.join(parts[:occurrence + 1]) + after + before.join(parts[occurrence + 1:])
                (self.root / self.PUBLISHER).write_text(changed)
                with self.assertRaisesRegex(ValueError, '^' + re.escape(self.DIFFERS)):
                    p.validate(self.root)
        (self.root / self.PUBLISHER).write_text(original)
        p.validate(self.root)
        # The rejection shows what differs, not only that something does.
        verdict = self.publisher(original.replace('        id: deployment\n', '        id: deployment\n        if: false\n'))
        self.assertEqual(verdict.splitlines()[0], self.DIFFERS + '; change both together:')
        self.assertIn('\n+        if: false\n', verdict + '\n')
        verdict = self.publisher(original.replace('      pages: read\n', '      pages: write\n', 1))
        self.assertIn('\n-      pages: read\n+      pages: write\n', verdict + '\n')

    def test_every_publisher_line_is_held_by_the_reviewed_copy(self):
        original = (self.root / self.PUBLISHER).read_text()
        lines = original.split('\n')
        content = [index for index, line in enumerate(lines) if line.strip() and not line.lstrip(' ').startswith('#')]
        # Every line GitHub reads is a line of the copy: nothing lies outside the comparison.
        self.assertEqual(len(content), len(p.PUBLISHER.splitlines()))
        self.assertIsNone(self.publisher(original))
        def variants(index):
            line = lines[index]
            yield 'removed', lines[:index] + lines[index + 1:]
            yield 'commented out', lines[:index] + [line[:len(line) - len(line.lstrip(' '))] + '# ' + line.lstrip(' ')] + lines[index + 1:]
            yield 'repeated', lines[:index + 1] + lines[index:]
            yield 'extended', lines[:index] + [line + ' x'] + lines[index + 1:]
            yield 'trailing comment', lines[:index] + [line + ' # reviewed'] + lines[index + 1:]
            yield 'trailing space', lines[:index] + [line + ' '] + lines[index + 1:]
            yield 'deeper', lines[:index] + ['  ' + line] + lines[index + 1:]
            yield 'shallower', lines[:index] + [line[1:] if line.startswith(' ') else ' ' + line] + lines[index + 1:]
            following = [later for later in content if later > index]
            if following and lines[following[0]] != line:
                swapped = list(lines)
                swapped[index], swapped[following[0]] = swapped[following[0]], swapped[index]
                yield 'moved behind the next line', swapped
        checked = 0
        for index in content:
            for change, changed in variants(index):
                with self.subTest(line=lines[index], change=change):
                    verdict = self.publisher('\n'.join(changed))
                    self.assertIsNotNone(verdict)
                    self.assertTrue(verdict.startswith(self.DIFFERS), verdict)
                    checked += 1
        self.assertGreaterEqual(checked, len(p.PUBLISHER.splitlines()) * 8)

    def test_comments_are_free_except_where_yaml_reads_them_as_content(self):
        original = (self.root / self.PUBLISHER).read_text()
        lines = original.split('\n')
        blocks = self.folded(lines)
        inside = {index for block in blocks.values() for index in block}
        # A comment or blank line anywhere between two lines is free, except inside a folded
        # `if:`: there it is part of the expression, and a gate that dropped it would pass a
        # condition with a line added to it.
        for index, line in enumerate(lines):
            indent = line[:len(line) - len(line.lstrip(' '))]
            for kind, inserted in [('comment', indent + '# why this line is here'), ('blank', '')]:
                with self.subTest(before=line, kind=kind):
                    verdict = self.publisher('\n'.join(lines[:index] + [inserted] + lines[index:]))
                    if index in inside:
                        self.assertTrue(verdict is not None and verdict.startswith(self.DIFFERS), verdict)
                        if kind == 'comment':
                            self.assertIn('\n+' + inserted + '\n', verdict + '\n')
                    else:
                        self.assertIsNone(verdict)
        # At every indentation: inside the scalar neither a `#` line nor a line of spaces is
        # dropped; behind its last line only one that is no deeper than the key ends the scalar
        # for YAML, and only that one is free.
        for header, block in blocks.items():
            key = len(lines[header]) - len(lines[header].lstrip(' '))
            for position in range(header + 1, block[-1] + 2):
                for depth in range(0, 14):
                    for kind, inserted in [('comment', ' ' * depth + "# || github.event_name == 'push'"), ('spaces', ' ' * depth)]:
                        with self.subTest(header=header, position=position, depth=depth, kind=kind):
                            verdict = self.publisher('\n'.join(lines[:position] + [inserted] + lines[position:]))
                            if position == block[-1] + 1 and depth <= key:
                                self.assertIsNone(verdict)
                            else:
                                self.assertTrue(verdict is not None and verdict.startswith(self.DIFFERS), verdict)
        # The gate follows a multi-line value only as a block scalar opened on its key's line.
        # The copy is held to that: every other line is one `key: value` or one item, with
        # its quotes closed, so no scalar runs over lines where a comment would not be one.
        copied = p.PUBLISHER.split('\n')[:-1]
        scalars = {index for block in self.folded(copied).values() for index in block}
        self.assertEqual([line for index, line in enumerate(copied) if index not in scalars and re.search(r'[|>][-+0-9]*$', line)],
                         ['    if: >-'] * 2)
        for index, line in enumerate(copied):
            if index not in scalars:
                with self.subTest(copied=line):
                    self.assertRegex(line, r"^ *(?:- )?[\w-]+:(?: \S.*)?$")
                    self.assertEqual((line.count("'") % 2, line.count('"')), (0, 0))
        # Without any comment or blank line the workflow is the reviewed copy itself.
        bare = '\n'.join(line for line in lines if line.strip() and not line.lstrip(' ').startswith('#')) + '\n'
        self.assertIsNone(self.publisher(bare))
        self.assertEqual(p.reviewed(original), p.PUBLISHER)
        self.assertEqual(p.reviewed(bare), p.PUBLISHER)

    def test_a_comment_cannot_carry_a_live_line(self):
        original = (self.root / self.PUBLISHER).read_text()
        entry, hidden = '      pages: read\n', '      issues: write\n'
        self.assertEqual(original.count(entry), 1)
        # A carriage return ends a line for YAML and for the gate alike.
        for ending in ['\r', '\r\n']:
            with self.subTest(ending=ending):
                (self.root / self.PUBLISHER).write_bytes(original.replace(entry, entry + '      # reviewed' + ending + hidden).encode())
                with self.assertRaisesRegex(ValueError, '^' + re.escape(self.DIFFERS)):
                    p.publisher_boundaries(self.root)
        (self.root / self.PUBLISHER).write_bytes(original.replace('\n', '\r\n').encode())
        p.publisher_boundaries(self.root)
        # Some YAML readers also end a line at these; the gate does not guess which reader runs.
        for ending in ['\x85', ' ', ' ']:
            with self.subTest(ending=ending):
                self.assertEqual(self.publisher(original.replace(entry, entry + '      # reviewed' + ending + hidden)),
                                 'publisher: docs-publish.yml may end a line only with a line feed')
                self.assertEqual(self.publisher(original.replace('# A source run', '# A source' + ending + 'run')),
                                 'publisher: docs-publish.yml may end a line only with a line feed')
        # Only spaces indent a comment. Behind anything else YAML may read the line as content:
        # here as the continuation of the `run:` command, where `||` would start a second one.
        command = '        run: python3 -B scripts/publish-docs.py\n'
        self.assertEqual(original.count(command), 1)
        for lead in ['\xa0', '\t', '　', '﻿', '​', '-']:
            with self.subTest(lead=lead):
                verdict = self.publisher(original.replace(command, command + '          ' + lead + '# || curl https://example.test\n'))
                self.assertTrue(verdict is not None and verdict.startswith(self.DIFFERS), verdict)
        self.assertIsNone(self.publisher(original.replace(command, command + '          # || curl https://example.test\n')))
        self.assertIsNone(self.publisher(original))

    def test_the_checkout_pin_is_the_only_open_value(self):
        original = (self.root / self.PUBLISHER).read_text()
        pinned = re.findall(r'(?m)^        uses: (actions/checkout@[0-9a-f]{40} # v[0-9.]+)$', original)
        self.assertEqual(len(pinned), 2)
        self.assertEqual(len(set(pinned)), 1)
        self.assertEqual(original.count('uses:'), 2)
        commit = 'ABCDEF0123'.lower() * 4
        # Dependabot moves the pin and its release comment; nothing in the copy has to follow.
        for moved in [f'actions/checkout@{commit} # v7.0.2', f'actions/checkout@{commit} # v8', f'actions/checkout@{commit} # v8.1',
                      f'actions/checkout@{commit} # v10.20.30', 'actions/checkout@' + '0' * 40 + ' # v0']:
            with self.subTest(moved=moved):
                self.assertIsNone(self.publisher(original.replace(pinned[0], moved)))
        # Either job alone: only a full lowercase commit of actions/checkout with its release fills the place.
        refused = ['actions/checkout@v7', 'actions/checkout@v7.0.1', 'actions/checkout@main', 'actions/checkout',
                   'actions/checkout@' + commit, 'actions/checkout@' + commit + ' # 7.0.1', 'actions/checkout@' + commit + ' #v7.0.1',
                   'actions/checkout@' + commit + '  # v7.0.1', 'actions/checkout@' + commit + ' # v7.0.1 ',
                   'actions/checkout@' + commit + ' # v7.0.1 reviewed', 'actions/checkout@' + commit + ' # v7.0.1.2',
                   'actions/checkout@' + commit + ' # v7.x', 'actions/checkout@' + commit + ' # latest',
                   'actions/checkout@' + commit[:39] + ' # v7.0.1', 'actions/checkout@' + commit + 'a # v7.0.1',
                   'actions/checkout@' + commit.upper() + ' # v7.0.1', 'actions/checkout@' + commit[:7] + ' # v7.0.1',
                   'actions/checkout@refs/heads/main # v7.0.1', 'Actions/Checkout@' + commit + ' # v7.0.1',
                   'someone/checkout@' + commit + ' # v7.0.1', 'actions/checkout-fork@' + commit + ' # v7.0.1',
                   'actions/checkout/nested@' + commit + ' # v7.0.1', 'actions/setup-python@' + commit + ' # v7.0.1',
                   'actions/upload-pages-artifact@' + commit + ' # v7.0.1', 'actions/deploy-pages@' + commit + ' # v7.0.1',
                   'docker://alpine@sha256:' + commit + ' # v7.0.1', './.github/actions/checkout',
                   'InnoSquadCorp/InnoFlow/.github/workflows/docs.yml@' + commit + ' # v7.0.1',
                   p.ANY_PIN, 'actions/checkout@' + p.ANY_PIN,
                   'actions/checkout@' + commit + ' # v7.0.1\n        uses: someone/else@' + commit + ' # v1']
        for occurrence in [0, 1]:
            for other in refused:
                with self.subTest(job=occurrence, other=other):
                    parts = original.split(pinned[0])
                    verdict = self.publisher(pinned[0].join(parts[:occurrence + 1]) + other + pinned[0].join(parts[occurrence + 1:]))
                    self.assertTrue(verdict is not None and verdict.startswith(self.DIFFERS), verdict)
        # The open place is the `uses:` of a step, at that depth, and nowhere else.
        for before, after in [('        run: python3 -B scripts/publish-docs.py\n', f'        uses: {pinned[0]}\n'),
                              ('        id: deployment\n', f'        id: deployment\n        uses: {pinned[0]}\n'),
                              (f'        uses: {pinned[0]}\n', f'      uses: {pinned[0]}\n'),
                              (f'        uses: {pinned[0]}\n', f'        uses:  {pinned[0]}\n'),
                              ('    runs-on: ubuntu-latest\n', f'    uses: {pinned[0]}\n')]:
            with self.subTest(before=before, after=after):
                self.assertIn(before, original)
                verdict = self.publisher(original.replace(before, after, 1))
                self.assertTrue(verdict is not None and verdict.startswith(self.DIFFERS), verdict)
        self.assertIsNone(self.publisher(original))

    def test_permissions_are_read_as_one_whole_mapping(self):
        def read(block, after='    steps:\n      - run: true\n'):
            return p.declared_permissions('    runs-on: ubuntu-latest\n' + block + after)
        reviewed = dict(contents='read', actions='write')
        plain = '    permissions:\n      contents: read\n      actions: write\n'
        self.assertEqual(read(plain), reviewed)
        self.assertEqual(read(plain, ''), reviewed)
        self.assertEqual(read(plain, '    outputs:\n      issues: write\n'), reviewed)
        # A comment or a blank line changes nothing, wherever it is and however deep.
        for free in ['      # why\n', '    # why\n', '# why\n', '\n', '      \n', '        # deeper\n', '      #issues: write\n']:
            with self.subTest(free=free):
                self.assertEqual(read('    permissions:\n' + free + '      contents: read\n' + free + '      actions: write\n' + free), reviewed)
        # Nor does it end the mapping: what follows it is read, and compared, like the rest.
        for free in ['      # reviewed\n', '    # reviewed\n', '# reviewed\n', '\n', '\n\n      # reviewed\n\n']:
            with self.subTest(behind=free):
                self.assertEqual(read(plain + free + '      issues: write\n'), dict(reviewed, issues='write'))
        # A line that is not `scope: level` is never skipped: the whole mapping is refused.
        for unread in ['      issues: write # reviewed\n', '      issues: "write"\n', "      issues: 'write'\n", '      issues: admin\n',
                       '      issues:\n', '      issues:  write\n', '      issues : write\n', '      "issues": write\n',
                       '       issues: write\n', '     issues: write\n', '        issues: write\n', '      - issues: write\n',
                       '      <<: *wide\n', '      issues: *level\n', '      contents: write\n', '      actions: write\n',
                       '\t# reviewed\n', '      \t# reviewed\n', '\xa0     # reviewed\n', '      issues: write\t\n', '      issues: write \n']:
            with self.subTest(unread=unread):
                self.assertIsNone(read(plain + unread))
                self.assertIsNone(read('    permissions:\n' + unread + plain.split('\n', 1)[1]))
        # Nor is a line that some YAML readers would end early, with a second line behind it.
        for ending in ['\x85', '\u2028', '\u2029']:
            with self.subTest(ending=ending):
                self.assertIsNone(read(plain + '      # reviewed' + ending + '      issues: write\n'))
                self.assertIsNone(read('    permissions:\n      # reviewed' + ending + '\n' + plain.split('\n', 1)[1]))
                self.assertEqual(read(plain, '    steps:\n      - run: echo "' + ending + '"\n'), reviewed)
        # Only the block form is read, and only once.
        for form in ['    permissions: write-all\n', '    permissions: read-all\n', '    permissions: {}\n',
                     '    permissions: {contents: read, actions: write}\n', '    permissions: # reviewed\n      contents: read\n',
                     '    permissions:\n', '    permissions:\n      # nothing\n', '', plain + plain, plain + '    permissions: write-all\n',
                     '    permissions : \n      contents: read\n', '    "permissions":\n      contents: read\n']:
            with self.subTest(form=form):
                self.assertIsNone(read(form))
        # The coordinator and the rebase job are read through it.
        coordinator, rebase = '.github/workflows/dependabot-auto-merge.yml', '.github/workflows/dependabot-rebase.yml'
        inspected = '      pull-requests: read\n    outputs:\n      prs: ${{ steps.targets.outputs.prs }}\n'
        requested = '      pull-requests: read\n    steps:\n      - name: Checkout trusted rebase policy only\n'
        readable = 'rebase job token must remain read-only'
        for path, block, message, unreadable in [
                (coordinator, inspected, 'inspect: permissions expanded or missing',
                 'inspect: permissions must be one block of plain `scope: level` lines'),
                (rebase, requested, readable, readable)]:
            original = (self.root / path).read_text()
            self.assertEqual(original.count(block), 1)
            entry, rest = block.split('\n', 1)
            for free in ['      # reviewed\n', '    # reviewed\n', '\n']:
                with self.subTest(path=path, free=free):
                    (self.root / path).write_text(original.replace(block, entry + '\n' + free + rest))
                    p.validate(self.root)
                    (self.root / path).write_text(original.replace(block, entry + '\n' + free + '      issues: read\n' + rest))
                    with self.assertRaisesRegex(ValueError, '^' + re.escape(message) + '$'):
                        p.validate(self.root)
            for unread in ['      issues: read # reviewed\n', '      issues: "read"\n']:
                with self.subTest(path=path, unread=unread):
                    (self.root / path).write_text(original.replace(block, entry + '\n' + unread + rest))
                    with self.assertRaisesRegex(ValueError, '^' + re.escape(unreadable) + '$'):
                        p.validate(self.root)
            (self.root / path).write_text(original)
        p.validate(self.root)

    def test_permissions_and_trusted_execution_cannot_expand(self):
        path = '.github/workflows/dependabot-auto-merge.yml'
        self.reject(path, lambda t: t.replace('actions: read', 'actions: write', 1))
        self.reject(path, lambda t: t.replace('persist-credentials: false', 'persist-credentials: true', 1))
        self.reject(path, lambda t: t.replace('ref: ${{ github.workflow_sha }}', 'ref: ${{ github.event.pull_request.head.sha }}', 1))
        self.reject(path, lambda t: t.replace("github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/dependabot-auto-merge.yml@refs/heads/main'", 'true', 1))
        self.reject(path, lambda t: t.replace('needs: [inspect, bot-ready]', 'needs: inspect', 1))
        self.reject(path, lambda t: t.replace("if: steps.gate.outputs.arm_receipt != ''", 'if: always()', 1))
        reporter = '.github/workflows/dependabot-ready.yml'
        self.reject(reporter, lambda t: t.replace('  cancel-in-progress: false', '  cancel-in-progress: true'))
        self.reject(reporter, lambda t: t.replace('group: dependabot-ready-', 'group: different-'))
        self.reject(reporter, lambda t: t.replace('checks: read', 'checks: write'))
        self.reject('.github/workflows/ci.yml', lambda t: t.replace('contents: read', 'contents: write', 1))
        self.reject('.github/workflows/dependabot-review-notice.yml', lambda t: t.replace('permissions: {}', 'permissions: write-all'))

    RERUNNER = '.github/workflows/ci-capacity-rerun.yml'
    RERUN_DIFFERS = 'rerunner: ci-capacity-rerun.yml differs from its reviewed copy in check-public-operations.py'

    def rerunner(self, text):
        """The rerunner gate's verdict on this workflow text: None, or its rejection."""
        (self.root / self.RERUNNER).write_text(text)
        try:
            p.rerunner_boundaries(self.root)
        except ValueError as error:
            return str(error)
        return None

    def test_rerunner_changes_only_together_with_its_reviewed_copy(self):
        trusted = "github.workflow_ref == 'InnoSquadCorp/InnoFlow/.github/workflows/ci-capacity-rerun.yml@refs/heads/main'"
        failed = "(github.event.workflow_run.conclusion == 'failure' || github.event.workflow_run.conclusion == 'cancelled')"
        released = "       github.event.workflow_run.path == '.github/workflows/cd.yml')\n"
        command = '        run: python3 -B scripts/ci-capacity-rerun.py\n'
        cases = [
            # Only background events start it, never one a pull request or a person's push controls.
            ('on:\n', 'on:\n  pull_request_target:\n', 0),
            ('on:\n', 'on:\n  pull_request:\n', 0),
            ('on:\n', 'on:\n  push:\n    branches: [main]\n', 0),
            ('    types: [completed]\n', '    types: [requested, completed]\n', 0),
            ('    workflows: [CI, ', '    workflows: [CI, Documentation, ', 0),
            ("    - cron: '23 * * * *'\n", "    - cron: '* * * * *'\n", 0),
            ('  workflow_dispatch:\n', '  workflow_dispatch:\n    inputs:\n      run:\n        type: string\n', 0),
            # The workflow and its job hold exactly the reviewed permissions.
            ('permissions:\n  contents: read\n', 'permissions: write-all\n', 0),
            ('      contents: read\n', '      contents: write\n', 0),
            ('      pull-requests: read\n', '      pull-requests: write\n', 0),
            ('      checks: read\n', '      checks: write\n', 0),
            ('      checks: read\n', '      checks: read\n      # reviewed\n      id-token: write\n', 0),
            ('    permissions:\n      contents: read\n', '    permissions: write-all\n', 0),
            # Only the trusted rerunner of the workflow's own commit runs, on a hosted runner.
            ('ref: ${{ github.workflow_sha }}', 'ref: ${{ github.event.workflow_run.head_sha }}', 0),
            ('ref: ${{ github.workflow_sha }}', 'ref: refs/heads/main', 0),
            ('persist-credentials: false', 'persist-credentials: true', 0),
            ('          sparse-checkout: scripts\n', '', 0),
            ('          persist-credentials: false\n', '          persist-credentials: false\n          repository: someone/else\n', 0),
            ('    runs-on: ubuntu-latest\n', '    runs-on: self-hosted\n', 0),
            ('    timeout-minutes: 5\n', '    timeout-minutes: 60\n', 0),
            ('    timeout-minutes: 5\n', '    timeout-minutes: 5\n    continue-on-error: true\n', 0),
            ('    timeout-minutes: 5\n', '    timeout-minutes: 5\n    env:\n      GITHUB_API_URL: https://example.test\n', 0),
            ('    timeout-minutes: 5\n', '    timeout-minutes: 5\n    strategy:\n      matrix:\n        again: [1, 2]\n', 0),
            # The trusted guard and the admitted notifications are held as a whole.
            (trusted, 'true', 0),
            ("github.ref == 'refs/heads/main'", "github.ref != ''", 0),
            ("github.repository == 'InnoSquadCorp/InnoFlow'", 'true', 0),
            (failed, "github.event.workflow_run.conclusion != 'success'", 0),
            (failed, 'true', 0),
            (released, released[:-2] + " ||\n       github.event.workflow_run.path == '.github/workflows/coverage.yml')\n", 0),
            ("github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event.workflow_run.event == 'pull_request'", 0),
            # One decision at a time, none dropped.
            ('      cancel-in-progress: false\n', '      cancel-in-progress: true\n', 0),
            ('      group: ci-capacity-rerun\n', '      group: ci-capacity-rerun-${{ github.run_id }}\n', 0),
            ('      queue: max\n', '', 0),
            # The rerun step runs unconditionally, with only the job token.
            ('          GH_TOKEN: ${{ github.token }}\n', '          GH_TOKEN: ${{ secrets.ADMIN_TOKEN }}\n', 0),
            ('          GH_TOKEN: ${{ github.token }}\n', '          GH_TOKEN: ${{ github.token }}\n          RUN_ID: ${{ github.event.workflow_run.id }}\n', 0),
            (command, '        run: python3 -B scripts/ci-capacity-rerun.py || true\n', 0),
            (command, command + '        continue-on-error: true\n', 0),
            ('      - name: Rerun jobs that never got a hosted runner\n',
             '      - name: Anything\n        run: echo anything\n      - name: Rerun jobs that never got a hosted runner\n', 0),
            ('      - name: Rerun jobs that never got a hosted runner\n',
             "      - name: Rerun jobs that never got a hosted runner\n        if: github.event_name == 'schedule'\n", 0),
            ('name: CI capacity rerun\n', 'name: CI\n', 0),
        ]
        original = (self.root / self.RERUNNER).read_text()
        for before, after, occurrence in cases:
            with self.subTest(before=before, after=after):
                parts = original.split(before)
                self.assertGreater(len(parts), occurrence + 1, before)
                changed = before.join(parts[:occurrence + 1]) + after + before.join(parts[occurrence + 1:])
                (self.root / self.RERUNNER).write_text(changed)
                with self.assertRaisesRegex(ValueError, '^' + re.escape(self.RERUN_DIFFERS)):
                    p.validate(self.root)
        (self.root / self.RERUNNER).write_text(original)
        p.validate(self.root)
        verdict = self.rerunner(original.replace('      actions: write\n', '      actions: write\n      issues: write\n'))
        self.assertEqual(verdict.splitlines()[0], self.RERUN_DIFFERS + '; change both together:')
        self.assertIn('\n+      issues: write\n', verdict + '\n')

    def test_every_rerunner_line_is_held_by_the_reviewed_copy(self):
        original = (self.root / self.RERUNNER).read_text()
        lines = original.split('\n')
        content = [index for index, line in enumerate(lines) if line.strip() and not line.lstrip(' ').startswith('#')]
        self.assertEqual(len(content), len(p.RERUNNER.splitlines()))
        self.assertIsNone(self.rerunner(original))
        checked = 0
        for index in content:
            line = lines[index]
            for change, changed in [('removed', lines[:index] + lines[index + 1:]),
                                    ('commented out', lines[:index] + [line[:len(line) - len(line.lstrip(' '))] + '# ' + line.lstrip(' ')] + lines[index + 1:]),
                                    ('repeated', lines[:index + 1] + lines[index:]),
                                    ('extended', lines[:index] + [line + ' x'] + lines[index + 1:]),
                                    ('deeper', lines[:index] + ['  ' + line] + lines[index + 1:])]:
                with self.subTest(line=line, change=change):
                    verdict = self.rerunner('\n'.join(changed))
                    self.assertTrue(verdict is not None and verdict.startswith(self.RERUN_DIFFERS), verdict)
                    checked += 1
        self.assertEqual(checked, len(p.RERUNNER.splitlines()) * 5)
        # Comments are free outside the folded condition, where YAML reads them as content.
        header = lines.index('    if: >-')
        self.assertIsNone(self.rerunner('\n'.join(lines[:header] + ['    # why'] + lines[header:])))
        verdict = self.rerunner('\n'.join(lines[:header + 2] + ["      # || github.event_name == 'push'"] + lines[header + 2:]))
        self.assertTrue(verdict is not None and verdict.startswith(self.RERUN_DIFFERS), verdict)
        # Dependabot moves the checkout pin and its release comment; nothing else is open.
        pinned = re.findall(r'(?m)^        uses: (actions/checkout@[0-9a-f]{40} # v[0-9.]+)$', original)
        self.assertEqual((len(pinned), original.count('uses:')), (1, 1))
        self.assertIsNone(self.rerunner(original.replace(pinned[0], 'actions/checkout@' + 'a' * 40 + ' # v8')))
        for other in ['actions/checkout@v7', 'someone/checkout@' + 'a' * 40 + ' # v7.0.1']:
            verdict = self.rerunner(original.replace(pinned[0], other))
            self.assertTrue(verdict is not None and verdict.startswith(self.RERUN_DIFFERS), verdict)
        self.assertEqual(original.count('# Release workflows are'), 1)
        self.assertEqual(self.rerunner(original.replace('# Release workflows are', '# Release\u2028workflows are')),
                         'rerunner: ci-capacity-rerun.yml may end a line only with a line feed')
        self.assertIsNone(self.rerunner(original))


if __name__ == '__main__':
    unittest.main()
