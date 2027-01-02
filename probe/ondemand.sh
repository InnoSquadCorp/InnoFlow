#!/usr/bin/env bash
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(git rev-parse HEAD)" = "$CANDIDATE"
test -z "$(git status --porcelain)"
data="$RUNNER_TEMP/observations"
mkdir -p "$data"

xcodebuild -version
xcrun swift --version
ruby -e '
require_relative "scripts/hosted-release-preflight"
runner = HostedReleasePreflight.new(Dir.pwd)
runner.hosted_environment!
check = JSON.parse(File.read("docs/contracts/release-evidence-policy.json")).fetch("checks").find { |c| c["id"] == "runtime-visionos-27.0" }
runner.with_provisioning_diagnostics(check["id"], File.join(ENV.fetch("RUNNER_TEMP"),"probe")) do
 runner.repair_runtime_fallback_mounts!(check)
 runner.provision_runtime!(check)
end'
dev=$(xcrun simctl create OnDemand com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K com.apple.CoreSimulator.SimRuntime.xrOS-27-0)
echo "created $dev"

cleanup() {
  python3 "$GITHUB_WORKSPACE/driver/probe/report.py" "$dev" || true
  if [[ -n "${sampler:-}" ]]; then kill "$sampler" || true; fi
  python3 scripts/runtime-preparation.py shutdown xcrun simctl shutdown "$dev" || true
  python3 scripts/runtime-preparation.py delete xcrun simctl delete "$dev" || true
}
trap cleanup EXIT
# Stream host data through the Actions log, including if the artifact step cannot run.
xcrun clang -O2 "$GITHUB_WORKSPACE/driver/probe/pressure.c" -o "$RUNNER_TEMP/pressure"
"$RUNNER_TEMP/pressure" > >(tee "$data/pressure.log" | awk '/^\[sample\]/ {print;fflush()}') &
sampler=$!
/usr/bin/python3 scripts/prepare-visionos-simulator.py "$dev"
/usr/bin/python3 - "$dev" <<'CONFIRM'
import sys,plistlib,pathlib
f=pathlib.Path("/private/var/tmp/com.apple.CoreSimulator.SimDevice." + sys.argv[1])/"disabled.plist"
cfg=plistlib.loads(f.read_bytes())
assert len(cfg)==74 and all(x is True for x in cfg.values())
assert not set(cfg).intersection({"com.apple.SurfBoard","com.apple.backboardd","com.apple.testmanagerd"})
print("[independent] read back 74 enabled overrides on specified device")
CONFIRM
args=(--destination "platform=visionOS Simulator,id=$dev" --derived-data "$RUNNER_TEMP/DerivedData")
echo "[stage] build-for-testing $SECONDS"
scripts/run-focused-platform-runtime-tests.sh "${args[@]}" --build-for-testing
echo "[stage] measured start $SECONDS"
ls -lah "$RUNNER_TEMP/DerivedData/Build/Products/"*.xctestrun
python3 scripts/runtime-preparation.py list xcrun simctl list devices available | grep "$dev" | grep '(Shutdown)'
INNOFLOW_PREFLIGHT_RUNTIME=1 scripts/run-focused-platform-runtime-tests.sh "${args[@]}" --result-bundle "$RUNNER_TEMP/ondemand.xcresult" 2>&1 | tee "$data/focused.log"
echo "[stage] measured end $SECONDS"

python3 scripts/runtime-preparation.py list xcrun simctl list devices available | grep "$dev"
xcrun xcresulttool get test-results summary --path "$RUNNER_TEMP/ondemand.xcresult" --compact >"$data/raw-summary.json"
python3 - "$data" "$dev" <<'VERIFY'
import json,sys
from pathlib import Path
d=Path(sys.argv[1])
s=json.loads((d/"raw-summary.json").read_text())
dev=s["devicesAndConfigurations"][0]["device"]
assert dev["deviceId"]==sys.argv[2] and dev["osVersion"]=="27.0" and dev["osBuildNumber"]=="24M362",dev
assert s["result"]=="Passed" and s["totalTestCount"]==364 and s["failedTests"]==s["skippedTests"]==0
assert s["expectedFailures"]==2 and s["passedTests"]==362
assert "[focused-runtime] PASS declarations=364 executed=364 unavailable=0" in (d/"focused.log").read_text()
print("[independent] exact device, OS, build and 364 test outcomes match")
VERIFY
