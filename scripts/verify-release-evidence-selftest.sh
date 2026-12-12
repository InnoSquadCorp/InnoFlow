#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
verifier="$script_dir/verify-release-evidence.sh"
recorder="$script_dir/record-release-evidence.sh"
manual_recorder="$script_dir/record-manual-release-evidence.sh"
snapshot_tool="$script_dir/release-candidate-snapshot.rb"
fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

repository="$fixture_root/repository"
evidence="$fixture_root/evidence"
policy="$fixture_root/docs/contracts/policy.json"
snapshot="$fixture_root/candidate.json"
manifest="$fixture_root/manifest.tsv"
fake_bin="$fixture_root/bin"
mkdir -p "$repository" "$evidence" "$fake_bin" "$fixture_root/docs/contracts"
git -C "$repository" init -q
git -C "$repository" config user.name selftest
git -C "$repository" config user.email selftest@example.invalid
printf 'candidate\n' >"$repository/source.txt"
git -C "$repository" add source.txt
git -C "$repository" commit -qm candidate

cat >"$policy" <<'JSON'
{
  "schema":"inno-flow-release-evidence-policy-v3",
  "stageOrder":["local-preflight","pre-publication","post-publication"],
  "profiles":{
    "static":{"evidenceKind":"automated","resultFormat":"command-exit","artifactContent":"allow-empty"},
    "command":{"evidenceKind":"automated","resultFormat":"command-exit","artifactContent":"non-empty"},
    "swift":{"evidenceKind":"automated","resultFormat":"swift-test-output","artifactContent":"non-empty","minimumTestCount":1},
    "tests":{"evidenceKind":"automated","resultFormat":"xcresult-summary","artifactContent":"non-empty","requiresRawArtifact":true,"minimumTestCount":2,"allowsExpectedFailures":false,"allowsRuntimeWarnings":false},
    "build":{"evidenceKind":"automated","resultFormat":"xcresult-build-results","artifactContent":"non-empty","requiresRawArtifact":true},
    "manual":{"evidenceKind":"manual-attestation","resultFormat":"manual-observation","artifactContent":"non-empty"}
  },
  "checks":[
    {"id":"static-empty","stage":"local-preflight","requirement":"required","profile":"static","allowedCommand":"true","component":"fixture","commandContract":{"executable":"true","exactArguments":[]}},
    {"id":"core","stage":"local-preflight","requirement":"required","profile":"command","allowedCommand":"printf","component":"fixture","commandContract":{"executable":"printf"}},
    {"id":"swift","stage":"local-preflight","requirement":"required","profile":"swift","allowedCommand":"printf","component":"fixture","commandContract":{"executable":"printf"},"minimumTestCount":2,"maximumTestCount":2,"expectedTestRunCount":1,"expectedResultSuites":["Required suite"]},
    {"id":"ui","stage":"local-preflight","requirement":"required","profile":"tests","allowedCommand":"xcodebuild test","component":"fixture","commandContract":{"executable":"xcodebuild","requiredArguments":["test","-resultBundlePath"]},"expectedTestIdentifiers":["A/testOne","A/testTwo"],"environment":{"platform":"iOS Simulator","os":"18.5"}},
    {"id":"build-fixture","stage":"local-preflight","requirement":"optional","profile":"build","allowedCommand":"xcodebuild build","component":"fixture","commandContract":{"executable":"xcodebuild","requiredArguments":["build","-resultBundlePath"]},"environment":{"platform":"macOS"}},
    {"id":"voiceover","stage":"local-preflight","requirement":"required","profile":"manual","environment":{"assistiveTechnology":"VoiceOver"}},
    {"id":"mutator","stage":"local-preflight","requirement":"optional","profile":"command","allowedCommand":"sh -c","component":"fixture","commandContract":{"executable":"sh","exactArguments":["-c","printf mutation >> source.txt"]}},
    {"id":"interruptor","stage":"local-preflight","requirement":"optional","profile":"command","allowedCommand":"sh -c","component":"fixture","commandContract":{"executable":"sh","exactArguments":["-c","kill -TERM \"$PPID\"; sleep 1"]}},
    {"id":"silent-failure","stage":"local-preflight","requirement":"optional","profile":"static","allowedCommand":"false","component":"fixture","commandContract":{"executable":"false","exactArguments":[]}},
    {"id":"failing-output","stage":"local-preflight","requirement":"optional","profile":"command","allowedCommand":"sh -c","component":"fixture","commandContract":{"executable":"sh","exactArguments":["-c","echo failing output; exit 7"]}},
    {"id":"remote","stage":"pre-publication","requirement":"required","profile":"command","allowedCommand":"printf","component":"fixture","commandContract":{"executable":"printf"},"trustedProducerRequired":true}
  ],
  "matrices":[]
}
JSON

