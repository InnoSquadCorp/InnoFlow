#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
fixture_root="$(mktemp -d)"
# macOS TMPDIR can pass through /var -> /private/var. Match the runner's
# realpath evidence roots without relaxing the fixture-only df boundary.
fixture_root="$(cd "$fixture_root" && pwd -P)"
cleanup() {
  if [[ "${INNOFLOW_KEEP_PREFLIGHT_FIXTURE:-0}" == "1" ]]; then
    echo "[release-preflight-selftest] fixture=$fixture_root" >&2
  else
    rm -rf "$fixture_root"
  fi
}
trap cleanup EXIT
repo="$fixture_root/repo"
evidence="$fixture_root/evidence"
mkdir -p "$repo/scripts" "$repo/docs/contracts"
for script in run-release-preflight.sh run-release-preflight.rb runtime-preparation.py release-runtime-catalog.rb release-candidate-snapshot.rb \
  release-evidence-tool.rb release-evidence-output-parser.rb swift-test-conditions.rb swift_test_conditions.py record-release-evidence.sh \
  verify-release-evidence.sh; do
  cp "$script_dir/$script" "$repo/scripts/$script"
done
# Redirect the copied helper to the isolated fixture before running anything.
mkdir "$fixture_root/device-settings"
/usr/bin/python3 - "$script_dir" "$repo" "$fixture_root" <<'PY'
from pathlib import Path
import sys

source, repo, root = map(Path, sys.argv[1:])
name = "prepare-visionos-simulator.py"
script = (source / name).read_text()
assert script.count('"/private/var/tmp"') == 1
(repo / "scripts" / name).write_text(script.replace('"/private/var/tmp"', repr(str(root / "device-settings"))))
PY
chmod +x "$repo/scripts/"*.sh "$repo/scripts/"*.rb
cat >"$repo/scripts/principle-gates.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "--static" ]] || exit 64
if [[ "${INNOFLOW_FIXTURE_FAIL:-0}" == "1" ]]; then
  for ((line = 1; line <= 60; line += 1)); do printf 'fixture output %02d\n' "$line"; done
  printf 'fixture long line %0600d\n' 0
  # Byte 500 starts a two-byte character, so the width bound cuts it in half.
  printf 'fixture split line %0480d\303\251 after the cut\n' 0
  echo '::error::fixture workflow command'
  echo 'intentional fixture failure'
  exit 7
fi
if [[ "${INNOFLOW_FIXTURE_WAIT:-0}" == "1" ]]; then
  printf 'ready\n' >"${INNOFLOW_FIXTURE_READY:?}"
  sleep 20
fi
echo 'fixture static gate passed'
SH
chmod +x "$repo/scripts/principle-gates.sh"
# Check the order and arguments without building or running any tests.
cat >"$repo/scripts/run-focused-platform-runtime-tests.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == "--destination" && "$3" == "--derived-data" ]] || exit 64
if [[ "$5" == --build-for-testing && $# -eq 5 ]]; then
  if [[ "${INNOFLOW_FIXTURE_SETUP:-}" == cold ]]; then
    [[ -f "$INNOFLOW_DEVICE_SETTINGS" ]] || { echo "Missing per-device setup before prebuild" >&2; exit 1; }
  fi
  printf 'prebuild %s\n' "${2##*id=}" >>"$INNOFLOW_RUNTIME_CALLS"
  printf '%s\n' "$2" "$4" >"$INNOFLOW_RUNTIME_CALLS.products"
  echo '::error::fixture build output'
  exit "${INNOFLOW_FIXTURE_BUILD_EXIT:-0}"
fi
[[ "$5" == --result-bundle && $# -eq 6 ]] || exit 64
diff "$INNOFLOW_RUNTIME_CALLS.products" <(printf '%s\n' "$2" "$4")
case "${INNOFLOW_FIXTURE_SETUP:-}" in
  cold)
    printf 'identify %s\n' "${2##*id=}" >>"$INNOFLOW_RUNTIME_CALLS"
    echo '[focused-runtime] phase=identity'
    ;;
  timeout|lost|exhausted|bad-inventory|late|raw|recovered|discovery-timeout)
    printf 'identify %s\n' "${2##*id=}" >>"$INNOFLOW_RUNTIME_CALLS"
    echo '[focused-runtime] phase=identity'
    if [[ "$INNOFLOW_FIXTURE_SETUP" == exhausted || "${2##*id=}" == A* ]]; then
      case "$INNOFLOW_FIXTURE_SETUP" in
        discovery-timeout|recovered)
          echo '[focused-runtime] phase=discovery'
          echo '[runtime-preparation] timeout phase=discovery'
          exit 124 ;;
        lost)
          echo '[focused-runtime] phase=discovery'
          echo 'xcodebuild: error: Unable to find a device matching the provided destination specifier:'
          exit 70 ;;
        bad-inventory) echo 'ambiguous or mismatched actual simulator runtime'; exit 1 ;;
        late) echo '[focused-runtime] phase=test' ;;
        raw) mkdir -p "$6" ;;
      esac
      echo '[runtime-preparation] timeout phase=identity'
      exit 124
    fi
    ;;
