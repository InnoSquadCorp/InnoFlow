#!/usr/bin/env python3
"""Rerun jobs that GitHub never gave a hosted runner, a bounded number of times.

When hosted macOS runners run short, GitHub cancels a queued job before any
step runs and annotates it with CAPACITY. That says nothing about the change,
yet the run fails, and nothing reran it on its own: in December 2026 a pull
request validation needed up to five attempts, and main CI stayed red for a
week. This background job reruns the failed jobs of the newest run of a
covered workflow when every job that did not succeed lost its runner that way,
or is an aggregate gate whose own reason blames only them, until the run has had
MAX_ATTEMPT attempts. The jobs of the new attempt still decide every check: a
lost job runs again, it is never waived. docs/CI_GATES.md, "Capacity reruns".
"""
from datetime import datetime, timedelta, timezone
import importlib.util
import json
import os
from pathlib import Path
import re
import sys
import time

# The exact annotation GitHub attaches when no hosted runner took a queued job.
CAPACITY = "The job was not acquired by Runner of type hosted even after multiple attempts"
JOB = "capacity-rerun"
WORKFLOW = ".github/workflows/ci-capacity-rerun.yml"
# Every attempt of a run counts, its first and a person's reruns included. In
# December 2026 a validation needed up to five attempts while a shortage lasted,
# and a lost job waited from a quarter of an hour to seven hours before GitHub
# cancelled it, so eight attempts keep a run trying for hours. Then a person decides.
MAX_ATTEMPT = 8
# How far back a scan looks for the newest run of each queue. A completion
# notification covers a run of any age; the scan only catches what one missed.
SCAN_DAYS = 3
CI = ".github/workflows/ci.yml"
MINIMUM = ".github/workflows/swift-6-2.yml"
# Release runs are evidence or publication that only a person starts, so none is
# rerun here. While one waits for or holds a runner, no rerun competes with it;
# its completion wakes this job for the reruns it deferred.
RELEASES = (".github/workflows/release-preflight.yml", ".github/workflows/release-evidence.yml",
            ".github/workflows/cd.yml")
CREATED = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
# ci-policy.py gives a gate's rejection as an error annotation with this title
# whose message is the reason. A gate that compares job results names the first
# job whose result is not the expected one: a job GitHub never gave a runner
# reports 'abandoned' to the jobs that need it, a cancelled job 'cancelled', and
# a gate that failed 'failure'. Every other reason, a stale or unverifiable proof
# among them, says something a rerun cannot change.
REJECTED = "CI policy rejected"
BLAME = re.compile(r"([a-z][a-z0-9-]*): expected success, got '(abandoned|cancelled|failure)'")
LOST_RESULTS = ("abandoned", "cancelled")
# GitHub counts a list apart from the page it returns, and while runs start and
# end, as they do around the completion that wakes this job, the two can
# disagree: the shared pager then rejects the read as truncated. That refused
# two reruns that were due (2026-12-26 23:41Z, 2026-12-27 06:02Z), and a refused
# notification waits for a scan that GitHub may never start, so such a read is
# sent again after each pause, at most COUNT_RETRY_BUDGET times in one run.
TRUNCATED = "truncated API pages"
COUNT_PAUSES = (5, 15)
COUNT_RETRY_BUDGET = 4


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


P = load("merge_policy", "dependabot-merge-policy.py")
METADATA = load("ci_metadata_policy", "ci-metadata-policy.py")
VERIFIER = load("verify_ci_metadata", "verify-ci-metadata.py")
# Each covered workflow with its aggregate gates, which only report the results
# of its other jobs: such a gate fails whenever one of those jobs was lost.
COVERED = {CI: METADATA.GATES, MINIMUM: {}}
# The run-name of the CI dispatch that verifies a Dependabot merge. ci.yml derives
# it and the run's concurrency group (`…-dependabot-<N>`) from the same input.
RECOVERY = re.compile(re.escape(P.PREFIX) + r"([1-9][0-9]*)")


