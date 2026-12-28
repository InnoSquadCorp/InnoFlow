# Validation gates adopted from InnoRouter

Reviewed on 2026-09-17 against InnoRouter commit
`5edd743b66772c724391f1224a674a3c8fb537a2`. InnoRouter remains unchanged.
The implementation borrows its validation contracts, with InnoFlow-specific
modules and candidate evidence. That comparison is historical provenance.
InnoFlow 6.1.0 was published on 2026-12-24; this guide describes the current
development validation workflow, not a new release receipt.

## Comparison and scope

| InnoRouter gate | InnoFlow treatment |
| --- | --- |
| Validated LCOV, numerical floor, component visibility | Added `run-coverage.sh`, exporter, validator, required-module policy and adversarial controls. All production modules stay visible in one report; no SwiftUI/macro source exclusions were copied. |
| Reusable coverage gate required by release | Both CI and CD call `coverage.yml`; missing, failed, cancelled or skipped release coverage blocks publication. |
| Separate reusable-workflow concurrency namespaces | Enforced by `check-coverage-workflow.rb`, including duplicate namespace negative controls. |
| Validation of the gate scripts themselves | CI runs `--static`, gate negative controls and independent consumers. The static mode includes API comparison builds and sample/document typechecks; it omits the full Debug/Release/sample runtime suites, which have separate jobs. |
| Independent macro-first consumer | Already covered by InnoFlow's external package compile contracts and Catalyst consumer; do not introduce a second fixture with weaker coverage. |
| TSan/ASan and platform runtime | Existing InnoFlow workflows and evidence policy remain authoritative. Coverage does not replace these gates. |
| DocC and release metadata | Existing DocC pinning, documentation parity, tag policy and release-evidence checks remain in place. |
| Per-product API snapshots and symbol budgets | InnoFlow has five public products. The compatibility checker compares all five against `STABLE_VERSION` and fails when the published tag is missing. The versioned [6.0 inventory](API_BREAKAGE_6_0.md) classifies the historical major change; no general symbol-budget policy is claimed. |
| Compile every annotated documentation code block | Every Swift fence is digest-bound in the [review ledger](contracts/doc-swift-fence-review.tsv): current examples compile in complete or explicit contextual fixtures, installation fragments become manifests, and historical snippets remain non-copyable. Named example tests must execute. Syntax parsing alone is insufficient. |
| Published 5.x-to-6.x migration consumer comparison | `check-migration-consumer.sh` builds the exact annotated 5.1.1 baseline and current checkout, checks behavior/tests and effect-extension contracts. This is separate from the ongoing stable API comparison. |

## Local execution

The required 28-check release matrix remains CI-only under the 2026-09-29
execution policy and 2026-10-06 runtime policy below. Do not install
its simulator runtimes or collect final release receipts on the user's Mac.
The commands below are development diagnostics, not release approval; see
the CI-only release pipeline below.

```bash
scripts/principle-gates.sh --static
scripts/principle-gates-selftest.sh
```

Static mode is not build-free: SwiftPM's API diagnosis compiles the current and
baseline products, and the sample guidance check typechecks SDK examples.
Both API jobs fetch full Git history so published baseline tags are available;
missing tags remain errors. The full `scripts/principle-gates.sh` runs its own negative controls before the
existing Debug/Release/sample runtime checks. Coverage is a separate explicit
command and required CI/release job to avoid silently doubling the cost of
every local principle-gate invocation.

Each coverage invocation creates a fresh `.build/coverage/run.*` directory,
retains a PASS/FAIL status, test log, LCOV, per-module summary and before/after
candidate snapshots. A source/policy change during execution fails the run.
The aggregate floor and required executable modules live in
[`coverage-policy.json`](contracts/coverage-policy.json): **85%** overall and
nonzero instrumentation for Core, Macros, SwiftUI and Testing. The `InnoFlow`
facade mainly declares/re-exports APIs; any instrumented lines it emits are
also included, without requiring declaration-only files to report execution.
Empty reports,
duplicate records, invalid or inconsistent counts, non-production paths,
missing modules and below-floor results fail before any publication step.
LLVM's documented-by-output LF/LH macro-region surplus is preserved when it
is internally consistent with DA rows; an empty DA set cannot claim positive
coverage. Numerical coverage describes instrumented source lines, not branch
exhaustiveness, device usability or VoiceOver behavior.