esac
printf 'test %s\n' "${2##*id=}" >>"$INNOFLOW_RUNTIME_CALLS"
echo '[focused-runtime] phase=test'
echo '[focused-runtime] phase=::error::not-a-phase'
echo "fixture focused runtime destination=$2"
if [[ "${INNOFLOW_FIXTURE_SETUP:-}" == recovered || "${INNOFLOW_FIXTURE_SETUP:-}" == cold ]]; then
  mkdir "$6"
  echo 'isolated xctest fixture' >"$6/fixture"
  exit 0
fi
exit 9
SH
chmod +x "$repo/scripts/run-focused-platform-runtime-tests.sh"
cat >"$repo/docs/contracts/release-evidence-policy.json" <<'JSON'
{
  "schema": "inno-flow-release-evidence-policy-v3",
  "stageOrder": ["local-preflight", "pre-publication", "post-publication"],
  "profiles": {
    "static": {"evidenceKind": "automated", "resultFormat": "command-exit", "artifactContent": "allow-empty"},
    "command": {"evidenceKind": "automated", "resultFormat": "command-exit", "artifactContent": "non-empty"},
    "tests": {"evidenceKind": "automated", "resultFormat": "xcresult-summary", "artifactContent": "non-empty", "requiresRawArtifact": true, "minimumTestCount": 1}
  },
  "checks": [
    {"id": "static-innoflow-diff", "stage": "local-preflight", "requirement": "required", "profile": "static", "allowedCommand": "git diff --check", "component": "innoflow", "commandContract": {"executable": "git", "exactArguments": ["diff", "--check"]}},
    {"id": "static-principle", "stage": "local-preflight", "requirement": "required", "profile": "command", "allowedCommand": "scripts/principle-gates.sh --static", "component": "innoflow", "commandContract": {"executable": "scripts/principle-gates.sh", "exactArguments": ["--static"]}},
    {"id": "runtime-visionos-2.5", "stage": "local-preflight", "requirement": "required", "profile": "tests", "allowedCommand": "scripts/run-focused-platform-runtime-tests.sh", "component": "innoflow", "commandContract": {"executable": "scripts/run-focused-platform-runtime-tests.sh", "requiredArguments": ["--destination", "--derived-data", "--result-bundle"]}, "environment": {"platform": "visionOS Simulator", "os": "2.5"}}
  ],
  "matrices": []
}
JSON
# Exercise the shipping visionOS version separately from the legacy boot tests.
ruby -rjson -e '
  path = ARGV.fetch(0)
  policy = JSON.parse(File.read(path))
  legacy = policy.fetch("checks").find { |row| row["id"] == "runtime-visionos-2.5" }
  policy["checks"] << legacy.merge("id" => "runtime-visionos-27.0",
    "environment" => legacy.fetch("environment").merge("os" => "27.0"))
  File.write(path, JSON.generate(policy))
' "$repo/docs/contracts/release-evidence-policy.json"
git -C "$repo" init -q
git -C "$repo" config user.name "InnoFlow Preflight Test"
git -C "$repo" config user.email "preflight@example.invalid"
git -C "$repo" add scripts docs
git -C "$repo" commit -qm fixture

cd "$repo"
for mode in execute resume; do
  if GITHUB_ACTIONS=false scripts/run-release-preflight.sh "$mode" \
    --evidence-root "$fixture_root/local-forbidden-$mode" >"$fixture_root/local-$mode.log" 2>&1; then
    echo "Local release preflight was accepted: $mode" >&2
    exit 1
  fi
  grep -q 'CI-only' "$fixture_root/local-$mode.log"
  [[ ! -e "$fixture_root/local-forbidden-$mode" ]] ||
    { echo "Local release preflight $mode created its evidence root" >&2; exit 1; }
done
# Emulate Actions only inside this isolated fixture; never run real release checks locally.
export GITHUB_ACTIONS=true
# Toolchain identity is part of every receipt, even for the fake static gate.
# Keep toolchain and disk reads inside the fixture too. No actual build or
# runtime allocation occurs here; the low-space control below overrides df.
# Unexpected compiler/build/disk commands must fail instead of reaching the host.
mkdir -p "$fixture_root/toolchainbin"
cat >"$fixture_root/toolchainbin/swift" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 1 && "$1" == "--version" ]] || { echo 'unexpected fixture swift command' >&2; exit 64; }
[[ "${INNOFLOW_FIXTURE_TOOLCHAIN_FAIL:-}" != "swift" ]] || { echo 'intentional Swift identity failure' >&2; exit 65; }
echo 'Swift version 6.4.0 (isolated preflight selftest)'
SH
cat >"$fixture_root/toolchainbin/xcodebuild" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 1 && "$1" == "-version" ]] || { echo 'unexpected fixture xcodebuild command' >&2; exit 64; }
[[ "${INNOFLOW_FIXTURE_TOOLCHAIN_FAIL:-}" != "xcodebuild" ]] || { echo 'intentional Xcode identity failure' >&2; exit 65; }
printf 'Xcode 27.0\nBuild version ISOLATED-SELFTEST\n'
SH
cat >"$fixture_root/toolchainbin/df" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 2 && "$1" == "-Pk" && -d "$2" && "$2" == "${INNOFLOW_PREFLIGHT_FIXTURE_ROOT:?}/"* ]] || {
  echo 'unexpected fixture df command' >&2
  exit 64
}
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'fixture 52428800 1048576 51380224 2%% /\n'
SH
chmod +x "$fixture_root/toolchainbin/"*
export INNOFLOW_PREFLIGHT_FIXTURE_ROOT="$fixture_root"
export PATH="$fixture_root/toolchainbin:$PATH"
for tool in swift xcodebuild; do
  if "$tool" test >"$fixture_root/unexpected-$tool.log" 2>&1; then
    echo "Unexpected toolchain command was accepted: $tool test" >&2
    exit 1
  fi
  grep -q "unexpected fixture $tool command" "$fixture_root/unexpected-$tool.log"