def trusted(environment):
    P.require(environment.get("GITHUB_REPOSITORY") == P.REPOSITORY and
              environment.get("GITHUB_REF") == "refs/heads/main" and
              environment.get("GITHUB_WORKFLOW_REF") == f"{P.REPOSITORY}/{WORKFLOW}@refs/heads/main" and
              environment.get("GITHUB_JOB") == JOB and
              environment.get("GITHUB_EVENT_NAME") in {"workflow_run", "schedule", "workflow_dispatch"},
              "capacity rerun requires its trusted background job on main")


def notification(environment):
    """The id of the run whose completion woke this job."""
    with open(environment["GITHUB_EVENT_PATH"], encoding="utf-8") as handle:
        event = json.load(handle)
    run = event.get("workflow_run") if isinstance(event, dict) else None
    run_id = run.get("id") if isinstance(run, dict) else None
    P.require(type(run_id) is int and run_id > 0, "notification without a run id")
    return run_id


def repository(api):
    repo = api.get(P.route(""))
    P.require(repo.get("full_name") == P.REPOSITORY and type(repo.get("id")) is int, "wrong repository")
    return repo["id"]


def queue(path, run, repo_id):
    """The concurrency queue of a run this job may rerun, or None.

    A rerun joins its run's queue again, where ci.yml cancels every other run and
    swift-6-2.yml replaces the one that waits, so only the newest run of a queue
    is rerun. The queues follow the workflows' concurrency groups: the push and
    dispatch runs of a workflow on main share one, and the CI dispatch that
    verifies a Dependabot merge has its own, which no other main run replaces.
    """
    if ((run.get("repository") or {}).get("id") != repo_id or
            (run.get("head_repository") or {}).get("id") != repo_id):
        return None
    if path == CI and run.get("event") == "pull_request":
        bound = VERIFIER.TITLE.fullmatch(str(run.get("display_title", "")))
        return f"pr:{bound[1]}" if bound and bound[2] == run.get("head_sha") else None
    if run.get("event") in {"push", "workflow_dispatch"} and run.get("head_branch") == "main":
        recovery = RECOVERY.fullmatch(str(run.get("display_title", "")))
        if path == CI and run.get("event") == "workflow_dispatch" and recovery:
            return f"dependabot:{recovery[1]}"
        return "main"
    return None


def newest(api, path, repo_id, since):
    """The newest run of each queue among the runs created at or after `since`."""
    P.require(bool(CREATED.fullmatch(since)), "invalid run creation time")
    runs = api.pages(P.route(f"actions/workflows/{Path(path).name}/runs?created=%3E%3D{since}"), "workflow_runs")
    found = {}
    for run in runs:
        P.require(type(run.get("id")) is int and run["id"] > 0 and
                  type(run.get("run_number")) is int and run["run_number"] > 0, "invalid run ordering")
        key = queue(path, run, repo_id)
        if key is not None and (key not in found or run["run_number"] > found[key]["run_number"]):
            found[key] = run
    return found


def candidates(api, repo_id, notified, now):
    """(workflow path, run id) to consider: the notified run, or the newest failed run of each queue."""
    if notified is not None:
        run = api.get(P.route(f"actions/runs/{notified}"))
        P.require(run.get("id") == notified, "notified run identity changed")
        if run.get("path") in COVERED:
            return [(run["path"], notified)]
        # A release run ended, so reruns deferred while it ran may proceed.
        P.require(run.get("path") in RELEASES, "notification from a workflow this job does not follow")
    since = (now - timedelta(days=SCAN_DAYS)).strftime("%Y-%m-%dT%H:%M:%SZ")
    found = []
    for path in COVERED:
        for key, run in sorted(newest(api, path, repo_id, since).items()):
            if run.get("status") == "completed" and run.get("conclusion") in {"failure", "cancelled"}:
                found.append((path, run["id"]))
    return found


