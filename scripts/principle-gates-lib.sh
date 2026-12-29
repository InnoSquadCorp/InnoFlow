#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CANONICAL_ROOT_DIR=""
SWIFTPM_JOBS="${PRINCIPLE_GATES_SWIFTPM_JOBS:-1}"
PROCESS_NICE="${PRINCIPLE_GATES_NICE:-15}"
SWIFT_FRONTEND_THREADS="${PRINCIPLE_GATES_SWIFT_FRONTEND_THREADS:-1}"
SWIFT_FRONTEND_THREAD_FLAGS=()
if [[ "$SWIFT_FRONTEND_THREADS" != "0" ]]; then
  SWIFT_FRONTEND_THREAD_FLAGS=(-Xswiftc -num-threads -Xswiftc "$SWIFT_FRONTEND_THREADS")
fi

HAS_RG=0
RG_BIN=""

cleanup_temp_dirs() {
  if [[ -n "$CANONICAL_ROOT_DIR" ]]; then
    rm -rf "$(dirname "$CANONICAL_ROOT_DIR")"
  fi
}

run_with_principle_gate_cleanup() (
  trap cleanup_temp_dirs EXIT
  "$@"
)

canonical_root_for_sample_package_tests() {
  if [[ "$(basename "$ROOT_DIR")" == "InnoFlow" ]]; then
    printf '%s\n' "$ROOT_DIR"
    return
  fi

  if [[ -n "$CANONICAL_ROOT_DIR" ]]; then
    printf '%s\n' "$CANONICAL_ROOT_DIR"
    return
  fi

  local temp_parent
  temp_parent="$(mktemp -d "${TMPDIR:-/tmp}/innoflow-principle-gates.XXXXXX")"
  CANONICAL_ROOT_DIR="$temp_parent/InnoFlow"
  mkdir -p "$CANONICAL_ROOT_DIR"

  if command -v rsync >/dev/null 2>&1; then
    rsync -a \
      --delete \
      --exclude '.build' \
      --exclude '.build-*' \
      --exclude '.git' \
      --exclude 'Repro' \
      "$ROOT_DIR/" "$CANONICAL_ROOT_DIR/"
  else
    ditto "$ROOT_DIR" "$CANONICAL_ROOT_DIR"
    find "$CANONICAL_ROOT_DIR" -maxdepth 1 -type d -name '.build*' -exec rm -rf {} +
    rm -rf \
      "$CANONICAL_ROOT_DIR/.git" \
      "$CANONICAL_ROOT_DIR/Repro"
  fi

  printf '%s\n' "$CANONICAL_ROOT_DIR"
}

initialize_search_backend() {
  if [[ "${PRINCIPLE_GATES_FORCE_NO_RG:-0}" == "1" ]]; then
    HAS_RG=0
    RG_BIN=""
    return
  fi

  if RG_BIN="$(command -v rg 2>/dev/null)"; then
    HAS_RG=1
  else
    HAS_RG=0
    RG_BIN=""
  fi
}

enumerate_target_files() {
  local target
  for target in "$@"; do
    if [[ -d "$target" ]]; then
      find "$target" -type f | sort
    elif [[ -e "$target" ]]; then
      printf '%s\n' "$target"
    fi
  done
}

enumerate_swift_files() {
  local target
  for target in "$@"; do
    if [[ -d "$target" ]]; then
      find "$target" -type f -name '*.swift' | sort
    elif [[ -f "$target" && "$target" == *.swift ]]; then
      printf '%s\n' "$target"
    fi
  done
}

search_lines() {
  local pattern="$1"
  shift

  if [[ "$HAS_RG" == "1" ]]; then
    "$RG_BIN" -H -n -- "$pattern" "$@"
    return $?
  fi

  local matched=1
  local file
  while IFS= read -r file; do
    if grep -Hn -E -- "$pattern" "$file"; then
      matched=0
    fi
  done < <(enumerate_target_files "$@")
  return "$matched"
}

search_swift_lines() {
  local pattern="$1"
  shift

  if [[ "$HAS_RG" == "1" ]]; then
    "$RG_BIN" -H -n --glob '*.swift' -- "$pattern" "$@"
    return $?
  fi

  local matched=1
  local file
  while IFS= read -r file; do
    if grep -Hn -E -- "$pattern" "$file"; then
      matched=0
    fi
  done < <(enumerate_swift_files "$@")
  return "$matched"
}

search_multiline() {
  local pattern="$1"
  shift

  if [[ "$HAS_RG" == "1" ]]; then
    "$RG_BIN" -n -U -Pzo -- "$pattern" "$@"
    return $?
  fi

  local matched=1
  local file
  while IFS= read -r file; do
    if SEARCH_PATTERN="$pattern" perl -0ne '
      BEGIN { $matched = 0 }
      if (/$ENV{SEARCH_PATTERN}/ms) {
        print "$ARGV\n";
        $matched = 1;
        last;
      }
      END { exit($matched ? 0 : 1) }
    ' "$file"; then
      matched=0
    fi
  done < <(enumerate_target_files "$@")
  return "$matched"
}

run_low_priority() {
  if [[ "$PROCESS_NICE" == "0" ]]; then
    "$@"
  else
    nice -n "$PROCESS_NICE" "$@"
  fi
}

search_lines_excluding() {
  local include_pattern="$1"
  local exclude_pattern="$2"
  shift 2

  local output
  output="$(search_lines "$include_pattern" "$@" || true)"
  if [[ -z "$output" ]]; then
    return 1
  fi

  local filtered
  filtered="$(printf '%s\n' "$output" | grep -E -v -- "$exclude_pattern" || true)"
  if [[ -z "$filtered" ]]; then
    return 1
  fi

  printf '%s\n' "$filtered"
}

reject_toolchain_internal_diagnostics() {
  local label="$1"
  local log_file="$2"

  if grep -E "Internal Error:|DecodingError\\.dataCorrupted|Corrupted JSON" "$log_file" >/dev/null; then
    echo "[principle-gates] Failed: $label emitted Swift toolchain internal diagnostics"
    grep -E "Internal Error:|DecodingError\\.dataCorrupted|Corrupted JSON" "$log_file" || true
    return 1
  fi
}

run_logged_gate_command() {
  local label="$1"
  shift

  local log_file
  log_file="$(mktemp "${TMPDIR:-/tmp}/innoflow-principle-gate-log.XXXXXX")"

  if ! "$@" >"$log_file" 2>&1; then
    cat "$log_file"
    echo "[principle-gates] Failed: $label command failed"
    rm -f "$log_file"
    return 1
  fi

  if ! reject_toolchain_internal_diagnostics "$label" "$log_file"; then
    cat "$log_file"
    rm -f "$log_file"
    return 1
  fi

  rm -f "$log_file"
}

require_pattern_in_every_file() {
  local pattern="$1"
  shift
  local label="docs/DEPENDENCY_PATTERNS.md"

  if [[ "${1:-}" == "--label" ]]; then
    shift
    label="${1:-$label}"
    shift || true
  fi

  local file
  for file in "$@"; do
    if [[ ! -f "$file" ]]; then
      echo "[principle-gates] Failed: $file not found"
      return 1
    fi
    if ! search_lines "$pattern" "$file" >/dev/null; then
      echo "[principle-gates] Failed: $file must link to $label"
      return 1
    fi
  done
}

count_line_matches() {
  local pattern="$1"
  shift

  local output
  output="$(search_lines "$pattern" "$@" || true)"
  if [[ -z "$output" ]]; then
    echo 0
    return
  fi

  printf '%s\n' "$output" | sed '/^$/d' | wc -l | tr -d ' '
}

warn_if_optimize_none_workaround_should_be_retested() {
  local version_line
  version_line="$(swift --version 2>/dev/null | head -n 1 || true)"

  if [[ "$version_line" =~ Swift\ version\ ([0-9]+)\.([0-9]+) ]]; then
    local major="${BASH_REMATCH[1]}"
    local minor="${BASH_REMATCH[2]}"
    if (( major > 6 || (major == 6 && minor >= 4) )); then
      echo "[principle-gates] Warning: Swift ${major}.${minor} detected; retest removing @_optimize(none) from Store, StoreOutputHub, and TestStore deinits (swiftlang/swift#88173)."
    fi
  fi
}

validate_doc_parity_contract_shape() {
  local contract_path="$1"

  jq -e '
    def non_empty_array($name):
      has($name) and (.[$name] | type == "array") and (.[$name] | length > 0);
    def typed_field($name; $kind):
      has($name) and (.[$name] | type == $kind);

    non_empty_array("requiredPatterns")
    and non_empty_array("sectionCounts")
    and non_empty_array("readmeCorePatterns")
    and non_empty_array("localizedHeaderParity")
    and non_empty_array("sampleIdentifiers")
    and all(
      .requiredPatterns[];
      typed_field("file"; "string")
      and typed_field("label"; "string")
      and typed_field("pattern"; "string")
    )
    and all(
      .sectionCounts[];
      typed_field("file"; "string")
      and typed_field("label"; "string")
      and typed_field("pattern"; "string")
      and typed_field("count"; "number")
    )
    and all(
      .readmeCorePatterns[];
      typed_field("label"; "string")
      and typed_field("pattern"; "string")
      and has("files")
      and (.files | type == "array")
      and (.files | length > 0)
      and all(.files[]; type == "string")
    )
    and all(
      .localizedHeaderParity[];
      typed_field("source"; "string")
      and typed_field("headerLevel"; "string")
      and typed_field("expectedSourceHeaderCount"; "number")
      and has("translations")
      and (.translations | type == "array")
      and (.translations | length > 0)
      and all(
        .translations[];
        typed_field("file"; "string")
        and typed_field("expectedHeaderCount"; "number")
      )
    )
    and all(
      .sampleIdentifiers[];
      typed_field("file"; "string")
      and has("values")
      and (.values | type == "array")
      and (.values | length > 0)
      and all(.values[]; type == "string")
    )
  ' "$contract_path" >/dev/null
}

