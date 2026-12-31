"""Executable impact matrix and fail-closed Git/result negative controls."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/ci-policy.py"
spec = importlib.util.spec_from_file_location("ci_policy", SCRIPT)
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)


def pr(labels=(), action="opened", author="contributor"):
    return {"action": action, **({"changes": {"base": {"ref": {"from": "develop"}}}} if action == "edited" else {}), "pull_request": {
        "labels": [{"name": x} for x in labels], "user": {"login": author},
    }}


def results(plan):
    return {"ci-plan": {"result": "success"}, **{
        job: {"result": "success" if selected else "skipped"}
        for job, selected in plan["jobs"].items()
    }}


def selected(plan):
    return {job for job, active in plan["jobs"].items() if active}


class SelectionTests(unittest.TestCase):
    def test_retarget_replans_the_new_base_without_running_title_edits(self):
        with tempfile.TemporaryDirectory(prefix='innoflow-retarget-ci-') as directory:
            root = Path(directory)
            env = dict(os.environ, GIT_AUTHOR_NAME='Fixture', GIT_COMMITTER_NAME='Fixture',
                       GIT_AUTHOR_EMAIL='fixture@example.invalid', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            def git(*args):
                return subprocess.check_output(['git', '-C', directory, '-c', 'commit.gpgsign=false', *args], env=env, text=True).strip()
            git('init', '-q', '-b', 'main')
            (root / 'README.md').write_text('base\n')
            git('add', 'README.md'); git('commit', '-qm', 'main')
            main = git('rev-parse', 'HEAD')
            (root / 'Sources').mkdir()
            (root / 'Sources/Changed.swift').write_text('struct Changed {}\n')
            git('add', 'Sources/Changed.swift'); git('commit', '-qm', 'integration')
            integration = git('rev-parse', 'HEAD')
            (root / 'README.md').write_text('docs\n')
            git('add', 'README.md'); git('commit', '-qm', 'head')
            head = git('rev-parse', 'HEAD')
            before_event = pr()
            before_event['pull_request'].update(base={'sha': integration}, head={'sha': head})
            before = policy.make_plan('pull_request', before_event, policy.changed_paths(root, integration, head),
                                      policy.prose.prove(root, integration, head))
            self.assertFalse(before['jobs']['tests'])
            event = pr(action='edited')
            event['pull_request'].update(base={'sha': main}, head={'sha': head})
            (root / 'event.json').write_text(json.dumps(event))
            result = subprocess.run(['python3', str(ROOT / 'scripts/ci-policy.py'), 'plan',
                '--event', str(root / 'event.json'), '--root', directory, '--output', str(root / 'plan.json')],
                env={**env, 'GITHUB_EVENT_NAME': 'pull_request'}, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            after = json.loads((root / 'plan.json').read_text())
            for job in policy.JOBS:
                self.assertTrue(after['jobs'][job])
            policy.evaluate(after, results(after))
            event['changes'] = {'title': {'from': 'old title'}}
            with self.assertRaisesRegex(ValueError, 'metadata-only'):
                policy.make_plan('pull_request', event, ['README.md'])

    def test_reserved_labels_follow_native_case_insensitive_comparison(self):
        for label in ('release-validation', 'Release-Validation', 'RELEASE-VALIDATION'):
            plan = policy.make_plan('pull_request', pr([label], 'labeled'), ['.github/dependabot.yml'])
            self.assertEqual(selected(plan), set(policy.JOBS))
        for label in ('run-asan', 'Run-ASan', 'RUN-ASAN'):
            plan = policy.make_plan('pull_request', pr([label], 'labeled'), ['.github/dependabot.yml'])
            self.assertEqual(selected(plan), {'policy', 'docs-required', 'lint', 'address-sanitizer'})
        for label in ('run-asan-other', 'run-asan ', 'release-validation-other', 'release-validation '):
            plan = policy.make_plan('pull_request', pr([label], 'labeled'), ['.github/dependabot.yml'])
            self.assertEqual(selected(plan), {'policy', 'docs-required'})

    def test_impact_matrix(self):
        docs = {"policy", "docs-required", "lint", "documentation"}
        # Markdown without a prose proof: every job that reads it. The static
        # principles keep their original execution dependencies.
        markdown = docs | {"principle-gates", "coverage"}
        automation = {"policy", "docs-required"}
        cases = [
            (["README.md"], markdown), ([".spi.yml"], docs), (["docs/MACRO_OPERATIONS.md"], markdown),
            (["CHANGELOG.md"], markdown), (["RELEASING.md"], markdown), (["CLAUDE.md"], markdown),
            (["skills/innoflow/SKILL.md"], markdown), (["Tools/innoflow-migrate/README.md"], markdown),
            (["docs/contracts/future.md"], set(policy.JOBS)),
            (["docs/guide.mdx"], set(policy.JOBS)),
            (["README.md", "Sources/InnoFlowCore/Store.swift"], set(policy.JOBS)),
            (["README.md", "scripts/run-coverage.sh"], set(policy.JOBS)),
            # CI automation that only the policy job and the coordinators run.
            *[([path], automation) for path in sorted(policy.AUTOMATION_TOOLS)],
            (["scripts/check-ci-efficiency.rb"], {"policy", "docs-required", "lint", "coverage", "principle-gates"}),
            (["scripts/check-ci-efficiency-selftest.sh"], {"policy", "docs-required", "lint", "coverage", "principle-gates"}),
            (["scripts/ci-capacity-rerun.py", "scripts/tests/test_ci_capacity_rerun.py",
              ".github/workflows/ci-capacity-rerun.yml", "docs/CI_GATES.md", "CHANGELOG.md"], markdown),
            (["scripts/dependabot-merge-policy.py", "scripts/check-public-operations.py"], automation),
            # The planner and what the selected jobs run keep the full graph.
            (["scripts/main-ci-reuse-policy.py"], set(policy.JOBS)),
            (["scripts/ci-metadata-policy.py"], set(policy.JOBS)),
            (["scripts/ci_prose_impact.py"], set(policy.JOBS)),
            (["scripts/tests/test_main_ci_reuse_policy.py"], set(policy.JOBS)),
            (["scripts/tests/test_focused_runtime_result.py"], set(policy.JOBS)),
            (["scripts/tests/fixtures/xcodebuild-showsdks-26.6.txt"], set(policy.JOBS)),
            (["scripts/principle-gates-lib.sh"], set(policy.JOBS)),
            (["scripts/compare-effect-timings.sh"], set(policy.JOBS)),
            (["scripts/dependabot-merge-policy.py", "scripts/ci-cache.py"], set(policy.JOBS)),
            (["Tools/generate-docc.sh"], docs),
            (["docs/contracts/doc-swift-fence-review.tsv"], docs),
            (["scripts/check-doc-copyable-examples.rb"], docs),
            ([".github/workflows/docs.yml"], docs),
            ([".github/workflows/docs-publish.yml"], docs),
            ([".github/workflows/coverage.yml"], {"policy", "docs-required", "coverage"}),
            ([".github/workflows/asan.yml"], {"policy", "docs-required", "lint", "address-sanitizer"}),
            ([".github/dependabot.yml"], {"policy", "docs-required"}),
            ([".coderabbit.yaml"], {"policy", "docs-required"}),
            ([".github/ISSUE_TEMPLATE/bug_report.md"], {"policy", "docs-required"}),
            ([".github/workflows/dependabot-auto-merge.yml"], {"policy", "docs-required"}),
            ([".github/workflows/dependabot-review-notice.yml"], {"policy", "docs-required"}),
            ([".github/workflows/dependabot-ready.yml"], {"policy", "docs-required"}),
            ([".github/workflows/dependabot-rebase.yml"], {"policy", "docs-required"}),
            ([".github/workflows/ci-capacity-rerun.yml"], {"policy", "docs-required"}),
            ([".github/workflows/merged-pr-cleanup.yml"], {"policy", "docs-required"}),
            ([".github/workflows/swift-6-2.yml"], {"policy", "docs-required"}),
            ([".github/workflows/benchmark-trend.yml"], {"policy", "docs-required"}),
            ([".github/workflows/contract-fixture-measurement.yml"], {"policy", "docs-required"}),
            ([".github/workflows/runtime-provisioning-probe.yml"], {"policy", "docs-required"}),
            ([".github/workflows/ci-multiplatform.yml"], {"policy", "docs-required"}),
            ([".github/workflows/release-kotlin.yml"], {"policy", "docs-required"}),
            ([".github/workflows/release-typescript.yml"], {"policy", "docs-required"}),
            (["kotlin/inno-flow-core/build.gradle.kts"], {"policy", "docs-required"}),
            (["typescript/package-lock.json"], {"policy", "docs-required"}),
            (["scripts/check-multiplatform-contract.sh"], {"policy", "docs-required"}),
            (["typescript/package-lock.json", ".github/workflows/ci-multiplatform.yml"], {"policy", "docs-required"}),
            # Their Markdown stays with the other documentation, and a neighbouring
            # path or a Swift change beside the package keeps its own requirement.
            (["kotlin/README.md"], markdown),
            (["typescript/packages/core/README.md"], markdown),
            (["typescript/docs/guide.mdx"], set(policy.JOBS)),
            (["kotlinx/build.gradle.kts"], set(policy.JOBS)),
            (["scripts/kotlin/tool.py"], set(policy.JOBS)),
            (["scripts/check-multiplatform-contract.rb"], set(policy.JOBS)),
            (["typescript/package-lock.json", "Sources/InnoFlowCore/Store.swift"], set(policy.JOBS)),
            (["typescript/package-lock.json", "contracts/conformance/counter-v1.json"], set(policy.JOBS)),
            (["docs/contracts/coverage-policy.json"], set(policy.JOBS)),
            (["docs/contracts/runtime-test-inventory.json"], set(policy.JOBS)),
            (["docs/contracts/release-evidence-policy.json"], set(policy.JOBS)),
            (["docs/contracts/future.json"], set(policy.JOBS)),
            (["docs/unknown.swift"], set(policy.JOBS)),
            (["scripts/ci-policy.py"], set(policy.JOBS)),
            (["scripts/tests/test_ci_policy.py"], set(policy.JOBS)),
            ([".swift-format"], set(policy.JOBS)),
            (["Package.swift"], set(policy.JOBS)),
            (["Package.resolved"], set(policy.JOBS)),
            (["future/new-script"], set(policy.JOBS)),
            ([".github/workflows/future.yml"], set(policy.JOBS)),
            ([".github/workflows/nested/coverage.yml"], set(policy.JOBS)),
            ([".github/actions/setup/action.yml"], set(policy.JOBS)),
            ([], set(policy.JOBS)),
        ]
        for paths, expected in cases:
            with self.subTest(paths=paths):
                plan = policy.make_plan("pull_request", pr(), paths)
                policy.validate_plan(plan)
                self.assertEqual(selected(plan), expected)
                policy.evaluate(plan, results(plan))

    def test_source_tests_examples_preserve_every_existing_gate(self):
        paths = [
            "Sources/InnoFlowCore/Store.swift", "Sources/InnoFlowMacros/InnoFlowMacro.swift",
            "Sources/InnoFlowSwiftUI/Store+SwiftUIBindings.swift", "Sources/InnoFlowTesting/TestStore.swift",
            "Sources/InnoFlow/InnoFlow.docc/InnoFlow.md", "Sources/README.md",
            "Tests/InnoFlowTestingTests/ManualTestClockTests.swift", "Tests/README.md",
            "Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Package.swift",
            "Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj/project.pbxproj",
            "Examples/README.md", "Plugins/future/plugin.swift", "Repro/scenario.swift",
        ]
        for path in paths:
            with self.subTest(path=path):
                plan = policy.make_plan("pull_request", pr(), [path])
                self.assertEqual(selected(plan), set(policy.JOBS))
                for job in policy.JOBS:
                    reduced = copy.deepcopy(plan)
                    reduced["jobs"][job] = False
                    with self.subTest(suppressed=job), self.assertRaises(ValueError):
                        policy.evaluate(reduced, results(reduced))

    def test_pr_lifecycle_bot_and_label_transitions(self):
        for action in policy.PR_ACTIONS:
            for labels in [[], ["dependencies"], ["run-asan"], ["release-validation"], ["run-asan", "release-validation"]]:
                for author in ["contributor", "dependabot[bot]"]:
                    plan = policy.make_plan("pull_request", pr(labels, action, author), [".github/dependabot.yml"])
                    expected = {"policy", "docs-required"}
                    if "run-asan" in labels:
                        expected |= {"lint", "address-sanitizer"}
                    if "release-validation" in labels or author == "dependabot[bot]":
                        expected = set(policy.JOBS)
                    with self.subTest(action=action, labels=labels, author=author):
                        self.assertEqual(selected(plan), expected)
                        policy.evaluate(plan, results(plan))
        # Removing the opt-in label recomputes the current exact change selection.
        removed = policy.make_plan("pull_request", pr(action="unlabeled"), ["README.md"])
        # No content proof: every job that reads Markdown, and no other.
        self.assertEqual(selected(removed), {"policy", "docs-required", "lint", "documentation", "principle-gates", "coverage"})

    def test_full_branches_queue_dispatch_and_empty_diff(self):
        for name, event in [
                ("push", {"ref": "refs/heads/main"}),
                ("push", {"ref": "refs/heads/develop"}),
                ("push", {"ref": "refs/heads/trunk", "repository": {"default_branch": "trunk"}}),
                ("merge_group", {"action": "checks_requested"}),
                ("workflow_dispatch", {}),
                ("workflow_dispatch", {"inputs": {"dependabot_merge_pr": "123"}})]:
            with self.subTest(name=name, event=event):
                plan = policy.make_plan(name, event, [".github/dependabot.yml"])
                self.assertTrue(all(plan["jobs"].values()))
                policy.evaluate(plan, results(plan))
        self.assertTrue(all(policy.make_plan("pull_request", pr(), [])["jobs"].values()))

    def test_bad_events_and_paths_reject_without_optimistic_plan(self):
        bad_events = [
            ("pull_request", {}, []),
            ("pull_request", {"action": "opened", "pull_request": {}}, []),
            ("pull_request", pr(action="closed"), []),
            ("pull_request", pr(action="ready_for_review"), []),
            ("pull_request", pr(), None), ("push", {"ref": "refs/heads/topic"}, []),
            ("push", {"ref": "refs/heads/main", "repository": []}, []),
            ("merge_group", {"action": "destroyed"}, []),
            ("pull_request_target", pr(), []), ("schedule", {}, []),
        ]
        for name, event, paths in bad_events:
            with self.subTest(event=event), self.assertRaises(ValueError):
                policy.make_plan(name, event, paths)
        for change in [None, [], {}, {"name": False}]:
            event = pr()
            event["pull_request"]["labels"] = change
            if change == []:
                continue
            with self.assertRaises(ValueError):
                policy.make_plan("pull_request", event, [])
        for user in [None, [], {}, {"login": None}, {"login": ""}]:
            event = pr()
            event["pull_request"]["user"] = user
            with self.assertRaises(ValueError):
                policy.make_plan("pull_request", event, [])
        for path in ["../Package.swift", "/Package.swift", "x/../../README.md", "a\nvalue=false",
                     "a\rvalue=false", "a\x00b", "a\\b", "a//b", "./README.md", "", None]:
            with self.subTest(path=path), self.assertRaises(ValueError):
                policy.make_plan("pull_request", pr(), [path])

    def test_transitive_execution_dependencies_are_preserved(self):
        self.assertEqual(policy.with_dependencies({"sample-ui-tests"}), {"policy", "docs-required", "lint", "sample-build", "sample-ui-tests"})
        self.assertEqual(policy.with_dependencies({"principle-gates"}), {"policy", "docs-required", "lint", "coverage", "principle-gates"})
        self.assertEqual(policy.with_dependencies({"sample-package-builds"}), {"policy", "docs-required", "lint", "sample-tests", "sample-package-builds"})


class GitDiffTests(unittest.TestCase):
    def test_real_git_deleted_renamed_changed_paths_cli_and_missing_anchor(self):
        with tempfile.TemporaryDirectory(prefix="innoflow-ci-diff-") as directory:
            root = Path(directory)
            env = dict(os.environ, GIT_AUTHOR_NAME="Fixture", GIT_COMMITTER_NAME="Fixture",
                       GIT_AUTHOR_EMAIL="fixture@example.invalid", GIT_COMMITTER_EMAIL="fixture@example.invalid")
            def git(*args):
                return subprocess.check_output(["git", "-C", directory, "-c", "commit.gpgsign=false", *args], env=env, text=True).strip()
            git("init", "-q", "-b", "main")
            (root / "Sources").mkdir()
            (root / "Sources/deleted.swift").write_text("struct Deleted {}\n")
            (root / "Sources/renamed.swift").write_text("struct Renamed {}\n" * 20)
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            (root / "Sources/deleted.swift").unlink()
            (root / "Sources/renamed.swift").rename(root / "renamed.md")
            git("add", "-A")
            git("commit", "-qm", "delete and rename source to docs")
            head = git("rev-parse", "HEAD")
            paths = policy.changed_paths(root, base, head)
            self.assertEqual(set(paths), {"Sources/deleted.swift", "Sources/renamed.swift", "renamed.md"})
            self.assertEqual(policy.changed_paths(root, head, head), [])
            plan = policy.make_plan("pull_request", pr(), paths)
            self.assertTrue(all(plan["jobs"].values()))
            event = pr(action="synchronize")
            event["pull_request"].update(base={"sha": base}, head={"sha": head})
            event_file, output, github_output = root / "event.json", root / "plan.json", root / "github-output"
            event_file.write_text(json.dumps(event))
            cmd = [sys_executable(), str(SCRIPT), "plan", "--event", str(event_file), "--root", directory, "--output", str(output)]
            proc = subprocess.run(cmd, env={**env, "GITHUB_EVENT_NAME": "pull_request", "GITHUB_OUTPUT": str(github_output)}, capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(json.loads(output.read_text()), plan)
            self.assertIn("plan=", github_output.read_text())
            for job in policy.JOBS:
                self.assertIn(f"{job}=true\n", github_output.read_text())
            output.unlink()
            github_output.unlink()
            event["pull_request"]["head"]["sha"] = "1" * 40
            event_file.write_text(json.dumps(event))
            proc = subprocess.run(cmd, env={**env, "GITHUB_EVENT_NAME": "pull_request", "GITHUB_OUTPUT": str(github_output)}, capture_output=True, text=True)
            self.assertNotEqual(proc.returncode, 0)
            self.assertFalse(output.exists())
            self.assertFalse(github_output.exists())

    def test_nul_status_stream_rename_copy_and_malformed_fail_closed(self):
        for stream in [b"R100\0Sources/old.swift\0docs/new.md\0", b"C075\0Sources/old.swift\0docs/new.md\0"]:
            with mock.patch.object(policy.subprocess, "check_output", return_value=stream):
                self.assertEqual(policy.changed_paths(ROOT, "1" * 40, "2" * 40), ["Sources/old.swift", "docs/new.md"])
        for stream in [b"M\0README.md", b"R100\0README.md\0", b"X\0README.md\0", b"U\0README.md\0", b"M\0\0", b"M\0\xff\0"]:
            with self.subTest(stream=stream), mock.patch.object(policy.subprocess, "check_output", return_value=stream):
                with self.assertRaises(ValueError):
                    policy.changed_paths(ROOT, "1" * 40, "2" * 40)
        for base, head in [("main", "2" * 40), ("1" * 39, "2" * 40), ("1" * 40, "HEAD"), (None, "2" * 40)]:
            with self.assertRaises(ValueError):
                policy.changed_paths(ROOT, base, head)


def sys_executable():
    import sys
    return sys.executable


class RequiredTests(unittest.TestCase):
    def test_all_job_results_reject_failure_cancel_missing_wrong_skip(self):
        for paths in [["README.md"], ["Sources/InnoFlowCore/Store.swift"]]:
            plan = policy.make_plan("pull_request", pr(), paths)
            policy.evaluate(plan, results(plan))
            for job in ("ci-plan", *policy.JOBS):
                expected = results(plan)[job]["result"]
                for status in ["failure", "cancelled", "timed_out", "neutral", "", None,
                               "skipped" if expected == "success" else "success"]:
                    needs = results(plan)
                    needs[job]["result"] = status
                    with self.subTest(job=job, status=status), self.assertRaises(ValueError):
                        policy.evaluate(plan, needs)
                needs = results(plan)
                del needs[job]
                with self.assertRaises(ValueError):
                    policy.evaluate(plan, needs)
            needs = results(plan)
            needs["unplanned"] = {"result": "success"}
            with self.assertRaises(ValueError):
                policy.evaluate(plan, needs)

    def test_plan_tampering_and_incomplete_evidence_fail_closed(self):
        original = policy.make_plan("pull_request", pr(), ["Package.swift"])
        mutations = [lambda p: p["jobs"].pop("coverage"),
                     lambda p: p["jobs"].update(coverage=False),
                     lambda p: p["jobs"].update(policy=False),
                     lambda p: p["jobs"].update(policy="true"),
                     lambda p: p.update(schema=2), lambda p: p.update(schema=True),
                     lambda p: p.update(lane="unrecognized"), lambda p: p.update(requested=["coverage"]),
                     lambda p: p.update(changes=None), lambda p: p.update(unknown=True),
                     lambda p: p["changes"][0].update(reason="documentation")]
        for mutate in mutations:
            plan = copy.deepcopy(original)
            mutate(plan)
            with self.assertRaises(ValueError):
                policy.evaluate(plan, results(plan))
        docs = policy.make_plan("pull_request", pr(), [".spi.yml"])
        for mutate in [lambda p: p.update(lane="full"), lambda p: p.update(lane="release-validation"),
                       lambda p: p.update(changes=[]), lambda p: p.update(requested=["address-sanitizer"]),
                       lambda p: p["jobs"].update(coverage=True)]:
            mutated = copy.deepcopy(docs)
            mutate(mutated)
            with self.assertRaises(ValueError):
                policy.evaluate(mutated, results(mutated))
        for value in ["", "{}", "null", "{invalid", json.dumps({**original, "unknown": True}), '{"schema":1,"schema":1}']:
            proc = subprocess.run([sys_executable(), str(SCRIPT), "evaluate"],
                                  env={**os.environ, "CI_PLAN": value, "CI_NEEDS": json.dumps(results(original))}, capture_output=True)
            self.assertNotEqual(proc.returncode, 0)

    def test_matrix_and_reusable_failure_cannot_be_skipped(self):
        plan = policy.make_plan("pull_request", pr(), ["Package.swift"])
        for job in ["documentation", "coverage", "package-builds", "focused-runtime-tests", "sample-package-builds"]:
            for status in ["failure", "cancelled", "skipped"]:
                needs = results(plan)
                needs[job]["result"] = status
                with self.subTest(job=job, status=status), self.assertRaises(ValueError):
                    policy.evaluate(plan, needs)

    def test_protected_documentation_bridge_obeys_exact_plan(self):
        for paths in [["README.md"], [".github/dependabot.yml"], ["Sources/InnoFlowCore/Store.swift"]]:
            plan = policy.make_plan("pull_request", pr(), paths)
            needs = {job: results(plan)[job] for job in ("ci-plan", "documentation")}
            policy.evaluate_documentation(plan, needs)
            for job in needs:
                expected = needs[job]["result"]
                for status in ["failure", "cancelled", "neutral", "", None,
                               "skipped" if expected == "success" else "success"]:
                    bad = copy.deepcopy(needs)
                    bad[job]["result"] = status
                    with self.subTest(paths=paths, job=job, status=status), self.assertRaises(ValueError):
                        policy.evaluate_documentation(plan, bad)
                bad = copy.deepcopy(needs)
                del bad[job]
                with self.assertRaises(ValueError):
                    policy.evaluate_documentation(plan, bad)
            with self.assertRaises(ValueError):
                policy.evaluate_documentation(plan, {**needs, "unexpected": {"result": "success"}})
            proc = subprocess.run([sys_executable(), str(SCRIPT), "evaluate-documentation"],
                                  env={**os.environ, "CI_PLAN": json.dumps(plan), "CI_NEEDS": json.dumps(needs)}, capture_output=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_cli_success_and_duplicate_needs_fail_closed(self):
        plan = policy.make_plan("workflow_dispatch", {}, [])
        proc = subprocess.run([sys_executable(), str(SCRIPT), "evaluate"],
                              env={**os.environ, "CI_PLAN": json.dumps(plan), "CI_NEEDS": json.dumps(results(plan))}, capture_output=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        with self.assertRaises(ValueError):
            policy.load_json('{"policy":{"result":"failure"},"policy":{"result":"success"}}')

    def test_cli_rejection_is_also_an_error_annotation(self):
        # The capacity rerun reads a failed gate's reason from this annotation.
        plan = policy.make_plan("workflow_dispatch", {}, [])
        needs = results(plan)
        needs["lint"]["result"] = "abandoned"
        for command, given in [("evaluate", needs), ("evaluate-documentation",
                                                     {"ci-plan": needs["ci-plan"], "documentation": {"result": "abandoned"}})]:
            job = "lint" if command == "evaluate" else "documentation"
            proc = subprocess.run([sys_executable(), str(SCRIPT), command],
                                  env={**os.environ, "CI_PLAN": json.dumps(plan), "CI_NEEDS": json.dumps(given)},
                                  capture_output=True, text=True)
            with self.subTest(command=command):
                self.assertEqual(proc.returncode, 1)
                self.assertEqual(proc.stderr, f"CI policy rejected: {job}: expected success, got 'abandoned'\n")
                self.assertEqual(proc.stdout, f"::error title=CI policy rejected::{job}: expected success, got 'abandoned'\n")

    def test_a_gate_whose_ci_plan_did_not_succeed_names_it(self):
        # CI Plan's outputs, the plan and the reuse proof, are empty when it never ran,
        # as when it lost its runner: the gates name the job, not the empty JSON.
        for result in ("abandoned", "cancelled", "failure", "skipped"):
            needs = {job: {"result": "skipped"} for job in policy.JOBS}
            needs["ci-plan"] = {"result": result}
            for command, given in [("evaluate", needs),
                                   ("evaluate-documentation", {"ci-plan": needs["ci-plan"], "documentation": {"result": "skipped"}})]:
                proc = subprocess.run([sys_executable(), str(SCRIPT), command],
                                      env={**os.environ, "CI_PLAN": "", "CI_REUSE": "", "CI_NEEDS": json.dumps(given)},
                                      capture_output=True, text=True)
                with self.subTest(command=command, result=result):
                    self.assertEqual(proc.returncode, 1)
                    self.assertEqual(proc.stdout, f"::error title=CI policy rejected::ci-plan: expected success, got '{result}'\n")


WORKFLOWS = ".github/workflows/"


def candidates(root=ROOT):
    """Workflows, scripts and tools, tracked or new, apart from the planner and its tests."""
    listed = subprocess.check_output([
        "git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard",
        "--", "scripts", "Tools", ".github/workflows"], text=True).split("\0")
    return sorted(name for name in listed
                  if name and name != "scripts/ci-policy.py" and not name.startswith("scripts/tests/"))


def named_by(pattern, names, root=ROOT):
    found = set()
    for name in names:
        path = root / name
        if not path.is_file():
            continue  # Deleted in the working tree but still in the index.
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        if re.search(pattern, text):
            found.add(name)
    return found


def package_root_pattern():
    roots = "|".join(re.escape(root.rstrip("/")) for root in policy.MULTIPLATFORM_ROOTS)
    return rf"(?<![\w.-])(?:{roots})/"


class OutsideGraphTests(unittest.TestCase):
    """A path the planner gives no job must stay unread by the jobs of the CI graph."""

    GRAPH = {"ci.yml", "coverage.yml", "docs.yml"}
    MULTIPLATFORM_WORKFLOWS = {"ci-multiplatform.yml", "release-kotlin.yml", "release-typescript.yml"}
    # Reviewed readers of each workflow without impact. Every one runs in the
    # policy job, which each plan selects, in Multiplatform CI, or in a
    # coordinator that runs from main outside this graph. A reader that only a
    # selected job runs gives the workflow that job as its impact instead.
    READERS = {
        "dependabot-auto-merge.yml": {
            "scripts/check-ci-workflows.py", "scripts/check-public-operations.py",
            "scripts/ci-cleanup-workflows.json", "scripts/dependabot-arm-policy.py",
            "scripts/dependabot-merge-policy.py", "scripts/dependabot-ready-policy.py"},
        "dependabot-review-notice.yml": {
            WORKFLOWS + "dependabot-auto-merge.yml", "scripts/check-public-operations.py",
            "scripts/dependabot-merge-policy.py"},
        "dependabot-ready.yml": {
            WORKFLOWS + "dependabot-auto-merge.yml", "scripts/check-ci-workflows.py",
            "scripts/check-public-operations.py", "scripts/ci-cleanup-workflows.json",
            "scripts/dependabot-merge-policy.py", "scripts/dependabot-ready-policy.py"},
        "dependabot-rebase.yml": {"scripts/check-public-operations.py", "scripts/dependabot-rebase.py"},
        "ci-capacity-rerun.yml": {
            WORKFLOWS + "dependabot-auto-merge.yml", "scripts/check-ci-efficiency-selftest.sh",
            "scripts/check-ci-efficiency.rb", "scripts/check-ci-workflows.py",
            "scripts/check-public-operations.py", "scripts/ci-capacity-rerun.py"},
        "merged-pr-cleanup.yml": {"scripts/merged_pr_cleanup.py"},
        "swift-6-2.yml": {
            WORKFLOWS + "ci-capacity-rerun.yml", "scripts/check-ci-efficiency-selftest.sh",
            "scripts/check-ci-efficiency.rb", "scripts/check-public-operations.py",
            "scripts/ci-capacity-rerun.py"},
        "benchmark-trend.yml": {"scripts/check-ci-efficiency-selftest.sh", "scripts/check-ci-efficiency.rb"},
        "contract-fixture-measurement.yml": {"scripts/check-ci-efficiency.rb"},
        "runtime-provisioning-probe.yml": {"scripts/check-ci-efficiency.rb"},
        "ci-multiplatform.yml": {
            "scripts/check-ci-efficiency-selftest.sh", "scripts/check-multiplatform-ci.py",
            "scripts/check-multiplatform-contract.sh"},
        "release-kotlin.yml": {"scripts/check-multiplatform-contract.sh"},
        "release-typescript.yml": {"scripts/check-multiplatform-contract.sh"},
    }

    def test_the_graph_calls_no_workflow_without_impact(self):
        def called(name):
            text = (ROOT / WORKFLOWS / name).read_text()
            return set(re.findall(r"uses:\s*['\"]?(?:\./|[\w.-]+/[\w.-]+/)\.github/workflows/([\w.-]+)", text))
        graph, pending = set(), {"ci.yml"}
        while pending:
            name = pending.pop()
            graph.add(name)
            pending |= called(name) - graph
        self.assertEqual(graph, self.GRAPH)
        for name, impact in policy.WORKFLOW_IMPACT.items():
            with self.subTest(name):
                self.assertTrue((ROOT / WORKFLOWS / name).is_file())
                if name in graph:
                    self.assertTrue(impact)
        self.assertEqual({name for name, impact in policy.WORKFLOW_IMPACT.items() if not impact},
                         set(self.READERS))

    def test_only_reviewed_files_name_a_workflow_without_impact(self):
        names = candidates()
        for workflow, reviewed in self.READERS.items():
            with self.subTest(workflow):
                unreviewed = named_by(re.escape(workflow), names) - {WORKFLOWS + workflow} - reviewed
                self.assertFalse(unreviewed, "a job of the CI graph that runs one of these needs "
                                 f"{workflow} in its impact: {sorted(unreviewed)}")

    def test_only_multiplatform_tooling_reads_the_multiplatform_packages(self):
        names = candidates()
        tools = set(policy.MULTIPLATFORM_TOOLS)
        workflows = {WORKFLOWS + name for name in self.MULTIPLATFORM_WORKFLOWS}
        self.assertEqual(policy.MULTIPLATFORM_ROOTS, ("kotlin/", "typescript/"))
        for tool in tools:
            with self.subTest(tool):
                self.assertTrue((ROOT / tool).is_file())
                callers = named_by(re.escape(Path(tool).name), names) - {tool} - tools - workflows
                self.assertFalse(callers, f"{tool} also runs outside Multiplatform CI: {sorted(callers)}")
        readers = named_by(package_root_pattern(), names) - tools - workflows
        self.assertFalse(readers, f"read the Kotlin or TypeScript package outside Multiplatform CI: {sorted(readers)}")

    def test_multiplatform_ci_validates_every_pull_request(self):
        # The planner leaves the packages to this workflow, so no path or
        # branch filter may keep it from a pull request into main or develop.
        text = (ROOT / WORKFLOWS / "ci-multiplatform.yml").read_text()
        triggers = text[text.index("\non:\n"):text.index("\nconcurrency:\n")]
        self.assertIn("\n  pull_request:\n    branches: [main, develop]\n", triggers)
        self.assertIn("\n  merge_group:\n", triggers)
        self.assertIsNone(re.search(r"paths|branches-ignore|types:\s*\[(?!checks_requested\])", triggers))
        for job in ("contracts", "kotlin-tests", "typescript-tests", "android-runtime"):
            self.assertIn(f"\n  {job}:\n", text)

    def test_reader_scan_finds_a_reader_outside_the_tooling(self):
        with tempfile.TemporaryDirectory(prefix="innoflow-ci-readers-") as directory:
            root = Path(directory)
            (root / "scripts/tests").mkdir(parents=True)
            (root / ".github/workflows").mkdir(parents=True)
            files = {
                "scripts/gate.sh": 'grep -F version "$ROOT/typescript/package.json"\n',
                "scripts/build.sh": "./kotlin/gradlew -p kotlin test\n",
                "scripts/unrelated.sh": "echo org.jetbrains.kotlin/plugin javascript/ my-typescript/ kotlin\n",
                "scripts/ci-policy.py": 'MULTIPLATFORM_ROOTS = ("kotlin/", "typescript/")\n',
                "scripts/tests/test_gate.py": '"kotlin/"\n',
                ".github/workflows/ci.yml": "run: scripts/gate.sh\n",
                ".github/workflows/swift-6-2.yml": "name: Swift 6.2\n",
                ".github/workflows/reader.yml": "paths: ['.github/workflows/swift-6-2.yml']\n",
            }
            for name, text in files.items():
                (root / name).write_text(text)
            subprocess.check_call(["git", "-C", directory, "init", "-q"])
            names = candidates(root)
            self.assertEqual(names, sorted(set(files) - {"scripts/ci-policy.py", "scripts/tests/test_gate.py"}))
            self.assertEqual(named_by(package_root_pattern(), names, root), {"scripts/gate.sh", "scripts/build.sh"})
            self.assertEqual(named_by(re.escape("swift-6-2.yml"), names, root) - {WORKFLOWS + "swift-6-2.yml"},
                             {WORKFLOWS + "reader.yml"})
            self.assertEqual(named_by(re.escape("gate.sh"), names, root), {WORKFLOWS + "ci.yml"})


def job_blocks(workflow, root=ROOT):
    """The text of each job of a workflow, by job id."""
    text = (root / WORKFLOWS / workflow).read_text()
    blocks, current = {}, None
    for line in text[text.index("\njobs:\n") + len("\njobs:\n"):].splitlines(keepends=True):
        match = re.fullmatch(r"  ([\w-]+):\s*\n", line)
        if match:
            current = match[1]
            blocks[current] = ""
        elif current:
            blocks[current] += line
    return blocks


def tool_pattern(tool):
    """A file name, or for a Python module also the name another module imports."""
    name = Path(tool).name
    names = [re.escape(name)]
    if name.endswith(".py") and name[:-3].isidentifier():
        names.append(re.escape(name[:-3]) + r"(?!\.)")
    return r"(?<![\w.-])(?:" + "|".join(names) + r")(?![\w-])"


def tool_stem(tool):
    """Text that every match of tool_pattern holds, so a plain search can rule a text out first."""
    name = Path(tool).name
    return name[:-3] if name.endswith(".py") and name[:-3].isidentifier() else name


def swift_files(root=ROOT):
    """Swift files outside the Kotlin and TypeScript packages, tracked or new, that the working tree has."""
    listed = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z", "--cached", "--others",
                                      "--exclude-standard", "--", "*.swift"], text=True).split("\0")
    # The index still lists a file that was deleted from the working tree and not yet staged.
    return sorted(name for name in listed if name and not name.startswith(("kotlin/", "typescript/")) and
                  (root / name).is_file())


GATE_LIBRARY = "scripts/principle-gates-lib.sh"
# The gate function that names Markdown without reading it: it assigns the paths the other functions read.
GATE_PATHS = "configure_principle_gate_paths"


def shell_word(name):
    return r"(?<![\w-])" + re.escape(name) + r"(?![\w-])"


def gate_functions(root=ROOT):
    """Each shell function of the principle gate library, the functions it names, and the library's top level."""
    bodies, top, current, close = {}, [], None, None
    for line in (root / GATE_LIBRARY).read_text().splitlines():
        match = re.match(r"([A-Za-z_]\w*)\(\) ([{(])", line)
        if match and current is None:
            # The body is a brace group or, for a function that runs in a subshell, a parenthesized list.
            current, close = match[1], {"{": "}", "(": ")"}[match[2]]
            bodies[current] = []
        elif current and line == close:
            current = None
        elif current:
            bodies[current].append(line)
        elif not line.lstrip().startswith("#"):
            top.append(line)
    bodies = {name: "\n".join(lines) for name, lines in bodies.items()}
    calls = {name: {other for other in bodies if other != name and re.search(shell_word(other), body)}
             for name, body in bodies.items()}
    return bodies, calls, "\n".join(top)


