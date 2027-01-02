# Releasing InnoFlow

This document defines the minimum release quality bar for InnoFlow.

> Runtime gate policy, 2026-10-06: the owner-approved policy supersedes the
> earlier 32-check requirement. The required preflight now has **28 checks**;
> only `runtime-ios-18.5`, `runtime-tvos-18.5`, `runtime-watchos-11.5`, and
> `runtime-visionos-2.5` are optional. They are omitted from the required gate,
> with no automatic advisory run. [Preflight 37475277403](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37475277403)
> could not download any of those four exact runtimes from Apple in either
> arm64 or universal format, before tests ran. Those failures remain historical
> evidence; they are not PASS results or final-candidate legacy runtime validation.
> All four OS 27 runtime checks, five SDK checks, three sample SDK checks,
> toolchains, source test inventories, receipt/raw-artifact validators and exact-SHA
> requirements remain unchanged. Minimum deployment support remains iOS 18 /
> macOS 15 / tvOS 18 / watchOS 11 / visionOS 2. A new candidate requires a new
> successful CI preflight; the failed run cannot be reused as release evidence.

> Execution policy, 2026-09-29: release preflight runs **only in CI**. Do not install
> release-matrix runtimes or execute the release matrix on the user's Mac. Dispatch
> `Release Preflight` on main. The legacy serialized stage name
> `local-preflight` is retained, but all its release evidence is CI-produced.
> Earlier local-execution plans and historical receipts do not override this
> policy. Local static checks and focused diagnostic/fixture tests are allowed.

> Scope revision, 2026-09-18: the owner has removed Mulbyul-specific validation
> from InnoFlow's release checklist. Mulbyul feature/UI/accessibility/VoiceOver
> checks are out of scope, not passed or waived failures. The historical pre-release
> plan is the [pre-release execution plan](docs/PRE_RELEASE_EXECUTION_PLAN_6_0.md), continuing the
> implementation history and reopened checks in [R52–R58](docs/FRAMEWORK_ONLY_REMEDIATION_PLAN_6_0.md).
> The JSON policy and release workflows now use a single InnoFlow candidate;
> retired product SHA/token/checkout/evidence inputs must not be reintroduced.
> InnoFlow's own platform, toolchain, consumer, sample, coverage, sanitizer and
> release-provenance gates remain required.

> Plan revision, 2026-09-23: the [comprehensive review](docs/COMPREHENSIVE_REVIEW_6_0_2026_09_23.md)
> adds selector correctness (R68) and a parent-lifetime contract decision (R69)
> before R59–R67; artifact integrity (F6) and sample guidance (F7) extend R62/R64.
> These dated plans record the remediation scope at that time; they are not
> current completion reports or publishing approval.
> The owner subsequently delegated D1/D2 implementation decisions; the local
> selection and lifetime changes are tracked in the [implementation log](docs/IMPLEMENTATION_PROGRESS_6_0_2026_09_23.md).
> Focused tests do not replace the final candidate-bound platform matrix.

> Publication boundary: the Release Gate has a `publish_release=false` default
> and requires an explicit true dispatch to enter the GitHub Release job.
> The 6.0.2 and 6.1.0 validation and publication succeeded in runs 37826649872
> and 51273972555. Future releases still require their own exact-SHA evidence
> and publication approval.
> A public `6.0.0` Git tag itself exposes the version to SPM consumers and
> requires authorization separate from evidence review or GitHub Release publication.

Current stable public release: `6.1.0` (published on GitHub Releases, 2026-12-24)

Release target: `6.2.0` (candidate prepared 2026-12-30; not tagged or published)