verify_doc_parity_contract() {
  local contract_path="docs/contracts/doc-parity.json"

  if [[ ! -f "$contract_path" ]]; then
    echo "[principle-gates] Failed: $contract_path is missing"
    return 1
  fi

  if ! command -v jq >/dev/null 2>&1; then
    echo "[principle-gates] Failed: jq is required to evaluate $contract_path"
    return 1
  fi

  if ! validate_doc_parity_contract_shape "$contract_path"; then
    echo "[principle-gates] Failed: $contract_path has an invalid contract shape"
    return 1
  fi

  local item
  local file
  local label
  local pattern
  while IFS= read -r item; do
    file="$(jq -r '.file' <<<"$item")"
    label="$(jq -r '.label' <<<"$item")"
    pattern="$(jq -r '.pattern' <<<"$item")"
    if [[ ! -f "$file" ]]; then
      echo "[principle-gates] Failed: $file not found"
      return 1
    fi
    if ! search_lines "$pattern" "$file" >/dev/null; then
      echo "[principle-gates] Failed: $file must include $label"
      return 1
    fi
  done < <(jq -c '.requiredPatterns[]' "$contract_path")

  local expected_count
  local actual_count
  while IFS= read -r item; do
    file="$(jq -r '.file' <<<"$item")"
    label="$(jq -r '.label' <<<"$item")"
    pattern="$(jq -r '.pattern' <<<"$item")"
    expected_count="$(jq -r '.count' <<<"$item")"
    if [[ ! -f "$file" ]]; then
      echo "[principle-gates] Failed: $file not found"
      return 1
    fi
    actual_count="$(count_line_matches "$pattern" "$file")"
    if [[ "$actual_count" != "$expected_count" ]]; then
      echo "[principle-gates] Failed: expected $file to contain exactly $expected_count '$label' section(s)"
      return 1
    fi
  done < <(jq -c '.sectionCounts[]' "$contract_path")

  local readme_file
  while IFS= read -r item; do
    label="$(jq -r '.label' <<<"$item")"
    pattern="$(jq -r '.pattern' <<<"$item")"
    while IFS= read -r readme_file; do
      if [[ ! -f "$readme_file" ]]; then
        echo "[principle-gates] Failed: $readme_file not found"
        return 1
      fi
      if ! search_lines "$pattern" "$readme_file" >/dev/null; then
        echo "[principle-gates] Failed: $readme_file must include README core pattern '$label'"
        return 1
      fi
    done < <(jq -r '.files[]' <<<"$item")
  done < <(jq -c '.readmeCorePatterns[]' "$contract_path")

  local sample_id
  while IFS= read -r item; do
    file="$(jq -r '.file' <<<"$item")"
    if [[ ! -f "$file" ]]; then
      echo "[principle-gates] Failed: $file not found"
      return 1
    fi
    while IFS= read -r sample_id; do
      if ! grep -F -q -- "$sample_id" "$file"; then
        echo "[principle-gates] Failed: $file must mention sample identifier $sample_id"
        return 1
      fi
    done < <(jq -r '.values[]' <<<"$item")
  done < <(jq -c '.sampleIdentifiers[]' "$contract_path")
}

DOC_AND_SAMPLE_PATHS=()
MARKDOWN_DOC_PATHS=()

configure_principle_gate_paths() {
  DOC_AND_SAMPLE_PATHS=(
    "README.md"
    "docs/USER_GUIDE.md"
    "README.ko.md"
    "README.es.md"
    "README.de.md"
    "README.zh-Hans.md"
    "README.ja.md"
    "README.ru.md"
    "CLAUDE.md"
    "docs/CONTRIBUTOR_RECIPES.md"
    "AGENTS.md"
    "ARCHITECTURE_CONTRACT.md"
    "CONTRIBUTING.md"
    "ARCHITECTURE_REVIEW.md"
    "PHASE_DRIVEN_MODELING.md"
    "docs/adr"
    "Sources/InnoFlow/InnoFlow.docc"
    "Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources"
  )

  MARKDOWN_DOC_PATHS=(
    "README.md"
    "README.ko.md"
    "README.es.md"
    "README.de.md"
    "README.zh-Hans.md"
    "README.ja.md"
    "README.ru.md"
    "ARCHITECTURE_CONTRACT.md"
    "CHANGELOG.md"
    "RELEASE_NOTES.md"
    "MIGRATION.md"
    "RELEASING.md"
    "docs"
    "Sources/InnoFlow/InnoFlow.docc"
    "Examples/README.md"
    "Examples/InnoFlowSampleApp/README.md"
  )
}

ensure_principle_gate_context() {
  initialize_search_backend
  cd "$ROOT_DIR"
  configure_principle_gate_paths
}