def run_graph(names, root=ROOT):
    """For each readable file, the files it names and the text it runs.

    A script that names the gate library runs the library functions it names
    and the functions those call, not the whole library. The path table is not
    text it runs, but a file the table names is a file the script names.
    """
    own = {}
    for name in names:
        path = root / name
        if not path.is_file():
            continue  # Deleted in the working tree but still in the index.
        try:
            own[name] = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
    patterns = {name: (tool_stem(name), re.compile(tool_pattern(name))) for name in own}
    library = patterns.get(GATE_LIBRARY, (None, None))[1]
    bodies, calls, _ = gate_functions(root) if library else ({}, {}, "")
    named, texts = {}, {}
    for name, text in own.items():
        functions, skipped = set(), {name}
        if library and name != GATE_LIBRARY and library.search(text):
            skipped.add(GATE_LIBRARY)
            pending = {function for function in bodies if re.search(shell_word(function), text)}
            while pending:
                function = pending.pop()
                functions.add(function)
                pending |= calls[function] - functions
        texts[name] = "\n".join([text] + [bodies[function] for function in sorted(functions - {GATE_PATHS})])
        everything = "\n".join([text] + [bodies[function] for function in sorted(functions)])
        named[name] = {other for other, (stem, pattern) in patterns.items()
                       if other not in skipped and stem in everything and pattern.search(everything)}
    return named, texts