done
if df -h "$fixture_root" >"$fixture_root/unexpected-df.log" 2>&1; then
  echo 'Unexpected disk command was accepted' >&2
  exit 1
fi
grep -q 'unexpected fixture df command' "$fixture_root/unexpected-df.log"
if df -Pk / >"$fixture_root/outside-fixture-df.log" 2>&1; then
  echo 'Disk read outside the fixture was accepted' >&2
  exit 1
fi
grep -q 'unexpected fixture df command' "$fixture_root/outside-fixture-df.log"
ruby -r ./scripts/release-runtime-catalog -e '
  {
    "ios" => ["iOS", "iOS Simulator", "18.5"],
    "tvos" => ["tvOS", "tvOS Simulator", "18.5"],
    "watchos" => ["watchOS", "watchOS Simulator", "11.5"],
    "visionos" => ["xrOS", "visionOS Simulator", "2.5"],
  }.each do |id, (runtime_platform, destination, version)|
    check = {"id" => "runtime-#{id}-#{version}", "environment" => {"os" => version, "platform" => destination}}
    runtime, device_types, actual_destination = ReleaseRuntimeCatalog.runtime_info(check)
    expected = "com.apple.CoreSimulator.SimRuntime.#{runtime_platform}-#{version.tr(".", "-")}"
    abort "incorrect runtime #{id}: #{runtime}" unless runtime == expected
    abort "missing device type #{id}" if device_types.empty?
    abort "incorrect destination #{id}" unless actual_destination == destination
  end
  abort "unexpected runtime entry" unless ReleaseRuntimeCatalog.runtime_info({"id" => "sdk-ios"}).nil?
'
scripts/run-release-preflight.sh plan --evidence-root "$evidence" --check-id static-innoflow-diff |
  grep -q 'git diff --check'
for tool in swift xcodebuild; do
  identity_evidence="$fixture_root/failed-identity-$tool"
  if INNOFLOW_FIXTURE_TOOLCHAIN_FAIL="$tool" scripts/run-release-preflight.sh execute \
    --evidence-root "$identity_evidence" --check-id static-innoflow-diff \
    >"$fixture_root/failed-identity-$tool.log" 2>&1; then
    echo "Failed toolchain identity was accepted: $tool" >&2
    exit 1
  fi
  option='--version'
  if [[ "$tool" == xcodebuild ]]; then option='-version'; fi
  grep -q "$tool $option failed" "$fixture_root/failed-identity-$tool.log"
  [[ ! -f "$identity_evidence/attempts.tsv" ]] ||
    { echo "Failed toolchain identity recorded an attempt: $tool" >&2; exit 1; }
done
scripts/run-release-preflight.sh execute --evidence-root "$evidence" --check-id static-innoflow-diff |
  grep -q 'PASS static-innoflow-diff'
scripts/run-release-preflight.sh report --evidence-root "$evidence" --check-id static-innoflow-diff |
  grep -q 'PASS_VERIFIED'
scripts/run-release-preflight.sh resume --evidence-root "$evidence" --check-id static-innoflow-diff |
  grep -q 'REUSED static-innoflow-diff'
[[ "$(wc -l <"$evidence/attempts.tsv")" -eq 2 ]] ||
  { echo "Expected 2 attempts.tsv lines after execute and reuse, got:" >&2; cat "$evidence/attempts.tsv" >&2; exit 1; }

# In the C locale Ruby reads the recorder's lines as US-ASCII; the runner still
# has to read them as UTF-8.
if LC_ALL=C LANG=C INNOFLOW_FIXTURE_FAIL=1 scripts/run-release-preflight.sh execute --evidence-root "$evidence" \
  --check-id static-principle >"$fixture_root/failure.log" 2>&1; then
  echo "Failed gate was accepted" >&2
  exit 1
fi
grep -q 'static-principle failed (attempt static-principle-[0-9a-f]*); see runs/' "$fixture_root/failure.log"
# The job log names the cause: the end of the output, bounded in lines and
# width, with workflow commands stopped behind a fresh token until it ends.
grep -q 'exited with status 7; the end of runs/static-principle-[0-9a-f]*/output.log (at most 40 lines of at most 500 bytes each):$' \
  "$fixture_root/failure.log"
grep -qx 'intentional fixture failure' "$fixture_root/failure.log"
grep -qx 'fixture output 25' "$fixture_root/failure.log"
if grep -q 'fixture output 24' "$fixture_root/failure.log"; then
  echo "Failure tail exceeded its line bound" >&2
  exit 1