run_authoring_surface_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking legacy @InnoFlow explicit reducer authoring"
  if search_multiline '@InnoFlow[\s\S]{0,200}struct[\s\S]{0,700}func reduce\(into[^)]*action:' "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: legacy explicit reducer authoring found in docs or sample sources"
    exit 1
  fi
  if search_lines 'some Reducer<State, Action>' "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: 6.0 reducer bodies must declare the Output generic (Never or Output)"
    exit 1
  fi

  echo "[principle-gates] Checking binding authoring contract"
  # `store.binding(\.$field, to: Feature.Action.setX)` is the preferred spelling;
  # `send:` remains supported indefinitely as a semantic alias. The projected
  # key-path check below is what the gate actually enforces — argument label is
  # left to idiomatic judgment.
  if search_lines "BindableProperty\\(" "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: docs or canonical sample still author state with direct BindableProperty"
    exit 1
  fi
  if search_lines_excluding "binding\\(\\\\\\.[A-Za-z_][A-Za-z0-9_]*" "binding\\(\\\\\\.\\$" "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: docs or canonical sample use non-projected binding key paths"
    exit 1
  fi
  if ! search_lines "@BindableField" README.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources >/dev/null; then
    echo "[principle-gates] Failed: expected @BindableField examples in docs or canonical sample"
    exit 1
  fi
  if search_lines "static let [A-Za-z_][A-Za-z0-9_]*(CasePath|ActionPath) = (CasePath|CollectionActionPath)<" "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: docs or canonical sample still manually define synthesized action paths"
    exit 1
  fi
  if search_lines "_ReducerBuilder[A-Za-z]+" README.md CLAUDE.md docs/CONTRIBUTOR_RECIPES.md AGENTS.md CONTRIBUTING.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources; then
    echo "[principle-gates] Failed: docs or canonical sample expose builder implementation types"
    exit 1
  fi
  if search_lines "_ReducerSequence|_OptionalReducer|_ConditionalReducer|_ArrayReducer|_EmptyReducer" "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: docs or canonical sample expose builder-internal composition types"
    exit 1
  fi
  if search_lines "extractAction|embedAction" "${DOC_AND_SAMPLE_PATHS[@]}"; then
    echo "[principle-gates] Failed: docs or canonical sample still mention closure-based scoping hooks"
    exit 1
  fi

  echo "[principle-gates] Checking Markdown .run throwing snippets"
  if search_multiline '\.run[[:space:]]*\{[^\n}]*\bin(?![ \t]+do[ \t]*\{)[^\n}]*try[ \t]+await' "${MARKDOWN_DOC_PATHS[@]}"; then
    echo "[principle-gates] Failed: Markdown docs must wrap throwing .run work in do/catch"
    exit 1
  fi
  if search_multiline '\.run[[:space:]]*\{[^\n}]*\bin[ \t]*\n(?![ \t]*do[ \t]*\{)(?:(?!\n[ \t]*do[ \t]*\{)[^}])*try[ \t]+await' "${MARKDOWN_DOC_PATHS[@]}"; then
    echo "[principle-gates] Failed: Markdown docs must wrap throwing .run work in do/catch"
    exit 1
  fi

  search_lines "static func logicalIdentifier" Sources/InnoFlowMacros/InnoFlowMacro+Identifiers.swift >/dev/null
  search_lines "func originalEnumControl" Tests/InnoFlowTests/MacroIdentifierConsistencyTests.swift >/dev/null
  search_lines "func missingPhaseStillDiagnoses" Tests/InnoFlowMacrosTests/IdentifierConsistencyMacroTests.swift >/dev/null

  search_lines "package final class FlowTaskCompletion" Sources/InnoFlowCore/FlowTask.swift >/dev/null
  search_lines "func trailingCompletion" Tests/InnoFlowTestingTests/RuntimeConsistencyTests.swift >/dev/null

  search_lines "public struct TestStoreDispatch" Sources/InnoFlowTesting/TestStoreDispatch.swift >/dev/null
  if search_lines "public typealias TestFlowTask" Sources/InnoFlowTesting/TestStoreDispatch.swift >/dev/null; then
    echo "[principle-gates] Failed: unpublished testing dispatch alias must not ship"
    exit 1
  fi

  search_lines "public struct OptionalChildLifetime" Sources/InnoFlowCore/OptionalChildLifetime.swift >/dev/null
  search_lines "func directSendDrainsBeforeReturnAndBeforeIndependentActions" Tests/InnoFlowTestingTests/OwnedSynchronousEffectConsistencyTests.swift >/dev/null
  search_lines "func parentFollowupsKeepIndependentLifetimeAfterChildClose" Tests/InnoFlowTestingTests/OwnedSynchronousEffectConsistencyTests.swift >/dev/null
  search_lines "func reusedReducerInDifferentScopesHasIndependentLifetimes" Tests/InnoFlowTestingTests/OptionalChildLifetimeConsistencyTests.swift >/dev/null

  python3 scripts/check-testing-contracts.py

  echo "[principle-gates] Checking official composition primitives"
  search_lines "public struct Reduce<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct CombineReducers<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct Scope<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct IfLet<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct IfCaseLet<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct ForEachReducer<" Sources/InnoFlowCore/ReducerComposition.swift >/dev/null
  search_lines "public struct StoreClock" Sources/InnoFlowCore/StoreClock.swift >/dev/null
  search_lines "public struct StoreInstrumentation" Sources/InnoFlowCore/StoreInstrumentation.swift >/dev/null
  search_lines "public final class SelectedStore<" Sources/InnoFlowCore/SelectedStore.swift >/dev/null
  search_lines "public struct EffectContext" Sources/InnoFlowCore/EffectTask.swift >/dev/null
  search_lines "public struct FlowTask" Sources/InnoFlowCore/FlowTask.swift >/dev/null
  search_lines "public struct OutputFlowTask" Sources/InnoFlowCore/FlowTask.swift >/dev/null
  search_lines "public protocol Reducer<State, Action, Output>" Sources/InnoFlowCore/Reducer.swift >/dev/null
  search_lines "public struct ReducerEffect<Action: Sendable, Output: Sendable>" Sources/InnoFlowCore/EffectTask.swift >/dev/null
  search_lines "associatedtype Output: Sendable = Never" Sources/InnoFlowCore/Reducer.swift >/dev/null
  search_lines "public func outputs\\(" Sources/InnoFlowCore/Store.swift >/dev/null
  search_lines "capturingOutputs" Sources/InnoFlowCore/Store.swift >/dev/null
  search_multiline 'public func outputs\([\s\S]{0,180}= \.unbounded' Sources/InnoFlowCore/Store.swift >/dev/null
  search_lines "public static func perform<" Sources/InnoFlowCore/EffectTask.swift >/dev/null
  search_lines "public func onChange<" Sources/InnoFlowCore/ReducerOnChange.swift >/dev/null
  search_lines "public func requireComplete\\(" Sources/InnoFlowCore/PhaseMap.swift >/dev/null
  search_lines "strictPhaseTotality" Sources/InnoFlow/InnoFlow.swift Sources/InnoFlowMacros >/dev/null
  search_lines "public func mermaidDiagram\\(" Sources/InnoFlowCore/PhaseTransitionGraph.swift >/dev/null
  search_lines "public func dotGraph\\(" Sources/InnoFlowCore/PhaseTransitionGraph.swift >/dev/null
  search_lines "public func receiveOutput" Sources/InnoFlowTesting/TestStore+Output.swift >/dev/null
  search_multiline 'extension Reducer where Output == Never[\s\S]{0,500}public func promoteOutput' Sources/InnoFlowCore/ReducerOutputMapping.swift >/dev/null
  search_multiline 'extension ReducerEffect where Output == Never[\s\S]{0,400}public func promoteOutput' Sources/InnoFlowCore/ReducerOutputMapping.swift >/dev/null
  search_lines 'func cancellingCapturedOutputConsumerCancelsDispatch' Tests/InnoFlowTests/ReducerOutputTests.swift >/dev/null
  search_lines 'func cancellationBeforeReductionDropsDescendants' Tests/InnoFlowTestingTests/FlowTaskCancellationBoundaryTests.swift >/dev/null
  search_lines 'func cancellationDuringObservationSuppressesOutput' Tests/InnoFlowTestingTests/FlowTaskCancellationBoundaryTests.swift >/dev/null
  search_lines 'func outputPromotionCannotDiscardRealOutputs' Tests/InnoFlowTests/CompileContractTests.swift >/dev/null
  search_lines 'func predicateReceivesNonEquatableOutput' Tests/InnoFlowTestingTests/TestStoreOutputMatchingTests.swift >/dev/null
  search_lines 'func invalidatedOutputHonorsTotalDeadline' Tests/InnoFlowTestingTests/TestStoreOutputMatchingTests.swift >/dev/null
  search_lines "public actor ManualTestClock" Sources/InnoFlowTesting/ManualTestClock.swift >/dev/null
  search_lines "public static func preview\\(" Sources/InnoFlowSwiftUI/Store+SwiftUIPreviews.swift >/dev/null
  search_lines "public func map<" Sources/InnoFlowCore/EffectTask.swift >/dev/null
  search_lines 'name: "InnoFlowSwiftUI"' Package.swift >/dev/null
  if search_swift_lines '^[[:space:]]*(@_exported[[:space:]]+)?(public[[:space:]]+)?import[[:space:]]+SwiftUI$' Sources/InnoFlowCore Sources/InnoFlow >/dev/null; then
    echo "[principle-gates] Failed: InnoFlowCore and the InnoFlow facade must not import SwiftUI"
    exit 1
  fi
  if ! search_multiline 'public func select<[\s\S]{0,220}dependingOn dependency:' Sources/InnoFlowCore/SelectedStore.swift >/dev/null; then
    echo "[principle-gates] Failed: SelectedStore dependency-annotated selection overload is missing"
    exit 1
  fi
  if ! search_multiline 'public func select<each Dep: Equatable & Sendable[\s\S]{0,200}dependingOnAll dependencies:\s*repeat KeyPath<' Sources/InnoFlowCore/SelectedStore.swift >/dev/null; then
    echo "[principle-gates] Failed: SelectedStore variadic dependingOnAll overload is missing"
    exit 1
  fi
  if ! search_multiline 'public func select<[\s\S]{0,280}dependingOn dependency:[\s\S]{0,100}id: String\? = nil' Sources/InnoFlowCore/SelectedStore.swift >/dev/null \
    || ! search_lines 'func keylessClosureSelectionsDoNotAliasCapturedInput' Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift >/dev/null \
    || ! search_lines 'func explicitSelectionIDsReuseOnlyLiveHandles' Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift >/dev/null \
    || ! search_lines 'func parentReleaseInvalidatesProjectionObservers' Tests/InnoFlowSwiftUIIntegrationTests/StoreScopeSelectionTests.swift >/dev/null; then
    echo "[principle-gates] Failed: 6.0 selection identity/lifetime contract is missing"
    exit 1
  fi
  if search_multiline 'public init\([\s\S]{0,240}extractAction:\s*@escaping' Sources/InnoFlowCore/ReducerComposition.swift; then
    echo "[principle-gates] Failed: reducer composition still exposes public closure-based action lifting"
    exit 1
  fi
  if search_multiline 'public func scope<[\s\S]{0,280}action:\s*@escaping\s*@Sendable' Sources/InnoFlowCore/ScopedStore.swift; then
    echo "[principle-gates] Failed: Store.scope still exposes public closure-based action lifting"
    exit 1
  fi
  if search_multiline 'public func scope<[\s\S]{0,320}extractAction:\s*@escaping' Sources/InnoFlowTesting/TestStore.swift; then
    echo "[principle-gates] Failed: TestStore.scope still exposes public closure-based action lifting"
    exit 1
  fi
  if search_lines "public func assertNoMoreActions" Sources >/dev/null; then
    echo "[principle-gates] Failed: assertNoMoreActions returned after its 6.0 removal"
    exit 1
  fi
  if search_lines '^[[:space:]]+assertMacroExpansion\(' Tests/InnoFlowMacrosTests >/dev/null; then
    echo "[principle-gates] Failed: macro snapshots must use the Swift Testing failure bridge"
    exit 1
  fi
  search_lines "SwiftSyntaxMacrosGenericTestSupport.assertMacroExpansion" Tests/InnoFlowMacrosTests/MacroExpansionTesting.swift >/dev/null
  search_lines "Issue.record" Tests/InnoFlowMacrosTests/MacroExpansionTesting.swift >/dev/null
}

run_sample_static_contract_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking canonical sample app only"
  local sample_entry="Examples/InnoFlowSampleApp/AGENTS.md"
  local sample_guide="Examples/InnoFlowSampleApp/CLAUDE.md"
  if ! grep -Fq '](CLAUDE.md)' "$sample_entry" ||
     ! grep -Fq 'InnoFlowSampleAppPackage' "$sample_guide" ||
     ! grep -Fq '@InnoFlow' "$sample_guide" ||
     grep -Eq 'YourApp|list_schems_ws|_name_ws[(]' "$sample_entry" "$sample_guide"; then
    echo "[principle-gates] Failed: sample guidance does not match the shared package contract"
    exit 1
  fi
  local sample_root_view="Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources/InnoFlowSampleAppFeature/InnoFlowSampleAppRootView.swift"
  local sample_catalog="Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources/InnoFlowSampleAppFeature/SampleCatalog.swift"
  local -a canonical_sample_ids=(
    'sample\.basics'
    'sample\.orchestration'
    'sample\.phase-driven-fsm'
    'sample\.router-composition'
    'sample\.authentication-flow'
    'sample\.list-detail-pagination'
    'sample\.offline-first'
    'sample\.realtime-stream'
    'sample\.form-validation'
    'sample\.bidirectional-websocket'
  )
  if [[ -d "Examples/CounterApp" || -d "Examples/TodoApp" ]]; then
    echo "[principle-gates] Failed: legacy example apps still exist"
    exit 1
  fi
  if [[ ! -d "Examples/InnoFlowSampleApp" ]]; then
    echo "[principle-gates] Failed: canonical sample app is missing"
    exit 1
  fi
  echo "[principle-gates] Checking sample dependency locks against the release package"
  ruby -rjson -e '
    expected = JSON.parse(File.read("Package.resolved")).fetch("pins")
    paths = [
      "Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Package.resolved",
      "Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    ]
    paths.each do |path|
      actual = JSON.parse(File.read(path)).fetch("pins")
      abort "[principle-gates] Failed: sample dependency lock drift: #{path}" unless actual == expected
    end
  '
  if search_lines "InnoFlowDIBridge|FeatureDependencies|import InnoDI|import InnoRouter" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc Examples/README.md Examples/InnoFlowSampleApp/README.md Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Package.swift; then
    echo "[principle-gates] Failed: canonical docs or sample still reference removed bridge/extra libraries"
    exit 1
  fi
  local sample_id
  for sample_id in "${canonical_sample_ids[@]}"; do
    search_lines "$sample_id" "$sample_root_view" "$sample_catalog" >/dev/null
  done

  echo "[principle-gates] Checking ownership boundary drift in sample sources"
  if search_lines_excluding "RouteStack|NavigationPath|NavigationStore|Navigator" "RouterCompositionDemo|InnoFlowSampleAppRootView" Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources; then
    echo "[principle-gates] Failed: navigation ownership leaked outside the router composition demo"
    exit 1
  fi

  if search_lines_excluding "import InnoNetworkWebSocket|WebSocketManager|WebSocketEvent|WebSocketTask|reconnect|retry policy|transport lifecycle|session lifecycle" "BidirectionalWebSocketDemo|InnoFlowSampleAppRootView|SampleCatalog" Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources; then
    echo "[principle-gates] Failed: network transport ownership leaked outside the explicitly labeled cross-framework demo"
    exit 1
  fi
}