cat >"$fixture_root/docs/contracts/diagnostic-inventory.json" <<'JSON'
{
  "schemaVersion":1,
  "suites":["OtherTests","PhaseExplorationConsistencyTests","TestingLocationConsistencyTests"],
  "expectedTestIdentifiers":["OtherTests/control()","PhaseExplorationConsistencyTests/actualTransitionCoverage()","TestingLocationConsistencyTests/swiftTestingUsesCallSite()"],
  "expectedFailureTestIdentifiers":["PhaseExplorationConsistencyTests/actualTransitionCoverage()","TestingLocationConsistencyTests/swiftTestingUsesCallSite()"]
}
JSON
ruby -rjson -rdigest -e '
  path, inventory = ARGV
  policy = JSON.parse(File.read(path))
  check = policy.fetch("checks").find { |entry| entry.fetch("id") == "ui" }.dup
  check.merge!("id" => "diagnostics", "requirement" => "optional",
    "testIdentifierInventory" => "docs/contracts/diagnostic-inventory.json",
    "testIdentifierInventorySha256" => Digest::SHA256.file(inventory).hexdigest)
  check.delete("expectedTestIdentifiers")
  policy.fetch("checks") << check
  File.write(path, JSON.generate(policy) + "\n")
' "$policy" "$fixture_root/docs/contracts/diagnostic-inventory.json"

# Inline check/profile/matrix data cannot widen the pinned diagnostic contract.
for mode in check profile matrix broad-failures broad-warnings; do
  invalid_policy="$fixture_root/docs/contracts/invalid-policy.json"
  ruby -rjson -e '
    source, destination, mode = ARGV
    policy = JSON.parse(File.read(source))
    case mode
    when "check" then policy.fetch("checks").first["expectedFailureTestIdentifiers"] = []
    when "profile" then policy.fetch("profiles").fetch("tests")["expectedFailureTestIdentifiers"] = []
    when "matrix"
      matrix = policy.fetch("checks").find { |check| check["id"] == "ui" }.dup
      matrix.delete("id")
      matrix.merge!("idTemplate" => "fixture-{platform}", "axes" => {"platform" => ["iOS"]},
        "expectedFailureTestIdentifiers" => [])
      policy["matrices"] = [matrix]
    else
      field = mode == "broad-failures" ? "allowsExpectedFailures" : "allowsRuntimeWarnings"
      policy.fetch("checks").find { |check| check["id"] == "diagnostics" }[field] = true
    end
    File.write(destination, JSON.generate(policy) + "\n")
  ' "$policy" "$invalid_policy" "$mode"
  if "$script_dir/release-evidence-tool.rb" validate-command --policy "$invalid_policy" \
      >"$fixture_root/invalid-policy.log" 2>&1; then
    echo "Unpinned diagnostic override passed: $mode" >&2
    exit 1
  fi
  grep -Ei 'expected failure identities must come from a pinned test inventory|must not broadly allow failures or warnings' \
    "$fixture_root/invalid-policy.log" >/dev/null
done

"$snapshot_tool" --repository "fixture=$repository" --policy "$policy" >"$snapshot"
candidate_hash="$(ruby -rjson -e 'puts JSON.parse(File.read(ARGV.fetch(0))).fetch("aggregateDigest")' "$snapshot")"
head_sha="$(git -C "$repository" rev-parse HEAD)"
producer_json="$(printf '{"schema":"inno-flow-github-actions-producer-v1","repository":"InnoSquad/InnoFlow","workflowPath":".github/workflows/release-evidence.yml","ref":"refs/heads/main","headSha":"%s","runId":"123","runAttempt":"1","candidateComponentLabel":"fixture"}' "$head_sha")"
trusted_context="$fixture_root/trusted-context.json"
printf '%s\n' "$(printf '{"schema":"inno-flow-github-actions-producer-v1","repository":"InnoSquad/InnoFlow","workflowPath":".github/workflows/release-evidence.yml","ref":"refs/heads/main","headSha":"%s","runId":"123","runAttempt":"1","candidateComponentLabel":"fixture","conclusion":"success","event":"workflow_dispatch","artifactName":"innoflow-release-evidence-fixture","artifactId":"77","artifactDigest":"sha256:%064d","artifactExpired":false,"artifactCreatedAt":"2026-09-11T00:00:00Z","artifactExpiresAt":"2026-10-11T00:00:00Z"}' "$head_sha" 0)" >"$trusted_context"

cat >"$fake_bin/xcrun" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
raw=""; kind=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    summary|tests|build-results) kind="$1" ;;
    --path) raw="${2:-}"; shift ;;
  esac
  shift
