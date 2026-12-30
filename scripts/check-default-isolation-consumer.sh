#!/usr/bin/env bash
# Features declared `nonisolated` must compose in a Swift 6 target whose
# default isolation is MainActor, and the unmarked composition must still be
# rejected for the documented reason.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURE="$ROOT/Tests/Fixtures/DefaultIsolationConsumer"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PACKAGE="${INNOFLOW_CONSUMER_PACKAGE_PATH:-$ROOT}"
JOBS="${INNOFLOW_CONSUMER_JOBS:-1}"
build() {
  INNOFLOW_CONSUMER_PACKAGE_PATH="$PACKAGE" \
    INNOFLOW_DEFAULT_ISOLATION_CONSUMER_APPROACHABLE="$1" \
    INNOFLOW_DEFAULT_ISOLATION_CONSUMER_NEGATIVE="$2" \
    swift build --package-path "$FIXTURE" --scratch-path "$TMP/build" --jobs "$JOBS" \
    -Xswiftc -warnings-as-errors
}
# Swift's Apple build driver may color diagnostics even in redirected output.
# Preserve the raw log and normalize only terminal escapes before matching.
plain_diagnostics() {
  python3 - "$1" <<'PY'
import re
import sys
from pathlib import Path
print(re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', Path(sys.argv[1]).read_text()), end='')
PY
}
build '' '' >"$TMP/default.log" 2>&1 || { cat "$TMP/default.log"; exit 1; }
echo "Default isolation consumer compiled"
build 1 '' >"$TMP/approachable.log" 2>&1 || { cat "$TMP/approachable.log"; exit 1; }
echo "Default isolation consumer compiled with approachable concurrency features"
if build '' unmarked >"$TMP/unmarked.log" 2>&1; then
  echo "error: unmarked default-isolation composition unexpectedly compiled" >&2
  exit 1
fi
plain_diagnostics "$TMP/unmarked.log" >"$TMP/unmarked.plain.log"
# Key the documented reason on an error in the negative source that names
# WritableKeyPath and Sendable, in either order, not on one compiler's wording
# (Swift 6.3 says "type 'WritableKeyPath<...>' does not conform to the
# 'Sendable' protocol").
if ! grep -Eq "UnmarkedComposition\.swift:[0-9]+:[0-9]+: error: .*(WritableKeyPath.*Sendable|Sendable.*WritableKeyPath)" \
  "$TMP/unmarked.plain.log"; then
  cat "$TMP/unmarked.log" >&2
  echo "error: unmarked default-isolation consumer failed for an unrelated reason" >&2
  exit 1
fi
echo "Expected default isolation rejection verified: unmarked"
