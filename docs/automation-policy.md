# CI, dependencies, and public operations

InnoFlow follows the common InnoSquad automation interface, with its own explicit
job inventory. This is an adaptation of InnoDI's prepared coordinator and
InnoRouter's full-source path policy; their package graphs and job names are not
interchangeable. Runtime APIs and release/performance thresholds are unchanged.

## Validation and changed paths

Every validation event creates **CI Plan**, **CI Required**, and the existing native
**Build Documentation** check. Workflow-level path filters are deliberately absent.
The planner uses the exact event base/head and Git's NUL-delimited name/status
stream. It includes deleted paths and both old/new names of renames or copies.
Unknown paths and empty diffs select full validation; malformed input, unavailable
anchors, or Git failure fail closed. The final evaluator rejects missing,
duplicate, unknown, failed, cancelled, or unexpectedly skipped job results.

- Source, macro, test, and live example changes preserve the complete prior CI
  graph: strict Debug/Release tests, macro fallback, API baseline and previous-stable
  migration consumer, both sanitizers, coverage, static principles/negative controls,
  five platform builds, four focused runtimes, sample package/platform builds and UI
  smoke tests. DocC is part of the same required aggregate
- Main/develop pushes, manual/merge-queue validation, `release-validation`, and
  verified Dependabot PRs select the full graph. `run-asan` selects ASAN in the
  main CI plan, including later revisions. The separate ASAN entry point remains a
  manual diagnostic, avoiding a second skipped PR check with the same name
- Markdown outside the source trees selects the jobs that read it: lint (fence
  syntax, the fence ledger and the copyable examples), DocC and the static
  principles, which keep coverage as their original execution dependency. A
  diff the planner proves to be prose selects lint and DocC alone. No build,
  test, sanitizer, simulator or API job reads Markdown; Markdown in a source
  tree and `docs/contracts/` keep the full graph. Declared individual workflow
  changes select their affected groups. Shared orchestration (the planner and
  its proofs), manifests/locks and unclassified tooling select the full graph.
  See the executable map in `scripts/ci-policy.py`
- A change limited to paths that no selectable job of this graph reads selects
  the policy job alone:
  - the Kotlin and TypeScript packages (`kotlin/`, `typescript/`, apart from
    their Markdown) and the multiplatform tools. Multiplatform CI builds and
    tests both packages for every pull request
  - the workflows the graph neither calls nor reads: Multiplatform CI and its
    two release workflows, the Swift 6.2 lane, the benchmark, measurement and
    runtime probe workflows, and the coordinators. The policy job holds every
    workflow to the linter, the pins, the timeouts and the shell, efficiency
    and macro-operations checks
  - the CI automation that only the policy job, CI Plan, the two aggregates and
    the coordinators run (`AUTOMATION_TOOLS`): the Dependabot, capacity rerun,
    metadata, documentation publisher and merged-PR coordinators, the public
    operations and workflow lint checks, and their tests. The policy job runs
    each check and every test in `scripts/tests` for every plan
  - `.coderabbit.yaml`, which no job reads

  The efficiency contract (`check-ci-efficiency.rb` and its selftest) selects
  the static principles as well, which run it again.
  `scripts/tests/test_ci_policy.py` rejects these declarations once a selectable
  job, a reusable workflow, Swift code or a file outside the reviewed readers
  names such a path, and pins the files that name Markdown and where they run:
  a job that a Markdown change does not select reaches none of them, directly
  or through the scripts it names. Until 2026-12-31
  these paths and unproven Markdown selected the full graph, so a lockfile
  update of the TypeScript package or a coordinator fix with its documentation
  ran all 26 macOS jobs. A verified Dependabot PR still selects the full graph
  by identity, and so does `main` after such a merge: `main` reuses a pull
  request's verification only for a full plan
- Selected jobs must succeed. Unselected jobs must be skipped. **Build
  Documentation** is an always-running validation aggregate for the existing
  protected context; it verifies the plan and the selected reusable DocC result
- Policy and planner changes are themselves tested with positive/negative fixtures.
  Matrices remain `fail-fast: false`, and no existing check uses `continue-on-error`