done
[[ -n "$raw" && -n "$kind" ]] || { echo "fake xcrun: missing result kind or --path" >&2; exit 64; }
cat "$raw/$kind.json"
if [[ "${SELFTEST_MUTATE_RAW_ON_SUMMARY:-0}" == "1" && "$kind" == "summary" ]]; then
  printf '\nmutated during semantic validation\n' >>"$raw/summary.json"
fi
SH
chmod +x "$fake_bin/xcrun"
cat >"$fake_bin/xcodebuild" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
destination=""; fixture=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -resultBundlePath) destination="${2:-}"; shift ;;
    --fixture) fixture="${2:-}"; shift ;;
  esac
  shift
done
[[ -n "$destination" && -n "$fixture" ]] || { echo "fake xcodebuild: missing -resultBundlePath or --fixture" >&2; exit 64; }
cp -R "$SELFTEST_XCRESULT_FIXTURES/$fixture.xcresult" "$destination"
echo "TEST SUCCEEDED"
SH
chmod +x "$fake_bin/xcodebuild"
export PATH="$fake_bin:$PATH"
export SELFTEST_XCRESULT_FIXTURES="$fixture_root/xcresults"

make_xcresult() {
  local name="$1" result="$2" failed="$3" expected="$4" warnings="$5"
  local raw="$SELFTEST_XCRESULT_FIXTURES/$name.xcresult"
  mkdir -p "$raw"
  printf '{"result":"%s","totalTestCount":2,"passedTests":%s,"failedTests":%s,"skippedTests":0,"expectedFailures":%s,"runtimeWarnings":%s,"devicesAndConfigurations":[{"device":{"platform":"iOS Simulator","osVersion":"18.5","deviceId":"fixture-device"}}]}\n' \
    "$result" "$((2 - failed))" "$failed" "$expected" "$warnings" >"$raw/summary.json"
  if [[ "$result" == "Passed" ]]; then
    printf '{"nodes":[{"nodeType":"Test Case","nodeIdentifier":"A/testOne","result":"Passed"},{"nodeType":"Test Case","nodeIdentifier":"A/testTwo","result":"Passed"}]}\n' >"$raw/tests.json"
  else
    printf '{"nodes":[{"nodeType":"Test Case","nodeIdentifier":"A/testOne","result":"Failed"},{"nodeType":"Test Case","nodeIdentifier":"A/testTwo","result":"Failed"}]}\n' >"$raw/tests.json"
  fi
}

make_build_xcresult() {
  local name="$1" status="$2" title="$3" warnings="$4"
  local raw="$SELFTEST_XCRESULT_FIXTURES/$name.xcresult"
  mkdir -p "$raw"
  printf '{"actionTitle":"%s","status":"%s","startTime":100,"endTime":101,"destination":{"platform":"macOS","osVersion":"27.0","deviceId":"fixture-mac","deviceName":"Mac"},"errorCount":0,"warningCount":%s,"analyzerWarningCount":0,"errors":[],"warnings":[],"analyzerWarnings":[]}\n' \
    "$title" "$status" "$warnings" >"$raw/build-results.json"
}

record() {
  local check_id="$1" artifact="$2" receipt="$3"; shift 3
  (cd "$repository" && "$recorder" --policy "$policy" --check-id "$check_id" --candidate-hash "$candidate_hash" \
    --candidate-snapshot "$snapshot" --evidence-root "$evidence" --artifact "$artifact" \
    --receipt "$receipt" --toolchain selftest --repository "fixture=$repository" \
    --component-label fixture --manifest manifest.tsv "$@")
}

verify_local() {
  "$verifier" --policy "$policy" --candidate-hash "$candidate_hash" --candidate-snapshot "$snapshot" \
    --evidence-root "$evidence" --manifest "$manifest" --stage local-preflight >/dev/null
}

verify_one() {
  "$script_dir/release-evidence-tool.rb" verify --policy "$policy" \
    --candidate "$candidate_hash" --candidate-snapshot "$snapshot" \
    --evidence-root "$evidence" --manifest "$manifest" \
    --attempt-index attempts.tsv --stage local-preflight \
    --only-check-id "$1" >/dev/null
}

expect_failure() {
  local description="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo "Expected failure: $description" >&2
    exit 1
  fi
}

