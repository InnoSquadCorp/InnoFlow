#!/bin/bash
# Diagnostic only, on branch diag/xcode27-volume-runtimes: it never produces
# release evidence and is not meant for main. It repeats one Release Preflight
# runtime check on an xcode-27 runner (create, boot, then the same focused
# runtime script with the same options) and records the simulator state before,
# during and after it.
#
# On xcode-27-arm64 20261123.0387.2 the tvOS 27.0 and watchOS 27.0 runtimes are
# registered twice and run from a disk-image fallback mount; simdiskimaged then
# remounts them as a cryptex about every ten minutes, which drops the runtime
# and shuts its simulators down (actions/runner-images#14946, Apple 191574717).
# `repair` applies the image-side fix of actions/runner-images PR 15416 inside
# the job before the check: every runtime on a fallback mount is re-registered
# once, as a plain disk image from its own DMG, so it is never remounted.
# `reproduce` runs the check without that repair.
# Written for Bash 3.2: every test sits in a condition that consumes its status.
set -euo pipefail

if [ "$#" -ne 9 ]; then
  echo "usage: $0 reproduce|repair <platform> <runtime-id> <device-type> <destination-platform> <observe-seconds> <idle-seconds> <sample-seconds> <out-dir>" >&2
  exit 64
fi
phase="$1"
platform="$2"
runtime="$3"
device_type="$4"
destination_platform="$5"
observe_seconds="$6"
idle_seconds="$7"
sample_seconds="$8"
out="$9"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
mkdir -p "$out"
started_local="$(date '+%Y-%m-%d %H:%M:%S')"

note() {
  printf '[diag %s %s %s] %s\n' "$(date -u +%H:%M:%S)" "$platform" "$phase" "$*"
}

images() {
  xcrun simctl runtime list -j | /usr/bin/python3 "$here/xcode27-runtime-images.py" "$@"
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
    echo "== image ImageOS=${ImageOS:-} ImageVersion=${ImageVersion:-}"
    echo "== sw_vers"
    sw_vers || true
    echo "== DEVELOPER_DIR=${DEVELOPER_DIR:-} xcode-select=$(xcode-select -p 2>&1 || true)"
    echo "== xcodebuild -version"
    xcodebuild -version || true
    echo "== CoreSimulator framework"
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' \
      /Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/Info.plist || true
    echo "== simctl runtime list"
    xcrun simctl runtime list || true
    echo "== simctl list runtimes"
    xcrun simctl list runtimes || true
    echo "== /Library/Developer/CoreSimulator/Volumes"
    ls -la /Library/Developer/CoreSimulator/Volumes 2>&1 || true
    echo "== disk"
    df -h / /System/Volumes/Data 2>&1 || true
  } >"$env_file" 2>&1 || true
  cat "$env_file"
}

observe() {
  label="$1"
  seconds="$2"
  udid="${3:--}"
  elapsed=0
  while [ "$elapsed" -lt "$seconds" ]; do
    sleep "$sample_seconds"
    elapsed=$((elapsed + sample_seconds))
    snapshot "$label-${elapsed}s" "$udid"
  done
}

