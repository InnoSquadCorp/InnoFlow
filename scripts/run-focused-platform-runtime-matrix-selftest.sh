#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/scripts"
cp "$SCRIPT_DIR/run-focused-platform-runtime-matrix.sh" "$TMP_ROOT/scripts/"

# Simulator lifecycle and runner calls share one ordered event log.
cat >"$TMP_ROOT/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-} ${2:-} ${3:-}" in
  "simctl list runtimes")
    printf '%s\n' '{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-5","isAvailable":true,"version":"18.5"}]}'
    ;;
  "simctl create "*)
    printf '%s\n' 'simctl create' >>"$FOCUSED_RUNTIME_EVENT_LOG"
    printf '%s\n' 'FAKE-DEVICE-ID'
    ;;
  "simctl boot "*)
    printf '%s\n' 'simctl boot' >>"$FOCUSED_RUNTIME_EVENT_LOG"
    [[ -z "${FOCUSED_RUNTIME_FAIL_BOOT:-}" ]] || exit 149
    ;;
  "simctl bootstatus "*|"simctl shutdown "*|"simctl delete "*)
    printf '%s\n' "simctl $2" >>"$FOCUSED_RUNTIME_EVENT_LOG"
    ;;
  *)
    printf 'unexpected xcrun arguments: %s\n' "$*" >&2
    exit 64
    ;;
esac
EOF
chmod +x "$TMP_ROOT/bin/xcrun"

cat >"$TMP_ROOT/scripts/run-focused-platform-runtime-tests.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
record="runner"
for argument in "$@"; do
  record+=" [$argument]"
done
printf '%s\n' "$record" >>"$FOCUSED_RUNTIME_EVENT_LOG"
if [[ -n "${FOCUSED_RUNTIME_FAIL_BUILD:-}" && " $* " == *" --build-for-testing "* ]]; then
  exit 65
fi
EOF
chmod +x "$TMP_ROOT/scripts/run-focused-platform-runtime-tests.sh"

export PATH="$TMP_ROOT/bin:$PATH"
export FOCUSED_RUNTIME_EVENT_LOG="$TMP_ROOT/events.log"
destination='[--destination] [platform=iOS Simulator,id=FAKE-DEVICE-ID]'

run_matrix() {
  rm -f "$FOCUSED_RUNTIME_EVENT_LOG"
  "$TMP_ROOT/scripts/run-focused-platform-runtime-matrix.sh" \
    --platform iOS \
    --runtime com.apple.CoreSimulator.SimRuntime.iOS-18-5 \
    "$@" >"$TMP_ROOT/output.log"
}

# The build runs while the simulator is shut down; booting waits for it, and
# the test run follows with the same destination and build options.
run_matrix
printf '%s\n' \
  'simctl create' \
  "runner $destination [--build-for-testing]" \
  'simctl boot' \
  'simctl bootstatus' \
  "runner $destination" \
  'simctl shutdown' \
  'simctl delete' \
  >"$TMP_ROOT/expected.log"
diff -u "$TMP_ROOT/expected.log" "$FOCUSED_RUNTIME_EVENT_LOG"
for phase in build-for-testing boot discover-and-test; do
  grep -E "^\[focused-runtime\] phase=$phase status=0 seconds=[0-9]+$" "$TMP_ROOT/output.log" >/dev/null
  grep -E "^\[focused-runtime\] resources after=$phase " "$TMP_ROOT/output.log" >/dev/null
done
grep -E '^\[focused-runtime\] resources after=create ' "$TMP_ROOT/output.log" >/dev/null

# Package and derived-data paths reach both runs unchanged (the runner resolves
# relative paths); only the test run writes the result bundle.
run_matrix --derived-data relative-derived-data --result-bundle relative.xcresult \
  --package-root "$TMP_ROOT"
printf '%s\n' \
  'simctl create' \
  "runner $destination [--derived-data] [relative-derived-data] [--package-root] [$TMP_ROOT] [--build-for-testing]" \
  'simctl boot' \
  'simctl bootstatus' \
  "runner $destination [--derived-data] [relative-derived-data] [--package-root] [$TMP_ROOT] [--result-bundle] [relative.xcresult]" \
  'simctl shutdown' \
  'simctl delete' \
  >"$TMP_ROOT/expected.log"
diff -u "$TMP_ROOT/expected.log" "$FOCUSED_RUNTIME_EVENT_LOG"

# A failed build keeps its status, never boots, and still deletes the device.
status=0
FOCUSED_RUNTIME_FAIL_BUILD=1 run_matrix || status=$?
[[ "$status" == 65 ]] || {
  echo "Build-only failure status was not preserved: $status" >&2
  exit 1
}
printf '%s\n' \
  'simctl create' \
  "runner $destination [--build-for-testing]" \
  'simctl shutdown' \
  'simctl delete' \
  >"$TMP_ROOT/expected.log"
diff -u "$TMP_ROOT/expected.log" "$FOCUSED_RUNTIME_EVENT_LOG"
grep -E '^\[focused-runtime\] phase=build-for-testing status=65 seconds=[0-9]+$' "$TMP_ROOT/output.log" >/dev/null

# A failed boot stops before discovery and test execution.
status=0
FOCUSED_RUNTIME_FAIL_BOOT=1 run_matrix || status=$?
[[ "$status" == 149 ]] || {
  echo "Boot failure status was not preserved: $status" >&2
  exit 1
}
printf '%s\n' \
  'simctl create' \
  "runner $destination [--build-for-testing]" \
  'simctl boot' \
  'simctl shutdown' \
  'simctl delete' \
  >"$TMP_ROOT/expected.log"
diff -u "$TMP_ROOT/expected.log" "$FOCUSED_RUNTIME_EVENT_LOG"

echo "[run-focused-platform-runtime-matrix-selftest] All checks passed"
