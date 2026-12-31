#!/usr/bin/env python3
"""Plan InnoFlow CI from exact Git changes and reject incomplete results (stdlib only)."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys

spec = importlib.util.spec_from_file_location("ci_prose_impact", Path(__file__).with_name("ci_prose_impact.py"))
prose = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prose)

JOBS = (
    "policy", "docs-required", "documentation", "coverage", "lint", "tests", "release-tests",
    "api-compatibility", "thread-sanitizer", "sample-tests", "package-builds",
    "focused-runtime-tests", "principle-gates", "sample-package-builds",
    "sample-build", "address-sanitizer", "sample-ui-tests", "swift-syntax-compatibility",
)
SHA = re.compile(r"[0-9a-f]{40}")
PR_ACTIONS = {"opened", "synchronize", "reopened", "labeled", "unlabeled", "edited"}
# These are the original execution dependencies, not a replacement test matrix.
DEPENDENCIES = {
    "tests": {"lint"}, "release-tests": {"lint"}, "api-compatibility": {"lint"},
    "thread-sanitizer": {"lint"}, "sample-tests": {"lint"},
    "package-builds": {"lint"}, "focused-runtime-tests": {"lint"},
    "principle-gates": {"lint", "coverage"}, "sample-package-builds": {"sample-tests"},
    "sample-build": {"lint"}, "address-sanitizer": {"lint"},
    "sample-ui-tests": {"sample-build"}, "swift-syntax-compatibility": {"lint"},
}
WORKFLOW_IMPACT = {
    "ci.yml": set(JOBS),
    "coverage.yml": {"coverage"},
    "docs.yml": {"lint", "documentation"},
    "docs-publish.yml": {"lint", "documentation"},
    "asan.yml": {"address-sanitizer"},
    "cd.yml": set(JOBS),
    "release-evidence.yml": set(JOBS),
    "release-preflight.yml": set(JOBS),
    "dependabot-auto-merge.yml": set(),
    "dependabot-review-notice.yml": set(),
    "dependabot-ready.yml": set(),
    "dependabot-rebase.yml": set(),
    "ci-capacity-rerun.yml": set(),
    # No job of this graph calls or reads the workflows below. The policy job,
    # which every plan runs, holds all workflows to the linter, the action pins,
    # the job timeouts, the shell checks, the efficiency contract and the
    # macro-operations flags. scripts/tests/test_ci_policy.py rejects an entry
    # here for a workflow that ci.yml or one of its reusable workflows names.
    "merged-pr-cleanup.yml": set(),
    "swift-6-2.yml": set(),
    "benchmark-trend.yml": set(),
    "contract-fixture-measurement.yml": set(),
    "runtime-provisioning-probe.yml": set(),
    "ci-multiplatform.yml": set(),
    "release-kotlin.yml": set(),
    "release-typescript.yml": set(),
}
# Multiplatform CI (ci-multiplatform.yml) builds and tests the Kotlin and
# TypeScript packages for every pull request, and no job of this graph reads
# them or the tools below. Their Markdown stays with the other documentation.
# scripts/tests/test_ci_policy.py rejects a reader outside these tools.
MULTIPLATFORM_ROOTS = ("kotlin/", "typescript/")
MULTIPLATFORM_TOOLS = {
    "scripts/check-android-api-selftest.py", "scripts/check-android-restoration.py",
    "scripts/check-android-restoration-selftest.py", "scripts/check-ksp-fixtures.py",
    "scripts/check-multiplatform-ci.py", "scripts/check-multiplatform-contract.sh",
    "scripts/test-multiplatform.sh",
}
# CI automation that no selectable job of this graph runs: the coordinators main
# starts for workflow_run, schedule and pull_request_target events, and the
# checks that only the policy job, CI Plan and the two aggregates run. The
# policy job, which every plan selects, runs each of these checks and every
# test in scripts/tests. The planner itself (this file, ci_prose_impact.py,
# main-ci-reuse-policy.py, ci-metadata-policy.py) is not listed and keeps the
# full graph. scripts/tests/test_ci_policy.py pins the files that name a tool.
AUTOMATION_TOOLS = {
    "scripts/check-public-operations.py", "scripts/tests/test_public_operations.py",
    "scripts/check-ci-workflows.py", "scripts/tests/test_ci_workflow_lint.py",
    "scripts/dependabot-merge-policy.py", "scripts/tests/test_dependabot_merge_policy.py",
    "scripts/dependabot-ready-policy.py", "scripts/tests/test_dependabot_ready_policy.py",
    "scripts/dependabot-arm-policy.py", "scripts/tests/test_dependabot_arm_policy.py",
    "scripts/dependabot-rebase.py", "scripts/tests/test_dependabot_rebase.py",
    "scripts/tests/test_dependabot_policy_alignment.py", "scripts/tests/fixtures/dependabot-full-ci.json",
    "scripts/ci-capacity-rerun.py", "scripts/tests/test_ci_capacity_rerun.py",
    "scripts/tests/fixtures/rerun-failed-jobs-api.json",
    "scripts/publish-docs.py", "scripts/tests/test_publish_docs.py",
    "scripts/ci-metadata-rerun.py", "scripts/tests/test_ci_metadata_rerun.py",
    "scripts/verify-ci-metadata.py", "scripts/tests/test_verify_ci_metadata.py",
    "scripts/metadata_wait.py", "scripts/tests/test_metadata_wait.py",
    "scripts/merged_pr_cleanup.py", "scripts/merged_pr_cleanup_plan.py", "scripts/ci-cleanup-workflows.json",
    "scripts/tests/test_merged_pr_cleanup_executor.py", "scripts/tests/test_merged_pr_cleanup_plan.py",
}
# The policy job runs the efficiency contract, and so do the static principles.
PRINCIPLE_TOOLS = {"scripts/check-ci-efficiency.rb", "scripts/check-ci-efficiency-selftest.sh"}
# Markdown outside the source trees is read by the policy job (links, parity,
# policy text), by lint (fence syntax, the fence ledger, copyable examples) and
# by the static principles (contract text, release sync). DocC stays with it as
# for proven prose. No build, test, sanitizer, simulator or API job reads it:
# scripts/tests/test_ci_policy.py pins the scripts and the Swift files that
# name a Markdown file, and that no other job reaches one of those scripts.
MARKDOWN_READERS = {"lint", "documentation", "principle-gates"}
DOC_TOOLS = {
    "Tools/generate-docc.sh", "scripts/check-doc-contract.sh",
    "scripts/check-doc-copyable-examples.rb", "scripts/check-doc-parity.sh",
    "scripts/check-doc-swift-syntax.rb", "scripts/doc-example-contexts.rb",
    "scripts/inventory-doc-swift-blocks.rb", "scripts/inventory-doc-swift-blocks-selftest.rb",
    "scripts/report-doc-fence-review.rb", "scripts/report-doc-fence-review-selftest.rb",
}
DOC_CONTRACTS = {
    "docs/contracts/doc-swift-syntax-exceptions.json",
    "docs/contracts/doc-swift-fence-review.tsv", "docs/contracts/doc-parity.json",
}


def reuse_policy():
    spec = importlib.util.spec_from_file_location("main_ci_reuse_policy", Path(__file__).with_name("main-ci-reuse-policy.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def reused_jobs(plan, proof):
    reuse = reuse_policy()
    reuse.validate_proof(proof)
    if not proof:
        return set()
    if plan["lane"] != "full" or plan["jobs"] != {job: True for job in JOBS}:
        raise ValueError("reuse must preserve every full logical requirement")
    return set(reuse.REUSED_JOBS)


def path_impact(path):
    if not isinstance(path, str) or not path or any(ord(c) < 32 or ord(c) == 127 for c in path):
        raise ValueError("invalid changed path")
    if path.startswith("/") or any(p in ("..", ".", "") for p in path.split("/")) or "\\" in path:
        raise ValueError("changed path must be a repository-relative POSIX path")
    # A source-tree README/DocC file can change generated APIs or executable
    # examples. Deliberately check source prefixes before documentation suffixes.
    if path.startswith(("Sources/", "Tests/", "Examples/", "Plugins/", "Repro/")):
        return set(JOBS), "source/macro/test/example (all InnoFlow gates)"
    if path in ("Package.swift", "Package.resolved", ".swift-format") or path.startswith(".github/actions/"):
        return set(JOBS), "shared package/toolchain"
    if path.startswith(".github/workflows/"):
        name = path.removeprefix(".github/workflows/")
        if name in WORKFLOW_IMPACT:
            return set(WORKFLOW_IMPACT[name]), "workflow:" + name
        return set(JOBS), "unknown workflow (full fallback)"
    if path in MULTIPLATFORM_TOOLS or (
            path.startswith(MULTIPLATFORM_ROOTS) and not path.endswith((".md", ".mdx"))):
        return set(), "multiplatform package/tooling (Multiplatform CI)"
    if path in AUTOMATION_TOOLS:
        return set(), "CI automation (policy job and coordinators)"
    if path in PRINCIPLE_TOOLS:
        return {"principle-gates"}, "CI efficiency contract (policy job and static principles)"
    if path == ".spi.yml" or path in DOC_TOOLS or path in DOC_CONTRACTS:
        return {"lint", "documentation"}, "documentation tooling/contract"
    # Other contracts include coverage floors, runtime inventory and release
    # policy; never mistake those for prose merely because they live in docs/.
    if path.startswith("docs/contracts/"):
        return set(JOBS), "shared verification contract"
    if path.startswith(".github/ISSUE_TEMPLATE/") or path in (
            ".github/dependabot.yml", ".github/PULL_REQUEST_TEMPLATE.md", ".github/FUNDING.yml", "LICENSE",
            ".coderabbit.yaml"):
        return set(), "public operations"
    if path.endswith(".md"):
        return set(MARKDOWN_READERS), "documentation (consumer contracts and static principles)"
    if path.startswith("docs/") and path.endswith((".png", ".jpg", ".svg")):
        return {"lint", "documentation"}, "documentation asset"
    return set(JOBS), "unknown/shared path (full fallback)"


def with_dependencies(selected):
    selected = set(selected) | {"policy", "docs-required"}
    while True:
        expanded = selected | set().union(*(DEPENDENCIES.get(job, set()) for job in selected))
        if expanded == selected:
            return selected
        selected = expanded


def changed_paths(root, base, head):
    if not SHA.fullmatch(base or "") or not SHA.fullmatch(head or ""):
        raise ValueError("diff anchors must be exact lowercase commit SHAs")
    raw = subprocess.check_output([
        "git", "-C", str(root), "diff", "--name-status", "-z", "--find-renames", base + "..." + head,
    ])
    if not raw:
        return []
    tokens = raw.decode("utf-8", errors="strict").split("\x00")
    if tokens.pop() != "":
        raise ValueError("truncated Git changed-file stream")
    paths = []
    index = 0
    while index < len(tokens):
        status = tokens[index]
        index += 1
        if not re.fullmatch(r"(?:[ADMT]|[RC][0-9]{1,3})", status):
            raise ValueError("unknown or unresolved Git file status")
        if status[0] in "RC" and int(status[1:]) > 100:
            raise ValueError("invalid Git similarity score")
        count = 2 if status[0] in "RC" else 1
        if len(tokens) - index < count:
            raise ValueError("missing changed-file path")
        # Both sides of a rename/copy and deleted files remain relevant even
        # when the old name no longer exists in the checkout.
        for path in tokens[index:index + count]:
            path_impact(path)
            paths.append(path)
        index += count
    return paths


def make_plan(event_name, event, paths, prose_proof=None):
    if not isinstance(event, dict) or not isinstance(paths, list):
        raise ValueError("event and changed paths have invalid types")
    lane = "full"
    requested = []
    if event_name == "pull_request":
        pr = event.get("pull_request")
        if event.get("action") not in PR_ACTIONS or not isinstance(pr, dict):
            raise ValueError("unsupported PR event")
        labels = pr.get("labels")
        user = pr.get("user")
        if not isinstance(labels, list) or any(not isinstance(x, dict) or not isinstance(x.get("name"), str) for x in labels):
            raise ValueError("missing or malformed PR labels")
        if not isinstance(user, dict) or not isinstance(user.get("login"), str) or not user["login"]:
            raise ValueError("missing or malformed PR author")
        if event["action"] == "edited" and not event.get("changes", {}).get("base"):
            raise ValueError("metadata-only edit must not create a validation plan")
        names = {label["name"].lower() for label in labels}
        lane = "release-validation" if user["login"] == "dependabot[bot]" or "release-validation" in names else "fast"
        if "run-asan" in names:
            requested = ["address-sanitizer"]
    elif event_name == "push":
        repository = event.get("repository", {})
        if not isinstance(repository, dict):
            raise ValueError("malformed repository metadata")
        default = repository.get("default_branch", "main")
        if not isinstance(default, str) or not default:
            raise ValueError("malformed default branch")
        if event.get("ref") not in {"refs/heads/main", "refs/heads/develop", "refs/heads/" + default}:
            raise ValueError("CI push must target main/develop/default branch")
    elif event_name == "merge_group":
        if event.get("action") != "checks_requested":
            raise ValueError("unsupported merge queue event")
    elif event_name != "workflow_dispatch":
        raise ValueError("unsupported CI event")
    selected = set(requested)
    changes = []
    for path in paths:
        impact, reason = path_impact(path)
        selected.update(impact)
        changes.append({"path": path, "reason": reason})
    selected = with_dependencies(selected)
    # Empty or unavailable evidence cannot justify skipping a validation gate.
    if lane != "fast" or not paths:
        selected = set(JOBS)
    plan = {"schema": 1, "lane": lane, "requested": requested,
            "jobs": {job: job in selected for job in JOBS}, "changes": changes}
    if lane == "fast" and prose_proof:
        prose.validate(prose_proof, paths)
        pr = event["pull_request"]
        if prose_proof["base"] != pr["base"]["sha"] or prose_proof["head"] != pr["head"]["sha"]:
            raise ValueError("prose proof is not for the current PR base/head")
        selected = with_dependencies({"lint", "documentation"} | set(requested))
        plan["jobs"] = {job: job in selected for job in JOBS}
        plan["prose"] = prose_proof
    return plan


def validate_plan(plan):
    fields = {"schema", "lane", "requested", "jobs", "changes"}
    if not isinstance(plan, dict) or set(plan) not in (fields, fields | {"prose"}):
        raise ValueError("missing or unknown plan fields")
    if type(plan["schema"]) is not int or plan["schema"] != 1 or plan["lane"] not in ("fast", "full", "release-validation"):
        raise ValueError("unsupported plan schema/lane")
    if not isinstance(plan["jobs"], dict) or set(plan["jobs"]) != set(JOBS) or any(type(v) is not bool for v in plan["jobs"].values()):
        raise ValueError("plan must declare every job with a boolean")
    if plan["requested"] not in ([], ["address-sanitizer"]):
        raise ValueError("invalid explicitly requested checks")
    if not isinstance(plan["changes"], list):
        raise ValueError("invalid change evidence")
    selected = set(plan["requested"])
    for change in plan["changes"]:
        if not isinstance(change, dict) or set(change) != {"path", "reason"}:
            raise ValueError("invalid change record")
        impact, reason = path_impact(change["path"])
        if change["reason"] != reason:
            raise ValueError("invalid changed-path requirement")
        selected.update(impact)
    expected = with_dependencies(selected)
    if plan["lane"] != "fast" or not plan["changes"]:
        expected = set(JOBS)
    if "prose" in plan:
        if plan["lane"] != "fast":
            raise ValueError("prose skips apply only to fast PR validation")
        prose.validate(plan["prose"], [change["path"] for change in plan["changes"]])
        expected = with_dependencies({"lint", "documentation"} | set(plan["requested"]))
    if plan["jobs"] != {job: job in expected for job in JOBS}:
        raise ValueError("plan does not match required changed-path and dependency selection")


def evaluate(plan, needs, proof=None):
    validate_plan(plan)
    reused = reused_jobs(plan, proof or {})
    if not isinstance(needs, dict) or set(needs) != set(JOBS) | {"ci-plan"}:
        raise ValueError("missing or unexpected CI result")
    for job, selected in {"ci-plan": True, **plan["jobs"]}.items():
        result = needs[job].get("result") if isinstance(needs[job], dict) else None
        expected = "success" if selected and job not in reused else "skipped"
        if result != expected:
            raise ValueError(f"{job}: expected {expected}, got {result!r}")


def evaluate_documentation(plan, needs):
    validate_plan(plan)
    if not isinstance(needs, dict) or set(needs) != {"ci-plan", "documentation"}:
        raise ValueError("missing or unexpected documentation result")
    for job, active in {"ci-plan": True, "documentation": plan["jobs"]["documentation"]}.items():
        result = needs[job].get("result") if isinstance(needs[job], dict) else None
        expected = "success" if active else "skipped"
        if result != expected:
            raise ValueError(f"{job}: expected {expected}, got {result!r}")


def require_ci_plan(needs):
    """Reject a gate whose CI Plan did not succeed before reading CI Plan's outputs.

    The plan and the reuse proof are CI Plan's outputs, empty when the job never
    ran, as when it lost its runner. The rejection then names the job, as
    `evaluate` and `evaluate_documentation` do, rather than the empty JSON, so
    the capacity rerun (scripts/ci-capacity-rerun.py) can tell whom it blames.
    """
    job = needs.get("ci-plan") if isinstance(needs, dict) else None
    result = job.get("result") if isinstance(job, dict) else None
    if result != "success":
        raise ValueError(f"ci-plan: expected success, got {result!r}")


def load_json(raw):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("duplicate JSON key: " + key)
            result[key] = value
        return result
    return json.loads(raw, object_pairs_hook=unique)


# A rejection is printed to standard error and also given as an error annotation
# with this title, because the API serves annotations while a log needs a
# download: the capacity rerun (scripts/ci-capacity-rerun.py) reruns a failed
# gate only when this reason blames a job that never got a runner.
REJECTED = "CI policy rejected"


def rejection(error):
    """The workflow command that turns `error` into one error annotation."""
    message = str(error).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return f"::error title={REJECTED}::{message}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    plan_cmd = sub.add_parser("plan")
    plan_cmd.add_argument("--event", required=True, type=Path)
    plan_cmd.add_argument("--root", type=Path, default=Path("."))
    plan_cmd.add_argument("--output", type=Path, required=True)
    plan_cmd.add_argument("--reuse-proof-json", default=os.environ.get("CI_REUSE", "{}"))
    for name in ("evaluate", "evaluate-documentation"):
        evaluate_cmd = sub.add_parser(name)
        evaluate_cmd.add_argument("--root", type=Path, default=Path("."))
        evaluate_cmd.add_argument("--plan-json", default=os.environ.get("CI_PLAN", ""))
        evaluate_cmd.add_argument("--needs-json", default=os.environ.get("CI_NEEDS", ""))
        evaluate_cmd.add_argument("--reuse-proof-json", default=os.environ.get("CI_REUSE", "{}"))
    args = parser.parse_args()
    try:
        if args.command == "plan":
            event = load_json(args.event.read_text())
            event_name = os.environ["GITHUB_EVENT_NAME"]
            paths = []
            prose_proof = None
            if event_name == "pull_request":
                pr = event["pull_request"]
                paths = changed_paths(args.root, pr["base"]["sha"], pr["head"]["sha"])
                try:
                    prose_proof = prose.prove(args.root, pr["base"]["sha"], pr["head"]["sha"])
                    if prose_proof:
                        # Rename-aware plan paths and the conservative proof
                        # must cover identical evidence before any skip.
                        prose.validate(prose_proof, paths)
                except (ValueError, OSError, subprocess.CalledProcessError) as error:
                    prose_proof = None
                    print(f"Prose proof unavailable; retain full Markdown requirements: {error}", file=sys.stderr)
            plan = make_plan(event_name, event, paths, prose_proof)
            validate_plan(plan)
            proof = load_json(args.reuse_proof_json)
            reused = reused_jobs(plan, proof)
            if reused and (event_name != "push" or event.get("ref") != "refs/heads/main" or proof["main"] != event.get("after")):
                raise ValueError("reused proof is not for this main push")
            payload = json.dumps(plan, separators=(",", ":"))
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(payload + "\n")
            if "GITHUB_OUTPUT" in os.environ:
                with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
                    stream.write("plan=" + payload + "\n")
                    for job, selected in plan["jobs"].items():
                        stream.write(job + "=" + str(selected and job not in reused).lower() + "\n")
            print(json.dumps(plan, indent=2))
        elif args.command == "evaluate-documentation":
            needs = load_json(args.needs_json)
            require_ci_plan(needs)
            plan = load_json(args.plan_json)
            if "prose" in plan:
                event = load_json(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
                prose.revalidate(plan["prose"], args.root, os.environ["GITHUB_EVENT_NAME"], event)
            evaluate_documentation(plan, needs)
            print("Build Documentation: planned documentation requirement satisfied.")
        else:
            needs = load_json(args.needs_json)
            require_ci_plan(needs)
            proof = load_json(args.reuse_proof_json)
            reuse = reuse_policy()
            reuse.validate_proof(proof)
            if proof:
                event = load_json(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
                reuse.revalidate(proof, event, os.environ)
            plan = load_json(args.plan_json)
            if "prose" in plan:
                event = load_json(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
                prose.revalidate(plan["prose"], args.root, os.environ["GITHUB_EVENT_NAME"], event)
            evaluate(plan, needs, proof)
            print("CI Required: every logical contract has fresh success or revalidated exact-tree PR evidence; no unexplained skips.")
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        print(f"{REJECTED}: {error}", file=sys.stderr)
        print(rejection(error))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