empty_row="$(record static-empty static-empty.log static-empty.receipt -- true)"
core_row="$(record core core.log core.receipt -- printf 'PASS\n')"
swift_output='Test run started.
Suite "Required suite" started.
Test "one" started.
Test "two" started.
Test "one" passed after 0.001 seconds.
Test "two" passed after 0.001 seconds.
Suite "Required suite" passed after 0.002 seconds.
Test run with 2 tests in 1 suite passed after 0.002 seconds.'
swift_row="$(record swift swift.log swift.receipt -- printf '%s\n' "$swift_output")"
make_xcresult ui Passed 0 0 '[]'
mkdir -p "$SELFTEST_XCRESULT_FIXTURES/ui.xcresult/nested"
printf 'nested raw evidence\n' >"$SELFTEST_XCRESULT_FIXTURES/ui.xcresult/nested/metadata.txt"
ui_row="$(record ui ui.log ui.receipt --raw-artifact ui.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/ui.xcresult" --fixture ui)"
printf 'VoiceOver traversal evidence\n' >"$evidence/voiceover.txt"
voiceover_row="$("$manual_recorder" --policy "$policy" --check-id voiceover --candidate-hash "$candidate_hash" \
  --candidate-snapshot "$snapshot" --evidence-root "$evidence" --artifact voiceover.txt \
  --receipt voiceover.receipt --manifest manifest.tsv --reviewer selftest --observed-at 2026-09-10T00:00:00Z \
  --environment-json '{"assistiveTechnology":"VoiceOver"}')"

write_manifest() {
  printf 'check_id\tstatus\tcandidate_hash\treceipt_path\n%s\n' "$1" >"$manifest"
}
all_local="$empty_row
$core_row
$swift_row
$ui_row
$voiceover_row"
write_manifest "$all_local"
verify_local
verify_one ui

# A valid raw artifact cannot authenticate a forged execution/unavailability report.
for check_id in ui swift; do
  cp "$evidence/$check_id.receipt" "$fixture_root/$check_id.receipt.original"
  for field in executedTestCount unavailableTestCount unavailableTestIdentifiers; do
    ruby -rjson -e '
      path, field = ARGV
      receipt = JSON.parse(File.read(path))
      receipt.fetch("result")[field] = field.end_with?("Identifiers") ? ["NeverRan/forged()"] : 999
      File.write(path, JSON.generate(receipt) + "\n")
    ' "$evidence/$check_id.receipt" "$field"
    expect_failure "forged $check_id receipt $field" verify_one "$check_id"
    cp "$fixture_root/$check_id.receipt.original" "$evidence/$check_id.receipt"
  done
  verify_one "$check_id"
done

# Required known diagnostics must keep exact identities and counters all the way
# through record and re-verification of the unchanged raw artifact.
for mode in good missing extra swapped failed skipped duplicate-issue wrong-passed-count warning \
    duplicate-id missing-id unknown-id malformed-counter missing-counter; do
  name="diagnostic-$mode"
  mkdir -p "$SELFTEST_XCRESULT_FIXTURES/$name.xcresult"
  ruby -rjson -e '
    root, mode, inventory_path = ARGV
    inventory = JSON.parse(File.read(inventory_path))
    identifiers = inventory.fetch("expectedTestIdentifiers")
    diagnostics = inventory.fetch("expectedFailureTestIdentifiers")
    cases = identifiers.map { |id| {"nodeType" => "Test Case", "nodeIdentifier" => id,
      "result" => diagnostics.include?(id) ? "Expected Failure" : "Passed"} }
    case mode
    when "missing" then cases[1]["result"] = "Passed"
    when "extra" then cases[0]["result"] = "Expected Failure"
    when "swapped" then cases[0]["result"], cases[1]["result"] = "Expected Failure", "Passed"
    when "failed" then cases[1]["result"] = "Failed"
    when "skipped" then cases[1]["result"] = "Skipped"
    when "duplicate-id" then cases[2]["nodeIdentifier"] = cases[1]["nodeIdentifier"]
    when "missing-id" then cases.pop
    when "unknown-id" then cases[1]["nodeIdentifier"] = "PhaseExplorationConsistencyTests/unknown()"
    end
    summary = {"result" => "Passed", "totalTestCount" => cases.length,
      "passedTests" => cases.count { |item| item["result"] == "Passed" },
      "failedTests" => cases.count { |item| item["result"] == "Failed" },
      "skippedTests" => cases.count { |item| item["result"] == "Skipped" },
      "expectedFailures" => cases.count { |item| item["result"] == "Expected Failure" },
      "runtimeWarnings" => [], "devicesAndConfigurations" => [{"device" => {
        "platform" => "iOS Simulator", "osVersion" => "18.5", "deviceId" => "fixture-device"}}]}
    case mode
    when "duplicate-issue" then summary["expectedFailures"] += 1
    when "wrong-passed-count" then summary["passedTests"] = cases.length
    when "warning" then summary["runtimeWarnings"] = ["unexpected runtime issue"]
    when "malformed-counter" then summary["passedTests"] = 1.0
    when "missing-counter" then summary.delete("expectedFailures")
    end
    File.write(File.join(root, "summary.json"), JSON.generate(summary) + "\n")
    File.write(File.join(root, "tests.json"), JSON.generate({"nodes" => cases}) + "\n")
  ' "$SELFTEST_XCRESULT_FIXTURES/$name.xcresult" "$mode" "$fixture_root/docs/contracts/diagnostic-inventory.json"
  if [[ "$mode" == good ]]; then
    diagnostic_row="$(record diagnostics "$name.log" "$name.receipt" --raw-artifact "$name.xcresult" \
      --environment-json '{"platform":"iOS Simulator","os":"18.5"}' \
      -- xcodebuild test -resultBundlePath "$evidence/$name.xcresult" --fixture "$name")"
    write_manifest "$all_local