fi
long_line="$(grep '^fixture long line ' "$fixture_root/failure.log")"
# Bash 3.2, the /bin/bash of macOS runners, does not stop at a failed [[ ]]
# under set -e: a [[ ]] check has to exit on its own.
[[ ${#long_line} -eq 500 && "$long_line" == 'fixture long line 000'* ]] ||
  { echo "Failure tail line is not cut at 500 bytes: ${#long_line}" >&2; exit 1; }
# The runner passes on a character cut at that bound as U+FFFD instead of
# failing on the invalid byte.
LC_ALL=C grep -qxF "$(printf 'fixture split line %0480d\357\277\275' 0)" "$fixture_root/failure.log" ||
  { echo "A character cut at the width bound did not reach the log as U+FFFD" >&2; exit 1; }
ruby -e '
  lines = File.readlines(ARGV.fetch(0), chomp: true)
  stop = lines.index { |line| line.match?(/\A::stop-commands::[0-9a-f]{32}\z/) } or abort "missing stop-commands"
  resume = lines.index("::#{lines[stop].delete_prefix("::stop-commands::")}::") or abort "missing resume token"
  command = lines.index("::error::fixture workflow command") or abort "missing fixture workflow command"
  abort "workflow command outside the stopped lines" unless stop < command && command < resume
' "$fixture_root/failure.log"
scripts/run-release-preflight.sh resume --evidence-root "$evidence" --check-id static-principle |
  grep -q 'PASS static-principle'
scripts/run-release-preflight.sh report --evidence-root "$evidence" --check-id static-principle |
  grep -q 'PASS_VERIFIED.*attempts=2'
[[ "$(wc -l <"$evidence/attempts.tsv")" -eq 4 ]] ||
  { echo "Expected 4 attempts.tsv lines after fail and retry, got:" >&2; cat "$evidence/attempts.tsv" >&2; exit 1; }

mkdir -p "$fixture_root/runtimebin"
cat >"$fixture_root/runtimebin/xcrun" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == xcresulttool && ( "${INNOFLOW_FIXTURE_SETUP:-}" == recovered || "${INNOFLOW_FIXTURE_SETUP:-}" == cold ) ]]; then
  [[ "$2" == get && "$3" == test-results && -f "$6/fixture" ]] || exit 64
  case "$4" in
    summary) echo '{"result":"Passed","totalTestCount":1,"passedTests":1,"failedTests":0,"skippedTests":0}' ;;
    tests) echo '{"nodes":[{"nodeType":"Test Case","nodeIdentifier":"Fixture/recovered","result":"Passed"}]}' ;;
    *) exit 64 ;;
  esac
  exit 0
fi
[[ "${1:-}" == "simctl" ]] || exit 64
shift
printf '%s\n' "$*" >>"${INNOFLOW_RUNTIME_CALLS:?}"
case "${1:-}" in
  list)
    printf '%s\n' '{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.xrOS-2-5","isAvailable":true},{"identifier":"com.apple.CoreSimulator.SimRuntime.xrOS-27-0","isAvailable":true}]}'
    ;;
  create)
    case "${3:-}" in
      *Apple-Vision-Pro-4K)
        [[ -z "${INNOFLOW_FIXTURE_UNCREATABLE_4K:-}" ]] || { echo 'incompatible device type' >&2; exit 65; }
        printf '%s\n' 'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA'
        ;;
      *Apple-Vision-Pro) printf '%s\n' 'BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB' ;;
      *) exit 65 ;;
    esac
    ;;
  boot)
    # With INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES set, every boot command succeeds.
    [[ "${2:-}" == 'BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB' || -n "${INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES:-}" ]] ||
      { echo 'incompatible 4K device' >&2; exit 65; }
    ;;
  bootstatus)
    # A boot that simctl accepted fails afterwards, as in job 145973536228:
    # every wait, or the first INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES waits.
    waits="$(grep -c '^bootstatus ' "$INNOFLOW_RUNTIME_CALLS")"
    if [[ -z "${INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES:-}" || "$waits" -le "$INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES" ]]; then
      printf 'Device boot failed\nfixture runtime profile not found\n' >&2
      exit 65
    fi
    ;;
  shutdown|delete) ;;
  *) exit 64 ;;
esac
SH
chmod +x "$fixture_root/runtimebin/xcrun"
# Record the pauses between boots instead of waiting for them.
cat >"$fixture_root/record-sleep.rb" <<'RUBY'
module Kernel
  def sleep(seconds = nil)
    File.open(ENV.fetch("INNOFLOW_FIXTURE_SLEEPS"), "a") { |file| file.puts(seconds.inspect) }
    seconds.to_i
  end
