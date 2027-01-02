#!/usr/bin/env bash
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(git rev-parse HEAD)" = "$CANDIDATE"
test -z "$(git status --porcelain)"
data="$RUNNER_TEMP/observations"
mkdir -p "$data"
xcrun clang -O2 -Wall "$GITHUB_WORKSPACE/driver/probe/pressure.c" -o "$RUNNER_TEMP/pressure"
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
"$RUNNER_TEMP/pressure" >"$data/pressure.log" &
sampler=$!
cleanup() {
  kill "$sampler" || true
  python3 scripts/runtime-preparation.py shutdown xcrun simctl shutdown "$dev" || true
  python3 scripts/runtime-preparation.py delete xcrun simctl delete "$dev" || true
}
trap cleanup EXIT
args=(--destination "platform=visionOS Simulator,id=$dev" --derived-data "$RUNNER_TEMP/DerivedData")
echo "[stage] build-for-testing $SECONDS"
scripts/run-focused-platform-runtime-tests.sh "${args[@]}" --build-for-testing
echo "[stage] measured start $SECONDS"
xcrun simctl list devices available | grep "$dev"
INNOFLOW_PREFLIGHT_RUNTIME=1 scripts/run-focused-platform-runtime-tests.sh "${args[@]}" --result-bundle "$RUNNER_TEMP/ondemand.xcresult" | tee "$data/focused.log"
echo "[stage] measured end $SECONDS"