def current(api, path, run, key, repo_id):
    """Why `run` is no longer the run to rerun, or None."""
    latest = newest(api, path, repo_id, run["created_at"]).get(key)
    if latest is None or latest["id"] != run["id"]:
        return "a newer run of its queue supersedes it"
    if key.startswith("pr:"):
        number = int(key[3:])
        pr = api.get(P.route(f"pulls/{number}"))
        base, head = pr.get("base") or {}, pr.get("head") or {}
        if not (pr.get("number") == number and pr.get("state") == "open" and base.get("ref") == "main" and
                (base.get("repo") or {}).get("id") == repo_id and (head.get("repo") or {}).get("id") == repo_id and
                head.get("sha") == run["head_sha"]):
            return f"PR {number} no longer awaits this head into main"
    elif path == CI:
        tip = api.get(P.route("git/ref/heads/main"))
        if (tip.get("object") or {}).get("sha") != run["head_sha"]:
            return "main has moved on"
    return None


def unacquired(job):
    """A job cancelled before any runner took it or any step ran."""
    return (job.get("status") == "completed" and job.get("conclusion") == "cancelled" and
            job.get("runner_id") in {None, 0} and not job.get("runner_name") and job.get("steps") == [])


def aggregate_failure(gates, job):
    """An aggregate gate whose own aggregation step, and nothing else, failed."""
    name = job.get("name")
    steps = job.get("steps")
    if name not in gates or not isinstance(steps, list):
        return False
    normal = [s for s in steps if s.get("name") == gates[name]]
    return (job.get("status") == "completed" and job.get("conclusion") == "failure" and
            len(normal) == 1 and normal[0].get("conclusion") == "failure" and
            all(s is normal[0] or (s.get("status") == "completed" and s.get("conclusion") in {"success", "skipped"})
                for s in steps))


def failure_annotations(api, job):
    """The failure annotations of a job's check run."""
    url = job.get("check_run_url", "")
    prefix = f"https://api.github.com/repos/{P.REPOSITORY}/check-runs/"
    P.require(isinstance(url, str) and url.startswith(prefix) and re.fullmatch(r"[1-9][0-9]*", url[len(prefix):]),
              "missing job/check association")
    return [a for a in api.pages(P.route(f"check-runs/{url[len(prefix):]}/annotations"))
            if a.get("annotation_level") == "failure"]


def capacity_annotated(api, job):
    """GitHub's capacity annotation is the job's only failure annotation."""
    failures = failure_annotations(api, job)
    return bool(failures) and all(a.get("message") == CAPACITY for a in failures)


def gate_reason(api, job):
    """The one reason ci-policy.py gave for a failed gate, or None."""
    reasons = [a.get("message") for a in failure_annotations(api, job) if a.get("title") == REJECTED]
    return reasons[0] if len(reasons) == 1 and isinstance(reasons[0], str) else None


def unexplained(api, gates):
    """Why one of these failed gates did not fail only because of lost jobs, or None.

    By now every other job that did not succeed lost its runner, so a gate that
    blames an 'abandoned' or 'cancelled' job blames a lost one, and a gate that
    blames a 'failure' blames another failed gate: that one must then blame a
    lost job. Any other reason keeps the run's verdict, and so does a gate that
    gives none, as every gate did before ci-policy.py annotated its reason.
    """
    blames = []
    for job in gates:
        reason = gate_reason(api, job)
        blames.append((job.get("name"), reason, BLAME.fullmatch(reason) if reason is not None else None))
    lost = [match is not None and match[2] in LOST_RESULTS for _, _, match in blames]
    # A gate that blames another gate's failure is reported after the gates it can blame.
    order = sorted(range(len(blames)), key=lambda index: blames[index][2] is not None and blames[index][2][2] == "failure")
    for index in order:
        name, reason, match = blames[index]
        others = lost[:index] + lost[index + 1:]
        if lost[index] or (match is not None and match[2] == "failure" and others and all(others)):
            continue
        if reason is None:
            return f"gate {name!r} gave no reason"
        # The reason is the run's own text: one bounded line in the log.
        return f"gate {name!r} failed for another reason: {reason[:200]!r}"
    return None