PR validation has read-only tokens, no release secrets, no persisted checkout
credentials, and no deployment. The metadata-only coordinator is a separate
trusted-main workflow. A successful metadata test suite is not live auto-merge
proof, Apple runtime evidence, or release readiness.

## Dependencies and lock coherence

Dependabot checks GitHub Actions every Monday at 09:00 Asia/Seoul (five open
version PRs), and Swift at 09:30 (three). Minor/patch updates are grouped as
`actions-minor-patch` and `swift-minor-patch`. SwiftSyntax is excluded from the
low-risk group using its normalized name `github.com/swiftlang/swift-syntax`.
Majors and all SwiftSyntax changes remain individual PRs and are **eligible** for
the same guarded auto-merge only after full exact-head CI succeeds.

The Swift inventory is `/` and the live consumer
`/Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage`. Historical test fixtures,
generated DocC packages and scratch consumers are intentionally excluded.
`release-validation` is requested alongside existing ecosystem labels. Missing
custom labels do not authorize reduced bot checks; identity independently selects
full validation. Creating labels is a separate owner-approved settings action.

`scripts/check-public-operations.py` requires the root, sample package, sample
Xcode workspace and DocC SwiftSyntax lock versions/revisions to agree with the
manifest's reviewed 603/604 range and DocC generator. Regenerate lockfiles with
SwiftPM from their actual manifests; do not fabricate origin hashes or loosen
frozen resolution to make CI green. A coordinated major proposal must update the
manifest range, all four locks, generator metadata, compatibility assertions and
relevant docs together while preserving Swift 6.3 primary, Swift 6.4 validation,
default/fallback build paths and existing performance contracts. Matching prebuilts
are optional availability; only artifact evidence proves their use. Additional
mandatory SwiftSyntax compatibility jobs exercise 603.0.0 on Swift 6.3 and
604.0.0 on Swift 6.4, while every prior primary job validates the committed 604
resolution. See [integration evidence](DEPENDENCY_INTEGRATION_2026_09_30.md).

## Candidate release and publication

InnoFlow retains its stronger existing release pipeline instead of replacing it
with a simpler shared template:

1. **Release Preflight** on exact main SHA runs all 28 required checks in isolated
   hosted CI jobs, including pinned tvOS/watchOS runtimes
2. After separate tag authorization, **Release Evidence Producer** binds the
   exact tag/SHA to successful CI preflight and records raw artifacts/provenance
3. **Release Gate** validates exact-tag evidence and runs verify-only by default:
   `publish_release=false`. Its existing input is the Flow spelling of the common
   `publish=false` contract
4. Separate publication approval with `publish_release=true` is gated by all
   existing evidence and the `release` environment. Publication binds checkout,
   DocC artifact/checksum and a final remote tag recheck to the candidate SHA

A tag is already public SwiftPM publication, even before a GitHub Release. Do not
create tags from an unapproved candidate run. Local static/selftests are diagnostics,
never substitutes for the 28-check required CI bundle. Live environment protection, repository
settings, tags and releases are not changed by this implementation. See
[RELEASING.md](../RELEASING.md).

## Documentation and OSS

Read-only reusable DocC validation is required through CI when selected. Main
publication consumes only the successful current-main CI artifact, including a
verified actual bot post-merge recovery run. A separate trusted-main API-only job
checks workflow/run/attempt/job and artifact provenance and rechecks current main
before Pages deployment. It never executes origin-run source or artifact contents
with a write token. Ordinary branch/manual CI and PRs cannot publish docs.
Standalone numeric-tag/manual Docs runs also must resolve to current main for
publication; an old tag cannot roll back the single live documentation root.

The publisher identifies its source by the run's workflow file path and workflow
ID, checked against the workflow the Actions API returns for that file. A run's
`name` and `display_title` are its `run-name`, which `ci.yml` sets per event, so
neither selects a source: no workflow may compare `workflow_run.name` or
`workflow_run.display_title` (`scripts/check-public-operations.py`), and
`scripts/publish-docs.py` reads the title only as the recovery marker it then
verifies against the merged PR. `scripts/tests/test_publish_docs.py` derives its
transcript from `ci.yml` and `docs.yml` — the evaluated `run-name` and every proof
job's steps with the conclusion the event gives each `if:` — so a workflow change
the publisher does not follow fails that suite. From 2026-10-03 until this rule the
deploy job matched the literal name `CI`, so every main CI notification was skipped,
and the script would have refused the same runs for the metadata step that
`CI Required` skips on every push.