The exporter includes every test binary produced by SwiftPM rather than
assuming one monolithic test bundle. It rejects missing/stale profiles and
does not replace a report when LLVM fails. SwiftUI and compiler bootstrap
lines remain visible, even when unreachable from the host unit tests.

## CI and release behavior

`CI Plan` selects jobs from the exact event's changed paths and approved reuse
proofs. Independent validation jobs depend only on that plan, including coverage
and principle gates. Code events cancel superseded validation; ordinary label
and non-base PR edits verify prior exact-head evidence in a separate metadata
queue. `release-validation` and `run-asan` affect the validation plan.
ASan is owned by the planned main CI job and follows later PR revisions;
the standalone ASan workflow is manual-only. Dependabot groups minor/patch
updates by ecosystem. See [the automation policy](automation-policy.md).

`CI Required` is the stable branch-protection surface. It runs after every
planned CI job and fails when a selected result is failed, cancelled, skipped,
missing, duplicate or unknown. Unselected jobs must be skipped. Documentation
has its own stable `Build Documentation` aggregate. Inspect the exact head's
plan and results; a skipped job alone cannot be called a pass.

Debug tests, Release configuration tests, platform builds, focused runtime
tests and the canonical sample build begin independently after CI Plan.
Each focused runtime job creates its simulator shut down, builds with
`run-focused-platform-runtime-tests.sh --build-for-testing`, and boots the
simulator only for discovery and test execution, which reuse those products.
A booted simulator competes with the serial build for the macos-26 runner's
three CPUs and 7 GB of memory: while the visionOS simulator stayed booted, its
build took a median of 38 minutes against 12 to 16 on the other platforms and
approached the 60-minute job limit. The build-only option is never valid
release evidence.
The CI principle job runs static contracts, negative controls and independent
consumers; `check-release-configuration.sh` retains the optimized build, full
Release test suite and isolated timing baseline. The unqualified
`principle-gates.sh` command remains a complete sequential suite executed in
the CI release preflight, not a required local task.
The default-isolation consumer builds `nonisolated` features in a Swift 6
target with `.defaultIsolation(MainActor.self)`, with and without the
approachable-concurrency upcoming features, and checks that the unmarked
composition is still rejected for its `Sendable` key path.

`Package Tests (Core)` keeps a copy of the host suite's merged output in the
runner's temporary directory and passes it to
`scripts/check-swift-test-evidence-output.rb`. That step applies
`release-evidence-output-parser.rb` with the `swift-6.3-toolchain` entry of the
release evidence policy, the code and the numbers Release Preflight uses for
that check: paired run, suite, test and case events, the exact test count, the
run count and the required suites. A suite that the policy or the parser does
not fit fails in the pull request instead of in a preflight on main. The step
first compares the job's compiler with the Swift line of the entry. When the
job runs a selected subset of the test targets, only the events are checked
and the log states that the policy entry was not evaluated; a partial run is
never reported as the complete suite. The step writes no receipt, manifest or
artifact, so a pass is a CI diagnostic and never release evidence. CI has no
complete host run on Swift 6.4 and no filtered sanitizer run: the static policy
gate derives the numbers of `swift-6.4-toolchain`, `full-principle`,
`tsan-focused` and `asan-focused` from the source inventory, and their real
output is first read in Release Preflight.

