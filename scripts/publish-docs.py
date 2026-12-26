#!/usr/bin/env python3
"""Publish inert Pages artifacts after API-only origin and current-main checks.

Executed only from the default-branch workflow revision. Never downloads source
or artifact contents, and never changes repository/Pages settings. A release tag
must still point at current main: the single site must not roll back to old docs.

A source reaches the publisher as a workflow_run notification, or, on the schedule,
as the notification `select` reads from the runs API for a current main that Pages
does not serve. Both pass the same proof; only the deploy job may mutate. The proof
reads the run's latest attempt, and the artifact it publishes is the one the
documentation job of that attempt uploaded, in the attempt that job ran in.
"""
import json
import os
from pathlib import Path
import re
import sys
import time
import urllib.error
import urllib.request

REPOSITORY = "InnoSquadCorp/InnoFlow"
APP = 15368  # GitHub Actions, not an arbitrary check with the same display name.
BOT = {"login": "dependabot[bot]", "id": 49699333, "type": "Bot"}
SHA = re.compile(r"[0-9a-f]{40}")
TAG = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
RECOVERY = re.compile(r"CI / Dependabot merge #([1-9][0-9]*)")
# A run's `name` is its run-name whenever the workflow sets one (ci.yml does, per
# event), so it never identifies the source workflow. The workflow file path and
# workflow ID do, checked against the workflow the Actions API returns for that file.
CI_PATH, DOCS_PATH = ".github/workflows/ci.yml", ".github/workflows/docs.yml"
WORKFLOWS = {CI_PATH: "CI", DOCS_PATH: "Documentation"}
# CI Required runs this step for pull_request metadata events only, so every push
# and dispatch run reports it skipped next to the required, successful proof step.
METADATA_STEP = "Verify prior validation for metadata"
# What a workflow_run notification and the runs API must agree on about one run.
IDENTITY = ("id", "run_attempt", "workflow_id", "path", "name", "head_sha", "head_branch", "event", "check_suite_id")
# Newest successful source runs of one commit that a scheduled selection proves. It
# counts the older ones in its warning and never reads them.
CANDIDATES = 10
# What identifies one execution of a job in every attempt that reports it. An attempt reports
# each job it does not run again (`gh run rerun --failed`, an automatic rerun of jobs that lost
# their runner) as a new job, with its own ID, check run, `created_at` and that attempt's
# `run_attempt`, repeating the earlier execution: the same runner, times, conclusion and steps
# (CI run 48841260741 attempts 1-2 and 50959773427 attempts 1-5, read 2026-12-26). A job's
# `run_attempt` is therefore the attempt that reports it, not always the one it ran in.
EXECUTION = ("name", "status", "conclusion", "head_sha", "runner_id", "runner_name", "started_at", "completed_at", "steps")
# docs.yml keeps every Pages artifact this many days (`retention-days`). An expired artifact
# leaves the run's listing without a trace, so a refusal for a missing one names this.
ARTIFACT_RETENTION_DAYS = 7