end
RUBY
# simctl calls with each created device's type in place of its name and runtime.
simctl_calls() {
  awk '$1 == "create" { print $1, $3; next } { print }' "$1"
}
four_k='create com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K'
vision_pro='create com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro'
device_a='AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA'
device_b='BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB'
listed='list runtimes -j'
# Keep the new visionOS device shut down through prebuild and identification.
# The focused command must still run and return independently verified evidence.
(
  base="$fixture_root/vision27"
  export RUNNER_ENVIRONMENT=github-hosted
  export INNOFLOW_DEVICE_SETTINGS="$fixture_root/device-settings/com.apple.CoreSimulator.SimDevice.$device_a/disabled.plist"
  export INNOFLOW_RUNTIME_CALLS="$base.calls" INNOFLOW_FIXTURE_SETUP=cold
  export INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES=0 PATH="$fixture_root/runtimebin:$PATH"
  scripts/run-release-preflight.sh execute --evidence-root "$base.evidence" --check-id runtime-visionos-27.0 \
    >"$base.log" 2>&1 || { cat "$base.log" >&2; exit 1; }
  grep -q 'create .*Apple-Vision-Pro-4K com.apple.CoreSimulator.SimRuntime.xrOS-27-0$' "$base.calls"
  grep -q "runtime-visionos-27.0 boot=xcodebuild device=$device_a" "$base.log"
  grep -q "device=$device_a disabled-background-jobs=74$" "$base.log"
  /usr/bin/python3 - "$INNOFLOW_DEVICE_SETTINGS" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as stream:
    jobs = plistlib.load(stream)
assert len(jobs) == 74 and all(value is True for value in jobs.values())
assert {"com.apple.intelligenceflowd", "com.apple.email.maild"} <= jobs.keys()
for name in ("SurfBoard", "backboardd", "runningboardd", "securityd", "testmanagerd"):
    assert "com.apple." + name not in jobs
PY
  # Reject a preexisting settings file, an untrusted path, and non-hosted use.
  helper=scripts/prepare-visionos-simulator.py
  ln -s "$fixture_root" "$fixture_root/device-settings/com.apple.CoreSimulator.SimDevice.$device_b"
  if /usr/bin/python3 "$helper" "$device_a" 2>/dev/null ||
      /usr/bin/python3 "$helper" "$device_b" 2>/dev/null ||
      /usr/bin/python3 "$helper" invalid 2>/dev/null ||
      RUNNER_ENVIRONMENT=self-hosted /usr/bin/python3 "$helper" CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC 2>/dev/null; then
    echo "Unsafe simulator configuration was accepted" >&2
    exit 1
  fi
  [[ ! -e "$fixture_root/disabled.plist" ]] || exit 1
  diff <(simctl_calls "$base.calls") <(printf '%s\n' "$listed" "$listed" \
    "$four_k" "prebuild $device_a" "identify $device_a" "test $device_a" "shutdown $device_a" "delete $device_a")
  scripts/run-release-preflight.sh report --evidence-root "$base.evidence" --check-id runtime-visionos-27.0 >"$base.report"
  grep -q 'PASS_VERIFIED.*attempts=1' "$base.report"
)
# A build failure must clean up before boot and never enter the recorder.
if INNOFLOW_RUNTIME_CALLS="$fixture_root/build-calls" INNOFLOW_FIXTURE_BUILD_EXIT=65 \
  PATH="$fixture_root/runtimebin:$PATH" scripts/run-release-preflight.sh execute \
    --evidence-root "$fixture_root/build-evidence" --check-id runtime-visionos-2.5 >"$fixture_root/build.log" 2>&1; then
  echo "Failed prebuild was accepted" >&2
  exit 1
fi
diff <(simctl_calls "$fixture_root/build-calls") <(printf '%s\n' "$listed" "$listed" \
  "$four_k" "prebuild $device_a" "shutdown $device_a" "delete $device_a")
grep -q 'phase=build-for-testing status=65 seconds=' "$fixture_root/build.log"
grep -qx '::error::fixture build output' "$fixture_root/build-evidence.work/"*/build-1.log
if grep -q '::error::fixture build output' "$fixture_root/build.log" || [[ -f "$fixture_root/build-evidence/attempts.tsv" ]]; then
  echo "Prebuild leaked command output or created test evidence" >&2
  exit 1
fi
if INNOFLOW_RUNTIME_CALLS="$fixture_root/runtime-calls" INNOFLOW_FIXTURE_SLEEPS="$fixture_root/runtime-sleeps" \
  RUBYOPT="-r$fixture_root/record-sleep.rb${RUBYOPT:+ $RUBYOPT}" PATH="$fixture_root/runtimebin:$PATH" \
  scripts/run-release-preflight.sh execute --evidence-root "$fixture_root/runtime-evidence" \
    --check-id runtime-visionos-2.5 >"$fixture_root/runtime.log" 2>&1; then
  echo "Stopped fixture runtime was accepted" >&2
  exit 1
fi
# A failed bootstatus deletes that simulator and boots the next device type,
# wrapping around, until three boots have failed.
grep -q 'No simulator ready for runtime-visionos-2.5 after 3 of at most 3 boots: ' "$fixture_root/runtime.log"
grep -q 'Apple-Vision-Pro: bootstatus failed: Device boot failed' "$fixture_root/runtime.log"
diff <(simctl_calls "$fixture_root/runtime-calls") <(printf '%s\n' "$listed" "$listed" \
  "$four_k" "prebuild $device_a" "boot $device_a" "shutdown $device_a" "delete $device_a" \
  "$vision_pro" "prebuild $device_b" "boot $device_b" "bootstatus $device_b -b" "shutdown $device_b" "delete $device_b" \
  "$four_k" "prebuild $device_a" "boot $device_a" "shutdown $device_a" "delete $device_a")
[[ "$(cat "$fixture_root/runtime-sleeps")" == $'10\n10' ]] || { echo "Boots did not pause twice for 10s" >&2; exit 1; }
[[ ! -f "$fixture_root/runtime-evidence/attempts.tsv" ]] ||
  { echo "Stopped fixture runtime recorded an attempt" >&2; exit 1; }