$diagnostic_row"
    verify_one diagnostics
    verify_local
    write_manifest "$all_local"
  else
    expect_failure "invalid diagnostic result: $mode" record diagnostics "$name.log" "$name.receipt" \
      --raw-artifact "$name.xcresult" --environment-json '{"platform":"iOS Simulator","os":"18.5"}' \
      -- xcodebuild test -resultBundlePath "$evidence/$name.xcresult" --fixture "$name"
    [[ ! -e "$evidence/$name.receipt" ]] || { echo "Invalid diagnostic receipt exists: $mode" >&2; exit 1; }
  fi
done

SELFTEST_MUTATE_RAW_ON_SUMMARY=1 expect_failure "raw artifact changed during verification" verify_one ui
cp "$SELFTEST_XCRESULT_FIXTURES/ui.xcresult/summary.json" "$evidence/ui.xcresult/summary.json"
verify_one ui

make_xcresult ui-mutate Passed 0 0 '[]'
SELFTEST_MUTATE_RAW_ON_SUMMARY=1 expect_failure "raw artifact changed during recording" \
  record ui ui-mutate.log ui-mutate.receipt --raw-artifact ui-mutate.xcresult \
    --environment-json '{"platform":"iOS Simulator","os":"18.5"}' \
    -- xcodebuild test -resultBundlePath "$evidence/ui-mutate.xcresult" --fixture ui-mutate
[[ ! -e "$evidence/ui-mutate.receipt" ]] || { echo "Mutation receipt must not exist" >&2; exit 1; }

make_build_xcresult build-good succeeded 'Building workspace InnoFlow' 0
build_row="$(record build-fixture build-good.log build-good.receipt --raw-artifact build-good.xcresult --environment-json '{"platform":"macOS"}' -- xcodebuild build -resultBundlePath "$evidence/build-good.xcresult" --fixture build-good)"
write_manifest "$all_local
$build_row"
verify_local
write_manifest "$all_local"
make_build_xcresult build-failed failed 'Building workspace InnoFlow' 0
expect_failure "failed build status" record build-fixture build-failed.log build-failed.receipt --raw-artifact build-failed.xcresult --environment-json '{"platform":"macOS"}' -- xcodebuild build -resultBundlePath "$evidence/build-failed.xcresult" --fixture build-failed
make_build_xcresult build-test succeeded 'Testing workspace InnoFlow' 0
expect_failure "non-build action" record build-fixture build-test.log build-test.receipt --raw-artifact build-test.xcresult --environment-json '{"platform":"macOS"}' -- xcodebuild build -resultBundlePath "$evidence/build-test.xcresult" --fixture build-test
make_build_xcresult build-warning succeeded 'Building workspace InnoFlow' 1
expect_failure "build warning" record build-fixture build-warning.log build-warning.receipt --raw-artifact build-warning.xcresult --environment-json '{"platform":"macOS"}' -- xcodebuild build -resultBundlePath "$evidence/build-warning.xcresult" --fixture build-warning

write_manifest "$core_row
$swift_row
$ui_row
$voiceover_row"
expect_failure "missing required row" verify_local
write_manifest "$all_local
$core_row"
expect_failure "duplicate row" verify_local
write_manifest "$all_local
unknown\tPASS\t$candidate_hash\tcore.receipt"
expect_failure "unknown check" verify_local
write_manifest "static-empty\tPASS\tstale\tstatic-empty.receipt
$core_row
$swift_row
$ui_row
$voiceover_row"
expect_failure "stale candidate" verify_local
write_manifest "$all_local"

cp "$evidence/core.log" "$fixture_root/core.log"
printf 'tampered\n' >"$evidence/core.log"
expect_failure "artifact tamper" verify_local
cp "$fixture_root/core.log" "$evidence/core.log"