validate_selected_store_dynamic_member_doc() {
  local lifecycle_doc="$1"
  local stale_dynamic_member_pattern
  stale_dynamic_member_pattern='(`?SelectedStore`?[[:space:]]+`?[Dd]ynamic-member`?[[:space:]]+reads[[:space:]]+(must[[:space:]]+|will[[:space:]]+|always[[:space:]]+)?(trap(s|ped)?|crash(es|ed)?|fail(s|ed)?[[:space:]]+with[[:space:]]+preconditionFailure|call(s)?[[:space:]]+preconditionFailure)[^.!?]{0,160}(optimized|release))|((optimized|release)[^.!?]{0,160}`?SelectedStore`?[[:space:]]+`?[Dd]ynamic-member`?[[:space:]]+reads[[:space:]]+(must[[:space:]]+|will[[:space:]]+|always[[:space:]]+)?(trap(s|ped)?|crash(es|ed)?|fail(s|ed)?[[:space:]]+with[[:space:]]+preconditionFailure|call(s)?[[:space:]]+preconditionFailure))'

  if ! search_multiline 'SelectedStore[\s\S]{0,320}[Dd]ynamic-member[\s\S]{0,240}(cached|last valid snapshot)' "$lifecycle_doc" >/dev/null; then
    echo "[principle-gates] Failed: $lifecycle_doc must tie SelectedStore dynamic-member reads to the cached-snapshot contract"
    return 1
  fi
  if search_multiline "$stale_dynamic_member_pattern" "$lifecycle_doc" >/dev/null; then
    echo "[principle-gates] Failed: $lifecycle_doc must not describe dynamic-member reads as trapping in optimized builds"
    return 1
  fi
}

verify_docc_plugin_pin() {
  local generator_path="$1"
  local release_policy_path="$2"
  local lockfile_path="$3"
  local plugin_version
  local plugin_revision
  local symbolkit_version
  local symbolkit_revision
  local swift_syntax_version
  local swift_syntax_revision

  plugin_version="$(
    sed -nE 's/^DOCC_PLUGIN_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$generator_path"
  )"
  if [[ -z "$plugin_version" ]]; then
    echo "[principle-gates] Failed: $generator_path must declare an exact semantic DOCC_PLUGIN_VERSION" >&2
    return 1
  fi
  plugin_revision="$(
    sed -nE 's/^DOCC_PLUGIN_REVISION="([0-9a-f]{40})"$/\1/p' "$generator_path"
  )"
  if [[ -z "$plugin_revision" ]]; then
    echo "[principle-gates] Failed: $generator_path must declare a lowercase 40-character DOCC_PLUGIN_REVISION" >&2
    return 1
  fi
  symbolkit_version="$(
    sed -nE 's/^DOCC_SYMBOLKIT_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$generator_path"
  )"
  symbolkit_revision="$(
    sed -nE 's/^DOCC_SYMBOLKIT_REVISION="([0-9a-f]{40})"$/\1/p' "$generator_path"
  )"
  swift_syntax_version="$(
    sed -nE 's/^DOCC_SWIFT_SYNTAX_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$generator_path"
  )"
  swift_syntax_revision="$(
    sed -nE 's/^DOCC_SWIFT_SYNTAX_REVISION="([0-9a-f]{40})"$/\1/p' "$generator_path"
  )"
  if [[ -z "$symbolkit_version" || -z "$symbolkit_revision" ]]; then
    echo "[principle-gates] Failed: $generator_path must pin swift-docc-symbolkit by semantic version and lowercase 40-character revision" >&2
    return 1
  fi
  if [[ -z "$swift_syntax_version" || -z "$swift_syntax_revision" ]]; then
    echo "[principle-gates] Failed: $generator_path must pin docs SwiftSyntax by semantic version and lowercase 40-character revision" >&2
    return 1
  fi
  if ! grep -F 'swift-docc-plugin", revision: "{plugin_revision}"' "$generator_path" >/dev/null; then
    echo "[principle-gates] Failed: $generator_path must inject swift-docc-plugin with the immutable revision variable" >&2
    return 1
  fi
  if grep -E 'swift-docc-plugin.*(exact:|from:|branch:)' "$generator_path" >/dev/null; then
    echo "[principle-gates] Failed: $generator_path must not use a mutable swift-docc-plugin requirement" >&2
    return 1
  fi
  if ! grep -F 'cp "$DOCC_LOCKFILE" "$DOCS_PACKAGE_DIR/Package.resolved"' "$generator_path" >/dev/null; then
    echo "[principle-gates] Failed: $generator_path must install the committed documentation lockfile" >&2
    return 1
  fi
  if [[ "$(grep -c -- '--disable-automatic-resolution' "$generator_path")" -lt 2 ]]; then
    echo "[principle-gates] Failed: every documentation command must disable automatic resolution" >&2
    return 1
  fi
  if ! ruby -rjson -e '
    path, plugin_revision, symbolkit_version, symbolkit_revision, syntax_version, syntax_revision = ARGV
    document = JSON.parse(File.read(path))
    pins = document.fetch("pins").to_h { |pin| [pin.fetch("identity"), pin] }
    expected = {
      "swift-docc-plugin" => [nil, plugin_revision],
      "swift-docc-symbolkit" => [symbolkit_version, symbolkit_revision],
      "swift-syntax" => [syntax_version, syntax_revision],
    }
    abort "unexpected documentation pins" unless pins.keys.sort == expected.keys.sort
    expected.each do |identity, (version, revision)|
      state = pins.fetch(identity).fetch("state")
      abort "revision mismatch for #{identity}" unless state["revision"] == revision
      abort "version mismatch for #{identity}" unless state["version"] == version
    end
  ' "$lockfile_path" "$plugin_revision" "$symbolkit_version" "$symbolkit_revision" "$swift_syntax_version" "$swift_syntax_revision"; then
    echo "[principle-gates] Failed: $lockfile_path must pin the complete expected documentation tool graph" >&2
    return 1
  fi
  if ! grep -F "\`swift-docc-plugin\` $plugin_version at revision \`$plugin_revision\`" "$release_policy_path" >/dev/null; then
    echo "[principle-gates] Failed: $release_policy_path must document swift-docc-plugin $plugin_version at revision $plugin_revision" >&2
    return 1
  fi
  if ! grep -F "\`swift-docc-symbolkit\` $symbolkit_version at revision \`$symbolkit_revision\`" "$release_policy_path" >/dev/null; then
    echo "[principle-gates] Failed: $release_policy_path must document swift-docc-symbolkit $symbolkit_version at revision $symbolkit_revision" >&2
    return 1
  fi
  if ! grep -F "\`swift-syntax\` $swift_syntax_version at revision \`$swift_syntax_revision\`" "$release_policy_path" >/dev/null; then
    echo "[principle-gates] Failed: $release_policy_path must document docs SwiftSyntax $swift_syntax_version at revision $swift_syntax_revision" >&2
    return 1
  fi
}

verify_release_test_commands() {
  local release_policy_path="$1"
  local main_command='swift test --jobs 1 --no-parallel -Xswiftc -warnings-as-errors'
  local release_command='swift test -c release --jobs 1 --no-parallel -Xswiftc -warnings-as-errors'

  if ! grep -F "$main_command" "$release_policy_path" >/dev/null; then
    echo "[principle-gates] Failed: $release_policy_path must document the deterministic main test command" >&2
    return 1
  fi
  if ! grep -F "$release_command" "$release_policy_path" >/dev/null; then
    echo "[principle-gates] Failed: $release_policy_path must document the deterministic release test command" >&2
    return 1
  fi
}