# A type simctl cannot create is not tried again. The remaining type gets every
# boot, as the only reviewed type of tvOS, iOS and watchOS does.
if INNOFLOW_RUNTIME_CALLS="$fixture_root/runtime-single-calls" INNOFLOW_FIXTURE_SLEEPS="$fixture_root/runtime-single-sleeps" \
  INNOFLOW_FIXTURE_UNCREATABLE_4K=1 \
  RUBYOPT="-r$fixture_root/record-sleep.rb${RUBYOPT:+ $RUBYOPT}" PATH="$fixture_root/runtimebin:$PATH" \
  scripts/run-release-preflight.sh execute --evidence-root "$fixture_root/runtime-single-evidence" \
    --check-id runtime-visionos-2.5 >"$fixture_root/runtime-single.log" 2>&1; then
  echo "Unbootable fixture runtime was accepted" >&2
  exit 1
fi
grep -q 'No simulator ready for runtime-visionos-2.5 after 3 of at most 3 boots: com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K: create failed: incompatible device type; ' \
  "$fixture_root/runtime-single.log"
diff <(simctl_calls "$fixture_root/runtime-single-calls") <(printf '%s\n' "$listed" "$listed" "$four_k" \
  "$vision_pro" "prebuild $device_b" "boot $device_b" "bootstatus $device_b -b" "shutdown $device_b" "delete $device_b" \
  "$vision_pro" "prebuild $device_b" "boot $device_b" "bootstatus $device_b -b" "shutdown $device_b" "delete $device_b" \
  "$vision_pro" "prebuild $device_b" "boot $device_b" "bootstatus $device_b -b" "shutdown $device_b" "delete $device_b")
[[ "$(cat "$fixture_root/runtime-single-sleeps")" == $'10\n10' ]] ||
  { echo "Boots of the remaining type did not pause twice for 10s" >&2; exit 1; }
[[ ! -f "$fixture_root/runtime-single-evidence/attempts.tsv" ]] ||
  { echo "Unbootable runtime recorded an attempt" >&2; exit 1; }

# After one failed bootstatus, the next simulator boots and the check runs on it.
if INNOFLOW_RUNTIME_CALLS="$fixture_root/runtime-retry-calls" INNOFLOW_FIXTURE_SLEEPS="$fixture_root/runtime-retry-sleeps" \
  INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES=1 \
  RUBYOPT="-r$fixture_root/record-sleep.rb${RUBYOPT:+ $RUBYOPT}" PATH="$fixture_root/runtimebin:$PATH" \
  scripts/run-release-preflight.sh execute --evidence-root "$fixture_root/runtime-retry-evidence" \
    --check-id runtime-visionos-2.5 >"$fixture_root/runtime-retry.log" 2>&1; then
  echo "Failed fixture runtime command was accepted" >&2
  exit 1
fi
grep -q 'simulator boot 1 of at most 3 failed, booting another in 10s: com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K: bootstatus failed' \
  "$fixture_root/runtime-retry.log"
grep -qx "fixture focused runtime destination=platform=visionOS Simulator,id=$device_b" "$fixture_root/runtime-retry.log"
grep -q 'phase=build-for-testing status=0 seconds=' "$fixture_root/runtime-retry.log"
grep -q 'phase=boot status=0 seconds=' "$fixture_root/runtime-retry.log"
grep -Eq 'phase=discover-and-test status=9 seconds=[0-9]+ output_bytes=[1-9][0-9]* step=test$' "$fixture_root/runtime-retry.log"
diff <(simctl_calls "$fixture_root/runtime-retry-calls") <(printf '%s\n' "$listed" "$listed" \
  "$four_k" "prebuild $device_a" "boot $device_a" "bootstatus $device_a -b" "shutdown $device_a" "delete $device_a" \
  "$vision_pro" "prebuild $device_b" "boot $device_b" "bootstatus $device_b -b" "test $device_b" "shutdown $device_b" "delete $device_b")
[[ "$(cat "$fixture_root/runtime-retry-sleeps")" == '10' ]] || { echo "Second boot did not pause once for 10s" >&2; exit 1; }
grep -q $'\truntime-visionos-2.5\tFAIL\t' "$fixture_root/runtime-retry-evidence/attempts.tsv"

# Retry only a lost destination or a preparation timeout. Each invocation must
# have a different attempt ID. The fixture's actual test always fails with 9.
for mode in timeout discovery-timeout lost exhausted bad-inventory late raw; do
  base="$fixture_root/setup-$mode"
  if INNOFLOW_RUNTIME_CALLS="$base.calls" INNOFLOW_FIXTURE_SLEEPS="$base.sleeps" \
    INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES=0 INNOFLOW_FIXTURE_SETUP="$mode" \
    RUBYOPT="-r$fixture_root/record-sleep.rb${RUBYOPT:+ $RUBYOPT}" PATH="$fixture_root/runtimebin:$PATH" \
    scripts/run-release-preflight.sh execute --evidence-root "$base.evidence" \
      --check-id runtime-visionos-2.5 >"$base.log" 2>&1; then
    echo "Accepted unresolved fixture $mode" >&2
    exit 1
  fi
  case "$mode" in
    timeout|discovery-timeout|lost)
      count=2
      diff <(grep -E '^(prebuild|identify|test|delete) ' "$base.calls") <(printf '%s\n' \
        "prebuild $device_a" "identify $device_a" "delete $device_a" \
        "prebuild $device_b" "identify $device_b" "test $device_b" "delete $device_b")
      grep -q 'phase=discover-and-test status=9 ' "$base.log"
      ;;
    exhausted) count=3 ;;
    *) count=1 ;;
  esac
  [[ "$(grep -c '^delete ' "$base.calls")" -eq "$count" && ! -e "$base.evidence/manifest.tsv" ]] ||
    { echo "Wrong recovery count for $mode" >&2; exit 1; }
  awk -F '\t' -v expected="$count" 'NR>1 { if ($3!="FAIL" || seen[$1]++) exit 1 } END { if (NR!=expected+1) exit 1 }' \
    "$base.evidence/attempts.tsv"