def reach(text, named, runs=lambda name: True):
    """The files a text names and the files those name in turn, each with the file that named it.

    A name is not a call, so this holds at least the files that running the text runs.
    """
    via = {name: None for name in named if tool_stem(name) in text and re.search(tool_pattern(name), text)}
    pending = list(via)
    while pending:
        name = pending.pop()
        if not runs(name):
            continue
        for other in sorted(named[name] - set(via)):
            via[other] = name
            pending.append(other)
    return via


def chain(name, via):
    """How a reach came to a file: the file, the file that named it, and so on."""
    names = [name]
    while via[names[-1]]:
        names.append(via[names[-1]])
    return " <- ".join(names)


REVIEW_BOT_EDITS = ("high_level_summary", "auto_apply_labels")
# The settings read against CodeRabbit's schema v2 on 2026-12-31. CodeRabbit
# ignores a key that schema does not have and reviews without it, so a new key
# is read against the schema before it is added here.
REVIEW_BOT_SETTINGS = {
    "language": None,
    "reviews": {"profile", "high_level_summary", "auto_apply_labels", "commit_status", "review_progress",
                "path_filters"},
    "chat": {"auto_reply"},
}


def parsed_yaml(*texts):
    """Each YAML text as the value it parses to."""
    # Ruby/Psych is already required by CI policy; do not add a Python YAML dependency.
    with tempfile.TemporaryDirectory(prefix="innoflow-yaml-") as directory:
        paths = [Path(directory) / f"{index}.yaml" for index in range(len(texts))]
        for path, text in zip(paths, texts):
            path.write_text(text)
        return json.loads(subprocess.check_output([
            "ruby", "-rjson", "-ryaml", "-e",
            "puts JSON.generate(ARGV.map { |p| YAML.safe_load(File.read(p), aliases: false) })",
            *map(str, paths)], text=True))


