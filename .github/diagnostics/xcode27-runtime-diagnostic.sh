#!/bin/bash
# Diagnostic only, on branch diag/xcode27-volume-runtimes: it never produces
# release evidence and is not meant for main. It repeats one Release Preflight
# runtime check on an xcode-27 runner (create, boot, then the same focused
# runtime script with the same options) and records the simulator state before,
# during and after it. `replace` first deletes the installed runtime image and
# installs the 27.0 runtime the way Release Preflight provisions a missing one
# (xcodebuild -downloadPlatform / -importPlatform), then repeats the check.
# Written for Bash 3.2: every test sits in a condition that consumes its status.
set -euo pipefail

if [ "$#" -ne 7 ]; then
  echo "usage: $0 reproduce|replace <platform> <runtime-id> <device-type> <destination-platform> <idle-minutes> <out-dir>" >&2
  exit 64
fi
phase="$1"
platform="$2"
runtime="$3"
device_type="$4"
destination_platform="$5"
idle_minutes="$6"
out="$7"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
mkdir -p "$out"
started_local="$(date '+%Y-%m-%d %H:%M:%S')"

note() {
  printf '[diag %s %s %s] %s\n' "$(date -u +%H:%M:%S)" "$platform" "$phase" "$*"
}

snapshot() {
  snap_label="$1"
  snap_udid="${2:--}"
  snap_prefix="$out/$(date -u +%H%M%S)-$phase-$snap_label"
  xcrun simctl list runtimes -j >"$snap_prefix-runtimes.json" 2>"$snap_prefix-runtimes.err" || true
  xcrun simctl list devices -j >"$snap_prefix-devices.json" 2>"$snap_prefix-devices.err" || true
  xcrun simctl runtime list -j >"$snap_prefix-runtime-list.json" 2>"$snap_prefix-runtime-list.err" || true
  mount >"$snap_prefix-mount.txt" 2>&1 || true
  pgrep -fl CoreSimulatorService >"$snap_prefix-service.txt" 2>&1 || true
  /usr/bin/python3 "$here/xcode27-runtime-summary.py" "$snap_prefix" "$runtime" "$snap_udid" "$snap_label" || true
}

environment() {
  env_file="$out/environment-$phase-$1.txt"
  {
    echo "== sw_vers"
    sw_vers || true
    echo "== DEVELOPER_DIR=${DEVELOPER_DIR:-} xcode-select=$(xcode-select -p 2>&1 || true)"
    echo "== xcodebuild -version"
    xcodebuild -version || true
    echo "== Xcode apps"
    ls -1d /Applications/Xcode*.app || true
    echo "== CoreSimulator framework"
    for plist in /Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/Info.plist \
      /Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/Info.plist; do
      if [ -f "$plist" ]; then
        /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' "$plist" || true
      fi
    done
    echo "== ~/Library/Developer/CoreSimulator"
    ls -la "$HOME/Library/Developer/CoreSimulator" || true
    if [ -f "$HOME/Library/Developer/CoreSimulator/RuntimeMap.plist" ]; then
      echo "== RuntimeMap.plist"
      plutil -p "$HOME/Library/Developer/CoreSimulator/RuntimeMap.plist" | head -n 150 || true
    else
      echo "== RuntimeMap.plist: absent"
    fi
    echo "== simctl runtime match list"
    xcrun simctl runtime match list || true
    echo "== simctl runtime list"
    xcrun simctl runtime list || true
    echo "== simulator SDKs of the selected Xcode"
    xcodebuild -showsdks -json | /usr/bin/python3 -c '
import json, sys
for sdk in json.load(sys.stdin):
    if "simulator" in sdk.get("platform", ""):
        print(sdk.get("canonicalName"), sdk.get("sdkVersion"), sdk.get("productBuildVersion"))
' || true
    echo "== /Library/Developer/CoreSimulator"
    ls -la /Library/Developer/CoreSimulator /Library/Developer/CoreSimulator/Volumes /Library/Developer/CoreSimulator/Images 2>&1 || true
    echo "== disk"
    df -h / /System/Volumes/Data 2>&1 || true
  } >"$env_file" 2>&1 || true
  cat "$env_file"
}