A source notification is not guaranteed. Of the 254 CI runs completed since the
publisher existed (measured 2026-12-06), GitHub started no publisher run for any of
the six recovery runs the coordinator dispatched with `GITHUB_TOKEN`, one for each of
the sixteen runs that token only re-ran, and none for two of the other 232. The
publisher therefore also runs on a schedule as a reconcile. Its cron asks for a run
every three hours, but GitHub starts scheduled runs best-effort, with no
execution-time guarantee: from 2026-12-07 to 2026-12-10 it started seven, 8.3 to 15.6
hours apart, so the reconcile bounds no publication delay. Its read-only
`select-source` job reads current main and ends when Pages reports `succeed` for that
commit. Otherwise it lists the successful push and dispatch runs of `ci.yml` and
`docs.yml` for that commit and proves the newest of them, up to `CANDIDATES` in
`scripts/publish-docs.py`, with the proof a notification gets. Only a proven run
reaches the deploy job, as the notification GitHub would have sent; that job proves it
again and creates nothing when the commit went live while it waited in the Pages
queue. A notification admits main push CI runs and standalone `Documentation` runs
only: a dispatched CI run, a recovery run included, reaches the deploy job through the
reconcile alone, because only its title tells it from a manual dispatch, which the
publisher always refuses and which therefore has no place in the Pages queue. An
unprovable source is logged with a warning and does not fail the run: no
schedule can restore an artifact after its seven-day retention, and the next verified
main run or a manual `Documentation` run on main publishes. A green scheduled run is
therefore no statement about the site. It speaks for the commit that was main when its
select job read the ref: that commit was already live, had no successful source run
yet, was published by the run, or went live while the deploy job waited in the queue.
With the warning it means that none of the newest `CANDIDATES` successful source runs
of that commit could be proven. When the commit has more such runs, the warning counts
the older ones the job did not read: a provable run can remain among them, and the
same selection repeats until a newer source exists. The manual `Documentation` run is
such a source: its own notification publishes it, and a later selection would prove it
first. A commit that becomes main after the selection is not that run's to publish:
its own notification or the next scheduled run does that.
`scripts/check-public-operations.py` holds the publisher workflow as reviewed and
compares every line outside comments with it, the checkout pin aside, so a trigger,
permission, condition, step or runner changes only together with that copy; no
scheduled publication has been observed in production before this workflow runs from
main.