def review_bot_edits(text, config):
    """Why a CodeRabbit configuration may still edit a pull request's description or labels."""
    reviews = config.get("reviews") if isinstance(config, dict) else None
    reviews = reviews if isinstance(reviews, dict) else {}
    settings = re.sub(r"(?m)#.*$", "", text)
    problems = []
    for key in REVIEW_BOT_EDITS:
        # The value CodeRabbit reads is the one under `reviews`, and only a boolean turns it off.
        if reviews.get(key) is not False:
            problems.append(f"reviews.{key} is not false")
        # Psych keeps the last of a repeated key; another reader may reject the file or keep the first.
        if len(re.findall(rf"\b{key}\b[\"']?\s*:", settings)) != 1:
            problems.append(f"{key} is not set exactly once")
    return problems


def review_bot_unreviewed(config):
    """The settings of a CodeRabbit configuration outside the reviewed ones, and its include patterns."""
    if not isinstance(config, dict):
        return ["the file is not a mapping"]
    problems = []
    for section, value in config.items():
        reviewed = REVIEW_BOT_SETTINGS.get(section, ())
        if section not in REVIEW_BOT_SETTINGS or isinstance(value, dict) != isinstance(reviewed, set):
            problems.append(section)
        elif isinstance(value, dict):
            problems += [f"{section}.{key}" for key in value if key not in reviewed]
    reviews = config.get("reviews")
    filters = reviews.get("path_filters", []) if isinstance(reviews, dict) else []
    # A pattern without `!` limits the review to the files it matches, and CodeRabbit does not warn.
    problems += [f"reviews.path_filters: {entry!r}" for entry in (filters if isinstance(filters, list) else [filters])
                 if not (isinstance(entry, str) and entry.startswith("!"))]
    return problems


