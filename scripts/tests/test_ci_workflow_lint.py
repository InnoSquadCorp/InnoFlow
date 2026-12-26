"""Supply-chain and compatibility boundaries of the required workflow linter."""
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import shutil
from unittest import mock
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('workflow_lint', ROOT / 'scripts/check-ci-workflows.py')
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)


class WorkflowLintTests(unittest.TestCase):
    def test_only_verified_regular_executable_is_written(self):
        for symlink in (False, True):
            buffer = io.BytesIO()
            with tarfile.open(fileobj=buffer, mode='w:gz') as archive:
                member = tarfile.TarInfo('actionlint')
                content = b'#!/bin/sh\nexit 0\n'
                if symlink:
                    member.type = tarfile.SYMTYPE
                    member.linkname = '/untrusted/executable'
                    archive.addfile(member)
                else:
                    member.size = len(content)
                    archive.addfile(member, io.BytesIO(content))
            data = buffer.getvalue()
            with tempfile.TemporaryDirectory() as directory:
                destination = Path(directory)
                digest = hashlib.sha256(data).hexdigest()
                with self.assertRaisesRegex(ValueError, 'checksum mismatch'):
                    p.unpack_verified(data + b'tampered', digest, destination)
                self.assertEqual(list(destination.iterdir()), [])
                if symlink:
                    with self.assertRaisesRegex(ValueError, 'regular executable'):
                        p.unpack_verified(data, digest, destination)
                    self.assertEqual(list(destination.iterdir()), [])
                else:
                    executable = p.unpack_verified(data, digest, destination)
                    self.assertEqual(executable.read_bytes(), content)
                    self.assertEqual(executable.stat().st_mode & 0o777, 0o700)

    def test_queue_lint_exception_cannot_hide_invalid_or_new_queue_values(self):
        names = ('ci.yml', 'dependabot-ready.yml', 'docs-publish.yml', 'dependabot-auto-merge.yml', 'ci-capacity-rerun.yml')
        for name in ('dependabot-auto-merge.yml', 'ci-capacity-rerun.yml'):
            original = (ROOT / '.github/workflows' / name).read_text()
            others = [ROOT / '.github/workflows' / other for other in names if other != name]
            with tempfile.TemporaryDirectory() as directory, self.subTest(name):
                path = Path(directory) / name
                path.write_text(original)
                p.check_queue_compatibility(others + [path])
                for changed in (
                        original.replace('      queue: max', '      queue: invalid', 1),
                        original.replace('      queue: max\n', '', 1),
                        original.replace('      queue: max', '      queue: max\n      queue: max', 1),
                        original + '\n  unreviewed:\n    concurrency:\n      queue: max\n',
                        original + '\n  unreviewed:\n    concurrency:\n      "queue": max\n'):
                    path.write_text(changed)
                    with self.assertRaises(ValueError):
                        p.check_queue_compatibility(others + [path])

    def test_diagnostics_exempt_only_exact_reviewed_queue_locations(self):
        paths = list((ROOT / '.github/workflows').glob('*.yml'))
        allowed = p.check_queue_compatibility(paths)
        errors = [dict(filepath=path, line=line, column=column, kind='syntax-check', message=p.QUEUE_DIAGNOSTIC)
                  for path, line, column in sorted(allowed)]
        def result(values, code=1, stderr=''):
            return subprocess.CompletedProcess([], code, json.dumps(values), stderr)
        p.require_clean_diagnostics(result(errors), allowed, ROOT)
        # YAML flow syntax can introduce queue on a different line/column
        # without matching the compatibility precheck's block-syntax pattern.
        for extra in (dict(errors[0], line=999), dict(errors[0], column=40),
                      dict(errors[0], filepath=str(ROOT / '.github/workflows/other.yml')),
                      dict(errors[0], message='invalid workflow'), dict(errors[0], kind='expression')):
            with self.assertRaises(ValueError):
                p.require_clean_diagnostics(result(errors + [extra]), allowed, ROOT)
        for output in (result(errors + [errors[0]]), result(errors[1:]), result([], 0),
                       result(None), result(errors, 2), result(errors, stderr='fatal error')):
            with self.assertRaises(ValueError):
                p.require_clean_diagnostics(output, allowed, ROOT)

    def test_ci_queue_exception_rejects_condition_or_location_drift(self):
        with tempfile.TemporaryDirectory() as directory:
            copies=[]
            for source in (ROOT / '.github/workflows').glob('*.yml'):
                path=Path(directory)/source.name;path.write_text(source.read_text());copies.append(path)
            p.check_queue_compatibility(copies)
            name, line=next((key[0],line) for key,line in p.QUEUE_LOCATIONS.items() if key == ('ci.yml', None))
            candidate=next(x for x in copies if x.name==name);original=candidate.read_text()
            for changed in [original.replace(line,line.replace("'max'", "'single'")),
                            original.replace(line+'\n',''),
                            original.replace(line,line+'\n'+line),
                            original.replace(line,'    '+line)]:
                candidate.write_text(changed)
                with self.assertRaises(ValueError):p.check_queue_compatibility(copies)

    def test_native_queue_exception_rejects_value_or_location_drift(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'dependabot-ready.yml'
            original = (ROOT / '.github/workflows/dependabot-ready.yml').read_text()
            others = [p for p in (ROOT / '.github/workflows').glob('*.yml') if p.name != path.name]
            for changed in [original.replace('  queue: max', '  queue: single'),
                            original.replace('  queue: max\n', ''),
                            original.replace('  queue: max', '    queue: max')]:
                path.write_text(changed)
                with self.assertRaises(ValueError): p.check_queue_compatibility(others + [path])

    def test_publisher_queue_exception_rejects_value_or_location_drift(self):
        original = (ROOT / '.github/workflows/docs-publish.yml').read_text()
        others = [workflow for workflow in (ROOT / '.github/workflows').glob('*.yml') if workflow.name != 'docs-publish.yml']
        self.assertEqual(original.count('      queue: max\n'), 1)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'docs-publish.yml'
            path.write_text(original)
            # The one exempted diagnostic is the deploy job's key, at its line and column.
            line = original.split('\n').index('      queue: max') + 1
            self.assertIn((str(path.resolve()), line, 7), p.check_queue_compatibility(others + [path]))
            for changed in [original.replace('      queue: max\n', '      queue: single\n'),
                            original.replace('      queue: max\n', ''),
                            original.replace('      queue: max\n', '      queue: max\n      queue: max\n'),
                            # The select job stays outside the Pages queue, and the workflow has none of its own.
                            original.replace('    outputs:\n', '    concurrency:\n      group: pages\n      queue: max\n    outputs:\n'),
                            original.replace('\njobs:\n', '\nconcurrency:\n  group: pages\n  queue: max\n\njobs:\n')]:
                self.assertNotEqual(changed, original)
                path.write_text(changed)
                with self.assertRaises(ValueError): p.check_queue_compatibility(others + [path])

    def test_column_one_yaml_comment_preserves_queue_job_context(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'example.yml'
            prefix='jobs:\n  example:\n    concurrency:\n'
            suffix='      group: example\n      queue: max\n'
            with patch.object(p, 'QUEUE_LOCATIONS', {('example.yml','example'): '      queue: max'}):
                path.write_text(prefix+suffix)
                self.assertEqual(len(p.check_queue_compatibility([path])),1)
                path.write_text(prefix+'# A valid YAML comment does not end the job.\n'+suffix)
                self.assertEqual(len(p.check_queue_compatibility([path])),1)
                path.write_text(prefix+'env:\n'+suffix)
                with self.assertRaises(ValueError):p.check_queue_compatibility([path])


    def test_active_linter_scratch_cannot_race_repository_consumer_copy(self):
        """Copy .github while the verified linter still exists in its scratch."""
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode='w:gz') as archive:
            content = b'#!/bin/sh\nexit 0\n'
            member = tarfile.TarInfo('actionlint')
            member.size = len(content)
            archive.addfile(member, io.BytesIO(content))
        data = buffer.getvalue()
        workflows = list((ROOT / '.github/workflows').glob('*.yml'))
        allowed = p.check_queue_compatibility(workflows)
        errors = [dict(filepath=path, line=line, column=column,
                       kind='syntax-check', message=p.QUEUE_DIAGNOSTIC)
                  for path, line, column in sorted(allowed)]
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / 'consumer-github'
            def lint(command, **kwargs):
                executable = Path(command[0]).resolve()
                self.assertTrue(executable.is_file())
                self.assertFalse(executable.is_relative_to(ROOT.resolve()))
                shutil.copytree(ROOT / '.github', destination)
                self.assertFalse(list(destination.rglob('actionlint')))
                return subprocess.CompletedProcess(command, 1, json.dumps(errors), '')
            with mock.patch.object(p.platform, 'system', return_value='Darwin'), \
                 mock.patch.object(p.platform, 'machine', return_value='arm64'), \
                 mock.patch.dict(p.ARCHIVES, {('Darwin','arm64'): ('fixture', hashlib.sha256(data).hexdigest())}), \
                 mock.patch.object(p.urllib.request, 'urlopen', return_value=io.BytesIO(data)), \
                 mock.patch.object(p.subprocess, 'run', side_effect=lint):
                p.main()