done

# One successful retry must still verify the first, failed attempt's bytes.
(
  base="$fixture_root/setup-recovered"
  export INNOFLOW_RUNTIME_CALLS="$base.calls" INNOFLOW_FIXTURE_SLEEPS="$base.sleeps"
  export INNOFLOW_FIXTURE_BOOTSTATUS_FAILURES=0 INNOFLOW_FIXTURE_SETUP=recovered
  export RUBYOPT="-r$fixture_root/record-sleep.rb${RUBYOPT:+ $RUBYOPT}" PATH="$fixture_root/runtimebin:$PATH"
  scripts/run-release-preflight.sh execute --evidence-root "$base.evidence" --check-id runtime-visionos-2.5 \
    >"$base.log" 2>&1 || { cat "$base.log" >&2; exit 1; }
  diff <(cut -f3 "$base.evidence/attempts.tsv") <(printf '%s\n' status FAIL PASS)
  scripts/run-release-preflight.sh report --evidence-root "$base.evidence" --check-id runtime-visionos-2.5 |
    grep -q 'PASS_VERIFIED.*attempts=2'
  first="$(awk -F '\t' 'NR==2 { print $1 }' "$base.evidence/attempts.tsv")"
  echo tampered >>"$base.evidence/runs/$first/output.log"
  scripts/run-release-preflight.sh report --evidence-root "$base.evidence" --check-id runtime-visionos-2.5 |
    grep -q 'FAILED_OR_STALE'
)

ruby -e 'File.open(ARGV[0], "w") { |lock| lock.flock(File::LOCK_EX); File.write(ARGV[1], "ready"); sleep 10 }' \
  "$evidence/.runner.lock" "$fixture_root/lock-ready" &
lock_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [[ -f "$fixture_root/lock-ready" ]] && break
  sleep 0.1
done
[[ -f "$fixture_root/lock-ready" ]] ||
  { echo "Fixture lock holder did not take the runner lock" >&2; kill "$lock_pid"; exit 1; }
if scripts/run-release-preflight.sh resume --evidence-root "$evidence" --check-id static-principle >"$fixture_root/lock.log" 2>&1; then
  echo "Concurrent runner was accepted" >&2
  kill "$lock_pid"
  exit 1
fi
grep -q 'Another preflight runner' "$fixture_root/lock.log"
kill "$lock_pid"
wait "$lock_pid" 2>/dev/null || true

interrupt_evidence="$fixture_root/interrupted-evidence"
INNOFLOW_FIXTURE_WAIT=1 INNOFLOW_FIXTURE_READY="$fixture_root/interrupt-ready" \
  scripts/run-release-preflight.sh execute --evidence-root "$interrupt_evidence" \
    --check-id static-principle >"$fixture_root/interrupt.log" 2>&1 &
runner_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [[ -f "$fixture_root/interrupt-ready" ]] && break
  sleep 0.1
done
[[ -f "$fixture_root/interrupt-ready" ]] ||
  { echo "Fixture runner did not reach its interruptible gate" >&2; kill -TERM "$runner_pid"; exit 1; }
kill -TERM "$runner_pid"
if wait "$runner_pid" 2>/dev/null; then
  echo "Interrupted runner returned success" >&2
  exit 1
fi
grep -q $'\tINTERRUPTED\t' "$interrupt_evidence/attempts.tsv"
scripts/run-release-preflight.sh resume --evidence-root "$interrupt_evidence" --check-id static-principle |
  grep -q 'PASS static-principle'
scripts/run-release-preflight.sh report --evidence-root "$interrupt_evidence" --check-id static-principle |
  grep -q 'PASS_VERIFIED.*attempts=2'

mkdir -p "$fixture_root/fakebin"
cat >"$fixture_root/fakebin/df" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 2 && "$1" == "-Pk" && -d "$2" && "$2" == "${INNOFLOW_PREFLIGHT_FIXTURE_ROOT:?}/"* ]] || {
  echo 'unexpected fixture df command' >&2
  exit 64
}
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'fixture 100 99 1 99%% /\n'
SH
chmod +x "$fixture_root/fakebin/df"
if PATH="$fixture_root/fakebin:$PATH" scripts/run-release-preflight.sh execute \
  --evidence-root "$fixture_root/low-space-evidence" --check-id static-principle \
  >"$fixture_root/low-space.log" 2>&1; then
  echo "Low-disk preflight was accepted" >&2
  exit 1
fi
grep -q 'Insufficient free space' "$fixture_root/low-space.log"
[[ ! -f "$fixture_root/low-space-evidence/attempts.tsv" ]] ||
  { echo "Low-disk preflight recorded an attempt" >&2; exit 1; }