class JobInputTests(unittest.TestCase):
    """The jobs a tool or a Markdown file selects are the selectable jobs that read it."""

    # CI Plan, the policy job and the two aggregates run for every plan.
    ALWAYS = {"ci-plan", "policy", "docs-required", "ci-required"}
    GRAPH = {"ci.yml", "coverage.yml", "docs.yml"}
    MARKDOWN = r"[\w*/-]\.mdx?\b"
    # Reviewed files that name a Markdown file, with where each one runs.
    MARKDOWN_READERS = {
        # The policy job, the planner and the aggregates: every plan.
        "scripts/check-doc-links.py", "scripts/check-readme-parity.py",
        "scripts/check-validation-prerequisites-selftest.sh", "scripts/ci_prose_impact.py",
        "scripts/check-package-index.py",
        # Lint: fence syntax, the fence ledger and the copyable examples.
        "scripts/doc-example-contexts.rb", "scripts/check-doc-copyable-examples.rb",
        "scripts/report-doc-fence-review.rb", "scripts/report-doc-fence-review-selftest.rb",
        "scripts/inventory-doc-swift-blocks.rb", "scripts/inventory-doc-swift-blocks-selftest.rb",
        "scripts/check-release-evidence-workflow.rb",
        # The static principles: contract text and release sync.
        "scripts/principle-gates-lib.sh", "scripts/principle-gates-selftest.sh", "scripts/check-release-sync.sh",
        # Outside the graph: coordinators, release and multiplatform workflows.
        "scripts/ci-capacity-rerun.py", "scripts/check-multiplatform-contract.sh",
        "Tools/extract-release-notes.sh", WORKFLOWS + "benchmark-trend.yml", WORKFLOWS + "cd.yml",
        WORKFLOWS + "ci-capacity-rerun.yml", WORKFLOWS + "swift-6-2.yml",
    }
    # Fixture manifests exclude their README from a target; nothing opens it.
    SWIFT_MARKDOWN = {
        "Tests/Fixtures/CollectionLifetimeConsumer/Package.swift",
        "Tests/Fixtures/DefaultIsolationConsumer/Package.swift",
        "Tests/Fixtures/EffectExecutionConsumer/Package.swift",
        "Tests/Fixtures/TestFlowTaskConsumer/Package.swift",
    }

    # Scripts that Swift tests execute, each with its one line that names the
    # principle gates: a comment and a usage text, which run nothing.
    GATE_MENTIONS = {
        "scripts/compare-effect-timings.sh": "# mirrors the rest of the shell math used by `principle-gates.sh`.",
        "scripts/compare-reducer-composition-perf.sh": "`scripts/principle-gates.sh`.'",
    }

    def test_only_the_policy_job_and_coordinators_name_ci_automation(self):
        names = candidates()
        blocks = job_blocks("ci.yml")
        self.assertTrue(self.ALWAYS < set(blocks))
        reusable = "".join((ROOT / WORKFLOWS / name).read_text() for name in sorted(self.GRAPH - {"ci.yml"}))
        outside = {name for name in names if name.startswith(WORKFLOWS) and Path(name).name not in self.GRAPH}
        tools = policy.AUTOMATION_TOOLS | policy.PRINCIPLE_TOOLS
        self.assertFalse(policy.AUTOMATION_TOOLS & policy.PRINCIPLE_TOOLS)
        swift = "".join((ROOT / name).read_text(encoding="utf-8") for name in swift_files())
        for tool in sorted(tools):
            with self.subTest(tool):
                self.assertTrue((ROOT / tool).is_file())
                pattern = tool_pattern(tool)
                allowed = tools | outside | {WORKFLOWS + "ci.yml"}
                runs_in = set(self.ALWAYS)
                if tool in policy.PRINCIPLE_TOOLS:
                    allowed |= {"scripts/principle-gates-lib.sh", "scripts/principle-gates-selftest.sh"}
                    runs_in |= {"principle-gates"}
                unreviewed = named_by(pattern, names) - {tool} - allowed
                self.assertFalse(unreviewed, f"a selectable job that runs one of these needs {tool} "
                                 f"in its impact: {sorted(unreviewed)}")
                selectable = sorted(job for job, text in blocks.items()
                                    if job not in runs_in and re.search(pattern, text))
                self.assertFalse(selectable, f"{tool} is named by jobs outside its impact")
                self.assertIsNone(re.search(pattern, reusable), f"{tool} is named by a reusable workflow")
                # Some Swift tests execute repository scripts; none may be a tool.
                self.assertIsNone(re.search(pattern, swift), f"{tool} is named by Swift code")

    def test_no_job_reads_the_review_bot_configuration(self):
        self.assertEqual(policy.path_impact(".coderabbit.yaml")[0], set())
        self.assertTrue((ROOT / ".coderabbit.yaml").is_file())
        self.assertFalse(named_by(r"coderabbit\.ya?ml", candidates()))

    def test_the_review_bot_edits_no_pull_request_description_or_label(self):
        # Each edit of the description and each label is an `edited` or
        # `labeled` event, which starts a metadata-only CI run.
        text = (ROOT / ".coderabbit.yaml").read_text()
        self.assertEqual(review_bot_edits(text, *parsed_yaml(text)), [])
        events = (ROOT / WORKFLOWS / "ci.yml").read_text()
        self.assertIn("    types: [opened, synchronize, reopened, labeled, unlabeled, edited]\n", events)

    def test_the_review_bot_configuration_holds_reviewed_settings_and_exclusions_only(self):
        config, = parsed_yaml((ROOT / ".coderabbit.yaml").read_text())
        self.assertEqual(review_bot_unreviewed(config), [])
        self.assertTrue(config["reviews"]["path_filters"])
        # The five keys CodeRabbit ignored in this file until 2026-12-31, and what
        # `focus` would have become as a path filter.
        ignored, included, scalar, bare = parsed_yaml(
            "language: ko-KR\nreviews:\n  profile: chill\n  comment_mode: concise\n  ignore: ['**/x/**']\n"
            "  focus: ['Sources/**']\n  review_categories: [security]\nchat:\n  enabled: true\n  auto_reply: true\n",
            "reviews:\n  path_filters: ['!**/x/**', 'Sources/**', 7]\n",
            "reviews: chill\nlanguage: {name: ko-KR}\ntone: brief\n",
            "- reviews\n")
        self.assertEqual(review_bot_unreviewed(ignored), [
            "reviews.comment_mode", "reviews.ignore", "reviews.focus", "reviews.review_categories", "chat.enabled"])
        self.assertEqual(review_bot_unreviewed(included), [
            "reviews.path_filters: 'Sources/**'", "reviews.path_filters: 7"])
        self.assertEqual(review_bot_unreviewed(scalar), ["reviews", "language", "tone"])
        self.assertEqual(review_bot_unreviewed(bare), ["the file is not a mapping"])
        self.assertEqual(review_bot_unreviewed({"reviews": {"path_filters": "Sources/**"}}),
                         ["reviews.path_filters: 'Sources/**'"])

    def test_only_the_parsed_review_settings_hold_the_review_bot(self):
        quiet = "reviews:\n  high_level_summary: false\n  auto_apply_labels: false\n"
        edits = {
            # The same key in another section, or in none, is not the setting.
            "reviews: {high_level_summary: true}\nchat:\n  high_level_summary: false\n"
            "  auto_apply_labels: false\n": {"reviews.high_level_summary is not false",
                                             "high_level_summary is not set exactly once",
                                             "reviews.auto_apply_labels is not false"},
            "chat:\n  high_level_summary: false\n  auto_apply_labels: false\n": {
                "reviews.high_level_summary is not false", "reviews.auto_apply_labels is not false"},
            "high_level_summary: false\nauto_apply_labels: false\n": {
                "reviews.high_level_summary is not false", "reviews.auto_apply_labels is not false"},
            "reviews: [high_level_summary, auto_apply_labels]\n": {
                "reviews.high_level_summary is not false", "high_level_summary is not set exactly once",
                "reviews.auto_apply_labels is not false", "auto_apply_labels is not set exactly once"},
            # A default is not a setting, and a string is not a boolean.
            "reviews:\n  high_level_summary: false\n": {
                "reviews.auto_apply_labels is not false", "auto_apply_labels is not set exactly once"},
            quiet.replace("summary: false", "summary: 'false'"): {"reviews.high_level_summary is not false"},
            quiet.replace("labels: false", "labels: true"): {"reviews.auto_apply_labels is not false"},
            # A comment sets nothing.
            "reviews:\n  # high_level_summary: false\n  auto_apply_labels: false\n": {
                "reviews.high_level_summary is not false", "high_level_summary is not set exactly once"},
        }
        commented = quiet + "  # high_level_summary: true\n"
        configs = parsed_yaml(quiet, commented, *edits)
        self.assertEqual(configs[0], {"reviews": {"high_level_summary": False, "auto_apply_labels": False}})
        self.assertEqual(review_bot_edits(quiet, configs[0]), [])
        self.assertEqual(review_bot_edits(commented, configs[1]), [])
        for (text, expected), config in zip(edits.items(), configs[2:]):
            with self.subTest(text=text):
                self.assertEqual(set(review_bot_edits(text, config)), expected)
        # A repeated key is rejected whichever of its values a reader keeps, so no reader parses these.
        for text in (quiet + "  high_level_summary: true\n",
                     "reviews: {'high_level_summary': true, high_level_summary: false, auto_apply_labels: false}\n"):
            with self.subTest(text=text):
                self.assertEqual(review_bot_edits(text, configs[0]), ["high_level_summary is not set exactly once"])

    def test_tools_are_scripts_and_their_tests_outside_the_planner(self):
        planner = {"scripts/ci-policy.py", "scripts/ci_prose_impact.py", "scripts/main-ci-reuse-policy.py",
                   "scripts/ci-metadata-policy.py", "scripts/tests/test_ci_policy.py",
                   "scripts/tests/test_ci_prose_impact.py", "scripts/tests/test_main_ci_reuse_policy.py",
                   "scripts/tests/test_ci_metadata_policy.py", "scripts/tests/test_ci_event_routing.py"}
        tools = policy.AUTOMATION_TOOLS | policy.PRINCIPLE_TOOLS | policy.MULTIPLATFORM_TOOLS
        self.assertFalse(tools & planner)
        self.assertFalse(tools & (policy.DOC_TOOLS | policy.DOC_CONTRACTS))
        for path in sorted(tools | planner):
            with self.subTest(path):
                self.assertTrue(path.startswith("scripts/"))
                self.assertTrue((ROOT / path).is_file())
        for path in sorted(planner):
            self.assertEqual(policy.path_impact(path)[0], set(policy.JOBS), path)

    def test_only_reviewed_files_name_markdown(self):
        self.assertEqual(policy.MARKDOWN_READERS, {"lint", "documentation", "principle-gates"})
        unreviewed = named_by(self.MARKDOWN, candidates()) - self.MARKDOWN_READERS
        self.assertFalse(unreviewed, "a job that runs one of these reads Markdown and belongs in "
                         f"MARKDOWN_READERS unless every plan selects it: {sorted(unreviewed)}")
        quoted = {name for name in swift_files()
                  if re.search(r'"[^"\n]*\.mdx?"', (ROOT / name).read_text(encoding="utf-8"))}
        self.assertFalse(quoted - self.SWIFT_MARKDOWN, f"Swift code opens Markdown: {sorted(quoted - self.SWIFT_MARKDOWN)}")

    def test_release_and_consumer_entry_points_read_no_markdown(self):
        # These entry points source the gate library, whose other functions read
        # documentation. The release configuration runs in a job that Markdown
        # does not select, so its functions may name Markdown only as paths.
        bodies, calls, top = gate_functions()
        for entry in ("run_release_configuration_checks", "run_independent_consumer_checks"):
            reached, pending = set(), {entry}
            while pending:
                name = pending.pop()
                reached.add(name)
                pending |= calls[name] - reached
            readers = {name for name in reached if re.search(self.MARKDOWN, bodies[name])}
            with self.subTest(entry):
                self.assertEqual(readers, {GATE_PATHS})
        paths = bodies[GATE_PATHS]
        self.assertIsNone(re.search(r"\b(?:cat|grep|rg|sed|awk|head|tail|ruby|python3?|source)\b|\$\(|<", paths))
        # Sourcing the library runs its top level, which reads nothing and runs the gates only when executed itself.
        self.assertIsNone(re.search(self.MARKDOWN, top))
        self.assertEqual({name for name in bodies if re.search(shell_word(name), top)}, {"run_principle_gates"})
        self.assertIn('if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then\n  run_principle_gates "$@"\nfi', top)
        # A function that runs in a subshell is a function too: the selftests it runs read Markdown.
        self.assertIn("principle-gates-selftest.sh", bodies["run_gate_negative_controls"])
        self.assertIn('source "$SCRIPT_DIR/principle-gates-lib.sh"', (ROOT / "scripts/check-release-configuration.sh").read_text())
        self.assertIn("run_release_configuration_checks", (ROOT / "scripts/check-release-configuration.sh").read_text())

    def test_only_the_jobs_markdown_selects_run_a_file_that_names_markdown(self):
        # test_only_reviewed_files_name_markdown pins which files name Markdown.
        # This pins where they run: a job that a Markdown change does not select
        # reaches none of them, directly or through the scripts it names.
        named, texts = run_graph(candidates())
        for name, mention in self.GATE_MENTIONS.items():
            lines = [line.strip() for line in (ROOT / name).read_text().splitlines() if "principle-gates" in line]
            self.assertEqual(lines, [mention], name)
            self.assertIn("scripts/principle-gates.sh", named[name])
            named[name] = named[name] - {"scripts/principle-gates.sh"}
        blocks = job_blocks("ci.yml")
        selected = self.ALWAYS | policy.MARKDOWN_READERS
        self.assertTrue(selected < set(blocks))
        # A job runs the scripts it names and the reusable workflows of this graph; any other workflow it names is data.
        runs = lambda name: not name.startswith(WORKFLOWS) or Path(name).name in self.GRAPH - {"ci.yml"}
        # Some Swift tests execute repository scripts, and no Markdown change selects them. A comment only mentions one.
        blocks["Swift code"] = "".join(re.sub(r"(?m)^\s*//.*$", "", (ROOT / name).read_text(encoding="utf-8"))
                                       for name in swift_files())
        reached = {job: reach(text, named, runs) for job, text in blocks.items()}
        readers = {job: {name for name in via if runs(name) and re.search(self.MARKDOWN, texts[name])}
                   for job, via in reached.items()}
        for job in sorted(set(blocks) - selected):
            with self.subTest(job):
                if job != "Swift code":  # test_only_reviewed_files_name_markdown holds the Markdown Swift code quotes.
                    self.assertIsNone(re.search(self.MARKDOWN, blocks[job]), f"{job} names Markdown itself")
                self.assertFalse(readers[job], f"{job} runs a file that names Markdown, and a Markdown change does "
                                 f"not select it: {sorted(chain(name, reached[job]) for name in readers[job])}")
        # The scan sees the readers of the jobs that every plan or a Markdown change selects, ...
        for job in ("policy", "lint", "principle-gates"):
            self.assertTrue(readers[job], job)
        # ... and enters the gate library by function: the release configuration sources it and reads no Markdown.
        self.assertIn("scripts/check-release-configuration.sh", reached["release-tests"])
        self.assertNotIn(GATE_LIBRARY, reached["release-tests"])
        # The documentation contract names no Markdown itself; the gate function it calls does.
        self.assertIsNone(re.search(self.MARKDOWN, (ROOT / "scripts/check-doc-contract.sh").read_text()))
        self.assertTrue(re.search(self.MARKDOWN, texts["scripts/check-doc-contract.sh"]))

    def test_scans_find_a_new_reader(self):
        with tempfile.TemporaryDirectory(prefix="innoflow-ci-inputs-") as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            (root / WORKFLOWS).mkdir(parents=True)
            files = {
                "scripts/gate.sh": 'grep -F contract "$ROOT/docs/GUIDE.md"\npython3 scripts/publish-docs.py\n',
                "scripts/wait.py": "import metadata_wait\n",
                "scripts/unrelated.sh": "echo publish-docs.pyc metadata_wait.other checksum.md5\n",
                WORKFLOWS + "ci.yml": "name: CI\njobs:\n  policy:\n    run: scripts/check.sh\n"
                                      "  tests:\n    run: |\n      swift test\n      scripts/gate.sh\n",
            }
            for name, text in files.items():
                (root / name).write_text(text)
            subprocess.check_call(["git", "-C", directory, "init", "-q"])
            names = candidates(root)
            self.assertEqual(named_by(self.MARKDOWN, names, root), {"scripts/gate.sh"})
            self.assertEqual(named_by(tool_pattern("scripts/publish-docs.py"), names, root), {"scripts/gate.sh"})
            self.assertEqual(named_by(tool_pattern("scripts/metadata_wait.py"), names, root), {"scripts/wait.py"})
            blocks = job_blocks("ci.yml", root)
            self.assertEqual(set(blocks), {"policy", "tests"})
            self.assertIn("scripts/gate.sh", blocks["tests"])
            self.assertNotIn("scripts/gate.sh", blocks["policy"])

    def test_reach_follows_scripts_and_enters_the_gate_library_by_function(self):
        with tempfile.TemporaryDirectory(prefix="innoflow-ci-reach-") as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            (root / WORKFLOWS).mkdir(parents=True)
            files = {
                GATE_LIBRARY: 'ROOT="$(pwd)"\n'
                              'configure_principle_gate_paths() {\n  GUIDE="$ROOT/docs/GUIDE.md"\n}\n'
                              'run_docs() {\n  configure_principle_gate_paths\n'
                              '  grep -F contract "$GUIDE" "$ROOT/README.md"\n}\n'
                              'run_release() (\n  configure_principle_gate_paths\n  "$SCRIPT_DIR/build.sh"\n)\n'
                              "# run_docs reads docs/GUIDE.md\n"
                              'if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then\n  run_docs\nfi\n',
                "scripts/release.sh": 'source "$SCRIPT_DIR/principle-gates-lib.sh"\nrun_release\n',
                "scripts/docs.sh": 'source "$SCRIPT_DIR/principle-gates-lib.sh"\nrun_docs\n',
                "scripts/wrapper.sh": '"$SCRIPT_DIR/gate.sh"\n',
                "scripts/gate.sh": 'grep -F contract "$ROOT/docs/GUIDE.md"\n',
                "scripts/build.sh": "swift build\n",
                WORKFLOWS + "docs.yml": "jobs:\n  build:\n    run: scripts/docs.sh\n",
                WORKFLOWS + "cd.yml": "jobs:\n  notes:\n    run: scripts/gate.sh\n",
                WORKFLOWS + "ci.yml": "name: CI\njobs:\n"
                                      "  tests:\n    run: |\n      swift test\n      scripts/wrapper.sh\n"
                                      "  release-tests:\n    run: scripts/release.sh\n"
                                      "  documentation:\n    uses: ./.github/workflows/docs.yml\n"
                                      "  policy:\n    run: grep -c jobs .github/workflows/cd.yml\n",
            }
            for name, text in files.items():
                (root / name).write_text(text)
            subprocess.check_call(["git", "-C", directory, "init", "-q"])
            bodies, calls, top = gate_functions(root)
            self.assertEqual(calls, {GATE_PATHS: set(), "run_docs": {GATE_PATHS}, "run_release": {GATE_PATHS}})
            self.assertEqual(bodies["run_release"], '  configure_principle_gate_paths\n  "$SCRIPT_DIR/build.sh"')
            self.assertEqual(top, 'ROOT="$(pwd)"\nif [[ "${BASH_SOURCE[0]}" == "$0" ]]; then\n  run_docs\nfi')
            named, texts = run_graph(candidates(root), root)
            runs = lambda name: not name.startswith(WORKFLOWS) or Path(name).name == "docs.yml"
            reached = {job: reach(text, named, runs) for job, text in job_blocks("ci.yml", root).items()}
            readers = {job: {name for name in via if runs(name) and re.search(self.MARKDOWN, texts[name])}
                       for job, via in reached.items()}
            # A wrapper hides the reader from a search of the job itself.
            self.assertEqual(reached["tests"], {"scripts/wrapper.sh": None, "scripts/gate.sh": "scripts/wrapper.sh"})
            self.assertEqual(readers["tests"], {"scripts/gate.sh"})
            self.assertEqual(chain("scripts/gate.sh", reached["tests"]), "scripts/gate.sh <- scripts/wrapper.sh")
            # This entry point sources the library for a function that names Markdown only in the path table.
            self.assertEqual(set(reached["release-tests"]), {"scripts/release.sh", "scripts/build.sh"})
            self.assertEqual(readers["release-tests"], set())
            # That one reads Markdown through its function, in a reusable workflow of the graph.
            self.assertEqual(set(reached["documentation"]), {WORKFLOWS + "docs.yml", "scripts/docs.sh"})
            self.assertEqual(readers["documentation"], {"scripts/docs.sh"})
            # A workflow outside the graph is data to the job that names it.
            self.assertEqual(reached["policy"], {WORKFLOWS + "cd.yml": None})
            self.assertEqual(readers["policy"], set())

    def test_scans_skip_a_file_deleted_from_the_working_tree(self):
        with tempfile.TemporaryDirectory(prefix="innoflow-ci-deleted-") as directory:
            root = Path(directory)
            for folder in ("kotlin", "scripts"):
                (root / folder).mkdir()
            for name in ("Kept.swift", "Gone.swift", "kotlin/Bridge.swift", "scripts/kept.sh", "scripts/gone.sh"):
                (root / name).write_text("// docs/GUIDE.md\n")
            subprocess.check_call(["git", "-C", directory, "init", "-q"])
            subprocess.check_call(["git", "-C", directory, "add", "--", "."])
            for name in ("Gone.swift", "scripts/gone.sh"):
                (root / name).unlink()
            (root / "New.swift").write_text("// docs/GUIDE.md\n")
            # The index still lists both, as it does until the deletion is staged.
            listed = subprocess.check_output(["git", "-C", directory, "ls-files", "--cached"], text=True).split()
            self.assertTrue({"Gone.swift", "scripts/gone.sh"} < set(listed))
            self.assertEqual(swift_files(root), ["Kept.swift", "New.swift"])
            self.assertEqual(candidates(root), ["scripts/gone.sh", "scripts/kept.sh"])
            self.assertEqual(named_by(self.MARKDOWN, candidates(root), root), {"scripts/kept.sh"})
            named, texts = run_graph(candidates(root), root)
            self.assertEqual((set(named), set(texts)), ({"scripts/kept.sh"}, {"scripts/kept.sh"}))


if __name__ == "__main__":
    unittest.main()