run_doc_contract_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking required documentation sections"
  verify_docc_plugin_pin Tools/generate-docc.sh RELEASING.md Tools/docc-package.resolved || exit 1
  verify_release_test_commands RELEASING.md || exit 1
  if [[ ! -f "ARCHITECTURE_CONTRACT.md" ]]; then
    echo "[principle-gates] Failed: ARCHITECTURE_CONTRACT.md is missing"
    exit 1
  fi
  if [[ ! -f "docs/adr/ADR-phase-transition-guards.md" ]]; then
    echo "[principle-gates] Failed: ADR-phase-transition-guards.md is missing"
    exit 1
  fi
  if [[ ! -f "docs/adr/ADR-declarative-phase-map.md" ]]; then
    echo "[principle-gates] Failed: ADR-declarative-phase-map.md is missing"
    exit 1
  fi
  if [[ ! -f "docs/adr/ADR-phase-map-totality-validation.md" ]]; then
    echo "[principle-gates] Failed: ADR-phase-map-totality-validation.md is missing"
    exit 1
  fi
  if ! search_lines "opt-in validation|partial by default" README.md PHASE_DRIVEN_MODELING.md Sources/InnoFlow/InnoFlow.docc >/dev/null; then
    echo "[principle-gates] Failed: docs must describe PhaseMap as partial-by-default with opt-in validation"
    exit 1
  fi
  if [[ ! -f "Sources/InnoFlow/InnoFlow.docc/VisionOSIntegration.md" ]]; then
    echo "[principle-gates] Failed: VisionOSIntegration.md is missing"
    exit 1
  fi
  if [[ ! -f "docs/DEPENDENCY_PATTERNS.md" ]]; then
    echo "[principle-gates] Failed: docs/DEPENDENCY_PATTERNS.md is missing"
    exit 1
  fi
  if [[ ! -f "docs/CROSS_FRAMEWORK.md" ]]; then
    echo "[principle-gates] Failed: docs/CROSS_FRAMEWORK.md is missing"
    exit 1
  fi
  if ! verify_doc_parity_contract; then
    exit 1
  fi

  python3 "$SCRIPT_DIR/check-doc-links.py" --root "$ROOT_DIR"

  echo "[principle-gates] Checking ADR document format"
  local adr_dir="docs/adr"
  if [[ ! -d "$adr_dir" ]]; then
    echo "[principle-gates] Failed: $adr_dir directory is missing"
    exit 1
  fi
  shopt -s nullglob
  local -a adr_files=("$adr_dir"/ADR-*.md)
  shopt -u nullglob
  if [[ "${#adr_files[@]}" -eq 0 ]]; then
    echo "[principle-gates] Failed: $adr_dir contains no ADR-*.md files"
    exit 1
  fi
  local adr_file
  local adr_basename
  local adr_section
  local -a adr_required_sections=("## Status" "## Context" "## Decision" "## Consequences")
  for adr_file in "${adr_files[@]}"; do
    adr_basename="$(basename "$adr_file")"
    if [[ ! "$adr_basename" =~ ^ADR-[a-z0-9]+(-[a-z0-9]+)*\.md$ ]]; then
      echo "[principle-gates] Failed: $adr_file filename must match ADR-{kebab-case}.md"
      exit 1
    fi
    for adr_section in "${adr_required_sections[@]}"; do
      if ! grep -qF -- "$adr_section" "$adr_file"; then
        echo "[principle-gates] Failed: $adr_file is missing required section '$adr_section'"
        exit 1
      fi
    done
  done

  echo "[principle-gates] Checking release surface sync"
  release_sync_output=""
  release_sync_status=0
  release_sync_output="$(scripts/check-release-sync.sh 2>&1)" || release_sync_status=$?
  if [[ "$release_sync_status" -ne 0 ]]; then
    if [[ -n "$release_sync_output" ]]; then
      printf '%s\n' "$release_sync_output" >&2
    fi
    echo "[principle-gates] CHECK-RELEASE-SYNC FAILED" >&2
    exit "$release_sync_status"
  fi

  echo "[principle-gates] Checking staged 6.x API compatibility gate"
  test -f STABLE_VERSION
  test -x scripts/check-api-compatibility.sh
  search_lines "STABLE_VERSION" scripts/check-api-compatibility.sh scripts/check-release-sync.sh >/dev/null
  search_lines "diagnose-api-breaking-changes" scripts/check-api-compatibility.sh >/dev/null
  test -x scripts/check-api-breakage-allowlist.py
  search_lines "check-api-breakage-allowlist.py" scripts/check-api-compatibility.sh >/dev/null
  search_lines "declaration must be a package-access declaration" scripts/check-api-breakage-allowlist.py >/dev/null
  search_lines "scripts/check-api-compatibility.sh" .github/workflows/ci.yml >/dev/null
  scripts/check-api-compatibility.sh
  if [[ -n "$release_sync_output" ]]; then
    printf '%s\n' "$release_sync_output"
  fi

  echo "[principle-gates] Checking localized README header parity baselines"
  doc_parity_output=""
  doc_parity_status=0
  doc_parity_output="$(scripts/check-doc-parity.sh 2>&1)" || doc_parity_status=$?
  if [[ "$doc_parity_status" -ne 0 ]]; then
    if [[ -n "$doc_parity_output" ]]; then
      printf '%s\n' "$doc_parity_output" >&2
    fi
    echo "[principle-gates] CHECK-DOC-PARITY FAILED" >&2
    exit "$doc_parity_status"
  fi
  if [[ -n "$doc_parity_output" ]]; then
    printf '%s\n' "$doc_parity_output"
  fi

  echo "[principle-gates] Checking guidance for selections, effect context, and SwiftUI integration"
  search_lines "SelectedStore" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "optionalValue" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "requireAlive" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  if search_lines 'state`/`value|state / value|cached-fallback `value`|cached-fallback value|`value` accessors' README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc; then
    echo "[principle-gates] Failed: current docs must not describe SelectedStore.value as a live contract"
    exit 1
  fi
  if search_lines_excluding "SelectedStore\\.value" "removed|not a cached-fallback accessor" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc; then
    echo "[principle-gates] Failed: current docs may only mention SelectedStore.value as removed API"
    exit 1
  fi
  local lifecycle_doc
  for lifecycle_doc in docs/USER_GUIDE.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc/InnoFlow.md; do
    validate_selected_store_dynamic_member_doc "$lifecycle_doc" || exit 1
  done
  search_lines "dependingOn:" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines 'semantic `id`|semantic `id:`' CLAUDE.md docs/CONTRIBUTOR_RECIPES.md README.md ARCHITECTURE_CONTRACT.md MIGRATION.md >/dev/null
  search_lines "always-refresh fallback|always refresh fallback" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "PhaseMap" README.md ARCHITECTURE_CONTRACT.md CLAUDE.md docs/CONTRIBUTOR_RECIPES.md PHASE_DRIVEN_MODELING.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "derivedGraph" README.md ARCHITECTURE_CONTRACT.md PHASE_DRIVEN_MODELING.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "EffectContext|context\\.sleep" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "FlowTask" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "Reducer output contract|typed.*Output|typed, ephemeral" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "receiveOutput" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlowTesting/InnoFlowTesting.docc >/dev/null
  search_lines "EffectTask\\.perform|perform\\(operation:success:failure:" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "onChange\\(of:perform:" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "requireComplete" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "validationReport" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "ADR-phase-transition-guards|guard-bearing transitions remain intentionally out of scope" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc docs/adr >/dev/null
  search_lines "ADR-declarative-phase-map|topology-only|post-reduce" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc docs/adr >/dev/null
  search_lines "delivers task cancellation synchronously" ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "deadlock-resistant|deadlock risk" ARCHITECTURE_CONTRACT.md README.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "StoreInstrumentation\\.sink|swift-metrics|Datadog|Prometheus" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "@Environment" README.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "Dependencies" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "ForEachReducer" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "Store\\.preview|#Preview" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc Examples/README.md Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "VoiceOver|accessibilityIdentifier|Dynamic Type" README.md ARCHITECTURE_CONTRACT.md Examples/InnoFlowSampleApp/README.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "modal dismiss|hub rows|destructive|cancellation" README.md ARCHITECTURE_CONTRACT.md Examples/InnoFlowSampleApp/README.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "accessibilityLabel|accessibilityHint" Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources >/dev/null
  search_lines "Dynamic Type" README.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "accessibilityIdentifier" README.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/README.md >/dev/null
  search_lines "visionOS" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "app layer owns window|immersive-space orchestration stays in the app layer|spatial runtime" README.md ARCHITECTURE_CONTRACT.md Sources/InnoFlow/InnoFlow.docc >/dev/null
  search_lines "PhaseMap\\(" Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources/InnoFlowSampleAppFeature/PhaseDrivenFSMDemo.swift >/dev/null
  if search_lines "On\\(Action\\._" README.md CLAUDE.md docs/CONTRIBUTOR_RECIPES.md PHASE_DRIVEN_MODELING.md Sources/InnoFlow/InnoFlow.docc Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources; then
    echo "[principle-gates] Failed: canonical docs or sample still expose underscored action path names in PhaseMap"
    exit 1
  fi
}

run_authoring_policy_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking @unchecked Sendable removal"
  if search_lines "@unchecked Sendable" Sources Tests Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Sources Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Tests; then
    echo "[principle-gates] Failed: @unchecked Sendable usage found"
    exit 1
  fi

  echo "[principle-gates] Checking unsafe isolation escapes"
  if search_lines 'nonisolated\(unsafe\)|@preconcurrency' Sources; then
    echo "[principle-gates] Failed: unsafe or compatibility isolation escape found in Sources"
    exit 1
  fi

  "$SCRIPT_DIR/check-concurrency-safety.sh" "$ROOT_DIR/Sources"

  echo "[principle-gates] Checking macro maintainability split"
  local macro_entry="Sources/InnoFlowMacros/InnoFlowMacro.swift"
  if search_lines "@BindableField|diagnoseMissingBindableFieldSetters|BindableFieldDiagnostic" "$macro_entry"; then
    echo "[principle-gates] Failed: bindable-field diagnostics leaked back into $macro_entry"
    exit 1
  fi
  local macro_entry_loc
  macro_entry_loc="$(wc -l < "$macro_entry" | tr -d ' ')"
  if [[ "$macro_entry_loc" -gt 300 ]]; then
    echo "[principle-gates] Failed: $macro_entry must stay under 300 lines (found $macro_entry_loc)"
    exit 1
  fi

  echo "[principle-gates] Checking TestStore effect-driver responsibility split"
  local test_store_driver="Sources/InnoFlowTesting/TestStore+EffectDriver.swift"
  local test_store_support_file
  for test_store_support_file in \
      "Sources/InnoFlowTesting/TestStore+EffectLifecycle.swift" \
      "Sources/InnoFlowTesting/TestStoreActionQueue.swift" \
      "Sources/InnoFlowTesting/TestStoreRunSupport.swift"; do
    if [[ ! -f "$test_store_support_file" ]]; then
      echo "[principle-gates] Failed: $test_store_support_file is missing"
      exit 1
    fi
  done
  if search_lines 'class ActionQueue|class TestStoreRunEndpoint|actor TestStoreRunBridge|func startRunTask' "$test_store_driver"; then
    echo "[principle-gates] Failed: TestStore support responsibilities leaked back into $test_store_driver"
    exit 1
  fi
  local test_store_file
  local test_store_loc
  for test_store_file in \
      "$test_store_driver" \
      "Sources/InnoFlowTesting/TestStore+EffectLifecycle.swift" \
      "Sources/InnoFlowTesting/TestStoreActionQueue.swift" \
      "Sources/InnoFlowTesting/TestStoreRunSupport.swift"; do
    test_store_loc="$(wc -l < "$test_store_file" | tr -d ' ')"
    if [[ "$test_store_loc" -gt 360 ]]; then
      echo "[principle-gates] Failed: $test_store_file must stay under 360 lines (found $test_store_loc)"
      exit 1
    fi
  done
}