`Core and Sample Packages (Swift 6.2, advisory)` in `swift-6-2.yml` builds the
core package and its tests, runs the tests, builds the release configuration and
runs the canonical sample package's tests with the minimum compiler, Swift 6.2
(Xcode 26.3 on `macos-15`). It is not in
`CI Required`, branch protection or the 28 release checks, so it gates no merge
or release and a red run has to be read. It runs when a change to a source, a test, the
manifest, the lock file, the sample app or the workflow itself is pushed to `main` or to a branch
whose name contains `swift-6.2-`, and by manual dispatch; to check a branch
before it merges, run
`gh workflow run swift-6-2.yml --ref <branch>`. It has no `pull_request` trigger,
because the Dependabot merge policy requires every check on a pull request's head
to succeed and the shared macOS runners are the bottleneck of pull request
validation. That policy reads the checks of the commit, whatever event started
them, so a dispatch on a Dependabot branch can hold back its auto-merge while the
latest run on that commit is pending or red. It is not a gate there either: a run
does not make the policy evaluate the pull request again, so one approved before
the run can merge without its result. To check such an update without that effect,
run the lane on another branch that adds a commit of its own.
`check-ci-efficiency.rb` holds the triggers and commands. The lane
covers the macOS host with the locked SwiftSyntax only: no other platform, no
simulator, not the sample's Xcode app target or its UI tests, and not the
`Tools`, benchmark or consumer fixture packages, which require Swift 6.3
(`Benchmarks/Comparison`: Swift 6.4).

`Release Gate /
release-evidence` requires `release-coverage` and the five-platform package
build matrix before processing candidate evidence. Each platform job builds
both the library and the canonical sample feature package, so a tag cannot
bypass the sample's tvOS, watchOS, or visionOS compile contract. The reusable
job has its own bounded
runtime and namespace; caller jobs deliberately have no `timeout-minutes`
because GitHub does not support it on reusable-workflow calls.

Workflow mutation tests exercise bypass attempts, conditional execution,
ignored failures, missing artifacts and concurrency collisions. Coverage
unit tests exercise malformed reports, module omission, floor changes,
multiple SwiftPM test bundles, stale profiles and failed LLVM exports.
The canonical release-evidence policy also requires the `coverage` command at
the legacy `local-preflight` stage, now executed in CI. The current policy
requires 28 checks; earlier adoption counts are historical.

## Capacity reruns