def lost_only(api, gates, jobs):
    """Why these jobs are not only jobs that lost their runner, or None when they are.

    An attempt cancelled while it waited for its concurrency group has no jobs;
    it lost nothing, so it is left alone like any other run without a lost job.
    """
    lost, failed = [], []
    for job in jobs:
        if job.get("status") == "completed" and job.get("conclusion") in {"success", "skipped"}:
            continue
        if aggregate_failure(gates, job):
            failed.append(job)
            continue
        # A failure, a timeout, or a job a runner took is the run's own verdict.
        if not unacquired(job):
            return f"job {job.get('name')!r} ended {job.get('conclusion')!r}"
        lost.append(job)
    if not lost:
        return "no job lost its runner"
    # Each annotation read is one request, so it happens only when nothing else decides.
    for job in lost:
        if not capacity_annotated(api, job):
            return f"job {job.get('name')!r} was cancelled for another reason"
    return unexplained(api, failed)


def plan(api, path, run_id, repo_id):
    """(label, target, reason): the rerun run `run_id` awaits, or why it awaits none."""
    run = api.get(P.route(f"actions/runs/{run_id}"))
    workflow = api.get(P.route("actions/workflows/" + Path(path).name))
    P.require(workflow.get("path") == path and workflow.get("state") == "active" and type(workflow.get("id")) is int,
              f"{path}: wrong or inactive workflow")
    P.require(run.get("id") == run_id and run.get("workflow_id") == workflow["id"] and run.get("path") == path and
              type(run.get("run_attempt")) is int and run["run_attempt"] >= 1 and
              bool(P.SHA.fullmatch(str(run.get("head_sha")))) and bool(CREATED.fullmatch(str(run.get("created_at")))),
              "unverifiable run identity")
    key = queue(path, run, repo_id)
    label = f"{Path(path).name} run {run_id} ({key or 'not followed'}) attempt {run['run_attempt']}"
    if key is None:
        return label, None, "neither a pull request validation of this repository nor a run on main"
    if not (run.get("status") == "completed" and run.get("conclusion") in {"failure", "cancelled"}):
        return label, None, "did not fail"
    if run["run_attempt"] >= MAX_ATTEMPT:
        return label, None, f"reached the bound of {MAX_ATTEMPT} attempts; a person decides"
    reason = current(api, path, run, key, repo_id)
    if reason is None:
        jobs = api.pages(P.route(f"actions/runs/{run_id}/attempts/{run['run_attempt']}/jobs"), "jobs")
        reason = lost_only(api, COVERED[path], jobs)
    if reason is not None:
        return label, None, reason
    return label, dict(path=path, run=run_id, attempt=run["run_attempt"], head=run["head_sha"], queue=key), None


def release_holding(api):
    """A release run that waits for or holds a runner, or None.

    Each release workflow's own lists are read: they change only when one of its
    runs starts or ends, while the repository's lists change with every run.
    """
    for path in RELEASES:
        for status in ("queued", "in_progress"):
            for run in api.pages(P.route(f"actions/workflows/{Path(path).name}/runs?status={status}"), "workflow_runs"):
                return run
    return None


class Recounting:
    """The API client, reading a list again when its count and its pages disagree.

    `paused` counts the pauses so far, so a caller can tell that time passed while
    it read: one before each list read again here, and one before each GET that
    the shared client sends again after a server error. Each spends one of its
    client's `retries_left`.
    """

    def __init__(self, api):
        self.api = api
        self.retries_left = COUNT_RETRY_BUDGET
        self.resend_budget = api.retries_left

    @property
    def paused(self):
        return COUNT_RETRY_BUDGET - self.retries_left + self.resend_budget - self.api.retries_left

    def get(self, path):
        return self.api.get(path)

    def mutate(self, method, path, payload):
        return self.api.mutate(method, path, payload)

    def pages(self, path, key=None):
        pauses = iter(COUNT_PAUSES)
        while True:
            try:
                return self.api.pages(path, key)
            except P.Rejected as error:
                if error.args != (TRUNCATED,):
                    raise
                pause = next(pauses, None) if self.retries_left > 0 else None
                if pause is None:
                    # Name the list, so that a refusal says which read disagreed.
                    raise P.Rejected(f"{TRUNCATED}: {path}") from error
                self.retries_left -= 1
                print(f"GitHub API {path}: {TRUNCATED}; reading it again in {pause}s", file=sys.stderr)
                time.sleep(pause)