class Rejected(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise Rejected(reason)


def route(suffix=""):
    return f"repos/{REPOSITORY}" + ("/" + suffix if suffix else "")


def positive(value):
    return type(value) is int and value > 0


class GitHub:
    def __init__(self):
        self.token = os.environ.get("GH_TOKEN")
        require(bool(self.token), "missing job token")

    def request(self, method, path, payload=None):
        require(path == route() or path.startswith(route() + "/"), "foreign API target")
        request = urllib.request.Request("https://api.github.com/" + path,
            data=None if payload is None else json.dumps(payload).encode(), method=method,
            headers={"Authorization": "Bearer " + self.token,
                     "Accept": "application/vnd.github+json", "Content-Type": "application/json",
                     "X-GitHub-Api-Version": "2022-11-28"})
        # No mutation retries: an uncertain create must be investigated first.
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
            return (json.loads(raw) if raw else None), response.headers

    def get(self, path):
        return self.request("GET", path)[0]

    def pages(self, path, key):
        result, page = [], 1
        while True:
            separator = "&" if "?" in path else "?"
            data, headers = self.request("GET", f"{path}{separator}per_page=100&page={page}")
            require(isinstance(data, dict) and isinstance(data.get(key), list), "malformed paginated API result")
            result.extend(data[key])
            # Follow pagination by page number, never an API-returned foreign URL.
            if 'rel="next"' not in headers.get("Link", ""):
                if "total_count" in data:
                    require(type(data["total_count"]) is int and len(result) == data["total_count"], "truncated API pages")
                return result
            page += 1
            require(page <= 1000, "excessive pagination")

    def mutate(self, path, payload):
        return self.request("POST", path, payload)[0]

    def id_token(self):
        url = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_URL", "")
        token = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN", "")
        require(url.startswith("https://") and bool(token), "missing OIDC request context")
        request = urllib.request.Request(url, headers={"Authorization": "Bearer " + token})
        with urllib.request.urlopen(request, timeout=30) as response:
            value = json.load(response)["value"]
        require(isinstance(value, str) and value and "\n" not in value, "invalid OIDC token")
        print("::add-mask::" + value)
        return value


def environment(env):
    require(env.get("GITHUB_REPOSITORY") == REPOSITORY and env.get("GITHUB_EVENT_NAME") in {"workflow_run", "schedule"} and
            env.get("GITHUB_REF") == "refs/heads/main" and
            env.get("GITHUB_WORKFLOW_REF") == f"{REPOSITORY}/.github/workflows/docs-publish.yml@refs/heads/main" and
            SHA.fullmatch(env.get("GITHUB_WORKFLOW_SHA", "")), "publisher is not the trusted main workflow")


def trigger(env):
    """The repository a scheduled run was started for, in place of a notification's."""
    identifier = env.get("GITHUB_REPOSITORY_ID", "")
    require(re.fullmatch(r"[1-9][0-9]*", identifier) is not None, "missing repository context")
    return {"id": int(identifier), "full_name": env.get("GITHUB_REPOSITORY")}


def same_repo(value, repository):
    return (value or {}).get("id") == repository["id"] and (value or {}).get("full_name") == REPOSITORY


def check_job(api, run, jobs, name, required_steps, allowed_skips=(), attempt=None):
    """Prove job `name` in the listing of one attempt of the run, by default its latest."""
    label = name if attempt is None else f"{name} (attempt {attempt})"
    matching = [job for job in jobs if job.get("name") == name]
    require(len(matching) == 1, "missing or duplicate source job: " + label)
    job = matching[0]
    require(positive(job.get("id")) and job.get("status") == "completed" and job.get("conclusion") == "success",
            "source job did not succeed: " + label)
    # Every attempt reports its jobs, the ones it carried over included, under its own number.
    require(job.get("run_id") == run["id"] and job.get("run_attempt") == (attempt or run["run_attempt"]),
            "source job of another run or attempt: " + label)
    check_url = re.fullmatch(rf"https://api\.github\.com/repos/{re.escape(REPOSITORY)}/check-runs/([1-9][0-9]*)",
                             job.get("check_run_url", ""))
    require(check_url is not None, "invalid source job/check connection: " + label)
    check = api.get(route("check-runs/" + check_url.group(1)))
    require(check.get("id") == int(check_url.group(1)) and check.get("name") == name and
            check.get("app", {}).get("id") == APP and check.get("check_suite", {}).get("id") == run["check_suite_id"] and
            check.get("head_sha") == run["head_sha"] and check.get("status") == "completed" and
            check.get("conclusion") == "success" and
            check.get("details_url") == f"https://github.com/{REPOSITORY}/actions/runs/{run['id']}/job/{job['id']}",
            "wrong source app/suite/job/head proof: " + label)
    steps = job.get("steps", [])
    names = [step.get("name") for step in steps]
    require(len(names) == len(set(names)) and set(required_steps) <= set(names), "missing or duplicate proof step: " + label)
    for step in steps:
        require(step.get("status") == "completed" and
                (step.get("conclusion") == "success" or
                 (step.get("conclusion") == "skipped" and step.get("name") in allowed_skips)),
                "failed or unexpected skipped source step: " + label)


def ran_in(api, run, jobs, name, required_steps):
    """The attempt in which the latest attempt's job `name` ran, as that attempt reports it.

    An execution appears first in the attempt that ran it, and again in every later attempt
    that carries it over. The earliest attempt whose job `name` has the latest one's execution
    is therefore the attempt it ran in, and its own record of the job is proven as the
    latest attempt's is: its check run of GitHub Actions in the run's check suite, its steps.
    A job that no earlier attempt reports ran in the latest attempt.
    """
    latest = run["run_attempt"]
    if latest == 1:
        return 1
    (job,) = [job for job in jobs if job.get("name") == name]
    execution = {key: job.get(key) for key in EXECUTION}
    require(positive(execution["runner_id"]) and
            all(isinstance(execution[key], str) and execution[key] for key in ("started_at", "completed_at")),
            "unidentified source job execution: " + name)
    for attempt in range(1, latest):
        earlier = api.pages(route(f"actions/runs/{run['id']}/attempts/{attempt}/jobs"), "jobs")
        same = [other for other in earlier if other.get("name") == name]
        # An attempt can lack the job: one cancelled while it waited for its concurrency group has no jobs.
        require(len(same) < 2 and len({other.get("id") for other in earlier}) == len(earlier),
                f"duplicate source jobs in attempt {attempt}")
        if same and {key: same[0].get(key) for key in EXECUTION} == execution:
            check_job(api, run, earlier, name, required_steps, attempt=attempt)
            return attempt
    return latest


def verify_recovery(api, run, repository):
    marker = RECOVERY.fullmatch(run.get("display_title", ""))
    require(marker is not None, "unverified main CI dispatch marker")
    pr = api.get(route("pulls/" + marker.group(1)))
    require(pr.get("number") == int(marker.group(1)) and pr.get("state") == "closed" and pr.get("merged") is True and
            all(pr.get("user", {}).get(key) == value for key, value in BOT.items()) and
            pr.get("merge_commit_sha") == run["head_sha"] and pr.get("base", {}).get("ref") == "main" and
            same_repo(pr.get("base", {}).get("repo"), repository) and same_repo(pr.get("head", {}).get("repo"), repository),
            "dispatch is not the actual same-repository Dependabot merge")


def verify_ref(api, run):
    branch = run["head_branch"]
    if branch != "main":
        require(run["path"] == DOCS_PATH and TAG.fullmatch(branch), "unsupported documentation ref")
        try:
            target = api.get(route("git/ref/tags/" + branch))["object"]
        except urllib.error.HTTPError as error:
            # A tag that is gone refuses this source like a tag that moved, so a scheduled
            # selection goes on to its next candidate. Any other failure is not an answer.
            require(error.code != 404, "source tag no longer exists")
            raise
        # Both lightweight and annotated release tags are supported; no tag code runs here.
        for _ in range(8):
            require(SHA.fullmatch(target.get("sha", "")), "invalid tag object")
            if target.get("type") == "commit":
                break
            require(target.get("type") == "tag", "unsupported tag object")
            target = api.get(route("git/tags/" + target["sha"]))["object"]
        require(target.get("type") == "commit" and target.get("sha") == run["head_sha"], "tag moved or did not resolve to source SHA")
    current = api.get(route("git/ref/heads/main"))["object"]
    require(current.get("type") == "commit" and current.get("sha") == run["head_sha"], "refusing stale documentation: source is not current main")


def proof(api, event):
    repository = api.get(route())
    require(repository.get("full_name") == REPOSITORY and repository.get("default_branch") == "main" and
            positive(repository.get("id")) and same_repo(event.get("repository"), repository), "wrong repository/default branch")
    notice = event.get("workflow_run", {})
    require(positive(notice.get("id")) and positive(notice.get("run_attempt")), "invalid source run/attempt")
    run = api.get(route(f"actions/runs/{notice['id']}"))
    require(all(run.get(key) == notice.get(key) for key in IDENTITY), "source notification is stale or forged")
    require(run.get("status") == "completed" and run.get("conclusion") == "success" and
            notice.get("status") == "completed" and notice.get("conclusion") == "success" and
            same_repo(run.get("repository"), repository) and same_repo(run.get("head_repository"), repository) and
            same_repo(notice.get("repository"), repository) and same_repo(notice.get("head_repository"), repository) and
            SHA.fullmatch(run.get("head_sha", "")) and positive(run.get("check_suite_id")), "unsuccessful or foreign source run")
    path = run.get("path")
    require(isinstance(path, str) and path in WORKFLOWS and
            run.get("event") in {"push", "workflow_dispatch"}, "unsupported source workflow/event")
    workflow = api.get(route("actions/workflows/" + path.rsplit("/", 1)[1]))
    require(positive(workflow.get("id")) and workflow.get("id") == run.get("workflow_id") and
            workflow.get("path") == path and workflow.get("name") == WORKFLOWS[path] and
            workflow.get("state") == "active", "wrong source workflow identity")
    jobs = api.pages(route(f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs"), "jobs")
    require(len({job.get("id") for job in jobs}) == len(jobs), "duplicate source jobs")
    if path == CI_PATH:
        require(run.get("head_branch") == "main", "CI source is not main")
        plan_steps = ["Plan exact changed paths"]
        skips = ["Verify actual post-merge main origin"]
        if run["event"] == "workflow_dispatch":
            verify_recovery(api, run, repository)
            plan_steps.append("Verify actual post-merge main origin")
            skips = []
        check_job(api, run, jobs, "CI Plan", plan_steps, skips)
        check_job(api, run, jobs, "CI Required", ["Require every planned CI result"], [METADATA_STEP])
        docs_job = "Documentation / Build Documentation"
    else:
        require(run["event"] == "workflow_dispatch" or TAG.fullmatch(run.get("head_branch", "")),
                "standalone branch pushes must be built by CI")
        docs_job = "Build Documentation"
    docs_steps = ["Checkout", "Build Documentation", "Upload Documentation Artifact"]
    check_job(api, run, jobs, docs_job, docs_steps)
    verify_ref(api, run)
    # docs.yml names its upload by the attempt the documentation job runs in. The latest
    # attempt vouches for the execution it reports, also one it carried over from an earlier
    # attempt, so the artifact of the attempt that ran it is the only one published: never one
    # of an execution the latest attempt does not report, which a later attempt replaced.
    attempt = ran_in(api, run, jobs, docs_job, docs_steps)
    artifacts = api.pages(route(f"actions/runs/{run['id']}/artifacts"), "artifacts")
    artifact_name = f"github-pages-{run['id']}-{attempt}-{run['head_sha']}"
    matches = [artifact for artifact in artifacts if artifact.get("name") == artifact_name]
    require(len(matches) < 2, f"duplicate Pages artifact of attempt {attempt}")
    require(len(matches) == 1, f"no Pages artifact of attempt {attempt} remains (kept {ARTIFACT_RETENTION_DAYS} days)")
    artifact = matches[0]
    require(artifact.get("expired") is not True, f"Pages artifact of attempt {attempt} has expired")
    origin = artifact.get("workflow_run", {})
    require(positive(artifact.get("id")) and artifact.get("expired") is False and positive(artifact.get("size_in_bytes")) and
            origin.get("id") == run["id"] and origin.get("repository_id") == repository["id"] and
            origin.get("head_repository_id") == repository["id"] and origin.get("head_branch") == run["head_branch"] and
            origin.get("head_sha") == run["head_sha"] and
            re.fullmatch(r"sha256:[0-9a-f]{64}", artifact.get("digest", "")), "unverified or incomplete Pages artifact")
    return {"run": run, "artifact": artifact}


def site(api):
    page = api.get(route("pages"))
    require(page.get("build_type") == "workflow", "Pages must already use workflow publishing; no settings are changed")
    url = page.get("html_url", "")
    require(url.startswith("https://") and "\n" not in url and "\r" not in url, "invalid configured Pages URL")
    return url


def live(api, sha):
    # The status endpoint also takes the commit a deployment was built from, and every
    # deployment here is built from its source commit (`pages_build_version`). Read
    # 2026-12-06: `succeed` for the commit Pages serves, an empty status for any other.
    status = api.get(route("pages/deployments/" + sha))
    return isinstance(status, dict) and status.get("status") == "succeed"


def notification(run):
    """What a workflow_run notification states about a run, read from the runs API."""
    notice = {key: run.get(key) for key in IDENTITY + ("status", "conclusion")}
    for key in ("repository", "head_repository"):
        owner = run.get(key)
        notice[key] = {field: owner.get(field) for field in ("id", "full_name")} if isinstance(owner, dict) else None
    return notice


def select(api, repository):
    """Find a verified source for current main when Pages does not serve that commit.

    Read-only. GitHub starts no workflow_run consumer for a run that GITHUB_TOKEN
    created (the Dependabot recovery dispatch of CI), and a notification can be late
    or lost, so the schedule asks the runs API what a notification would have said.
    Returns that notification, or None when it could prove none of the runs it read, and
    its log.
    """
    head = api.get(route("git/ref/heads/main"))["object"]
    require(head.get("type") == "commit" and SHA.fullmatch(head.get("sha", "")), "invalid main ref")
    sha = head["sha"]
    if live(api, sha):
        return None, [f"::notice::Nothing to publish: current main {sha} is the live Pages deployment"]
    runs = []
    for path in WORKFLOWS:
        listing = f"actions/workflows/{path.rsplit('/', 1)[1]}/runs?head_sha={sha}&status=success"
        runs.extend(api.pages(route(listing), "workflow_runs"))
    # The listing is only a hint. `proof` decides each run, as it does for a notification.
    candidates = sorted((run for run in runs if isinstance(run, dict) and positive(run.get("id")) and
                         run.get("event") in {"push", "workflow_dispatch"}),
                        key=lambda run: run["id"], reverse=True)
    log = []
    for run in candidates[:CANDIDATES]:
        notice = notification(run)
        try:
            proof(api, {"repository": repository, "workflow_run": notice})
        except (Rejected, KeyError, TypeError) as error:
            log.append(f"Run {run['id']} cannot be published: " + " ".join(str(error).split()))
            continue
        return notice, log + [f"::notice::Selected run {notice['id']} attempt {notice['run_attempt']} of "
                              f"{notice['path']} for unpublished current main {sha}"]
    if not candidates:
        return None, [f"::notice::Nothing to publish yet: current main {sha} has no successful push or dispatch source run"]
    examined = "successful source runs"
    if len(candidates) > CANDIDATES:
        # The older ones were never read, so one of them may still be publishable.
        examined = f"{CANDIDATES} newest successful source runs ({len(candidates) - CANDIDATES} older not examined)"
    # Not a failure: nothing here can heal it, and the next verified main run publishes.
    return None, log + [f"::warning::Current main {sha} is not published and none of its {examined} "
                        "can be verified. Run the Documentation workflow on main to publish it"]


def publish(api, event, sleep=time.sleep):
    verified = proof(api, event)
    run, artifact = verified["run"], verified["artifact"]
    url = site(api)
    token = api.id_token()
    # Revalidate all origin/check/artifact evidence after waiting for the shared
    # Pages queue and obtaining OIDC. Never deploy a replaced attempt or moved ref.
    latest = proof(api, event)
    require(latest == verified, "source proof changed before publication")
    verify_ref(api, run)  # Final main/tag read immediately before the only create.
    deployment = api.mutate(route("pages/deployments"), {
        "artifact_id": artifact["id"], "pages_build_version": run["head_sha"],
        "oidc_token": token, "environment": "github-pages",
    })
    deployment_id = str(deployment.get("id", ""))
    require(re.fullmatch(r"[A-Za-z0-9_-]+", deployment_id), "invalid Pages deployment ID")
    deadline, errors = time.monotonic() + 600, 0
    for _ in range(120):
        if time.monotonic() >= deadline:
            break
        try:
            status = api.get(route("pages/deployments/" + deployment_id))
        except urllib.error.URLError:
            errors += 1
            if errors >= 10:
                api.mutate(route("pages/deployments/" + deployment_id + "/cancel"), {})
                raise Rejected("Pages status unavailable; cancellation requested") from None
            sleep(5)
            continue
        if status.get("status") == "succeed":
            return url
        # Terminal/temporary errors follow actions/deploy-pages at
        # 7e97763d1f8271fc88f351a0c275f37de7f32094 (src/internal/deployment.js).
        # Additional intermediate states come from the Pages deployment schema:
        # https://docs.github.com/en/rest/pages/pages#get-the-status-of-a-github-pages-deployment
        # Transient status failures never create a new deployment.
        # `deployment_queued` is in neither source: the live API returned it as the
        # first status after a create (publish run 36887168389, 2026-10-01), and that
        # action keeps polling a status it does not list. It waits inside the same bounds.
        state = status.get("status")
        require(not isinstance(state, str) or state not in {
                    "deployment_failed", "deployment_content_failed", "deployment_cancelled", "deployment_lost"},
                "Pages deployment failed: " + str(state))
        if not isinstance(state, str) or state not in {
                "deployment_queued",
                "deployment_in_progress", "syncing_files", "finished_file_sync", "updating_pages", "purging_cdn",
                "queued", "pending", "unknown_status", "not_found", "deployment_attempt_error"}:
            diagnostic = f"Unknown Pages status {state!r}"
            # Preserve the escaped status even if the single cancel request fails.
            print(diagnostic + "; requesting cancellation", file=sys.stderr)
            api.mutate(route("pages/deployments/" + deployment_id + "/cancel"), {})
            raise Rejected(diagnostic + "; cancellation requested")
        sleep(5)
    # Timeout does not create a second deployment. The known operation is stopped.
    api.mutate(route("pages/deployments/" + deployment_id + "/cancel"), {})
    raise Rejected("Pages deployment timed out and cancellation was requested")


def reconcile(api, event, sleep=time.sleep):
    """Publish a selected source unless its commit went live while this job was queued."""
    sha = event["workflow_run"].get("head_sha")
    require(isinstance(sha, str) and SHA.fullmatch(sha) is not None, "invalid selected source")
    if live(api, sha):
        return site(api), False
    return publish(api, event, sleep), True


def main(arguments):
    env = os.environ
    environment(env)
    scheduled = env["GITHUB_EVENT_NAME"] == "schedule"
    api = GitHub()
    if arguments == ["select"]:
        require(scheduled, "source selection belongs to the scheduled reconcile")
        source, log = select(api, trigger(env))
        with open(env["GITHUB_OUTPUT"], "a") as output:
            output.write("source=" + (json.dumps(source, separators=(",", ":")) if source else "") + "\n")
        print("\n".join(log))
        return
    require(not arguments, "unsupported publisher arguments")
    if scheduled:
        # The select job's reading stands in for the notification and is proven again here.
        source = json.loads(env.get("SELECTED_SOURCE") or "null")
        require(isinstance(source, dict), "missing selected source")
        url, deployed = reconcile(api, {"repository": trigger(env), "workflow_run": source})
    else:
        url, deployed = publish(api, json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text())), True
    with open(env["GITHUB_OUTPUT"], "a") as output:
        output.write("page_url=" + url + "\n")
    print(("Published verified current-main documentation: " if deployed else
           "The selected commit is already the live Pages deployment; nothing was deployed: ") + url)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (Rejected, KeyError, TypeError, ValueError, urllib.error.URLError) as error:
        # HTTPError string contains status, not the authenticated request headers.
        print("::error::Documentation publication rejected: " + str(error), file=sys.stderr)
        raise SystemExit(1)