For 6.1.0, [Release Preflight run 49736358034](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/49736358034)
(step 19), [Release Evidence Producer run 50054239424](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/50054239424)
(step 20), the verify-only [Release Gate run 51073015139](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/51073015139)
and the publication [Release Gate run 51273972555](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/51273972555)
(step 21) completed the exact-SHA validation, evidence and publication gates at
tag commit `f887c27768d44be0adb2512899730dd74cf00a59`. The post-publication
development branch promotes the stable API baseline to 6.1.0. The historical
candidate procedure below does not alter the immutable release tag. 6.0.2's
[Release Gate run 37826649872](https://github.com/InnoSquadCorp/InnoFlow/actions/runs/37826649872)
completed the same gates at tag commit `1176de1e4783b638c03a9334f43cc49378957148`.

## Current and historical release state

6.1.0 is published, as is 6.0.2. Do not create their tags again or rerun
publication as routine maintenance. For the next release, record a new target
version, candidate branch and immutable SHA, then align installation snippets
and release metadata with that target. Retain the currently published stable
marker until publication. Tag creation and GitHub Release publication remain
separate gates.

The next target is 6.2.0. Its changelog section, migration section, release
notes, the seven README installation snippets, the user guide and this file
name 6.2.0, while `STABLE_VERSION` stays 6.1.0.
`scripts/check-readme-parity.py` takes the target from the newest
`RELEASE_NOTES.md` section, as `scripts/check-release-sync.sh` does, requires
every `from:` and `exact:` pin in the seven READMEs to name that target, and
still requires every README to link the published stable source and name its
publication date and tag commit. After publication, promote `STABLE_VERSION`,
that README provenance (also pinned in `scripts/check-readme-parity.py`) and
the published wording together in one development commit, and rebind
`docs/contracts/api-breakage-allowlist.json` to the new baseline.

The next two paragraphs record the earlier 6.0 release attempts. Their dates,
SHAs and failures are historical evidence, not pending instructions.

The 6.0.2 candidate is dated 2026-10-07. The existing 6.0.0 tag at
`188c2732d26350cf01afadade3dac89a2b73b68f` is preserved; its `Unreleased`
CHANGELOG entry failed the tagged date gate and no GitHub Release was published
at that check. Its prior evidence was not reused for 6.0.2. The later 6.0.2
preflight, tag gate and publication completed at the SHA recorded above.

The existing 6.0.1 tag at `70fb831b2481ee9fe4b92d3087cc467baeaded80`
is also preserved. Its main CI and 28-check preflight succeeded, but its
Release Gate selftests inherited the real tag into synthetic repositories and
failed before publication. 6.0.2 isolates those fixtures without weakening the
real checker or reusing any prior candidate's receipts.

The preflight plan runs `INNOFLOW_REQUIRE_RELEASE_DATE=1 scripts/check-release-sync.sh`
before launching the matrix, so an undated candidate fails before tagging. This
checks candidate metadata only; it neither proves publication nor creates a tag.

## Stable release readiness

The 6.2.0 release tag must be exactly `6.2.0`; do not create or document a `v6.2.0`
tag. A release is publish-ready only after its exact tag triggers a successful
GitHub Actions `Release Gate`.

For the current development line, and again before creating the next release
tag, run and confirm the following in CI (not a local release matrix):

1. Main package tests: `swift test --jobs 1 --no-parallel -Xswiftc -warnings-as-errors`
2. Release package tests: `swift test -c release --jobs 1 --no-parallel -Xswiftc -warnings-as-errors`
3. Sample package tests: `swift test --package-path Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage --disable-automatic-resolution --jobs 1 -Xswiftc -warnings-as-errors`
   CI builds the sample feature package for its declared `tvOS`, `watchOS`,
   and `visionOS` destinations. The tag-triggered Release Gate builds it on
   all five declared destinations; CI release validation must do the same.
   The sample SwiftPM package and Xcode project's tracked `Package.resolved`
   files must match the root package pins. CI and release checks disable
   automatic package resolution so the canonical sample cannot silently use
   a different SwiftSyntax patch than the release candidate.
   Also run the required Swift 6.3 command-line sample gate through
   `scripts/check-sample-swift63.sh --scratch-path <isolated-build-path>` on
   GitHub-hosted `macos-26` with Xcode 26.6 selected. The script discovers
   that Xcode's macOS SDK; it does not use a developer-specific toolchain or
   SDK path. This CLI gate excludes only preview declarations; the canonical
   Xcode sample app build must separately pass without the exclusion flag.
4. Macro source fallback: `swift build --disable-experimental-prebuilts --product InnoFlow --jobs 1 -Xswiftc -warnings-as-errors`
5. Macro operations contract: `scripts/check-macro-operations.sh`
6. Package builds for every declared destination: `macOS`, `iOS`, `tvOS`,
   `watchOS`, and `visionOS`, using
   `scripts/run-sdk-platform-build.sh --platform <platform> --derived-data <absolute-dir> --result-bundle <absolute-xcresult>`.
   The wrapper binds the package-only workspace and `InnoFlow-Package` scheme,
   disables automatic resolution/code signing, and requires a fresh, clean
   build-result bundle. The same wrapper's `--sample` mode binds the canonical
   sample package and `InnoFlowSampleAppFeature` scheme. Required CI preflight
   `sample-sdk-tvos`, `sample-sdk-watchos`, and `sample-sdk-visionos` receipts
   cover the sample destinations beyond its macOS tests and iOS app build.
7. Public API comparison against the current published stable baseline:
   `swift package diagnose-api-breaking-changes "$(cat STABLE_VERSION)" --products InnoFlow InnoFlowCore InnoFlowSwiftUI InnoFlowTesting InnoFlowInspector`.
   CI uses `scripts/check-api-compatibility.sh`, which reads the same stable
   marker by default. The historical 5.1.1→6.0 major migration comparison
   remains separate from the ongoing five-product compatibility check.
   A minor or patch release must have no unexplained breakage. A major release
   may return a nonzero result only when every public migration is documented.
   The digester also reports `package`-access declarations, which no consumer
   can use. Those diagnostics are listed one by one in
   `docs/contracts/api-breakage-allowlist.json`; `scripts/check-api-breakage-allowlist.py`
   accepts an entry only when the cited baseline `package` declaration is the
   declaration the message names (same kind, enclosing types and argument
   labels) or a type on its path, so neither a `public` declaration nor an
   unrelated `package` one can be listed. The list is bound to one baseline:
   when `STABLE_VERSION` moves, rebind it to the new release and keep only the
   diagnostics of package-access changes merged after that release's tag.
   The 6.0.0 classification is recorded in
   [docs/API_BREAKAGE_6_0.md](docs/API_BREAKAGE_6_0.md).
8. Thread and address sanitizer package tests, each with `--jobs 1 --no-parallel`.
9. DocC generation: `Tools/generate-docc.sh` (`swift-docc-plugin` 1.5.0 at revision `647c708be89f834fa6a6d4945442793a77ddf5b6`, `swift-docc-symbolkit` 1.0.0 at revision `b45d1f2ed151d057b54504d653e0da5552844e34`, and `swift-syntax` 604.0.0 at revision `050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf`, resolved only from `Tools/docc-package.resolved`)
10. Release sync: `scripts/check-release-sync.sh`
11. Doc parity: `scripts/check-doc-parity.sh`
    Run `scripts/check-doc-swift-syntax.rb` for syntax and
    `scripts/report-doc-fence-review.rb --require-complete` for the complete,
    digest-bound fence inventory. Syntax parsing does not prove type correctness.
    `scripts/check-doc-copyable-examples.rb` compiles exact reviewed fences with
    warnings as errors, supplies explicitly documented app-model contexts,
    executes the named runtime tests, and parses installation manifests for all
    seven README languages. Its output reports the actual target/fence/test
    counts; do not reuse candidate-era counts after changing the inventory.
    Byte-identical localized code is bound to the same compiled example by the
    README parity check. Historical snippets remain marked non-copyable.
    The separate sample guidance gate covers its SwiftUI, SwiftData and testing
    contexts. Keep all entries in `docs/contracts/doc-swift-fence-review.tsv`
    bound to executable checkers; unreviewed, missing or changed fences fail.
12. Full principle gates: `scripts/principle-gates.sh`
13. Instrumented coverage and required-module inventory: `scripts/run-coverage.sh`.
    The shared CI/release workflow enforces the repository-owned
    [coverage policy](docs/contracts/coverage-policy.json), preserves the raw
    report and module summary, and fails if the candidate changes during the run.
    See [gate mapping and limits](docs/CI_GATES.md) for the InnoRouter adoption.

`STABLE_VERSION` records the public stable release at the source revision:
currently `6.1.0`. The ongoing API checker uses that tag across all five public
products and fails if it is missing. An explicit `INNOFLOW_API_BASELINE` override
is reserved for an intentional major-line comparison; it does not change the
stable marker. The 5.1.1→6.0 migration consumer and
[API breakage classification](docs/API_BREAKAGE_6_0.md) retain their historical
baseline.

The immutable 6.0.2 candidate/tag retains `STABLE_VERSION=5.1.1`, and the
immutable 6.1.0 candidate/tag retains `STABLE_VERSION=6.0.2`. Promoting either
before its tag existed would have invalidated that frozen snapshot. Both
publications have since completed; development metadata now records 6.1.0. Do
not rewrite a release tag or interpret its prior-stable marker as the current
release state.

The following exact commands are the tag gate for the 6.2.0 candidate. For a
later release, substitute its reviewed numeric version; never use them to
recreate the published 6.0.2 or 6.1.0 tags.

After separate authorization to create the exact candidate tag,
release-tag enforcement must also pass:

```bash
INNOFLOW_REQUIRE_RELEASE_TAG=1 INNOFLOW_RELEASE_VERSION=6.2.0 scripts/check-release-sync.sh
```

That command intentionally requires the exact local tag `6.2.0` to point at
the checked-out commit and `STABLE_VERSION` to remain earlier than the target
in the tagged candidate. In GitHub Actions, the triggering `GITHUB_REF_NAME` is authoritative
and must match the staged version. The gate must not normalize or accept
`v6.2.0`. The command is expected to fail while the candidate is deliberately
untagged.

## Release Checklist

Before tagging a release (automated release checks execute in CI):

1. Update [CHANGELOG.md](CHANGELOG.md).
2. Decide whether [MIGRATION.md](MIGRATION.md) needs a new entry.
3. Run both deterministic main and release package test commands above; keep
   `--jobs 1 --no-parallel` so shared-runner scheduling cannot invalidate
   wall-clock timeout assertions.
4. Run the sample package test suite in `Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage` with `--jobs 1`.
5. Build the `InnoFlow-Package` scheme for every declared Apple platform. The
   tag workflow runs these as independent required jobs, and release publishing
   depends on all five succeeding.
6. Compare the public API with the previous stable tag. For a major release,
   classify every reported external break and verify that [MIGRATION.md](MIGRATION.md)
   provides its replacement. Do not treat package-scoped implementation
   diagnostics as consumer-facing API removals. Keep the version-specific
   classification artifact in `docs/` with the release change.
7. Run both thread and address sanitizer suites. The tag workflow runs them as
   independent required jobs, and release publishing depends on both.
8. Run [scripts/principle-gates.sh](scripts/principle-gates.sh).
9. Generate DocC through [Tools/generate-docc.sh](Tools/generate-docc.sh) and
   confirm the combined `InnoFlowCore` / `InnoFlow` site plus the nested
   `InnoFlowTesting` API reference are present.
10. Confirm the README and localized README installation snippets match the intended public tag.
11. Confirm [ARCHITECTURE_CONTRACT.md](ARCHITECTURE_CONTRACT.md) and localized README selection guidance match the current public contract.
12. Confirm the GitHub Actions `Release Gate` workflow will run from the intended tag.
13. Confirm tag-triggered release gates run [scripts/principle-gates.sh](scripts/principle-gates.sh) with release-tag enforcement enabled.
14. Confirm the matching `## [<tag>]` section exists in [CHANGELOG.md](CHANGELOG.md); the release workflow publishes that body automatically.
15. Confirm the macro source-fallback workflow passes and the consumer runbook in [docs/MACRO_OPERATIONS.md](docs/MACRO_OPERATIONS.md) matches the release toolchain.
16. Keep `STABLE_VERSION` at the currently published release in a new
    tag-creating candidate. Compare all five products against that stable tag;
    for a major release, also require its versioned migration consumer and
    reviewed API breakage inventory before tagging. Only after GitHub Release is
    published, promote the stable marker and current-stable wording on the
    development branch; that post-publication commit must not rewrite the
    immutable tag or reuse pre-tag receipts.
17. Confirm [SECURITY.md](SECURITY.md) lists the candidate major and every
    intentionally supported prior line; remove versions that no longer receive
    coordinated fixes.
18. Confirm the repository's server-side tag rules prevent update and deletion
    of release tags. The local and workflow checks bind the triggering tag to
    the checked-out commit, but only immutable-tag enforcement closes the gap
    between a completed gate and the later GitHub Release API call.
19. Dispatch `Release Preflight` (`release-preflight.yml`) on `main` at the
    exact frozen candidate SHA. GitHub-hosted jobs create `candidate.json`,
    execute all 28 required checks from the canonical
    [JSON evidence policy](docs/contracts/release-evidence-policy.json), retains
    receipts/raw xcresults, and verifies the full `local-preflight` stage.
    Only success uploads `innoflow-release-preflight-<exact-SHA>`; failed or
    cancelled runs preserve a separately named diagnostic artifact, never a
    release input. Record the successful run ID before authorizing the tag.
    Missing required runtimes/toolchains block CI and must be provisioned on the CI
    runner, not the user's Mac. Do not change main while freezing the release;
    a new candidate SHA requires a new run. No preloaded local bundle is used.
    Swift 6.3 uses `macos-26` / Xcode 26.6; other checks use `xcode-27` /
    Xcode 27.0. There is one job per check, with at most six jobs concurrent.
    Missing exact runtimes are downloaded/imported from Apple in that job.
    The downloader prefers `arm64`. Only an explicit response that the exact
    platform/version's `arm64Only` variant is unavailable permits one retry
    with Apple's `universal` format at the same pinned OS version. Network,
    authentication, import, or post-import availability failures still block
    the check; no newer runtime substitutes for the requested identifier.
    On macOS 27, a runtime check first registers every simulator runtime that
    runs from a disk-image fallback mount (a cryptex image mounted under
    `/Library/Developer/CoreSimulator/Volumes`) once, as a plain disk image
    from its own DMG, as the image fix in actions/runner-images PR 15416 does.
    On `xcode-27-arm64` 20261123.0387.2, `simdiskimaged` remounts such a
    runtime as a cryptex about every ten minutes and shuts booted simulators
    down (actions/runner-images#14946, Apple 191574717). The step clones the
    DMG, deletes every registration of that build until none and no
    MobileAsset is left, adds the clone, restarts `simdiskimaged` and requires
    each build to be registered once as a ready disk image and the check's own
    runtime to be available; otherwise the check fails. The build never
    changes, and an image without fallback mounts is left as it is.
    After the GitHub-hosted environment guard, but before Git candidate or
    toolchain validation and runtime provisioning, setup metadata and command
    output are streamed to a fresh outside-checkout
    `<evidence-root>-provisioning/provisioning.log`. Failed/cancelled jobs
    upload this directory alongside any check evidence, including when setup
    failed before receipts existed. Setup diagnostics never enter successful
    shard archives and cannot count as a PASS receipt.
    Aggregation rejects missing/extra shards, mismatched snapshots and damaged
    raw evidence; partial shards are not release inputs. Start a fresh dispatch
    to repeat already-successful jobs (immutable artifacts are not overwritten).
20. Dispatch `Release Evidence Producer` on the exact immutable tag with the
    successful `preflight_run_id` and explicit release
    approval. The GitHub-hosted `xcode-27` runner checks out the exact candidate,
    verifies the prior CI run's repository, workflow, main ref, exact SHA,
    success and artifact identity/digest/expiry, downloads its bundle,
    reopens every CI receipt and raw artifact, records the tag baseline and
    dispatch actor's approval, and uploads
    `innoflow-release-evidence-<exact-tag-SHA>`. A missing runner, CI artifact,
    or approval leaves the release blocked.
21. After that producer run has completed successfully, dispatch the tag's
    `Release Gate` with the producer GitHub Actions run ID that
    owns artifact `innoflow-release-evidence-<exact-tag-SHA>`. Leave
    `publish_release` at its default `false` for a verify-only run. A plain
    tag push or a verify-only dispatch cannot create the GitHub Release,
    although pushing the public tag already exposes that version to SwiftPM
    consumers and requires separate authorization. The evidence job downloads that immutable
    artifact outside the source checkout, verifies its live GitHub run and
    artifact digest, records the independent `remote-ci` receipt, and verifies
    all local-preflight and pre-publication rows against the exact InnoFlow
    candidate. After reviewing a successful verify-only result, a separately
    authorized dispatch of the same exact tag with `publish_release=true` and
    the evidence run ID is required to enter the publication job. That job
    also requires the evidence prerequisite to succeed in its own run.
    Publication enters the `release` GitHub environment; administrators must
    separately configure and verify required reviewers and tag-only deployment
    rules there. The workflow declaration alone does not enable protections.
    Attempts for the same ref serialize without cancelling a running release.
    The publication checkout is pinned to the exact event SHA, downloads only
    this run's SHA-named DocC asset, verifies its checksum, and rechecks that
    the remote tag still targets that SHA immediately before the release API
    request. This last check narrows the race; it does not replace the
    server-side immutable-tag rules in step 18. Missing assets fail closed.

The evidence manifest cannot define its own required set. The versioned JSON
policy does, and verification rejects missing, duplicate, unknown, failed,
skipped, blocked, stale-candidate, path-escaping, symlinked, empty, or
digest-mismatched inputs. XCTest receipts retain the raw xcresult and require
`Passed`, the policy's test-count range and expected test identity, zero failed,
skipped, or expected-failure tests, and zero runtime warnings. Manual
attestations require the expected environment, reviewer, UTC observation time,
and a hashed non-empty artifact; generating a receipt is not a substitute for
performing the manual check.

Optional checks may be omitted; any optional receipt that is submitted still
undergoes the same strict validation. The `local-preflight` completion log's
`expected=32` counts the full policy inventory, including the four optional
checks; the required receipt count is 28. It does not claim 32 executed passes.

For a candidate, `scripts/run-release-preflight.sh plan
--evidence-root <outside-repository-directory>` lists the policy's required local
check IDs, their reviewed commands, and expected environments without running
them. `plan` and `report` are available locally. In CI only, `execute` collects
them serially into a new evidence root; `resume`
reuses only independently verified receipts for the same candidate and current
toolchain, then runs missing checks. `report` distinguishes verified passes
from missing or stale attempts and prints elapsed time and artifact paths.
Use `--check-id <id>` for a focused CI diagnostic attempt; the official workflow
always executes the complete inventory. Keep the evidence root and its
adjacent `.work` directory outside the source checkout. Failed attempts stay
in the evidence root; a modified previously recorded artifact requires a new
evidence root rather than relabeling or deleting the old receipt. A check
whose command exits with a failure also prints the end of that command's
output in the job log, at most 40 lines of at most 500 bytes each, with
workflow commands stopped meanwhile; the attempt's `output.log` keeps all of
it. A check that fails later, at receipt validation or the manifest update,
prints the validator's message instead. When the command itself fails, the
attempt is recorded before the end of its output is printed, and that printing
is best effort: a closed or unread standard error changes neither the record
nor the exit status.

Each runtime check creates a simulator and runs `build-for-testing` while it
is shut down. The recorded discovery and test run uses the same destination
and DerivedData. Only that run produces the test receipt and raw result bundle.
For visionOS 27.0, Xcode manages simulator startup. Starting the simulator
with `simctl boot` before the recorder runs can stall even the Swift version
and device queries on the hosted runner. The log shows `boot=xcodebuild`
and the created device ID. The runner reads that device's runtime while
it is shut down and checks the actual test result against the same ID and OS.

Before the first launch of this disposable visionOS 27.0 device,
`scripts/prepare-visionos-simulator.py` writes a per-device `disabled.plist`
for 74 background jobs, including search indexing, personal assistants and
app synchronization. These services competed with test discovery for the
hosted runner's three cores and 7 GiB of memory. The test still exercises
SwiftUI and uses the same discovery inventory and raw xcresult verification.
The helper requires GitHub-hosted CI and refuses to overwrite an existing
file. The override lives only on the ephemeral runner under the new UDID.
This relies on CoreSimulator's private settings layout. Recheck the list
and startup behavior when changing the runner image or adding tests that
depend on background services. Other runtimes keep their default services
and explicit boot and bootstatus before discovery.

The job log shows elapsed time every minute during build, explicit boot
and discovery/test phases. Where available, the log
also reports output size and the latest simulator identity, discovery, test
or validation marker.
The runtime step has a 90-minute limit within the three-hour job. On failure
or cancellation, the diagnostics upload includes the build logs from the
adjacent `.work` directory and excludes the build products.

Release Preflight limits simulator identity queries to three minutes and
test enumeration to fifteen minutes. It bounds the simulator lifecycle
commands separately, including a ten-minute wait for explicit boot readiness.
If boot fails, an identity or enumeration command times out, or Xcode
reports that the destination disappeared during enumeration, the runner
deletes the simulator and tries the next reviewed device type. These failures
share one limit of three device attempts. Each new destination gets a build before boot.
After a recorded failure the next invocation gets a fresh attempt ID and
result path. The verifier checks the earlier attempt logs as well. Inventory
errors, cancellations and failures after test execution starts stop the check.
The runner never changes
the runtime or its OS version. The runner
does not accept a dirty candidate, create a commit or tag, import historical
logs, or substitute for the final full verifier. The required local checks
must all pass in CI for the same frozen candidate before the pre-tag gate can close.
The execution guard is an operational safeguard, not an authentication token:
setting `GITHUB_ACTIONS=true` locally does not create trusted CI evidence. The
producer verifies the real GitHub run before accepting any bundle.

Evidence policy v3 is intentionally fail-closed and is not compatible with v2
receipts. V3 requires an automated check to declare its repository component
and structured command contract, validates both before execution, binds the
candidate digest before and after execution, and records execution metadata in
a v3 receipt. Automated receipts record the logical component path (`.` for
InnoFlow), and root SwiftPM/SDK checks reject package, project, or workspace
redirection to a different input. Every invocation also appends a distinct PASS, FAIL, BLOCKED, or
INTERRUPTED diagnostic receipt to `attempts.tsv`; the canonical manifest points
only to a PASS receipt, and verification reopens the corresponding PASS attempt
plus every indexed attempt artifact. Artifact and receipt paths are single-use
so a retry cannot overwrite the first failure. Regenerate the candidate
snapshot and every receipt after a v2 policy or receipt is encountered; do not
relabel or migrate prior evidence.

Swift Testing checks use `swift-test-output`, not process exit alone. The
verifier requires every run, test, and suite start to have one terminal event,
each run summary to match its own leaves and suites, the exact policy count
range, every required suite and test name, and no failed, skipped, cancelled,
or signal-terminated run anywhere in the log. Required suite and test names
are ASCII: a receipt reads the output as bytes, so a name outside ASCII could
not be matched. A parameterized test must start exactly as many cases as its
terminal event reports, also when none started; the cases are counted for each
test on its own, because two suites in one run may use the same display name.
Swift Testing prints argument values verbatim, so a case whose argument holds a
line break spans several lines: the verifier reads it as one event and rejects
a case start that an event, a signal diagnostic or a line that only looks like
an event interrupts. XCTest commands must write exactly
one previously nonexistent result bundle through `-resultBundlePath` (or the
accessibility runner's `--result-bundle-path`) matching `--raw-artifact`; an old
xcresult cannot be attached to a new successful command.

Main CI rehearses this acceptance for the Swift 6.3 host suite. After
`Package Tests (Core)` runs the suite, `scripts/check-swift-test-evidence-output.rb`
applies the same parser and the `swift-6.3-toolchain` policy entry to the
captured output and fails the job on every reason the verifier would report,
so a test that the policy or the parser does not fit is found in its pull
request. That result is a CI diagnostic. It writes no receipt and is never
accepted as release evidence; a run of selected test targets is checked for
its events only and reported as not evaluated. The Swift 6.4 host checks,
`full-principle` and the focused sanitizer checks have no such rehearsal:
their real output is first read by the preflight.

Source test inventories retain every declaration and its AST `conditionalContexts`,
including compiler-inactive declarations; parameterized tests count once. Regenerate
`swift-test-inventory.json` with `scripts/report-swift-test-inventory.sh` after the
final test sources change. The focused inventory preserves the reviewed union plus
`conditionalContextsByIdentifier`, copied exactly from those source declarations.
Its discovery and result validators select the exact active set using the captured
Swift compiler version. Receipt recording and verification also compare the full
compiler identity in the execution log with the receipt toolchain. Swift 6.3 and
6.4 host counts are distinct when declarations require `compiler(>=6.4)`;
`full-principle` uses `2 * Swift-6.4-declarations + 1`. Swift 6.3 reports the
host suite as one run. Swift 6.4 reports one run for each test target that has
a selected test, so the policy's run counts follow the declared test targets:
that number for the Swift 6.4 host check, and twice that number plus the
baseline gate for `full-principle`. The focused sanitizer checks select with
`swift test --filter`, which searches the whole Swift Testing ID. That ID ends
in the source file name, so a suite declared in a file the filter names is
selected even when its type name is not.
`scripts/check-release-evidence-policy.rb` resolves that selection from the
source inventory and requires the policy's test count, run count and suite
list to match it; a suite that joins the selection must be reviewed there.
Unknown conditions or compiler identities fail closed. Runtime OS versions cannot
substitute for compiler identity, and regenerated inventories are never execution
receipts or permission to change focused suites, diagnostic outcomes or run counts.

The three compiler-6.4 Observation didSet declarations also require OS 27 APIs.
They carry function-level `@available` attributes, preserved in the AST inventory,
and the exact `observation-didset-os27` capability is pinned by test identifier.
Focused runs resolve their actual simulator device/runtime before discovery and
compare it with the raw xcresult device identity. When explicitly run, the
optional legacy runtimes must report those three declarations as `Skipped`;
OS 27 must report each as `Passed`. Missing IDs, empty legacy passes, modern
skips, other skips and unknown
runtime identities fail closed. Receipts report executed and unavailable counts
separately while retaining the complete compiled declaration count and the two
existing diagnostic outcomes. Native discovery/result schemas remain subject to
fresh Apple CI validation; synthetic fixtures are only tooling tests.

The Swift 6.4 host and full-principle receipts require captured actual macOS 27.0
identity from `sw_vers`, regardless of runner label. They retain the ordinary
Swift-output skip prohibition and require each didSet declaration to complete
once (host) or twice (full-principle). A future host without that runtime blocks
these required checks. An aggregate Swift Testing "tests passed" line is never
proof that an unavailable test body ran.

The producer does not manufacture preflight evidence. Required command results
and raw artifacts must come from the successful exact-SHA main CI run. The
producer adds only the exact-tag baseline and explicit dispatch approval. The
later tag workflow adds only the independent GitHub producer-run verification;
it cannot verify its own pending conclusion. If any required row, trusted
runner, exact checkout, run ID, or unexpired artifact is unavailable, release
publication remains blocked rather than silently reducing the policy.

## GitHub Release Notes

The tag-triggered `Release Gate` runs the principle gate with release-tag enforcement, but a tag push does not create a GitHub Release. After the exact-tag evidence producer and a verify-only Release Gate run have passed, a separately approved `workflow_dispatch` with `publish_release=true` may create the GitHub Release. That publishing job uses the matching section of [CHANGELOG.md](CHANGELOG.md) as its release body.

That changelog section should summarize:

- user-facing package graph or runtime changes
- documentation or release-process changes
- migration impact, if any

## Documentation Expectations

Each release should leave these entrypoints consistent:

1. [README.md](README.md)
2. [README.kr.md](README.kr.md), [README.jp.md](README.jp.md), and [README.cn.md](README.cn.md)
3. [ARCHITECTURE_CONTRACT.md](ARCHITECTURE_CONTRACT.md)
4. [RELEASE_NOTES.md](RELEASE_NOTES.md)
5. [MIGRATION.md](MIGRATION.md)
6. [Sources/InnoFlow/InnoFlow.docc/InnoFlow.md](Sources/InnoFlow/InnoFlow.docc/InnoFlow.md)
7. [Sources/InnoFlowTesting/InnoFlowTesting.docc/InnoFlowTesting.md](Sources/InnoFlowTesting/InnoFlowTesting.docc/InnoFlowTesting.md)

If a release changes package-consumer behavior or authoring contracts, update those docs in the same change.

## SwiftSyntax Upgrade Policy

`swift-syntax` is bounded to the reviewed `"603.0.0"..<"605.0.0"` range.
All live maintainer/sample/DocC locks record 604.0.0; the root and sample
manifests accept Swift 6.2, which only the advisory `swift-6-2.yml` lane runs;
Swift 6.3 remains the lowest toolchain of mandatory CI and Release Preflight,
and Xcode 26.6 remains the primary. Mandatory CI also validates the
603.0.0 floor on Swift 6.3 and the 604 line on Xcode 27 / Swift 6.4. Source
fallback remains an existing supported path, with clean-build diagnostics;
a green build is not evidence of matching prebuilt use. No runtime performance,
coverage, job timeout, public API or 28-check required release threshold is weakened.
An intentional release-hardening dependency update includes:

1. Updating `Package.swift`, the root/sample/Xcode/DocC locks and DocC generator metadata together; regenerate SwiftPM locks from their actual manifests and verify the Xcode lock on hosted Apple CI.
2. Running the macro test suite and compile-contract tests with warnings as errors.
3. Running `swift format lint --strict --recursive Sources Tests Examples` with the Swift toolchain used by CI.
4. Updating macro diagnostic expectations, migration notes, or release notes when the public authoring surface changes.
5. Building the external macro consumer and `InnoFlow` product with `--disable-experimental-prebuilts`.

## Swift-DocC Plugin Upgrade Policy

`Tools/generate-docc.sh` injects `swift-docc-plugin` 1.5.0 at revision
`647c708be89f834fa6a6d4945442793a77ddf5b6` into a temporary package copy.
`Tools/docc-package.resolved` also pins its executable SymbolKit dependency and
the repository's SwiftSyntax dependency. Automatic resolution is disabled for
every documentation command. This keeps the tools out of the consumer graph
while making local, Pages, and release-artifact generation execute the same
immutable documentation tool graph.

Upgrade any version, revision, or lockfile pin only in an intentional documentation-tooling change
that regenerates the combined `InnoFlowCore` / `InnoFlow` site and the nested
`InnoFlowTesting` reference with warnings treated as errors. Update this policy
and the changelog in the same commit.

## Automated Release Artifacts

The release workflow publishes these assets to the GitHub Release:

- packaged DocC archive

If artifact naming or release-note sourcing changes, update this document and [CHANGELOG.md](CHANGELOG.md) in the same release.