artifact="$(find "$evidence/runs" -name output.log -type f -print -quit)"
printf 'tampered\n' >>"$artifact"
if scripts/run-release-preflight.sh resume --evidence-root "$evidence" --check-id static-innoflow-diff >"$fixture_root/tamper.log" 2>&1; then
  echo "Tampered receipt was reused" >&2
  exit 1
fi
grep -q 'stale or damaged' "$fixture_root/tamper.log"
[[ "$(wc -l <"$evidence/attempts.tsv")" -eq 4 ]] ||
  { echo "Rejected tampered receipt changed attempts.tsv:" >&2; cat "$evidence/attempts.tsv" >&2; exit 1; }

printf 'candidate changed\n' >"$repo/candidate-marker.txt"
git -C "$repo" add candidate-marker.txt
git -C "$repo" commit -qm changed-candidate
if scripts/run-release-preflight.sh resume --evidence-root "$evidence" --check-id static-principle >"$fixture_root/candidate.log" 2>&1; then
  echo "Changed candidate was accepted" >&2
  exit 1
fi
grep -q 'Candidate snapshot changed' "$fixture_root/candidate.log"
scripts/run-release-preflight.sh report --evidence-root "$evidence" --check-id static-principle |
  grep -q 'STALE_CANDIDATE'

printf 'dirty\n' >"$repo/dirty-file"
if scripts/run-release-preflight.sh execute --evidence-root "$fixture_root/dirty-evidence" --check-id static-innoflow-diff >"$fixture_root/dirty.log" 2>&1; then
  echo "Dirty candidate was accepted" >&2
  exit 1
fi
grep -q 'clean isolated candidate' "$fixture_root/dirty.log"

aggregate_repo="$fixture_root/aggregate-repo"
git clone -q "$repo" "$aggregate_repo"
git -C "$aggregate_repo" config user.name "InnoFlow Preflight Test"
git -C "$aggregate_repo" config user.email "preflight@example.invalid"
ruby -rjson -e '
  path = ARGV.fetch(0)
  policy = JSON.parse(File.read(path))
  policy.fetch("checks").each do |check|
    check["requirement"] = "optional" if check.fetch("id").start_with?("runtime-")
  end
  File.write(path, JSON.pretty_generate(policy) + "\n")
' "$aggregate_repo/docs/contracts/release-evidence-policy.json"
git -C "$aggregate_repo" add -- docs/contracts/release-evidence-policy.json
git -C "$aggregate_repo" commit -qm aggregate-fixture
"$aggregate_repo/scripts/run-release-preflight.sh" resume \
  --evidence-root "$fixture_root/aggregate-evidence" >"$fixture_root/aggregate.log"
# Four fixture checks, with both runtime rows marked optional in this clone.
grep -q 'RELEASE_EVIDENCE_COMPLETE.*rows=2 expected=4' "$fixture_root/aggregate.log"
if "$aggregate_repo/scripts/run-release-preflight.sh" plan \
  --evidence-root "$fixture_root/aggregate-evidence" --check-id runtime-visionos-2.5 \
  >"$fixture_root/optional-plan.log" 2>&1; then
  echo "Optional runtime entered required preflight plan" >&2
  exit 1
fi
grep -q 'Unknown local-preflight check' "$fixture_root/optional-plan.log"
verify_aggregate_manifest() {
  ruby -e '
    lines = File.readlines(ARGV.fetch(0), chomp: true)
    abort "Wrong manifest header" unless lines.shift == "check_id\tstatus\tcandidate_hash\treceipt_path"
    rows = lines.map { |line| line.split("\t", -1) }
    abort "Expected exactly two complete PASS rows" unless rows.length == 2 &&
      rows.all? { |row| row.length == 4 && row[1] == "PASS" } &&
      rows.map(&:first).sort == %w[static-innoflow-diff static-principle]
  ' "$1"
}
verify_aggregate_manifest "$fixture_root/aggregate-evidence/manifest.tsv"
for mutation in missing duplicate extra; do
  mutated_manifest="$fixture_root/aggregate-$mutation.tsv"
  ruby -e '
    source, destination, mutation = ARGV
    lines = File.readlines(source)
    case mutation
    when "missing" then lines.delete_at(1)
    when "duplicate" then lines[2] = lines[1]
    when "extra" then lines << lines[1]
    else abort "Unknown manifest mutation"
    end
    File.write(destination, lines.join)
  ' "$fixture_root/aggregate-evidence/manifest.tsv" "$mutated_manifest" "$mutation"
  if verify_aggregate_manifest "$mutated_manifest" >"$fixture_root/aggregate-$mutation.log" 2>&1; then
    echo "Invalid aggregate manifest was accepted: $mutation" >&2
    exit 1
  fi
  grep -q 'Expected exactly two complete PASS rows' "$fixture_root/aggregate-$mutation.log"
done

echo '[release-preflight-selftest] isolated version-only toolchains and disk, identity failure, plan, execute, exact aggregate manifest and missing/duplicate/extra controls, verified report, reuse, fail/retry with bounded inert failure tail, runtime boot/bootstatus rotation with bounded retries and cleanup, lock, interrupt/retry, disk, tamper, candidate-change, dirty controls passed'