When the hosted macOS runners (`macos-26`, `xcode-27`, `macos-15`) run short,
GitHub cancels a queued job before any step runs and annotates it with "The job
was not acquired by Runner of type hosted even after multiple attempts". Nothing
in the change failed, yet `CI Required` then rejects the run ("expected
success, got 'abandoned'"), and nothing reran such a job on its own except one
first-attempt rerun of a pull request validation. In December 2026 a validation
needed up to five attempts, a lost job waited between a quarter of an hour and
seven hours before GitHub cancelled it, and nothing reran a failed `main` run.

`ci-capacity-rerun.yml` runs `scripts/ci-capacity-rerun.py`, which requests a
rerun of the failed jobs of a run (`POST …/rerun-failed-jobs`) only when all of
this holds:

- The run is a run of `ci.yml` or `swift-6-2.yml` in this repository: the
  validation of an open pull request into `main` whose title binds the pull
  request and its current head, or a push or dispatch run on `main`. A `ci.yml`
  run on `main` must be for the current tip. Metadata-only runs, forks, other
  branches, merge queue runs and every release workflow are left alone.
- It is the newest run of its concurrency queue. A rerun joins the queue again,
  where `ci.yml` cancels every other run and `swift-6-2.yml` replaces the one
  that waits, so an older run is never rerun. The queues are the workflows'
  concurrency groups: the validations of a pull request, the push and dispatch
  runs of a workflow on `main`, and each `ci.yml` dispatch that verifies a
  Dependabot merge (`CI / Dependabot merge #<N>`), which `ci.yml` queues by its
  pull request, apart from the other runs on `main`.
- Its latest attempt failed or was cancelled, and the run has had fewer than
  eight attempts, counting the first and every rerun a person started. Eight
  attempts keep a run trying for hours; then a person decides.
- Every job of that attempt that did not succeed or skip either lost its
  runner, that is, it was cancelled with no runner and no step and GitHub's
  capacity annotation is its only failure annotation, or it is an aggregate
  gate (`CI Required`, `Build Documentation`) whose aggregation step alone
  failed. At least one job lost its runner. A failure, a timeout, a job a
  runner took, a cancellation by a person or by a newer push, and the capacity
  notice without the failure annotation each keep the run's verdict.
- Each failed gate blames only jobs that lost their runner. `ci-policy.py`
  gives a gate's rejection as an error annotation titled `CI policy rejected`
  as well as in the log, and a gate that compares job results names the first
  job whose result is not the expected one, starting with `CI Plan`: a gate
  checks that job before it reads its outputs, the plan and the reuse proof,
  which are empty when the job lost its runner. The reason must say that a job
  expected to succeed reported `abandoned`, as a job without a runner does, or
  `cancelled`, or that a gate failed whose own reason blames such a job:
  `CI Required` compares `Build Documentation` before the documentation job.
  Any other reason keeps the run's verdict, among them a reuse proof older than
  24 hours ("source verification is stale or from the future"), which no rerun
  can freshen: `main` run 51803175937 lost runners in attempts 3 and 4 while
  its gate rejected exactly that. So does a gate that gives no reason, as every
  gate did before `ci-policy.py` annotated its reason. A rerun checks out the
  commit its run started with, so a run that started before that change keeps
  its verdict in every attempt.

Right before the request the script reads the run, its queue, the pull
request head or the tip of `main`, and last the queued and in-progress runs of
each release workflow again. One decision sends at most one request: after an
unknown reply it reads the run back, an attempt that did not appear fails the
job, and a later wake-up decides afresh. The jobs of the new attempt decide
every check. The required checks and the 28 release checks are unchanged, and
a job that loses its runner in all eight attempts stays failed for a person: a
missing runner is retried, never waived.

GitHub counts a list apart from the page it returns, and while runs start and
end, as they do around the completion that wakes this job, the count can
disagree with the runs listed. The shared pager then rejects the read as
"truncated API pages", which refused four due reruns on 2026-12-26 and
2026-12-27 and left them to a person or to a scan hours later. The script
sends such a read again after 5 and then 15 seconds, at most four times in one
run of the job; a read that still disagrees refuses that run's rerun and names
the list. A newer run of the queue can start during a pause, and the rerun
would cancel it, so when a pause falls among the reads right before the
request, the script makes all of them again and requests the rerun only after
a round without one. The shared client's own pauses count too: it sends a GET
again after 5 and then 15 seconds when GitHub answers with a server error
(500, 502, 503 or 504), at most four times in one run. The script reads each
release workflow's own lists, which change only when a release run starts or
ends, rather than the repository's, which change with every run.

The job runs when a run of either workflow fails or is cancelled, when a
release run (`release-preflight.yml`, `release-evidence.yml`, `cd.yml`)
completes, hourly at minute 23, and by dispatch on `main`. A notification only
names a run; the script reads everything else from the API. Release runs are
evidence or publication that only a person starts (`RELEASING.md`), so none is
rerun here. While a release run is queued or in progress, every rerun waits,
because its jobs would compete with the release for the same few macOS runners:
once the read before a request finds one, that request and every later one of
the same wake-up wait, and the release run's completion starts a scan. A
release run that starts after that read can still meet the rerun's jobs, since
nothing serializes the two workflows. The scan considers the newest run
of each queue created in the last three days and catches a completion that no
notification announced. The completion of an attempt that a job token
requested is announced as well (PR 115 on 2026-12-18). GitHub starts scheduled
runs only when it can, and here it started two of the first sixteen hourly
scans after this workflow was added, so the scan is a backstop and no promise:
a notified run is decided once, and a run that a refusal or a missing
notification left failed waits for the next scan that starts, or for a person.

The metadata-only `CI Required` and `Build Documentation` of a pull request are
not rerun when its validation restarts: they fail again as soon as they see a
failed attempt, and waiting would poll for hours. Once the validation succeeds,
the coordinator's `metadata-rerun` reruns a metadata run that failed before
([Dependabot auto-merge](dependabot-auto-merge.md)), but only while the
verifier can accept the evidence. A rerun of failed jobs lists every job in
its new attempt, and a job it did not run again keeps the completion time of
the attempt that ran it, while the metadata verifier accepts the validation's
`CI Required` and `Build Documentation` only within 24 hours of their
completion. When the documentation gate succeeded more than 24 hours before the
validation turns green, the coordinator leaves the metadata run failed and says
so in its log. Rerunning all of the validation's jobs (`gh run rerun <run-id>`,
without `--failed`), or a push, gives the gates fresh evidence, and the
coordinator reruns the metadata run once that validation succeeds. Reuse of a
validation by `main` CI also takes only jobs that completed within 24 hours, so
after such a merge `main` CI runs in full.