run_sequence() {
  tag="$1"
  idle="$2"
  snapshot "$tag-start"
  if dev="$(xcrun simctl create "Diag-$platform-$tag" "$device_type" "$runtime")"; then
    note "created device $dev ($device_type on $runtime)"
  else
    note "RESULT $tag create_failed"
    return 0
  fi
  snapshot "$tag-created" "$dev"
  if xcrun simctl boot "$dev" >"$out/$tag-boot.log" 2>&1 && xcrun simctl bootstatus "$dev" -b >>"$out/$tag-boot.log" 2>&1; then
    note "booted $dev"
  else
    note "BOOT FAILED $dev"
    tail -n 20 "$out/$tag-boot.log" || true
  fi
  snapshot "$tag-booted" "$dev"
  minute=0
  while [ "$minute" -lt "$idle" ]; do
    sleep 60
    minute=$((minute + 1))
    snapshot "$tag-idle-${minute}m" "$dev"
  done
  note "starting the focused runtime check with the Release Preflight options"
  (
    cd "$root"
    scripts/run-focused-platform-runtime-tests.sh \
      --destination "platform=$destination_platform,id=$dev" \
      --derived-data "$RUNNER_TEMP/diag-derived-$platform-$tag" \
      --result-bundle "$out/$tag-focused.xcresult"
  ) >"$out/$tag-focused.log" 2>&1 &
  focused_pid=$!
  while kill -0 "$focused_pid" 2>/dev/null; do
    sleep 60
    snapshot "$tag-focused" "$dev"
  done
  if wait "$focused_pid"; then
    focused_status=0
  else
    focused_status=$?
  fi
  snapshot "$tag-end" "$dev"
  note "RESULT $tag focused_exit=$focused_status"
  grep -E '^\[(focused-runtime|swift-test-inventory)\]|cannot determine|native architecture is nil|Unable to boot|error:' \
    "$out/$tag-focused.log" | tail -n 30 || true
  echo "$focused_status" >"$out/$tag-result.txt"
  xcrun simctl shutdown "$dev" >/dev/null 2>&1 || true
  xcrun simctl delete "$dev" >/dev/null 2>&1 || true
}

runtime_present() {
  xcrun simctl list runtimes -j | /usr/bin/python3 -c '
import json, sys
sys.exit(0 if any(item.get("identifier") == sys.argv[1] for item in json.load(sys.stdin)["runtimes"]) else 1)
' "$runtime"
}

replace_runtime() {
  snapshot "R-before"
  image_id="$(xcrun simctl runtime list -j | /usr/bin/python3 -c '
import json, sys
ids = [key for key, value in json.load(sys.stdin).items()
       if isinstance(value, dict) and value.get("runtimeIdentifier") == sys.argv[1]]
print(ids[0] if len(ids) == 1 else "")
' "$runtime" || true)"
  if [ -z "$image_id" ]; then
    note "RESULT R no_unique_runtime_image"
    return 1
  fi
  note "deleting runtime image $image_id"
  if xcrun simctl runtime delete "$image_id" >"$out/R-delete.log" 2>&1; then
    note "deleted with simctl"
  elif sudo xcrun simctl runtime delete "$image_id" >>"$out/R-delete.log" 2>&1; then
    note "deleted with sudo simctl"
  else
    note "RESULT R delete_failed"
    cat "$out/R-delete.log" || true
    return 1
  fi
  waited=0
  while runtime_present && [ "$waited" -lt 300 ]; do
    sleep 10
    waited=$((waited + 10))
  done
  snapshot "R-deleted"
  download="$RUNNER_TEMP/diag-runtime-download-$platform"
  rm -rf "$download"
  mkdir -p "$download"
  if xcodebuild -downloadPlatform "$platform" -buildVersion 27.0 -architectureVariant arm64 -exportPath "$download" >"$out/R-download.log" 2>&1; then
    note "downloaded the arm64 variant"
  elif xcodebuild -downloadPlatform "$platform" -buildVersion 27.0 -architectureVariant universal -exportPath "$download" >>"$out/R-download.log" 2>&1; then
    note "downloaded the universal variant"
  else
    note "RESULT R download_failed"
    tail -n 30 "$out/R-download.log" || true
    return 1
  fi
  image="$(find "$download" -name '*.dmg' -type f | head -n 1)"
  if [ -z "$image" ]; then
    note "RESULT R no_downloaded_image"
    return 1
  fi
  note "importing $image ($(du -h "$image" | cut -f1))"
  if xcodebuild -importPlatform "$image" >"$out/R-import.log" 2>&1; then
    note "imported"
  else
    note "RESULT R import_failed"
    tail -n 30 "$out/R-import.log" || true
    return 1
  fi
  snapshot "R-imported"
}

coresimulator_log() {
  log_file="$out/coresimulator-$phase.log"
  predicate='subsystem BEGINSWITH "com.apple.CoreSimulator" OR process == "simdiskimaged" OR process CONTAINS "CoreSimulatorService" OR process == "diskimagesiod"'
  if ! /usr/bin/log show --start "$started_local" --style compact --predicate "$predicate" >"$log_file" 2>&1; then
    sudo /usr/bin/log show --start "$started_local" --style compact --predicate "$predicate" >"$log_file" 2>&1 || true
  fi
  note "CoreSimulator log: $(wc -l <"$log_file" | tr -d ' ') lines"
  grep -i -E 'unmount|eject|detach|/Volumes/|garbage|delet|invalidat|terminat|relaunch|cannot determine|runtime bundle|not available|unusable|disk image' \
    "$log_file" | cut -c1-400 | head -n 150 || true
}

environment start
case "$phase" in
  reproduce)
    run_sequence A "$idle_minutes"
    ;;
  replace)
    if replace_runtime; then
      environment imported
      run_sequence B "$idle_minutes"
    else
      note "RESULT B skipped because the runtime was not replaced"
    fi
    ;;
  *)
    echo "unknown phase: $phase" >&2
    exit 64
    ;;
esac
coresimulator_log