A run that turns green when only its failed jobs run again, by hand
(`gh run rerun --failed`) or by automation ([capacity reruns](CI_GATES.md#capacity-reruns)),
is a source like any other. The proof
reads the run's latest attempt, and that attempt reports each job it did not run
again as a new job of its own: a new ID and check run in the run's check suite, its
own `created_at` and `run_attempt`, and the earlier execution's runner, times,
conclusion and steps (CI runs 48841260741 and 50959773427, read 2026-12-26 and kept
in `scripts/tests/fixtures/rerun-failed-jobs-api.json`). A job's `run_attempt` is
therefore the attempt that reports it, not always the one it ran in, while
`docs.yml` names the Pages artifact by the attempt its documentation job ran in.
Until this rule the publisher required the artifact of the latest attempt, which
such a run does not have: Publish Documentation run 48914253899 and reconcile
48939571784 refused main CI run 48841260741, green in attempt 2 with the
documentation job of attempt 1, and the site kept older documentation. The
publisher now reads the attempts from the first and takes the earliest whose
documentation job reports the latest attempt's execution (`EXECUTION` in
`scripts/publish-docs.py`): that attempt ran the job, and its own record of the job
is proven as the latest attempt's is, by its check run of GitHub Actions in the
run's check suite, its `run_attempt` and its steps. A job that no earlier attempt
reports ran in the latest attempt. Only the artifact of the attempt that ran the
latest attempt's documentation job is published: an execution that a later attempt
replaced is never deployed, and no other attempt's artifact stands in for a missing
one. Every job record the proof reads must carry the run and the attempt that
listed it. `docs.yml` keeps each Pages artifact for seven days
(`ARTIFACT_RETENTION_DAYS`; the suite holds the two together), up from three, so
that a run that turns green days after its documentation job ran still has the
artifact; one is about 1.4 MB. An expired artifact leaves the run's listing without
a trace, so the refusal names the attempt and the retention, and a manual
`Documentation` run on main publishes instead.

Deploy jobs share the `pages` concurrency group and run one at a time, and with
`queue: max` a job that waits there keeps its place. GitHub's default queue holds one
waiting job and cancels it for the next arrival, but here an arrival supersedes
nothing: every deploy job proves its own source against current main immediately
before its one create, so a job for a commit that is no longer main is refused
whenever it runs, and the job for current main publishes whatever arrived around it.
Under the default, with one deployment running and the deployment of current main
waiting, a third job that the publisher then refuses (a late source of an older
commit, a manual `Documentation` run of another ref) would cancel that publication and
leave it to the next reconcile, whenever GitHub starts it. The cost is that such a job
now runs to its refusal, a failed run instead of a cancelled one, and that every
waiting notification for one commit deploys it again; a scheduled job still creates
nothing for a commit that is live. GitHub documents the queue as holding up to 100
waiting jobs, cancelling arrivals beyond them, and as first in, first out by the time
each job began to wait, without guaranteeing that order; the publisher relies on no
order. The same documentation calls concurrency and environments unconnected and says
nothing more about a queued job that names an environment: `github-pages` has only its
branch policy (read 2026-12-06), and every deploy job runs from `main`. No two deploy
jobs are known to have waited together: the 27 main push CI runs that succeeded since
the publisher existed finished at least four hours apart, and each of the four
successful deployments took under half a minute (measured 2026-12-06). The queue has
therefore not been observed in production. The reviewed publisher copy holds the queue
line like every other, and `QUEUE_LOCATIONS` exempts exactly that key from actionlint
1.7.12, which predates `concurrency.queue`.

The Pages publisher accepts only `succeed` as completion and preserves its bounded
polling, API-error budget and cancellation behavior. The official REST response
schema additionally defines `syncing_files`, `finished_file_sync`, `updating_pages`
and `purging_cdn` as intermediate states; these continue polling. So does
`deployment_queued`, which that schema does not list: the live API returned it as
the first status after a create, when publish run `36887168389` (2026-10-01) logged
`Unknown Pages status 'deployment_queued'` and cancelled its own deployment. It was
observed, not inferred, and `actions/deploy-pages` at the commit the publisher cites
also keeps polling a status it does not list. Every other unrecognized value is
still diagnosed exactly with escaped representation, and cancellation of the known
deployment is requested once, without creating another one. The failed publication
before it (run `36854902983`) did not log its response status, so that value remains
unknown; local state-machine tests do not prove that a live deployment leaves
`deployment_queued` or succeeds.


SPI configuration uses the existing external DocC site rather than promising that
SPI runs Flow's custom multi-target generator. Registration and current-version
indexing are separate facts; see [SPI policy](SWIFT_PACKAGE_INDEX.md). Existing
LICENSE, CONTRIBUTING, SECURITY and conduct policies remain in force.

## Activation is separate

On 2026-09-30 the inspected main ruleset `15900286` strictly required **CI Required**
and **Build Documentation**, pinned to GitHub Actions app `15368`, with PR review
thread resolution and no bypass actors. Auto-merge was disabled. The release-tag
ruleset `24190928` was present. Classic protection returned 403 and was not assumed
absent. This PR preserves those contexts and does not mutate settings.

See [Dependabot activation and safety contract](dependabot-auto-merge.md) for the
additional Ready context, native feature, dedicated job scopes and flag-last order.

## Ready transitions, exact caches and main proof reuse

The standardization reference is InnoDI PR #50 at commit
`ffaab38bb63ead5c2aa3374b0f7c2900ec83e9c8` (tree
`d1a8fffac0b4c889583774c5fd74a1c67abff0df`). Flow's jobs, consumers and release
contracts remain its own inventory; no DI job names or performance-history
writer are introduced.
The subsequent DI fix at `1e334b1b0f0da84bc0c9a921d0df2383541cc148` (tree
`3d95cd94ce6598e19cf9e6ca47dbee187641ad4b`) changes only history shell guards
and their portability regressions. Flow has no history writer or corresponding
bare-conditional shell guards, so that delta needs no Flow code adaptation.
The subsequent trusted transport/source fix at
`ba42609324767f28588e302473561800c80228fb` (tree
`c3ec46a19cffe967aa630d84be8c360aa6133606`) is adapted to Flow's own coordinator
inventory, including immutable inspector source attribution for empty skipped
matrix-name expressions.

`ready_for_review` is metadata eligibility only. It invokes the trusted native
**Dependabot Ready** reporter, not the heavy CI graph. Open, synchronize, reopen,
base retargeting and changes to `release-validation` or `run-asan` still plan PR
validation. Reserved label names are compared case-insensitively, matching native
workflow expressions. Making a PR Ready does not grant CI success, invalidate an
actual failure, or bypass native review rules.

Title/body edits and unrelated label additions/removals create a `CI metadata-only v1`
run with its own per-run concurrency key. Every validation job is skipped, so it
cannot cancel real validation. Its **CI Required** / **Build Documentation** gates
keep those names but skip their own aggregation: the `Verify prior validation for
metadata` step only mirrors the latest real validation of the exact head, live base,
workflow and label set. It waits a bounded time for that validation, at pauses
growing from 30 seconds to five minutes, and retries transient GitHub API
failures and rate-limit replies within the same bound, but never synthesizes a
pass. A 403 that GitHub does not mark as a rate limit still rejects at once.
Base edits and missing label identity select real validation. No-op recognition
binds the immutable workflow blob, merge parents, run/attempt, complete skipped
job inventory and native check provenance. Titles alone are never proof. Pending
or unverifiable newer metadata blocks bot readiness and makes main reuse fall
back to full validation. Verified completion wakes reconciliation of the latest
real CI and native Ready, including when Ready was already green.
CodeRabbit writes no summary into the PR description (`high_level_summary: false`
in `.coderabbit.yaml`): it rewrote the description after every review, and those
edits started 21 of the 41 metadata-only runs among the last 100 CI runs on
2026-12-31. It applies no label either (`auto_apply_labels: false`).
`scripts/tests/test_ci_policy.py` holds both settings as the booleans the file
parses to under `reviews`, each set exactly once.

The coordinator skips non-PR CI notifications before allocating an inspector and
skips the Ready planner when its authoritative target list is empty. It starts a
job for a `workflow_run` notification only when that notification can change
the job's decision: one inspector per review notice, the Ready planner only for
a verified bot and a terminal reporter, and the metadata rerun writer only for
a completed CI run. Jobs lost to runner capacity are rerun by a separate
workflow ([capacity reruns](CI_GATES.md#capacity-reruns)). See [the shared request budget](dependabot-auto-merge.md#the-shared-request-budget).
Main push, schedule and manual post-merge recovery retain their separate
admission path.

The existing required policy job runs `scripts/check-ci-workflows.py`, pinning
**actionlint 1.7.12** and the platform archive SHA-256. It bounds downloads, extracts
only the verified regular executable, and disables optional host-dependent
shellcheck/pyflakes integration. Its reviewed `concurrency.queue` compatibility
exceptions (`QUEUE_LOCATIONS`) match exact diagnostic file, line, column, kind and text; other
workflow errors remain blocking. All runner job timeouts were already explicit
and are retained without lowering validation budgets.

Dependency caches contain only SwiftPM repository mirrors and downloaded prebuilts.
They never contain `.build` products, test results, coverage output, DerivedData,
DocC output, release evidence or reusable pass/fail verdicts. Each validation job
uses an explicit profile; platform and SwiftSyntax matrix cells also use explicit
variants. Exact keys bind the full Apple Swift/Xcode/SDK, OS-build and architecture
identities, repository manifests/resolved locks and the cache helper contract.
SDK identity retains the exact version/build/path returned for every listed SDK.
Identical section/display/identifier rows may repeat in Xcode's output; each
occurrence must resolve to identical SDK metadata before coalescing. Conflicting
rows or changing query results still fail. The profile's required host/target SDKs
must have nonempty application-style build IDs and valid versions/absolute paths.
Unused SDKs retain their raw build strings in the fingerprint without imposing an
application SDK's format. In the observed Xcode 26.6 image, unused DriverKit 25.5
returns an empty build string; no required application SDK is exempted. Missing
metadata fields, failed commands and missing required SDKs still fail closed.
There are no broad restore prefixes. The SwiftSyntax matrix fingerprints only
after its audited lock version/revision has been resolved and verified. Source
fallback, compiler diagnostics, sanitizer flags, frozen sample resolution and
coverage cleanup are unchanged. A cache hit cannot skip any assertion.

Cache `restored` and `report` observations are intentionally fail-closed. A
restored-state error stops downstream validation; a report error fails its job,
including when the report runs under `always()`. Cache availability is optional,
but broken identity/observation is never silently called a successful validation.
Cache timings and hit/miss metadata are observations, not a measured speedup claim.

On a normal single-commit, same-repository squash merge to current `main`, CI may
reuse exactly eleven logical groups from a successful PR run:

- Package Tests (Core), including macro source fallback, all Debug contracts and
  the release evidence parser check of the suite's output
- Package Tests (Release)
- Package Tests (ThreadSanitizer) and Package Tests (AddressSanitizer)
- Package Build on macOS, iOS, tvOS, watchOS and visionOS
- SwiftSyntax Compatibility on Swift 6.3/603.0.0 and Swift 6.4/604.0.0
- Package Tests (Sample), Sample Package Build on tvOS, watchOS and visionOS, and
  Canonical Sample Build
- Canonical Sample UI Smoke Tests
- Focused Runtime Tests on iOS, tvOS, watchOS and visionOS

The source must be the latest run and latest successful attempt of this exact CI
workflow and PR head, with the complete 30-job Flow inventory. Immutable tested
merge parents must equal current merge base/head, and its entire Git tree must
match the new main tree. This includes every workflow, helper and test blob.
GitHub Actions app/suite/job/check IDs, exact check URLs, repository identities,
all referenced reusable workflow SHAs and every required successful step are
verified. Prior-attempt check IDs are accepted only through exact repository-bound
check URLs. Source verification must finish before merge and be at most 24 hours
old both at admission and final revalidation. Metadata reads are bracketed by a
fresh latest-run/attempt and current-main check.

All logical plan requirements stay true. A separate, schema-checked proof changes
only those eleven physical execution outputs. **CI Required** repeats the complete
read-only proof after the fresh jobs finish; evidence that changes or disappears
then fails the aggregate. Before jobs skip, missing/ambiguous/stale proof, API
errors, forks, changed trees, direct/multiple/forced pushes and unsupported merge
shapes fall back to the complete original CI. Ordinary PRs, develop pushes, queue
and manual/recovery runs never obtain reuse permission.

Fresh main work always includes policy, lint and documentation consumer contracts,
coverage and its exact-SHA artifacts, API baseline/previous-stable migration,
static principles and negative controls, both aggregates, DocC upload and
current-main publication checks. Until 2026-12-31 the focused runtime matrices and
all sample build, test and UI work ran again on `main` as well, because each run
selects its simulator. The source run selected its simulators on the same runner
images at most 24 hours before the merge, and the host test groups, which were
already reused, depend on the image in the same way. The owner approved their
reuse on 2026-12-31: a `main` run after such a merge starts 5 macOS jobs instead
of 15. No PR artifacts are
consumed and no check conclusion is synthesized by this optimization. The 28-check required
Release Preflight, tag-bound evidence producer and explicit
`publish_release=false`/publication approval contract are unchanged. Successful
PR reuse is ordinary CI evidence, never a replacement release receipt.