run_macro_operations_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking macro-first consumer operations"
  local operations_doc="docs/MACRO_OPERATIONS.md"
  local syntax_range

  if [[ ! -f "$operations_doc" ]]; then
    echo "[principle-gates] Failed: $operations_doc is missing"
    exit 1
  fi

  # This upgrade deliberately admits only the reviewed 603/604 lines.
  # The package accepts Swift 6.2; required CI starts at Swift 6.3 and tests
  # the 603 floor and 604 resolution. Arbitrary widening remains a policy failure.
  syntax_range="$(
    sed -nE 's/.*swift-syntax\.git", "([0-9]+)\.0\.0"\.\.<"([0-9]+)\.0\.0".*/\1:\2/p' Package.swift
  )"
  if [[ -z "$syntax_range" ]]; then
    echo "[principle-gates] Failed: Package.swift must use the reviewed SwiftSyntax range"
    exit 1
  fi
  local syntax_line_lower="${syntax_range%%:*}"
  local syntax_line_upper="${syntax_range##*:}"
  if [[ "$syntax_line_lower" != 603 || "$syntax_line_upper" != 605 ]]; then
    echo "[principle-gates] Failed: swift-syntax range must retain the reviewed 603.0.0 ..< 605.0.0 bounds (found ${syntax_line_lower}.0.0 ..< ${syntax_line_upper}.0.0)"
    exit 1
  fi
  local resolved_syntax_version
  resolved_syntax_version="$(
    sed -nE '/"identity" : "swift-syntax"/,/"version"/ s/.*"version" : "([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' Package.resolved | head -1
  )"
  if [[ "${resolved_syntax_version%%.*}" != 603 && "${resolved_syntax_version%%.*}" != 604 ]]; then
    echo "[principle-gates] Failed: Package.resolved swift-syntax (${resolved_syntax_version:-missing}) must stay on a reviewed 603/604 toolchain line"
    exit 1
  fi
  if ! grep -F "\"${syntax_line_lower}.0.0\"..<\"${syntax_line_upper}.0.0\"" "$operations_doc" >/dev/null; then
    echo "[principle-gates] Failed: $operations_doc must document the swift-syntax range \"${syntax_line_lower}.0.0\"..<\"${syntax_line_upper}.0.0\""
    exit 1
  fi

  if ! search_multiline 'name: "InnoFlowCore"[\s\S]{0,160}dependencies: \[\]' Package.swift >/dev/null; then
    echo "[principle-gates] Failed: InnoFlowCore must remain independent of macro targets"
    exit 1
  fi
  if ! search_multiline 'name: "InnoFlow"[\s\S]{0,180}"InnoFlowCore"[\s\S]{0,120}"InnoFlowMacros"' Package.swift >/dev/null; then
    echo "[principle-gates] Failed: InnoFlow must connect the core runtime and macro target"
    exit 1
  fi

  local required_text
  for required_text in \
      'swift build --disable-experimental-prebuilts --product InnoFlow' \
      'swift test --disable-experimental-prebuilts' \
      '-skipMacroValidation' \
      '-skipPackagePluginValidation' \
      '--disable-sandbox' \
      'InnoFlowCore'; do
    if ! grep -F -- "$required_text" "$operations_doc" >/dev/null; then
      echo "[principle-gates] Failed: $operations_doc must document $required_text"
      exit 1
    fi
  done

  local readme_file
  for readme_file in README.md README.ko.md README.es.md README.de.md README.zh-Hans.md README.ja.md README.ru.md; do
    if ! grep -F 'docs/MACRO_OPERATIONS.md' "$readme_file" >/dev/null; then
      echo "[principle-gates] Failed: $readme_file must link to $operations_doc"
      exit 1
    fi
  done

  if ! grep -F -- '--disable-experimental-prebuilts' .github/workflows/ci.yml >/dev/null; then
    echo "[principle-gates] Failed: CI must verify the source-built SwiftSyntax fallback"
    exit 1
  fi
  if ! grep -F -- '--disable-experimental-prebuilts' .github/workflows/cd.yml >/dev/null; then
    echo "[principle-gates] Failed: the release gate must verify the source-built SwiftSyntax fallback"
    exit 1
  fi
  if ! search_multiline 'func exportedMacroFeaturesWorkAcrossTargetBoundaries[\s\S]{0,30000}"--disable-experimental-prebuilts"' Tests/InnoFlowTests/CompileContractTests.swift >/dev/null; then
    echo "[principle-gates] Failed: the external macro consumer must exercise the source-built fallback"
    exit 1
  fi
  if ! grep -F 'public macro InnoFlowCasePathIgnored()' Sources/InnoFlow/InnoFlow.swift >/dev/null; then
    echo "[principle-gates] Failed: InnoFlow must expose the per-case action-path opt-out macro"
    exit 1
  fi
  if ! grep -F 'InnoFlowCasePathIgnoredMacro.self' Sources/InnoFlowMacros/InnoFlowMacro.swift >/dev/null \
      || [[ ! -f Sources/InnoFlowMacros/InnoFlowCasePathIgnoredMacro.swift ]]; then
    echo "[principle-gates] Failed: the action-path opt-out macro must remain registered"
    exit 1
  fi
  # Action and Output synthesis share one traversal. The traversal computes
  # where the opt-out marker applies, matching the attribute by its logical
  # name in both the plain and the module-qualified spelling, and both
  # element synthesizers derive their generation scope from it, so neither
  # can ignore the marker.
  local action_path_source="Sources/InnoFlowMacros/InnoFlowMacro+CasePathSynthesis.swift"
  local shared_path_source="Sources/InnoFlowMacros/InnoFlowMacro+OutputPathSynthesis.swift"
  if ! grep -F 'named: "InnoFlowCasePathIgnored",' "$shared_path_source" >/dev/null \
      || ! grep -F 'if outputAttributeName(attribute) == expectedName {' "$shared_path_source" >/dev/null \
      || ! grep -F 'return logicalIdentifier(identifier.name)' "$shared_path_source" >/dev/null \
      || ! grep -F 'return logicalIdentifier(member.name)' "$shared_path_source" >/dev/null \
      || ! grep -F 'ignoredContexts: ignoredContexts' "$shared_path_source" >/dev/null \
      || ! grep -F '(site.unavailableContexts + site.ignoredContexts).filter' "$shared_path_source" >/dev/null \
      || ! grep -F 'synthesizedConditionalCasePathSources(' "$action_path_source" >/dev/null \
      || ! grep -F 'casePathGenerationScope(at: site, manualContexts: manualContexts)' "$action_path_source" >/dev/null \
      || ! search_multiline 'casePathGenerationScope\(at: site, manualContexts: manualContexts\)[[:space:]]*else[[:space:]]*\{[[:space:]]*return \[\]' "$action_path_source" >/dev/null; then
    echo "[principle-gates] Failed: action-path synthesis must honor the per-case opt-out marker"
    exit 1
  fi
  # Manual paths and name collisions follow one rule for both enums: each
  # synthesizer excludes the conditions of a canonical manual path before it
  # reserves the helper name through the shared reservation.
  local path_source
  for path_source in "$action_path_source" "$shared_path_source"; do
    if ! search_multiline 'manualPathNames\.contexts\([[:space:]]*memberName,[[:space:]]*overlapping: site\.conditionalContext[[:space:]]*\)' "$path_source" >/dev/null \
        || ! search_multiline 'guard[[:space:]]+reserveGeneratedCasePathName\(' "$path_source" >/dev/null; then
      echo "[principle-gates] Failed: $path_source must apply the shared manual-path and collision rule"
      exit 1
    fi
  done
  if ! grep -F 'actionCaseInsideIfConfigSynthesizesConditionalPath' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'actionCasesInsideElseIfAndNestedIfConfigKeepTheirStructure' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'actionPathsMirrorAvailability' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'localPayloadNameWithoutLabelSynthesizesCasePath' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'manualActionPathsReplaceSynthesisWhereTheyAreActive' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'sameActionCaseNameInSeparateConditionsSynthesizesBothPaths' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover declaration-site Action path synthesis"
    exit 1
  fi
  local parity_test
  for parity_test in \
      manualPathTakesPrecedence \
      manualPathInNarrowerConditionSynthesizesTheComplement \
      sameCaseNameInSeparateConditionsIsNotACollision \
      differentlyNamedCasesInOverlappingConditionsCollide \
      copiedAvailabilityCarriesNoComment \
      outputLocalPayloadNamesSynthesizeLikeUnlabeledPayloads; do
    if ! grep -F "func $parity_test(" Tests/InnoFlowMacrosTests/CasePathDeclarationSiteParityTests.swift >/dev/null; then
      echo "[principle-gates] Failed: macro tests must lock the shared Action/Output declaration-site rule ($parity_test)"
      exit 1
    fi
  done
  if ! grep -F 'childPhaseMapIsNotTheFeaturesOwn' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null \
      || ! grep -F 'ownDomainPhaseMapIsStillDiagnosed' Tests/InnoFlowMacrosTests/ActionPathShapeMacroTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover child-domain phase map detection"
    exit 1
  fi
  local consumer_feature
  for consumer_feature in ManualPathPrecedenceFeature RepeatedCaseNameFeature DeclarationSiteOptionalParent; do
    if ! grep -F "struct $consumer_feature" Tests/InnoFlowTests/MacroDeclarationSiteConsumerTests.swift >/dev/null; then
      echo "[principle-gates] Failed: the declaration-site consumer must compile $consumer_feature with the real compiler"
      exit 1
    fi
  done
  if ! grep -F 'manualCasePathsSuppressUnsupportedPayloadWarnings' Tests/InnoFlowMacrosTests/InnoFlowMacrosTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover canonical manual CasePath warning suppression"
    exit 1
  fi
  if ! grep -F 'aliasedAndFactoryManualCasePathsSuppressWarnings' Tests/InnoFlowMacrosTests/InnoFlowMacrosTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover aliased and factory-built manual CasePaths"
    exit 1
  fi
  if ! grep -F 'multiPayloadWarningUsesGeneratedActionPathBaseName' Tests/InnoFlowMacrosTests/InnoFlowMacrosTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover underscored multi-payload diagnostic names"
    exit 1
  fi
  if ! grep -F 'explicitCasePathOptOutSkipsSynthesisAndWarnings' Tests/InnoFlowMacrosTests/InnoFlowMacrosTests.swift >/dev/null; then
    echo "[principle-gates] Failed: macro tests must cover explicit action-path opt-out behavior"
    exit 1
  fi
  if ! grep -F -- '-warnings-as-errors' Tests/InnoFlowTests/CompileContractTests.swift >/dev/null; then
    echo "[principle-gates] Failed: the external macro consumer must compile with warnings treated as errors"
    exit 1
  fi
  local action_path_contract_doc
  for action_path_contract_doc in README.md CLAUDE.md docs/CONTRIBUTOR_RECIPES.md ARCHITECTURE_CONTRACT.md; do
    if ! grep -F '@InnoFlowCasePathIgnored' "$action_path_contract_doc" >/dev/null; then
      echo "[principle-gates] Failed: $action_path_contract_doc must document the action-path opt-out contract"
      exit 1
    fi
  done
  if search_lines '--disable-sandbox' .github/workflows >/dev/null; then
    echo "[principle-gates] Failed: CI must preserve the compiler-plugin sandbox"
    exit 1
  fi
  if search_lines '-skipPackagePluginValidation' .github/workflows >/dev/null; then
    echo "[principle-gates] Failed: CI must not bypass validation for every package plugin"
    exit 1
  fi
}

