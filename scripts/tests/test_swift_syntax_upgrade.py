"""Keep reviewed 603/604 admission paired with exact blocking compatibility jobs."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('operations', ROOT / 'scripts/check-public-operations.py')
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)


class SwiftSyntaxUpgradeTests(unittest.TestCase):
    def test_minimum_and_reviewed_range_cannot_be_silently_changed(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            sample = policy.SAMPLE + '/Package.swift'
            for file in policy.LOCKS + ['Package.swift', sample, 'Tools/generate-docc.sh']:
                dest = root / file
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / file, dest)
            policy.coherence(root)
            manifest = (root / 'Package.swift').read_text()
            mutations = [manifest.replace('swift-tools-version: 6.2', 'swift-tools-version: 6.3'),
                         manifest.replace('swift-tools-version: 6.2', 'swift-tools-version: 6.1'),
                         manifest.replace('"603.0.0"..<"605.0.0"', '"604.0.0"..<"605.0.0"'),
                         manifest.replace('"603.0.0"..<"605.0.0"', '"603.0.0"..<"606.0.0"')]
            for text in mutations:
                (root / 'Package.swift').write_text(text)
                with self.assertRaises(ValueError):
                    policy.coherence(root)
            (root / 'Package.swift').write_text(manifest)
            sample_manifest = (root / sample).read_text()
            (root / sample).write_text(
                sample_manifest.replace('swift-tools-version: 6.2', 'swift-tools-version: 6.3'))
            with self.assertRaisesRegex(ValueError, 'sample manifest'):
                policy.coherence(root)
            (root / sample).write_text(sample_manifest)
            policy.coherence(root)
            for file in policy.LOCKS:
                doc = json.loads((root / file).read_text())
                next(p for p in doc['pins'] if p['identity'] == 'swift-syntax')['state']['version'] = '605.0.0'
                (root / file).write_text(json.dumps(doc))
            with self.assertRaises(ValueError):
                policy.coherence(root)

    def test_toolchain_banner_accepts_optional_patch_but_rejects_wrong_line(self):
        ci = json.loads(subprocess.check_output(['ruby', '-ryaml', '-rjson', '-e',
            'puts YAML.safe_load(File.read(ARGV[0]), aliases: false).to_json',
            str(ROOT / '.github/workflows/ci.yml')], text=True))
        script = next(s['run'] for s in ci['jobs']['swift-syntax-compatibility']['steps']
                      if s['name'] == 'Verify pinned compatibility toolchain')
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'xcodebuild').write_text('#!/bin/sh\nprintf "Xcode 27.0\\n"\n')
            (root / 'swift').write_text('#!/bin/sh\nprintf "%s\\n" "$TEST_SWIFT_BANNER"\nexit "${TEST_SWIFT_EXIT:-0}"\n')
            for tool in ['xcodebuild', 'swift']:
                (root / tool).chmod(0o755)
            env = dict(os.environ, PATH=temp + os.pathsep + os.environ['PATH'])
            cases = [
                ('6.4', 'Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)', True),
                ('6.4', 'Apple Swift version 6.4.1 (swiftlang-6.4.1)', True),
                ('6.3', 'Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3)', True),
                ('6.4', 'Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3)', False),
                ('6.4', 'Apple Swift version 6.40 (swiftlang-6.40.0)', False),
                ('6.4', 'Apple Swift version 6x4 (swiftlang-6.4.0)', False),
                ('6.4', 'Swift version 6.4 (swift-6.4-RELEASE)', False),
                ('6.4', '', False),
            ]
            for line, banner, allowed in cases:
                with self.subTest(line=line, banner=banner):
                    result = subprocess.run(['bash', '-c', script], env=dict(env,
                        SWIFT_LINE=line, TEST_SWIFT_BANNER=banner), capture_output=True, text=True)
                    self.assertEqual(result.returncode == 0, allowed, result.stdout + result.stderr)
            result = subprocess.run(['bash', '-c', script], env=dict(env, SWIFT_LINE='6.4',
                TEST_SWIFT_BANNER=cases[0][1], TEST_SWIFT_EXIT='1'), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)

    def test_real_workflow_keeps_floor_forward_and_exact_proof(self):
        ci = json.loads(subprocess.check_output(['ruby', '-ryaml', '-rjson', '-e',
            'puts YAML.safe_load(File.read(ARGV[0]), aliases: false).to_json',
            str(ROOT / '.github/workflows/ci.yml')], text=True))
        job = ci['jobs']['swift-syntax-compatibility']
        self.assertEqual(job['needs'], 'ci-plan')
        self.assertEqual(job['if'], "needs.ci-plan.outputs.swift-syntax-compatibility == 'true'")
        self.assertIs(job['strategy']['fail-fast'], False)
        rows = job['strategy']['matrix']['include']
        self.assertEqual(rows, [
            dict(runner='macos-26', xcode='26.6', swift='6.3', syntax='603.0.0', revision='2b59c0c741e9184ab057fd22950b491076d42e91'),
            dict(runner='xcode-27', xcode='27.0', swift='6.4', syntax='604.0.0', revision='050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf'),
        ])
        self.assertIn('swift-syntax-compatibility', ci['jobs']['ci-required']['needs'])
        self.assertEqual(job['env']['DEVELOPER_DIR'], '/Applications/Xcode_${{ matrix.xcode }}.app/Contents/Developer')
        steps = {s['name']: s for s in job['steps']}
        self.assertEqual(steps['Checkout exact compatibility candidate']['with'], {'ref': '${{ github.sha }}', 'persist-credentials': False})
        resolve = steps['Resolve and verify audited SwiftSyntax']['run']
        self.assertIn('swift package resolve swift-syntax --version "$SYNTAX_VERSION"', resolve)
        self.assertIn("matches[0]['state']['revision'] == os.environ['SYNTAX_REVISION']", resolve)
        testing = steps['Test macro and external compile contracts']['run']
        for required in ['--no-parallel', '-warnings-as-errors', 'InnoFlowMacrosTests|CompileContractTests']:
            self.assertIn(required, testing)
        for step in steps.values():
            if step['name'] == 'Report cache observations':
                self.assertEqual(step.get('if'), 'always()')
            else:
                self.assertNotIn('if', step)
            self.assertNotIn('continue-on-error', step)


if __name__ == '__main__':
    unittest.main()