cp "$evidence/ui.xcresult/nested/metadata.txt" "$fixture_root/ui-metadata.txt"
printf 'modified raw evidence\n' >"$evidence/ui.xcresult/nested/metadata.txt"
expect_failure "nested xcresult tamper" verify_local
expect_failure "single-check nested xcresult tamper" verify_one ui
cp "$fixture_root/ui-metadata.txt" "$evidence/ui.xcresult/nested/metadata.txt"
mkdir "$evidence/ui.xcresult/empty"
expect_failure "empty directory addition" verify_one ui
rmdir "$evidence/ui.xcresult/empty"

core_attempt_id="$(ruby -rjson -e 'puts JSON.parse(File.read(ARGV.fetch(0))).fetch("attemptId")' "$evidence/core.receipt")"
cp "$evidence/attempts.tsv" "$fixture_root/attempts.tsv"
awk -F '\t' -v attempt="$core_attempt_id" 'NR == 1 || $1 != attempt' "$evidence/attempts.tsv" >"$fixture_root/attempts-without-core.tsv"
cp "$fixture_root/attempts-without-core.tsv" "$evidence/attempts.tsv"
expect_failure "canonical attempt row missing" verify_local
cp "$fixture_root/attempts.tsv" "$evidence/attempts.tsv"
core_attempt="$evidence/attempts/core/$core_attempt_id.json"
cp "$core_attempt" "$fixture_root/core.attempt.json"
ruby -rjson -e 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j["status"]="FAIL"; File.write(p, JSON.pretty_generate(j)+"\n")' "$core_attempt"
expect_failure "attempt receipt tamper" verify_local
cp "$fixture_root/core.attempt.json" "$core_attempt"

cp "$evidence/core.receipt" "$fixture_root/core.receipt"
ruby -rjson -e 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j["command"]=["false"]; File.write(p, JSON.pretty_generate(j)+"\n")' "$evidence/core.receipt"
expect_failure "command relabel" verify_local
cp "$fixture_root/core.receipt" "$evidence/core.receipt"
ruby -rjson -e 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("execution")["componentPath"]="../foreign"; File.write(p, JSON.pretty_generate(j)+"\n")' "$evidence/core.receipt"
expect_failure "execution path relabel" verify_local
cp "$fixture_root/core.receipt" "$evidence/core.receipt"

cp "$snapshot" "$fixture_root/candidate.good.json"
ruby -rjson -e 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j["components"][0]["files"][0]["sha256"]="0"*64; File.write(p, JSON.pretty_generate(j)+"\n")' "$snapshot"
expect_failure "candidate snapshot tamper" verify_local
cp "$fixture_root/candidate.good.json" "$snapshot"

mv "$evidence/ui.xcresult" "$fixture_root/ui.xcresult"
expect_failure "raw xcresult missing" verify_local
mv "$fixture_root/ui.xcresult" "$evidence/ui.xcresult"