run_community_health_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking open-source community health"
  local required_file
  for required_file in \
      LICENSE \
      CODE_OF_CONDUCT.md \
      CONTRIBUTING.md \
      SECURITY.md \
      SUPPORT.md \
      GOVERNANCE.md \
      .github/ISSUE_TEMPLATE/bug_report.md \
      .github/ISSUE_TEMPLATE/feature_request.md \
      .github/ISSUE_TEMPLATE/question.md \
      .github/ISSUE_TEMPLATE/config.yml \
      .github/PULL_REQUEST_TEMPLATE.md \
      .github/dependabot.yml; do
    if [[ ! -f "$required_file" ]]; then
      echo "[principle-gates] Failed: required community file $required_file is missing"
      exit 1
    fi
  done

  if ! ruby -e 'require "yaml"; ARGV.each { |path| YAML.load_file(path) }' \
      .github/ISSUE_TEMPLATE/config.yml .github/dependabot.yml; then
    echo "[principle-gates] Failed: community YAML is invalid"
    exit 1
  fi

  search_lines 'SUPPORT\.md' README.md CONTRIBUTING.md >/dev/null
  search_lines 'GOVERNANCE\.md' README.md CONTRIBUTING.md >/dev/null
  search_lines 'CODE_OF_CONDUCT\.md' README.md >/dev/null
  search_lines 'SECURITY\.md' README.md >/dev/null
  search_lines 'security/advisories/new' SECURITY.md SUPPORT.md .github/ISSUE_TEMPLATE/config.yml >/dev/null
  search_lines 'initial acknowledgment within 7 calendar days' SECURITY.md >/dev/null
  search_lines '^blank_issues_enabled:[[:space:]]*false$' .github/ISSUE_TEMPLATE/config.yml >/dev/null
  search_lines '^name:[[:space:]]*Usage question$' .github/ISSUE_TEMPLATE/question.md >/dev/null
  search_lines '^labels:[[:space:]]*question$' .github/ISSUE_TEMPLATE/question.md >/dev/null
  ruby -ryaml -e '
    config = YAML.safe_load(File.read(ARGV.fetch(0)), aliases: false)
    ecosystems = config.fetch("updates").map { |update| update.fetch("package-ecosystem") }
    abort "[principle-gates] Missing required Dependabot ecosystems" unless
      %w[github-actions swift].all? { |ecosystem| ecosystems.include?(ecosystem) }
  ' .github/dependabot.yml
  search_lines '@Ethan-IS' GOVERNANCE.md >/dev/null
  python3 "$(dirname "${BASH_SOURCE[0]}")/check-package-index.py" "$ROOT_DIR"
}

run_workflow_security_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Checking GitHub Actions commit SHA pins"
  "$SCRIPT_DIR/check-workflow-action-pins.sh" "$ROOT_DIR/.github/workflows"

  echo "[principle-gates] Checking GitHub Actions job timeouts"
  "$SCRIPT_DIR/check-workflow-job-timeouts.sh" "$ROOT_DIR/.github/workflows"

  echo "[principle-gates] Checking that workflow run-block checks consume their status"
  ruby "$SCRIPT_DIR/check-workflow-shell-checks.rb" "$ROOT_DIR/.github/workflows"

  ruby "$SCRIPT_DIR/check-ci-efficiency.rb" "$ROOT_DIR"
  ruby "$SCRIPT_DIR/check-coverage-workflow.rb" "$ROOT_DIR/.github/workflows"
  ruby "$SCRIPT_DIR/check-release-evidence-policy.rb" "$ROOT_DIR"

  echo "[principle-gates] Checking tag-release multi-platform build coverage"
  local ci_workflow="$ROOT_DIR/.github/workflows/ci.yml"
  if ! grep -E 'platform: \[tvOS, watchOS, visionOS\]' "$ci_workflow" >/dev/null; then
    echo "[principle-gates] Failed: canonical sample package CI must build tvOS, watchOS, and visionOS"
    return 1
  fi
  local release_workflow="$ROOT_DIR/.github/workflows/cd.yml"
  if [[ ! -f "$release_workflow" ]]; then
    echo "[principle-gates] Failed: release workflow is missing"
    exit 1
  fi
  if ! search_lines \
      'platform: \[macOS, iOS, tvOS, watchOS, visionOS\]' \
      "$release_workflow" >/dev/null; then
    echo "[principle-gates] Failed: tag release must build macOS, iOS, tvOS, watchOS, and visionOS"
    exit 1
  fi
  echo "[principle-gates] Checking candidate-bound release evidence dependency"
  "$SCRIPT_DIR/check-release-evidence-workflow.sh" "$release_workflow"
  if ! search_lines \
      'sanitizer: \[thread, address\]' \
      "$release_workflow" >/dev/null; then
    echo "[principle-gates] Failed: tag release must run thread and address sanitizer suites"
    exit 1
  fi
  if [[ ! -x "$SCRIPT_DIR/run-focused-platform-runtime-tests.sh" \
      || ! -x "$SCRIPT_DIR/run-focused-platform-runtime-matrix.sh" ]]; then
    echo "[principle-gates] Failed: focused platform runtime harnesses must be executable"
    exit 1
  fi
  local workflow
  for workflow in "$ROOT_DIR/.github/workflows/ci.yml" "$release_workflow"; do
    search_lines 'platform: \[iOS, tvOS, watchOS, visionOS\]' "$workflow" >/dev/null
    search_lines 'run-focused-platform-runtime-matrix\.sh' "$workflow" >/dev/null
  done
  local suite
  for suite in EffectRunSchedulerTests DispatchDiagnosticsTests FlowScopeTests OutputCasePathTests; do
    search_lines "$suite" "$SCRIPT_DIR/run-focused-platform-runtime-tests.sh" >/dev/null
  done
}

run_release_configuration_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Verifying release build succeeds (SIL inliner regression guard)"
  warn_if_optimize_none_workaround_should_be_retested
  # Use an isolated build path so release object files do not leak into the
  # main .build/ tree. The stale-scope and phase-map subprocess harnesses
  # enumerate .build/**/InnoFlow.build/*.o to link probe binaries; mixing
  # debug and release artifacts there causes duplicate-symbol failures.
  RELEASE_GATE_BUILD_PATH="${ROOT_DIR}/.build-principle-gates-release"
  if ! run_logged_gate_command "release build" run_low_priority swift build \
      --package-path "$ROOT_DIR" \
      --build-path "$RELEASE_GATE_BUILD_PATH" \
      -c release \
      --jobs "$SWIFTPM_JOBS" \
      "${SWIFT_FRONTEND_THREAD_FLAGS[@]}"; then
    echo "[principle-gates] Failed: 'swift build -c release' failed; inspect the build diagnostic above"
    swift --version || true
    rm -rf "$RELEASE_GATE_BUILD_PATH"
    exit 1
  fi

  echo "[principle-gates] Running package tests in release configuration"
  # Release-mode test gate. Uses an isolated build path for the same reason as
  # the release build gate above. Catches regressions where tests pass in debug
  # but fail under release optimization (e.g., flaky timing assertions that
  # assumed a fixed `Task.yield()` count).
  #
  # Run the full release suite without the timing baseline gate enabled. The
  # baseline comparison uses absolute timings, so running it alongside the
  # rest of the release suite creates cross-suite scheduler contention and can
  # produce false regressions even when the implementation is healthy.
  if ! run_low_priority swift test \
      --package-path "$ROOT_DIR" \
      --build-path "$RELEASE_GATE_BUILD_PATH" \
      -c release \
      --jobs "$SWIFTPM_JOBS" \
      --no-parallel \
      "${SWIFT_FRONTEND_THREAD_FLAGS[@]}" \
      -Xswiftc -warnings-as-errors; then
    echo "[principle-gates] Failed: 'swift test -c release' failed — release-mode regression"
    rm -rf "$RELEASE_GATE_BUILD_PATH"
    exit 1
  fi

  echo "[principle-gates] Running isolated release timing baseline gate"
  # `INNOFLOW_CHECK_EFFECT_BASELINE=1` opts the `EffectTimingBaselineGate` in
  # for this dedicated release-only run so malformed or incomplete timing
  # captures still fail CI. Metric regressions are reported as non-blocking
  # trend output because wall-clock effect timings are runner-sensitive. Reuse
  # the release gate build path from the full release suite so SwiftSyntax does
  # not need to be compiled repeatedly on local machines.
  if ! run_low_priority env INNOFLOW_CHECK_EFFECT_BASELINE=1 swift test \
      --package-path "$ROOT_DIR" \
      --build-path "$RELEASE_GATE_BUILD_PATH" \
      -c release \
      --jobs "$SWIFTPM_JOBS" \
      "${SWIFT_FRONTEND_THREAD_FLAGS[@]}" \
      -Xswiftc -warnings-as-errors \
      --filter EffectTimingBaselineGate; then
    echo "[principle-gates] Failed: isolated release timing baseline gate regressed"
    rm -rf "$RELEASE_GATE_BUILD_PATH"
    exit 1
  fi
  rm -rf "$RELEASE_GATE_BUILD_PATH"
}

