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
        files += ['.github/workflows/' + n for n in ['ci.yml', 'coverage.yml', 'docs.yml', 'docs-publish.yml', 'asan.yml', 'dependabot-auto-merge.yml', 'dependabot-review-notice.yml', 'dependabot-ready.yml', 'dependabot-rebase.yml']]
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
        for path, before, after in [
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "github.event.workflow_run.name == 'CI'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/docs.yml'", "github.event.workflow_run.name == 'Documentation'"),
                (publisher, "github.event.workflow_run.path == '.github/workflows/ci.yml'", "startsWith(github.event.workflow_run.display_title, 'CI ')"),
                (coordinator, "github.event.workflow_run.path != '.github/workflows/ci.yml'", "github.event.workflow_run.name != 'CI'")]:
            with self.subTest(path=path, after=after):
                original = (self.root / path).read_text()
                self.assertEqual(original.count(before), 1)
                self.edit(path, lambda text, a=before, b=after: text.replace(a, b))
                with self.assertRaisesRegex(ValueError, Path(path).name + ': select a workflow_run source by its workflow file'):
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


if __name__ == '__main__':
    unittest.main()