make_xcresult all-failed Failed 2 0 '[]'
expect_failure "all tests failed" record ui failed.log failed.receipt --raw-artifact all-failed.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/all-failed.xcresult" --fixture all-failed
make_xcresult expected-failure Passed 0 1 '[]'
expect_failure "expected failure" record ui expected.log expected.receipt --raw-artifact expected-failure.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/expected-failure.xcresult" --fixture expected-failure
make_xcresult warning Passed 0 0 '[{"message":"runtime issue"}]'
expect_failure "runtime warning" record ui warning.log warning.receipt --raw-artifact warning.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/warning.xcresult" --fixture warning
make_xcresult wrong-required Passed 0 0 '[]'
printf '{"nodes":[{"nodeType":"Test Case","nodeIdentifier":"A/testOne","result":"Passed"},{"nodeType":"Test Case","nodeIdentifier":"A/unrelated","result":"Passed"}]}\n' >"$SELFTEST_XCRESULT_FIXTURES/wrong-required.xcresult/tests.json"
expect_failure "missing required test identifier" record ui wrong-required.log wrong-required.receipt --raw-artifact wrong-required.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/wrong-required.xcresult" --fixture wrong-required
make_xcresult stale Passed 0 0 '[]'
cp -R "$SELFTEST_XCRESULT_FIXTURES/stale.xcresult" "$evidence/stale.xcresult"
expect_failure "preexisting xcresult" record ui stale.log stale.receipt --raw-artifact stale.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/stale.xcresult" --fixture stale
[[ ! -e "$evidence/stale.log" ]] || { echo "Command ran with a stale xcresult" >&2; exit 1; }
make_xcresult linked-directory Passed 0 0 '[]'
mkdir -p "$SELFTEST_XCRESULT_FIXTURES/linked-directory.xcresult/nested"
ln -s .. "$SELFTEST_XCRESULT_FIXTURES/linked-directory.xcresult/nested/linked"
expect_failure "directory symlink in raw xcresult" record ui linked-directory.log linked-directory.receipt --raw-artifact linked-directory.xcresult --environment-json '{"platform":"iOS Simulator","os":"18.5"}' -- xcodebuild test -resultBundlePath "$evidence/linked-directory.xcresult" --fixture linked-directory
[[ ! -e "$evidence/linked-directory.receipt" ]] || { echo "Symlinked raw evidence received a PASS receipt" >&2; exit 1; }
expect_failure "empty artifact forbidden" record core empty-core.log empty-core.receipt -- true
expect_failure "zero Swift tests" record swift zero-swift.log zero-swift.receipt -- printf 'Test run with 0 tests in 0 suites passed after 0.001 seconds.\n'
expect_failure "hidden Swift failure behind exit zero" record swift hidden-failure.log hidden-failure.receipt -- printf 'Test run with 2 tests in 1 suite failed after 0.001 seconds.\n%s\n' "$swift_output"
expect_failure "hidden Swift skip behind exit zero" record swift hidden-skip.log hidden-skip.receipt -- printf 'Test "ignored" skipped because unavailable.\n%s\n' "$swift_output"
expect_failure "path traversal" record core ../escape.log escape.receipt -- printf 'PASS\n'
expect_failure "unexpected argument rejected before execution" record static-empty should-not-run.log should-not-run.receipt -- true --unexpected
[[ ! -e "$evidence/should-not-run.log" ]] || { echo "Policy-violating command executed" >&2; exit 1; }
expect_failure "candidate mutation during execution" record mutator mutation.log mutation.receipt -- sh -c 'printf mutation >> source.txt'
[[ ! -e "$evidence/mutation.receipt" ]] || { echo "Mutation receipt must not exist" >&2; exit 1; }
expect_failure "interrupted evidence command" record interruptor interrupted.log interrupted.receipt -- sh -c 'kill -TERM "$PPID"; sleep 1'
[[ ! -e "$evidence/interrupted.receipt" ]] || { echo "Interrupted receipt must not become canonical" >&2; exit 1; }
git -C "$repository" checkout -q -- source.txt
printf 'preexisting mutation\n' >>"$repository/source.txt"
expect_failure "candidate mutation before execution" record static-empty before-mutation.log before-mutation.receipt -- true
[[ ! -e "$evidence/before-mutation.log" ]] || { echo "Command ran for stale candidate" >&2; exit 1; }
git -C "$repository" checkout -q -- source.txt
# A failed command names its cause to the caller: the end of its output, with
# workflow commands stopped meanwhile, or that it printed nothing.
if record core failed-core.log failed-core.receipt -- printf 'core output %d\n' 1 bad >/dev/null 2>"$fixture_root/failed-core.err"; then
  echo "Failed evidence command was accepted" >&2
  exit 1
fi
grep -qx 'Evidence command exited with status 1; the end of failed-core.log (at most 40 lines of at most 500 bytes each):' \
  "$fixture_root/failed-core.err"
grep -q 'invalid number' "$fixture_root/failed-core.err"
grep -qx 'core output 1' "$fixture_root/failed-core.err"
token="$(sed -n 's/^::stop-commands::\([0-9a-f]\{32\}\)$/\1/p' "$fixture_root/failed-core.err")"
[[ -n "$token" && "$(tail -n 1 "$fixture_root/failed-core.err")" == "::$token::" ]] ||
  { echo "Failure tail did not resume workflow commands at its end" >&2; exit 1; }
if record silent-failure silent-failure.log silent-failure.receipt -- false >/dev/null 2>"$fixture_root/silent-failure.err"; then
  echo "Failed silent evidence command was accepted" >&2
  exit 1
fi
[[ "$(cat "$fixture_root/silent-failure.err")" == 'Evidence command exited with status 1 without output' ]] ||
  { echo "Silent evidence command failure was not named" >&2; exit 1; }
# Printing is best effort. A caller that closed standard error, or whose
# reader of it is gone, still gets the attempt and the exit status it would
# have got: for a failed command, and for an attempt that is blocked.
attempts_with_status() {
  awk -F '\t' -v status="$1" 'NR > 1 && $3 == status' "$evidence/attempts.tsv" | wc -l | tr -d ' '
}
recorded_failures="$(attempts_with_status FAIL)"
set +e
record failing-output closed-stderr.log closed-stderr.receipt -- sh -c 'echo failing output; exit 7' >/dev/null 2>&-
closed_stderr_exit=$?
set -e
[[ $closed_stderr_exit -eq 7 ]] ||
  { echo "Closed standard error changed the exit status to $closed_stderr_exit" >&2; exit 1; }