class Deferred(Exception):
    """A release run waits for or holds a runner, so no rerun competes with it now."""


def request(api, label, target, repo_id):
    """POST one failed-job rerun once the run is still the one to rerun; never repeat it."""
    # A pause among these reads lets a newer run of the queue start, which a rerun
    # of this one would cancel, so they are all made again until a round has no
    # pause. The pauses of one run of the job are bounded, and so is this loop.
    while True:
        paused = api.paused
        run = api.get(P.route(f"actions/runs/{target['run']}"))
        if not (run.get("id") == target["run"] and run.get("run_attempt") == target["attempt"] and
                run.get("status") == "completed" and run.get("conclusion") in {"failure", "cancelled"} and
                run.get("head_sha") == target["head"]):
            return label + ": changed meanwhile; left alone"
        reason = current(api, target["path"], run, target["queue"], repo_id)
        if reason is not None:
            return label + ": " + reason
        # Release runs are read last, right before the request: one that started while
        # earlier runs were handled defers this one. One that starts after this read
        # can still meet the rerun.
        holder = release_holding(api)
        if holder is not None:
            raise Deferred(holder)
        if api.paused == paused:
            break
    try:
        api.mutate("POST", P.route(f"actions/runs/{target['run']}/rerun-failed-jobs"), {})
    except Exception as error:
        # A lost reply is not permission to POST again; read the attempt back.
        print(f"{label}: rerun request raised {type(error).__name__}: {error}", file=sys.stderr)
    for index in range(4):
        live = api.get(P.route(f"actions/runs/{target['run']}"))
        attempt = live.get("run_attempt")
        if type(attempt) is int and attempt > target["attempt"]:
            P.require(live.get("id") == target["run"] and attempt == target["attempt"] + 1 and
                      live.get("head_sha") == target["head"], "rerun run identity changed")
            return f"{label}: failed jobs rerun as attempt {attempt}; its jobs decide the checks"
        if index < 3:
            time.sleep(2)
    raise P.Rejected(label + ": rerun outcome unconfirmed; no automatic retry")


def main():
    try:
        trusted(os.environ)
        notified = notification(os.environ) if os.environ["GITHUB_EVENT_NAME"] == "workflow_run" else None
        api = Recounting(P.GitHub())
    except (KeyError, TypeError, ValueError, OSError) as error:
        print("Capacity rerun rejected: " + str(error), file=sys.stderr)
        return 1
    status, plans = 0, []
    try:
        repo_id = repository(api)
        for path, run_id in candidates(api, repo_id, notified, datetime.now(timezone.utc)):
            try:
                label, target, reason = plan(api, path, run_id, repo_id)
            except (KeyError, TypeError, ValueError, OSError) as error:
                # Evidence that cannot be read leaves the failed checks in place; other runs proceed.
                print(f"{Path(path).name} run {run_id}: no capacity rerun: {error}", file=sys.stderr)
                status = 1
                continue
            if target is None:
                print(f"{label}: {reason}")
            else:
                plans.append((label, target))
    except (KeyError, TypeError, ValueError, OSError) as error:
        print("Capacity rerun stopped: " + str(error), file=sys.stderr)
        return 1
    holder = None
    for label, target in plans:
        if holder is None:
            try:
                print(request(api, label, target, repo_id))
                continue
            except Deferred as deferred:
                # The rest waits too; the release run's completion starts a scan.
                holder = deferred.args[0]
            except (KeyError, TypeError, ValueError, OSError) as error:
                print(f"{label}: no capacity rerun: {error}", file=sys.stderr)
                status = 1
                continue
        print(f"{label}: deferred while release run {holder.get('id')} of {holder.get('path')} "
              "waits for or holds a runner")
    return status


if __name__ == "__main__":
    sys.exit(main())
