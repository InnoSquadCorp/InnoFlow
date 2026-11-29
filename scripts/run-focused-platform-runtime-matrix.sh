#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $0 --platform <iOS|tvOS|watchOS|visionOS> [--runtime <latest|runtime-id>] [runtime-test-options]"
  echo "Runtime test options: --package-root <dir> --derived-data <dir> --result-bundle <path>"
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
platform=""
runtime="latest"
# Build options reach both runner invocations, so the test run reuses the
# products of the build-only run; the result bundle belongs to the test run.
build_options=()
result_options=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      platform="${2:-}"
      shift 2
      ;;
    --runtime)
      runtime="${2:-}"
      shift 2
      ;;
    --package-root|--derived-data)
      build_options+=( "$1" "${2:-}" )
      shift 2
      ;;
    --result-bundle)
      result_options+=( "$1" "${2:-}" )
      shift 2
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

case "$platform" in
  iOS)
    runtime_prefix="com.apple.CoreSimulator.SimRuntime.iOS-"
    device_types=( "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro" )
    destination_platform="iOS Simulator"
    ;;
  tvOS)
    runtime_prefix="com.apple.CoreSimulator.SimRuntime.tvOS-"
    device_types=( "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K" )
    destination_platform="tvOS Simulator"
    ;;
  watchOS)
    runtime_prefix="com.apple.CoreSimulator.SimRuntime.watchOS-"
    device_types=( "com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-10-46mm" )
    destination_platform="watchOS Simulator"
    ;;
  visionOS)
    runtime_prefix="com.apple.CoreSimulator.SimRuntime.xrOS-"
    device_types=(
      "com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K"
      "com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro"
    )
    destination_platform="visionOS Simulator"
    ;;
  *)
    usage
    exit 64
    ;;
esac

if [[ "$runtime" == "latest" ]]; then
  runtime="$({ xcrun simctl list runtimes -j; } | /usr/bin/python3 -c '
import json
import re
import sys

prefix = sys.argv[1]
candidates = []
for runtime in json.load(sys.stdin).get("runtimes", []):
    identifier = runtime.get("identifier", "")
    if not runtime.get("isAvailable", False) or not identifier.startswith(prefix):
        continue
    version = tuple(int(part) for part in re.findall(r"\d+", runtime.get("version", "")))
    candidates.append((version, identifier))
if not candidates:
    sys.exit(1)
print(max(candidates)[1])
' "$runtime_prefix")"
fi

if ! xcrun simctl list runtimes -j | /usr/bin/python3 -c '
import json
import sys

identifier = sys.argv[1]
if not any(
    runtime.get("identifier") == identifier and runtime.get("isAvailable", False)
    for runtime in json.load(sys.stdin).get("runtimes", [])
):
    sys.exit(1)
' "$runtime"; then
  echo "Requested simulator runtime is unavailable: $runtime" >&2
  exit 69
fi

device_name="InnoFlow-Focused-${platform}-$$"
device_id=""
for device_type in "${device_types[@]}"; do
  if device_id="$(xcrun simctl create "$device_name" "$device_type" "$runtime" 2>/dev/null)"; then
    break
  fi
done
if [[ -z "$device_id" ]]; then
  echo "No compatible simulator device type for platform=$platform runtime=$runtime" >&2
  exit 69
fi
cleanup() {
  xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
  xcrun simctl delete "$device_id" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

# One best-effort line per phase: load, swap, free memory and the CPU/RSS of
# simulator runtime processes. It never fails the run.
resource_snapshot() {
  /usr/bin/python3 - "$1" <<'PY' || true
import re
import subprocess
import sys


def run(*arguments):
    try:
        return subprocess.run(arguments, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


load = run("sysctl", "-n", "vm.loadavg").strip("{} \n").split()[:3]
swap = re.search(r"used = (\S+)", run("sysctl", "-n", "vm.swapusage"))
statistics = run("vm_stat")
page = re.search(r"page size of (\d+) bytes", statistics)
page_bytes = int(page.group(1)) if page else 4096
pages = {name: int(count) for name, count in re.findall(r"^Pages ([^:]+):\s+(\d+)\.", statistics, re.M)}


def mebibytes(*names):
    return sum(pages.get(name, 0) for name in names) * page_bytes // 1048576


simulator_count, simulator_cpu, simulator_rss = 0, 0.0, 0
processes = []
for line in run("ps", "-Axo", "pcpu=,rss=,comm=").splitlines():
    fields = line.split(None, 2)
    if len(fields) != 3:
        continue
    try:
        cpu, rss = float(fields[0]), int(fields[1]) // 1024
    except ValueError:
        continue
    if "/RuntimeRoot/" in fields[2]:
        simulator_count += 1
        simulator_cpu += cpu
        simulator_rss += rss
    processes.append((cpu, rss, fields[2].rsplit("/", 1)[-1]))
top = ",".join("%s:%.0f%%/%dM" % (name, cpu, rss) for cpu, rss, name in sorted(processes, reverse=True)[:3])
print("[focused-runtime] resources after=%s load=%s swap-used=%s free=%dM compressed=%dM "
      "simulator-processes=%d simulator-cpu=%.0f%% simulator-rss=%dM top=%s" % (
          sys.argv[1], "/".join(load) or "?", swap.group(1) if swap else "?",
          mebibytes("free", "speculative"), mebibytes("occupied by compressor"),
          simulator_count, simulator_cpu, simulator_rss, top or "?"), flush=True)
PY
}

run_phase() {
  local name="$1" started="$SECONDS" status=0
  shift
  echo "[focused-runtime] phase=$name begin"
  "$@" || status=$?
  echo "[focused-runtime] phase=$name status=$status seconds=$(( SECONDS - started ))"
  resource_snapshot "$name"
  return "$status"
}

boot_device() {
  xcrun simctl boot "$device_id" && xcrun simctl bootstatus "$device_id" -b
}

echo "[focused-runtime] created=$device_name id=$device_id runtime=$runtime"
resource_snapshot create
destination="platform=$destination_platform,id=$device_id"
# Build while the new simulator is still shut down. A booted simulator competes
# with the serial build for the runner's CPUs and memory; while the visionOS
# simulator stayed booted, this build took about 2.5 times as long as on the
# other platforms. The test run reuses these products, so boot just before it.
run_phase build-for-testing "$script_dir/run-focused-platform-runtime-tests.sh" \
  --destination "$destination" \
  ${build_options[@]+"${build_options[@]}"} \
  --build-for-testing
run_phase boot boot_device
run_phase discover-and-test "$script_dir/run-focused-platform-runtime-tests.sh" \
  --destination "$destination" \
  ${build_options[@]+"${build_options[@]}"} \
  ${result_options[@]+"${result_options[@]}"}