The job draws on the repository's shared job-token request budget
([the shared request budget](dependabot-auto-merge.md#the-shared-request-budget)):
a few requests for a notification that cannot lead to a rerun; for one that
can, about one more per lost job and per failed gate, and six for the release
workflows' lists right before the request; at most four lists read again and
four GETs sent again in one run, and as many more rounds of the reads right
before the request; and a few per queue for a scan. Its token can write Actions
only to request reruns and reads contents, checks and pull requests. It has no
secret and no `pull_request_target` trigger, and it checks out only `scripts/`
of its own commit. One run decides at a time, and a notification that waits is
not dropped.

`check-public-operations.py` holds the workflow to a reviewed copy.
`check-ci-efficiency.rb` holds its triggers to the current names of the
workflows it follows and requires every workflow with a job off the Ubuntu
runners to be followed, a release workflow, or reviewed as outside the rerun:
manual or tag-only (`asan.yml`, `runtime-provisioning-probe.yml`, `docs.yml` on
a tag), called by `ci.yml`, whose run is the one rerun (`coverage.yml`,
`docs.yml`), or a non-blocking measurement (`benchmark-trend.yml`,
`contract-fixture-measurement.yml`). `scripts/tests/test_ci_capacity_rerun.py`
covers the decisions.

When the documentation job of a `main` run succeeded before a rerun of its
failed jobs, the run keeps that earlier attempt's artifact, and
`docs-publish.yml` publishes it: the publisher proves the attempt that ran the
latest attempt's documentation job and deploys only the artifact of that
attempt ([automation policy](automation-policy.md#documentation-and-oss)).
`docs.yml` keeps the artifact for seven days, so a run that turns green days
after its documentation job ran can still be published. Once the artifact has
expired, the publisher refuses the run, the scheduled `Publish Documentation`
run warns that current `main` is not published, and a manual `Documentation`
run (`docs.yml`) on `main` publishes it.

## Runtime gate policy (2026-10-06)

The owner-approved policy supersedes the earlier 32-check requirement. Only
`runtime-ios-18.5`, `runtime-tvos-18.5`, `runtime-watchos-11.5`, and
`runtime-visionos-2.5` are optional, omitted from the required gate without an
automatic advisory run. [Preflight 37475277403](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37475277403)
could not download any of those exact runtimes from Apple in either arm64 or
universal format before tests ran. Preserve those failures and earlier records;
they do not establish final-candidate legacy runtime coverage and are not PASS.

All four OS 27 runtimes, five SDK checks, three sample SDK checks and toolchains
remain required. Source test inventories and receipt/raw-artifact validators
remain unchanged.
Minimum deployment support remains iOS 18 / macOS 15 / tvOS 18 / watchOS 11 /
visionOS 2. The required 28 checks still need original receipts/raw artifacts
for one exact SHA. A new candidate requires a new successful CI preflight;
the failed run cannot be reused as release evidence.

## CI-only release pipeline (2026-09-29; runtime scope revised 2026-10-06)

- Problem: a local 32-check matrix required large runtime installations and
  local evidence transfers before CI could validate a release.
- Constraints: retain all 28 required checks, exact SHA, Swift 6.3/6.4, five SDKs,
  three sample SDKs, four OS 27 runtime targets, raw evidence, separate public
  tag/Release approvals and fresh GitHub-hosted job isolation. Mulbyul remains excluded. Self-hosted
  runners are not used or required.
- Alternatives: keep local collection; re-execute everything after tagging;
  or execute once on main CI and let the tag producer verify that successful
  exact-SHA run. The third option avoids local installs and duplicate matrices.
- Execution: manually dispatch `Release Preflight` on main, never PR code.
  The required policy generates 28 isolated jobs (maximum concurrency six).
  Swift 6.3 uses `macos-26` / Xcode 26.6; other jobs use `xcode-27` / Xcode 27.0.
  Each runtime job downloads/imports only its exact missing runtime from Apple.
  A final hosted job combines unchanged receipt/raw bytes and independently
  verifies all 28 required checks. Successful artifacts are SHA-bound;
  failure/cancellation artifacts have a distinct name. The producer also uses
  `xcode-27`; no local SDK path or preinstalled custom Swift toolchain is assumed.
- Failure behavior: absent runners/required runtime images leave the gate queued or
  failed. Do not fall back to local execution or remove required checks. The producer
  rejects incomplete/failed, wrong-workflow/ref/SHA, expired or ambiguous runs.
- Validation: workflow/provenance mutation tests and isolated execution-guard
  fixtures run in ordinary PR lint. Actual 28-check release proof requires the
  main CI run. `local-preflight` remains the serialized stage name only.

Runner availability and installed versions were checked against GitHub's
[Xcode 27 image inventory](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
and the successful PR #44 CI log (Xcode 26.6 / Swift 6.3.3). The `xcode-27`
label is a public preview: environment checks fail closed if the selected Xcode
or Swift changes. Runtime provisioning uses Apple's documented
[`xcodebuild -downloadPlatform` / `-importPlatform`](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components).
On macOS 27 a runtime check first registers simulator runtimes that run from a
disk-image fallback mount once, as plain disk images, the procedure of the
image fix for [actions/runner-images#14946](https://github.com/actions/runner-images/issues/14946)
(see `RELEASING.md`).
Provisioning failures, hosted storage limits, or removed pinned images for required
checks are CI failures, not grounds to skip them or run the matrix locally. Failed
jobs can be retried; to repeat already-successful jobs start a new workflow dispatch,
because successful artifacts are immutable and never overwritten.

Every shard, complete preflight and producer artifact transports one
`evidence.tar.gz`. GitHub's ZIP artifact transport
[does not preserve file permissions](https://github.com/actions/upload-artifact#permission-loss),
which are included in receipt digests. The nested archive preserves both bytes
and modes; extraction rejects traversal, links, special files and duplicates.
The final verifier still reopens the original receipts and raw xcresults.

After an approved immutable tag is created at the same SHA, dispatch
`Release Evidence Producer` with `preflight_run_id` and explicit approval.
It downloads the verified CI artifact instead of accepting local intake.
Then run the tag's verify-only `Release Gate`; publication remains a separate
authorized dispatch. This implementation alone is not a successful CI run.

GitHub execution, release approval and publication still require the existing
release process. Local script and workflow checks do not prove a remote run.

## Initial measurement

On 2026-09-17, local Xcode 27 / Swift 6.4 ran 711 runtime tests and 68 macro
tests with coverage; both suites passed. The two test bundles jointly reported
14,127 / 16,304 lines (**86.65%**) with no production-module exclusions:

| Module | Covered / instrumented lines | Coverage |
| --- | --- | --- |
| InnoFlowCore | 7,666 / 8,581 | 89.34% |
| InnoFlowMacros | 2,584 / 3,101 | 83.33% |
| InnoFlowSwiftUI | 116 / 178 | 65.17% |
| InnoFlowTesting | 3,761 / 4,444 | 84.63% |

The 85% aggregate floor is therefore retained from InnoRouter without copying
its native-UI exclusions. The lower SwiftUI result is visible follow-up work;
an aggregate pass is not a claim that every module exceeds 85%. This initial
measurement validates only the recorded source, not Swift 6.3 compatibility
or remote CI. Each subsequent runner invocation retains its own candidate
snapshots and results instead of reusing these numbers as release evidence.