# actions/runner-images PR 15416, Repair-XcodeSimulatorRuntimes, in Bash.
repair_fallback_runtimes() {
  repair_log="$out/repair.log"
  builds="$(images fallback-builds || true)"
  if [ -z "$builds" ]; then
    note "RESULT repair none_needed"
    return 0
  fi
  note "runtimes on a disk-image fallback mount: $(echo "$builds" | tr '\n' ' ')"
  cache="$HOME/Library/Caches/XcodeInstall"
  mkdir -p "$cache"
  for build in $builds; do
    note "$build registrations: $(images registrations "$build" | tr '\n' ' ')"
    note "$build image files: $(images dmg-paths "$build" | tr '\n' ' ')"
    dmg=""
    while IFS= read -r candidate; do
      [ -n "$candidate" ] || continue
      found="$(sudo find "$candidate" -name '*.dmg' -size +100M 2>/dev/null | head -n 1 || true)"
      if [ -n "$found" ]; then
        dmg="$found"
        break
      fi
    done <<EOF
$(images dmg-paths "$build" || true)
EOF
    if [ -z "$dmg" ]; then
      note "RESULT repair failed $build no_dmg"
      return 1
    fi
    copy="$cache/$build.dmg"
    note "$build: keeping a clone of $dmg"
    if ! { sudo cp -c "$dmg" "$copy" && sudo chown "$USER" "$copy"; } >>"$repair_log" 2>&1; then
      note "RESULT repair failed $build copy"
      return 1
    fi
    retries=30
    asset_waits=0
    while :; do
      registrations="$(images registrations "$build" || true)"
      if sudo test -e "$dmg"; then asset_left=1; else asset_left=0; fi
      if [ -z "$registrations" ] && [ "$asset_left" -eq 0 ]; then
        break
      fi
      if [ "$retries" -eq 0 ]; then
        note "RESULT repair failed $build still_registered=[$(echo "$registrations" | tr '\n' ' ')] asset_left=$asset_left"
        return 1
      fi
      retries=$((retries - 1))
      if [ -n "$registrations" ]; then
        for registration in $registrations; do
          xcrun simctl runtime delete "$registration" >>"$repair_log" 2>&1 || true
        done
      else
        asset_waits=$((asset_waits + 1))
        if [ $((asset_waits % 3)) -eq 0 ]; then
          xcrun simctl runtime scan-and-mount >>"$repair_log" 2>&1 || true
        fi
      fi
      sleep 10
    done
    note "$build: every registration and its MobileAsset are gone after $((30 - retries)) rounds"
    if ! xcrun simctl runtime add "$copy" >>"$repair_log" 2>&1; then
      note "RESULT repair failed $build add"
      tail -n 20 "$repair_log" || true
      return 1
    fi
    rm -f "$copy"
    note "$build: added as a disk image"
  done
  if sudo launchctl kickstart -k system/com.apple.CoreSimulator.simdiskimaged >>"$repair_log" 2>&1; then
    note "restarted simdiskimaged"
  else
    note "simdiskimaged restart failed"
  fi
  retries=12
  while :; do
    sleep 10
    if unfixed="$(images verify $builds)"; then
      note "RESULT repair ok builds=$(echo "$builds" | tr '\n' ' ')"
      return 0
    fi
    if [ "$retries" -eq 0 ]; then
      note "RESULT repair failed not_registered_once: $(echo "$unfixed" | tr '\n' ';')"
      return 1
    fi
    retries=$((retries - 1))
  done
}

run_sequence() {
  tag="$1"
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
  observe "$tag-idle" "$idle_seconds" "$dev"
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
    sleep "$sample_seconds"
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
  xcrun simctl shutdown "$dev" >/dev/null 2>&1 || true
  xcrun simctl delete "$dev" >/dev/null 2>&1 || true
}

coresimulator_log() {
  log_file="$out/coresimulator-$phase.log"
  predicate='process == "simdiskimaged" OR process == "cryptexd" OR process CONTAINS "CoreSimulatorService" OR process BEGINSWITH "SimLaunchHost" OR process == "diskimagesiod"'
  if ! /usr/bin/log show --start "$started_local" --style compact --predicate "$predicate" >"$log_file" 2>&1; then
    sudo /usr/bin/log show --start "$started_local" --style compact --predicate "$predicate" >"$log_file" 2>&1 || true
  fi
  note "CoreSimulator log: $(wc -l <"$log_file" | tr -d ' ') lines; image events follow"
  grep -v -E 'xpc:connection|DIIODaemonDelegate|AutomaticTermination|Sending load request for liblaunch|AssetData directory contains no disk image' "$log_file" |
    grep -i -E 'duplicate|prefer|unmount|shutting down|force|eject|copying|deleting|failed to install cryptex|cannot use mount point|unusable|remov|scan|inventory|crash|sigbus|malformed|added|registered' |
    cut -c1-400 | tail -n 200 || true
}

environment start
snapshot "pre-0s"
observe pre "$observe_seconds"
case "$phase" in
  reproduce)
    run_sequence A
    ;;
  repair)
    if repair_fallback_runtimes; then
      note "repair finished"
    else
      note "repair did not finish; running the check anyway"
    fi
    environment repaired
    run_sequence B
    ;;
  *)
    echo "unknown phase: $phase" >&2
    exit 64
    ;;
esac
coresimulator_log