run_independent_consumer_checks() {
  ensure_principle_gate_context

  # Keep these external-package builds inside the existing full-principle
  # release receipt. Their own runners enforce unit/CLI/semantic controls;
  # nested Swift Testing summaries must not alter the root-suite receipt.
  echo "[principle-gates] Checking the independent Level 1 consumer"
  run_logged_gate_command "Level 1 consumer" run_low_priority env \
    INNOFLOW_PACKAGE_PATH="$ROOT_DIR" SWIFT_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-level-one-consumer.sh"
  echo "[principle-gates] Checking the independent test dispatch consumer"
  run_logged_gate_command "Test dispatch consumer" run_low_priority env \
    INNOFLOW_CONSUMER_PACKAGE_PATH="$ROOT_DIR" INNOFLOW_CONSUMER_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-test-dispatch-consumer.sh"
  echo "[principle-gates] Checking the independent dispatch identity consumer"
  run_logged_gate_command "Dispatch identity consumer" run_low_priority env \
    INNOFLOW_CONSUMER_PACKAGE_PATH="$ROOT_DIR" INNOFLOW_CONSUMER_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-dispatch-identity-consumer.sh"
  echo "[principle-gates] Checking the independent effect execution consumer"
  run_logged_gate_command "Effect execution consumer" run_low_priority env \
    INNOFLOW_CONSUMER_PACKAGE_PATH="$ROOT_DIR" INNOFLOW_CONSUMER_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-effect-execution-consumer.sh"
  echo "[principle-gates] Checking the independent collection lifetime consumer"
  run_logged_gate_command "Collection lifetime consumer" run_low_priority env \
    INNOFLOW_CONSUMER_PACKAGE_PATH="$ROOT_DIR" INNOFLOW_CONSUMER_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-collection-lifetime-consumer.sh"
  echo "[principle-gates] Checking the independent default isolation consumer"
  run_logged_gate_command "Default isolation consumer" run_low_priority env \
    INNOFLOW_CONSUMER_PACKAGE_PATH="$ROOT_DIR" INNOFLOW_CONSUMER_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-default-isolation-consumer.sh"
  echo "[principle-gates] Checking the independent Apple SwiftUI consumer"
  run_logged_gate_command "SwiftUI consumer" run_low_priority env \
    INNOFLOW_PACKAGE_PATH="$ROOT_DIR" SWIFT_JOBS="$SWIFTPM_JOBS" \
    "$SCRIPT_DIR/check-swiftui-consumer.sh"
  echo "[principle-gates] Checking the independent AST migration consumer"
  run_logged_gate_command "AST migration consumer" run_low_priority env \
    INNOFLOW_MIGRATION_PACKAGE_PATH="$ROOT_DIR" \
    "$ROOT_DIR/Tools/innoflow-migrate/scripts/check.sh"
}

run_release_build_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Running package tests"
  # SwiftPM's --jobs limit applies to the build, while Swift Testing still
  # schedules suites concurrently. On shared macOS runners that can starve
  # unrelated MainActor-bound timeout tests behind long-running randomized
  # effect suites until their guardrail timeouts fire together.
  run_low_priority swift test \
    --package-path "$ROOT_DIR" \
    --jobs "$SWIFTPM_JOBS" \
    --no-parallel \
    -Xswiftc -warnings-as-errors

  run_independent_consumer_checks
  run_release_configuration_checks
}

run_sample_runtime_contract_checks() {
  ensure_principle_gate_context

  echo "[principle-gates] Running sample package tests"
  local sample_test_root
  sample_test_root="$(canonical_root_for_sample_package_tests)"
  local sample_package_path
  sample_package_path="$sample_test_root/Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage"
  # The sample package has its own .build cache. Clean it before testing so
  # local branch switches cannot reuse a stale source-file graph for InnoFlow.
  run_low_priority swift package --package-path "$sample_package_path" clean
  if ! run_logged_gate_command \
      "sample package tests" \
      run_low_priority swift test --package-path "$sample_package_path" --disable-automatic-resolution --jobs "$SWIFTPM_JOBS" -Xswiftc -warnings-as-errors; then
    exit 1
  fi

  echo "[principle-gates] Building canonical sample app"
  # Xcode's shared DerivedData can retain a SwiftSyntax prebuilt module from
  # an earlier compiler revision. A new DerivedData path selects prebuilts
  # matching this invocation's compiler and keeps another user's cache intact.
  local sample_derived
  sample_derived="$(mktemp -d "${TMPDIR:-/tmp}/innoflow-sample-derived.XXXXXX")"
  if ! run_logged_gate_command \
      "canonical sample app build" \
      run_low_priority xcodebuild \
      -jobs 1 \
      -derivedDataPath "$sample_derived" \
      -project "$sample_test_root/Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj" \
      -scheme InnoFlowSampleApp \
      -disableAutomaticPackageResolution \
      -destination 'generic/platform=iOS' \
      CODE_SIGNING_ALLOWED=NO \
      CODE_SIGNING_REQUIRED=NO \
      build; then
    echo "[principle-gates] Preserved failed sample DerivedData: $sample_derived"
    exit 1
  fi
  rm -rf "$sample_derived"

  echo "[principle-gates] Checking PhaseMap totality enforcement"
  # Phase-managed reducers in the core (Sources/InnoFlowCore) live behind a
  # post-reduce contract (`@InnoFlow(phaseManaged: true)` + `static var
  # phaseMap`). The opt-in `PhaseMapDiagnostics` reporter surfaces *runtime*
  # drift, but only `assertPhaseMapCovers(...)` catches *missing transitions*
  # at test time. If anyone introduces a phase-managed feature inside the core
  # we want an explicit totality assertion landing alongside it; otherwise the
  # contract silently drifts on every new action case.
  #
  # The line-head anchor (`^[[:space:]]*@InnoFlow`) skips doccomment matches
  # because doccomment lines start with `///`. Examples and macro definitions
  # are intentionally excluded — sample-app totality is product polish, not
  # a core contract.
  set +e
  phase_managed_uses=$(
    find Sources/InnoFlowCore \
      -name '*.swift' \
      -not -path '*/InnoFlow.docc/*' \
      -print0 \
      | xargs -0 grep -lE "^[[:space:]]*@InnoFlow\(phaseManaged: true\)" 2>/dev/null
  )
  phase_managed_status=$?
  set -e

  if [[ $phase_managed_status -le 1 && -n "$phase_managed_uses" ]]; then
    if ! grep -RqE "assertPhaseMapCovers" Tests 2>/dev/null; then
      echo "[principle-gates] Failed: phase-managed features found in Sources/InnoFlowCore but Tests/InnoFlowTests has no assertPhaseMapCovers(...) call"
      echo "[principle-gates] Files containing @InnoFlow(phaseManaged: true):"
      printf '  %s\n' "${phase_managed_uses}"
      echo "[principle-gates] Remediation: add 'assertPhaseMapCovers(YourFeature.phaseMap, expectedTriggersByPhase: [...])' to a test in Tests/InnoFlowTests."
      echo "[principle-gates] Reason: phase-managed contracts are easy to drift silently. Totality is the only test path that surfaces missing legal transitions in every build configuration."
      exit 1
    fi
  fi

}

run_authoring_checks() {
  run_authoring_surface_checks "$@"
  run_authoring_policy_checks "$@"
  run_macro_operations_checks "$@"
  run_community_health_checks "$@"
}

run_sample_contract_checks_impl() {
  run_sample_static_contract_checks "$@"
  run_sample_runtime_contract_checks "$@"
}

run_sample_contract_checks() {
  run_with_principle_gate_cleanup run_sample_contract_checks_impl "$@"
}

run_gate_negative_controls() (
  # Successful fixtures must not contribute synthetic compiler identities,
  # test events or failure diagnostics to the enclosing release evidence.
  local log_file script status
  log_file="$(mktemp "${TMPDIR:-/tmp}/innoflow-principle-selftests.XXXXXX")" || exit $?
  trap 'rm -f "$log_file"' EXIT
  for script in principle-gates-selftest.sh check-concurrency-safety-selftest.sh; do
    if "$SCRIPT_DIR/$script" >"$log_file" 2>&1; then
      echo "[principle-gates] $script passed"
    else
      status=$?
      cat "$log_file" >&2
      exit "$status"
    fi
  done
)

run_principle_gates_impl() {
  # --static skips the build/test gates (release builds, debug + release
  # test runs, sample runtime contracts) and keeps only the fast static
  # analysis. Intended for local pre-commit iteration; CI and release
  # preparation must run the full suite.
  local gate_mode="full"
  case "${1:-}" in
    "") ;;
    --static)
      gate_mode="static"
      shift
      ;;
    --help)
      echo "Usage: scripts/principle-gates.sh [--static]"
      echo "Run without arguments for the complete release gate; --static runs only fast static checks."
      return 0
      ;;
    *)
      echo "[principle-gates] Unknown argument: $1" >&2
      echo "Usage: scripts/principle-gates.sh [--static]" >&2
      return 64
      ;;
  esac
  if [[ $# -ne 0 ]]; then
    echo "[principle-gates] Unexpected extra argument: $1" >&2
    echo "Usage: scripts/principle-gates.sh [--static]" >&2
    return 64
  fi

  run_workflow_security_checks
  run_authoring_surface_checks
  run_sample_static_contract_checks
  run_doc_contract_checks
  run_authoring_policy_checks
  run_macro_operations_checks
  run_community_health_checks

  if [[ "$gate_mode" == "static" ]]; then
    echo "[principle-gates] Static checks passed (release-build and sample-runtime evidence is collected by Release Preflight CI, not locally)"
    return 0
  fi

  local compiler_identity
  compiler_identity="$(swift --version)"
  # swift --version can leave driver text without a newline on stderr.
  # Frame the stdout identity separately without merging the two streams.
  printf '\n[swift-test-inventory] compiler: %s\n' "${compiler_identity%%$'\n'*}"
  if [[ "$(uname -s)" == Darwin ]]; then
    printf '[swift-test-inventory] host-runtime: {"platform":"macOS","os":"%s"}\n' "$(sw_vers -productVersion)"
  fi
  echo "[principle-gates] Checking gate negative controls"
  run_gate_negative_controls
  run_release_build_checks
  run_sample_runtime_contract_checks
  echo "[principle-gates] All checks passed"
}

run_principle_gates() {
  run_with_principle_gate_cleanup run_principle_gates_impl "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  run_principle_gates "$@"
fi