[[ "$(attempts_with_status FAIL)" -eq $((recorded_failures + 1)) ]] ||
  { echo "Closed standard error lost the FAIL attempt" >&2; exit 1; }
[[ ! -e "$evidence/closed-stderr.receipt" ]] ||
  { echo "Failed evidence command received a receipt" >&2; exit 1; }
# The reader closes its end and says so before the recorder starts, so the
# recorder never finds a reader, however the two sides are scheduled.
unread_stderr_closed="$fixture_root/unread-stderr.closed"
set +e
{
  waited=0
  until [[ -e "$unread_stderr_closed" || $waited -ge 600 ]]; do
    sleep 0.05
    waited=$((waited + 1))
  done
  record failing-output unread-stderr.log unread-stderr.receipt -- sh -c 'echo failing output; exit 7'
} 2>&1 >/dev/null | {
  exec <&-
  : >"$unread_stderr_closed"
}
unread_stderr_exit="${PIPESTATUS[0]}"
set -e
[[ -e "$unread_stderr_closed" ]] ||
  { echo "The reader of standard error did not close it" >&2; exit 1; }
[[ $unread_stderr_exit -eq 7 ]] ||
  { echo "Unread standard error changed the exit status to $unread_stderr_exit" >&2; exit 1; }
[[ "$(attempts_with_status FAIL)" -eq $((recorded_failures + 2)) ]] ||
  { echo "Unread standard error lost the FAIL attempt" >&2; exit 1; }
# The artifact of the failed command above exists, so this attempt is blocked.
recorded_blocks="$(attempts_with_status BLOCKED)"
set +e
record core failed-core.log failed-core.receipt -- printf 'core output %d\n' 1 bad >/dev/null 2>&-
blocked_exit=$?
set -e
[[ $blocked_exit -eq 1 ]] ||
  { echo "Closed standard error changed a blocked attempt's exit status to $blocked_exit" >&2; exit 1; }
[[ "$(attempts_with_status BLOCKED)" -eq $((recorded_blocks + 1)) ]] ||
  { echo "Closed standard error lost the BLOCKED attempt" >&2; exit 1; }

remote_row="$(record remote remote.log remote.receipt --producer-json "$producer_json" -- printf 'PASS\n')"
write_manifest "$all_local
$remote_row"
expect_failure "trusted context required" "$verifier" --policy "$policy" --candidate-hash "$candidate_hash" \
  --candidate-snapshot "$snapshot" --evidence-root "$evidence" --manifest "$manifest" --stage pre-publication
"$verifier" --policy "$policy" --candidate-hash "$candidate_hash" --candidate-snapshot "$snapshot" \
  --evidence-root "$evidence" --manifest "$manifest" --stage pre-publication \
  --trusted-producer-context "$trusted_context" >/dev/null
ruby -rjson -e 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j["runId"]="999"; File.write(p, JSON.generate(j)+"\n")' "$trusted_context"
expect_failure "trusted context mismatch" "$verifier" --policy "$policy" --candidate-hash "$candidate_hash" \
  --candidate-snapshot "$snapshot" --evidence-root "$evidence" --manifest "$manifest" --stage pre-publication \
  --trusted-producer-context "$trusted_context"

"$script_dir/release-evidence-tool.rb" record-attempt --policy "$policy" --check-id core \
  --candidate "$candidate_hash" --attempt-id interrupted-fixture --status INTERRUPTED \
  --evidence-root "$evidence" --attempt-index attempts.tsv --component-label fixture \
  --working-directory "$repository" --started-at 2026-09-10T00:00:00Z \
  --finished-at 2026-09-10T00:00:01Z --exit-code 143 \
  --detail-json '{"signal":"TERM"}' -- sleep 10 >/dev/null
expect_failure "duplicate attempt ID" "$script_dir/release-evidence-tool.rb" record-attempt \
  --policy "$policy" --check-id core --candidate "$candidate_hash" \
  --attempt-id interrupted-fixture --status INTERRUPTED --evidence-root "$evidence" \
  --attempt-index attempts.tsv --component-label fixture --working-directory "$repository" \
  --started-at 2026-09-10T00:00:00Z --finished-at 2026-09-10T00:00:01Z \
  --exit-code 143 --detail-json '{}' -- sleep 10
for status in PASS FAIL BLOCKED INTERRUPTED; do
  awk -F '\t' -v expected="$status" 'NR > 1 && $3 == expected { found = 1 } END { exit found ? 0 : 1 }' \
    "$evidence/attempts.tsv" || { echo "Attempt index is missing $status" >&2; exit 1; }
done

ruby "$script_dir/release-evidence-conditions-selftest.rb"
ruby "$script_dir/release-evidence-availability-selftest.rb"
echo "[verify-release-evidence-selftest] All checks passed"
