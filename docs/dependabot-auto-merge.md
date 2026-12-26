# Dependabot auto-merge: prepared, not activated

The repository prepares native squash auto-merge for verified Dependabot PRs,
including majors and SwiftSyntax updates. Existing review, compatibility, API,
coverage and performance checks remain in force. Human PRs are never automatically
armed by this coordinator. The coordinator uses no PAT, App installation, credential
or bypass, and this implementation does not change repository settings. Only the
separate, optional rebase requester below can hold an owner-provided secret.

## Trusted execution

`scripts/dependabot-merge-policy.py` executes only from trusted default-main code.
Every job and mutating CLI command requires the repository, `refs/heads/main` and
exact default-main workflow reference. Coordinator checkouts use SHA-pinned actions, sparse `scripts`, and
`persist-credentials: false`. The inspector pins `github.workflow_sha` to expose
immutable source attribution; the other coordinator jobs use `refs/heads/main`.
The separate read-only native reporter
checks out `github.workflow_sha`, binding execution to immutable trusted-main code.
It reads API metadata only: no PR checkout, dependencies, caches, downloaded
artifacts or PR-controlled shell commands execute with write permission.

| Job | Dedicated token scopes |
| --- | --- |
| inspect | contents, actions, checks, pull-requests read |
| ready-plan | contents, actions, checks, pull-requests read |
| ready-refresh | contents, checks, pull-requests read; actions write |
| bot-ready | contents, pull-requests write; actions, checks read |
| post-merge-plan | contents, actions, pull-requests read |
| native Ready | contents, actions, checks, pull-requests read |
| post-merge | contents, pull-requests read; actions write |
| metadata-rerun | contents, pull-requests read; actions write |
| Review Notice | no permissions, checkout, dependencies, secrets or artifacts |
| Dependabot rebase | contents, actions, pull-requests read; optional `DEPENDABOT_REBASE_TOKEN` in one step |

These scopes are prepared code and need owner review before merging/activation.
The post-merge job's actions-write scope has no arbitrary dispatch interface:
only the hardcoded `ci.yml`, `main`, and an actually merged bot PR are accepted.

## Exact proof and native enforcement

The bot identity must match login `dependabot[bot]`, ID `49699333`, type `Bot`.
The PR must be open, non-draft, conflict-free, same-repository, and based on main.
Actor, labels, title, branch prefix and semver category are not authorization.

The coordinator validates the latest actual exact-head `pull_request` CI run and latest
attempt: active workflow ID/path, repository IDs, unique PR association, head/base
SHAs and current test-merge parents must agree. Every expanded Flow job in `CORE`
must succeed, including both sanitizers, all platform/runtime/sample matrix cells,
API/migration checks, coverage, principles, DocC, planner and both aggregates.
All required validation steps are explicitly inventoried; removing a secondary
step also fails. Only the recovery-origin guard, PR DocC upload and failed-runtime
artifact preservation may be expected skipped steps. Whole validation jobs cannot
skip in a bot proof.

Jobs are bound to exact GitHub Actions app/suite/check/job IDs, details URL,
head/test-merge SHA and attempt. All API pages are read. Missing, duplicate,
foreign, stale, pending, failed, cancelled, neutral and unexpected skipped results
fail closed. Earlier completed runs/attempts can be superseded only by the fully
validated latest attempt. Additional current-head checks/statuses must succeed.
CodeRabbit therefore reports through its commit status (`review_progress: false`
in `.coderabbit.yaml`): a review skipped for a seatless bot PR ends that status as
success, whereas the equivalent check run ends as skipped.
Ready does not wait on itself.

An entirely skipped metadata event is exempt only after `ci-metadata-policy.py`
verifies its immutable workflow, merge parents, all job/check identities and every
attempt. Its completion is a wake-up, never validation evidence; reconciliation
rechecks current full CI and native Ready before arming. Pending, forged or
unrecognized no-ops fail closed. The shared metadata verifier is included in the
Ready reporter's source-compatibility proof. Empty Ready target lists allocate
no planner, while main/schedule/manual post-merge recovery remains independent.

A metadata recheck waits at most 5h50m for its validation, so a validation queued
longer on scarce runners leaves the newer recheck failed, and no later event
replaces those required checks. The coordinator's `metadata-rerun` job
(`ci-metadata-rerun.py`) reruns that exact run only after the latest validation of
the same head and current test merge succeeds, only when the failed attempt
started before that success, only when the attempt failed solely in its
metadata gates, and only while both gates of that validation, `CI Required` and
`Build Documentation`, completed within the 24 hours the verifier accepts: a
rerun of failed jobs keeps the completion time of the jobs it does not run
again ([capacity reruns](CI_GATES.md#capacity-reruns)). Otherwise it logs that
the validation needs all of its jobs rerun, or a push. The rerun's own verifier
still decides the checks, and the merge proof accepts earlier failed gate
attempts only when the latest attempt verified validation. A stale test merge is never rerun; it needs a new head or base
update. Ready refresh then follows on the next coordinator event or the hourly
schedule. The metadata verifier treats a dropped connection, timeout, a body cut
short of its declared length or a GitHub 5xx reply as "not yet known" and
retries within the same 5h50m bound. A rate-limit reply is "not yet known" too:
a 429, or a 403 that carries `retry-after`, an `x-ratelimit-remaining` of 0 or
GitHub's own rate-limit message. The gate then makes no request for as long as
GitHub asks, and fails at once when that is longer than the bound has left.
Every other API answer, including a 403 without those marks, an untrusted TLS
certificate and every proof failure still reject at once. The coordinator scripts
report a broken API reply as a connection error, so one PR's transport failure
never stops the others. They reject a rate-limit reply without waiting, and
print the reply's rate-limit headers and message with the rejection. A GET that
GitHub answers with 500, 502, 503 or 504 is sent again after 5 and then 15
seconds, at most four times in one run of a script. No other request is sent
again: a mutation's outcome must be read back first, and GraphQL, queries
included, travels as POST.

Hosted macOS arm64 capacity shortages cancel queued validation jobs before any
step runs, with GitHub's annotation "The job was not acquired by Runner of type
hosted even after multiple attempts". The coordinator does not rerun them: the
separate `ci-capacity-rerun.yml` reruns the failed jobs of the newest pull
request validation, `main` CI or Swift 6.2 lane run when every failure is such a
cancellation or an aggregate gate that only reported one, up to the run's
eighth attempt ([capacity reruns](CI_GATES.md#capacity-reruns)). A real
failure, a timeout or a cancellation by a person or a newer push is the
change's verdict and is never rerun, and the rerun's own jobs decide every
check. Once the validation of a pull request succeeds, rerun or not, the
coordinator's `metadata-rerun` reruns a metadata-only check that failed before
it, as long as the verifier can still accept the validation's gates.

Optional requested reviewers/teams are notifications for an exactly verified
same-repository Dependabot PR, not an additional approval requirement. Requests
and CODEOWNERS stay unchanged; a manual re-request alone is not a pause switch.
Actual pending/changes-requested reviews, unresolved threads and native required
approval decisions still block readiness. A comment does not clear requested changes. Review events wake a zero-permission notice; the trusted coordinator
re-reads APIs. Thread resolution has no dedicated Actions event and is checked on
the next wake or hourly reconciliation. There is a review-event race between the
last read and processing a new event; this is not an atomic review lock. Existing
native review-thread resolution remains enforced independently. Activation also
requires an applicable active repository-native `pull_request` rule, verified
through the same source and visible-bypass checks as native CI rules, with
`required_review_thread_resolution=true` in at least one applicable PR rule.
GitHub's [native PR rule](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/reviewing-proposed-changes-in-a-pull-request#submitting-your-review)
blocks `CHANGES_REQUESTED` from reviewers with write/admin/owner access. This does
not impose a new positive approval count: the existing zero-approval policy is
retained. Reviews from other readers remain sampled metadata checks, not a native
atomic veto. Missing, inactive or unverifiable native PR protections block
activation; this code never changes repository settings to satisfy the guard.

Native active main rules must require **CI Required**, **Build Documentation**
and **Dependabot Merge Ready**, each from Actions app `15368`. Visible bypass
capability is rejected. Every applicable CI/PR ruleset must report this workflow
token's `current_user_can_bypass=never`. Redacted `bypass_actors` is not an empty
list; absent runtime no-bypass proof leaves automation in standby. An owner audit
does not replace that runtime proof or justify an admin credential in the workflow.

The repository's explicitly configured strictness is preserved (`false` and `true`
are accepted; missing/non-boolean values fail closed). Every proof still requires
current main, exact test-merge parents and matching full CI. With non-strict rules,
base movement after the last proof and before native merging is not atomically
prevented. This limitation needs owner acceptance; the code does not change
strictness or add a credential to manufacture stronger assurances. Read-only REST
responses may omit native merge settings; only omitted fields use a repository
ID/name-bound GraphQL query. Explicit false/malformed settings never fall back.

GitHub owns one unconditional, fixed-name **Dependabot Merge Ready** job in
`dependabot-ready.yml`; no API creates or patches its verdict. Its read-only
snapshot validates current eligibility, and an always-running enforcement step
requires an explicit true result. Infrastructure/API/evaluation failure, missing
output, cancellation or ambiguous provenance cannot become green readiness.
Human PR success means only “manual policy applies”; it grants no auto-merge.

The reporter's trusted run title and evaluation-step name bind PR number, head,
head/base repository IDs, main base and immutable source SHA. This permits a human
fork reporter whose REST `pull_requests` association is empty without inferring
identity from a branch/SHA alone. PR code is never checked out. Latest verdicts and
refresh writers require the original reporter/coordinator/policy blobs to match
trusted main; historical check attribution still verifies original main ancestry.
A superseded event/head cannot publish a late accepted verdict.

GitHub can expose the exact unevaluated matrix-name expression for a PR-target
`ready-refresh` job that never expands. Only a terminal skipped job/check with
empty steps may use this exception, bound to exact workflow/event/run/attempt,
head, app, suite and job/check URL, plus a successful native inspector carrying
its immutable main-ancestry source SHA. Lookalike text, executed steps, unknown
source or other outcomes remain blocked. Legacy same-head coordinator runs
without that source marker can require an explicitly approved fresh commit;
a new metadata event cannot establish missing historical source attribution.

The bot coordinator uses a controlled **failed** native Ready as the merge
barrier. Only that exact failure run/attempt/job/check can authorize a new
`enablePullRequestAutoMerge(expectedHeadOid, SQUASH)`. It proves current eligibility
twice before enable and again afterward while the same failure still blocks
native merging. Only then may the final successful `bot-ready` step publish a
receipt. A green/unarmed PR is first refreshed to failure; it is never enabled
while green. Failed eligibility protectively cancels the verified bot request.
There is no direct merge or admin bypass fallback.

The native receipt binds current head/base/test-merge, full CI run/attempt, PR node,
immutable trusted source, the exact failed Ready tuple and current native request.
Request identity includes GitHub Actions' actor, squash method, enabled timestamp
and the unique latest auto-merge timeline event ID. Thus cancellation/re-enabling,
even within one timestamp second, cannot reuse an old receipt. The reporter checks
an exact completed/successful `bot-ready` job and its final step plus the successful
inspector's source attribution. It does not wait for the entire coordinator run,
which still contains the refresh job. All Ready/receipt source checkouts are immutable.

`ready-plan` runs after bot reconciliation and plans each PR in isolation. A PR
whose own plan is rejected gets no target: an obsolete reporter definition, or a
recorded reporter cancellation or infrastructure failure that awaits operator
recovery for that PR. The planner publishes the other PRs' verified targets and
then fails. The writer runs for those published targets, never when the planner
failed without them: errors of the planner's own API reads still abort the whole
plan unpublished. Its narrowly privileged
actions-write writer may rerun only the verified failed reporter job for the
immediately next attempt, while armed only with the same coordinator run's completed
receipt.
The readonly reporter rechecks that receipt, the native request and current full
proof before publishing success. A receipt cannot authorize attempt N+2 or a new
reporter run. Existing armed success/pending is maintained only with its matching
activation proof, never by issuing a new enable during a pending verdict.

Reporter, coordinator and refresh share one per-PR non-cancelling max queue.
No job waits for another participant's completion while holding the queue: refresh
only observes rerun acceptance/attempt advancement. A queued activation with no job
yet is recognized only by the exact receipt and predecessor; it exempts no check
IDs and cannot hide an orphan check. Authoritative prior-writer history prevents
duplicate requests for the same run/attempt. That history starts when the target
attempt started: an earlier-created writer rejects itself before requesting, and
`pull_request_target` runs, which never run the writer, are not read.

Each refresh claim keeps all verification in a read-only preflight step, then a
request step that only POSTs and reads back the next attempt. Preflight spends one
proof pair, counting an armed bot only through the writer run's own receipt, and
ends with cheap PR/attempt identity reads instead of a second full proof; the rerun
reporter re-verifies everything itself. No API read precedes the POST, so an
executed request step means a POST was attempted, and only such a step blocks later
claims for that tuple. Every refresh step, checkout included, has its own timeout
and together they fit inside the job timeout, so slow earlier steps never shorten
the request step: slow verification is cut with the request skipped, so it cannot
poison the tuple. A job cancelled mid-step likewise records later default steps as
skipped. `check-public-operations.py` enforces these budgets.
Preflight yields to an earlier unstarted claim instead of failing, so a burst of
wakes resolves at its last claim without poisoning the tuple; the request step
itself never retries. An executed request step that failed, timed out or lost its
reply still requires an explicit reporter rerun: a lost reply is no permission to
POST again. Unknown write outcomes get bounded readback, never a blind retry.
API/infrastructure failures require operator recovery. A new trusted definition requires a fresh PR lifecycle run, not a rerun
of old workflow code against a new policy. Checks permissions remain read-only;
no API creates or patches Ready.

Reconciliation lists all open PRs, managing main PRs plus verified bots retargeted
away from main so those old native requests are still cancelled. Non-main human
PRs remain outside that managed surface.
Uncertain writes are read back and never blindly retried. API denial is a blocker.

## The shared request budget

Every job token of the repository draws on one API request budget. A required
check that runs out of it fails for a reason unrelated to the change, as the
metadata gates of two PRs did on 2026-12-06. Two rules keep the automation
inside the budget.

The metadata wait repeats its verifier after 30 seconds and then at pauses that
grow by half up to five minutes. One pending attempt reads six API objects, so a
waiting gate spends at most 96 requests in its first hour and 72 in each later
one, where a fixed 30-second pause spent about 670.

A `workflow_run` notification is only a wake-up: every job re-reads the API. The
coordinator therefore starts a job for a notification only when the notification
can change that job's decision.

| Notification | Jobs that run |
| --- | --- |
| CI `requested`, `in_progress` | inspect; for a verified bot also bot-ready and the Ready planner |
| CI `completed` | the same, plus metadata-rerun |
| Ready `requested`, `in_progress` | inspect; for a verified bot also bot-ready |
| Ready `completed` | inspect; for a verified bot also bot-ready and the Ready planner |
| Review Notice `completed` | inspect; for a verified bot also bot-ready and the Ready planner |
| Review Notice `requested`, `in_progress` | none |

- A review notice is one inert job, and its three notifications say the same
  thing. Only `completed` starts the inspector.
- The Ready planner can produce a refresh only for a verified Dependabot PR,
  because a human PR's Ready verdict is always "manual policy applies", and only
  once the reporter is terminal. It needs a bot among the notification's targets
  and skips the reporter's `requested` and `in_progress`. A bot armed in a run
  without the planner is refreshed by the next run that has it, as after a
  `pull_request_target` event.
- The metadata rerun writer reads CI runs only, so among notifications only a
  completed CI run can give it work.
- `bot-ready` keeps every CI and Ready notification, including the one that
  cancels a bot's request when its CI is rerun.

A GitHub server failure costs one run of a coordinator, Ready or rerun script at
most four more requests: the shared client sends only a failed GET again, at
most twice per request. One such 502 kept PR 99 blocked for six hours on
2026-12-07.

The hourly schedule, main pushes and manual dispatch still run every job for
every open PR. A plan rejection of a human PR (an obsolete reporter definition,
or a reporter that needs operator recovery) is therefore reported there and no
longer on each notification. `test_ci_event_routing.py` holds the table above
against the workflow's own conditions.

## Actual post-merge recovery

A GITHUB_TOKEN merge cannot be assumed to emit a normal push workflow. Reconciliation
finds a unique actually merged bot PR at **current main**, verifies author/repository,
closed/merged state and merge commit twice, then dispatches only `CI` on main.
An existing exact-main push or marked recovery run prevents duplicate dispatch,
including failures; failed-run retries require operator review.

The input alone grants no publication permission. CI Plan independently verifies
the actual bot merge and `GITHUB_SHA == current main`. Only that successful proof
can authorize recovery's DocC artifact. Pages deployment verifies the run and SHA
again. GitHub announces no completed run that `GITHUB_TOKEN` dispatched, so the
publisher's scheduled reconcile selects the recovery run instead of a notification
(`docs/automation-policy.md`). Main moving during dispatch fails closed; the next main push/reconciliation
covers the new tip. Recovery uses a separate CI concurrency group, and reusable
build groups include run ID, so an obsolete recovery cannot cancel a newer native
main push or its DocC/coverage jobs. Hourly schedules are best-effort, not an execution-time SLA.
This change does not assert that native Ready fork handling, main proof reuse or
post-merge recovery has been observed after deployment; fixture tests are distinct
from live activation evidence.

## Serialized rebase requests

Every main change leaves the other open Dependabot PRs on an obsolete base. Their
merge proof rejects until Dependabot rebases them, and a policy change also needs
that fresh lifecycle event for a new Ready. Dependabot obeys `@dependabot rebase`
only from an account with push access; it refuses `github-actions[bot]` and GitHub
Apps, and a workflow-token branch update would neither start CI nor keep the PR
Dependabot-managed. The separate `Dependabot rebase` workflow
(`dependabot-rebase.py`) therefore keeps that credential out of the coordinator.

It runs only on main pushes, a requested main CI run (which covers post-merge
recovery dispatch), the hourly schedule and manual dispatch, from immutable
trusted-main source with a read-only job token. It asks for one rebase at a time:

- A Dependabot PR whose base is current main is the current update. While its
  latest validation is pending, running or successful, nothing else is asked; a
  failed validation parks it so the queue moves on.
- Otherwise the oldest stale update is asked once, with the exact comment
  `@dependabot rebase`. Dependabot marks a command it accepts with its own +1
  reaction within seconds and ignores accounts without push access, so only that
  reaction makes a rebase or recreate request made after the head commit pending
  work, for one hour. An unacknowledged request, whoever wrote it, holds the queue
  for ten minutes because Dependabot may not have answered yet, and then decides
  nothing. A stranger's comment therefore delays the queue by at most ten minutes
  per comment (repeated comments repeat the delay) and never ends it for that
  head. The secret's own unacknowledged request fails the run (its account may
  lack push access) and is never repeated for the same head; neither is an
  accepted request that produced no new head.

The comment only starts Dependabot's own rebase. CI, the merge proof and Ready
decide everything after it. Without the secret, the workflow only reports the
update that needs a manual `@dependabot rebase`.

To enable it, the owner creates a fine-grained personal access token for an
account with push access, limited to this repository and **Pull requests: Read
and write**, with an expiry, and stores it as the repository secret
`DEPENDABOT_REBASE_TOKEN`. Deleting the secret returns to manual requests.
`check-public-operations.py` keeps the triggers, the read-only job token and the
single step holding the secret under review.

## Owner-approved flag-last activation

1. Review the final Draft PR SHA and CI, then separately approve/manual-merge this
   implementation. Do not enable auto-merge on a human implementation PR
2. Keep `DEPENDABOT_AUTO_MERGE_ENABLED` absent/false. Obtain a fresh PR lifecycle
   event after trusted-main deployment to establish the native Ready reporter.
   Existing API-created legacy Ready checks are not reused as native proof; bot
   heads with legacy checks need a fresh head/lifecycle run before admission.
   Confirm no bootstrap cycle before enabling new bot approvals
3. Preserve all existing main/tag protections, the chosen strictness, CI Required
   and Build Documentation, review-thread resolution and no bypass. Add only the new
   **Dependabot Merge Ready** Actions context to the main rule. Audit inherited
   and classic protections; inaccessible APIs are not evidence of absence
   Verify the active native PR rule and thread-resolution requirement without
   changing the existing approval count. Keep activation disabled if either
   native rule proof or the separate owner no-bypass audit is incomplete
4. Enable native auto-merge with squash retained. Inspect outstanding bot requests
   while the flag stays false. Do not arm unvalidated PRs manually
5. Set `DEPENDABOT_AUTO_MERGE_ENABLED=true` last, dispatch the coordinator on main,
   observe failing PRs staying blocked, and verify actual merged SHA main CI/docs

Turning the flag off prevents new approvals and later reconciliation cancels bot
requests; it is not a synchronous emergency stop. Disable the repository feature
or cancel outstanding native requests for an immediate stop. Missing custom labels,
release-environment protection and token-scope activation need explicit approval.

References: [Dependabot automation](https://docs.github.com/en/code-security/tutorials/secure-your-dependencies/automate-dependabot-with-actions),
[workflow events](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows),
[GITHUB_TOKEN recursion](https://docs.github.com/en/actions/concepts/security/github_token),
[native expected-head input](https://docs.github.com/en/graphql/reference/pulls#enablepullrequestautomergeinput).
