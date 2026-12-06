#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
root_dir="$(cd "$script_dir/.." && pwd)"
fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

mkdir -p "$fixture_root/docs/contracts" "$fixture_root/Tests/InnoFlowTests" "$fixture_root/scripts"
cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/"
cp "$root_dir/docs/contracts/runtime-test-inventory.json" "$fixture_root/docs/contracts/"
cp "$root_dir/docs/contracts/swift-test-inventory.json" "$fixture_root/docs/contracts/"
cp "$root_dir/docs/contracts/sample-test-inventory.json" "$fixture_root/docs/contracts/"
sample_package="Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage"
mkdir -p "$fixture_root/$sample_package/Tests"
cp "$root_dir/$sample_package/Package.swift" "$fixture_root/$sample_package/"
cp -R "$root_dir/$sample_package/Tests/InnoFlowSampleAppFeatureTests" "$fixture_root/$sample_package/Tests/"
cp "$root_dir/Package.swift" "$fixture_root/"
cp -R "$root_dir/Tests/"* "$fixture_root/Tests/"
cp "$root_dir/Tests/InnoFlowTests/CompileContractTests.swift" "$fixture_root/Tests/InnoFlowTests/"
cp "$root_dir/scripts/run-focused-platform-runtime-tests.sh" "$fixture_root/scripts/"
cp "$root_dir/scripts/run-release-preflight.sh" "$root_dir/scripts/run-release-preflight.rb" \
  "$root_dir/scripts/release-runtime-catalog.rb" "$fixture_root/scripts/"
cp "$root_dir/scripts/check-sample-swift63.sh" "$fixture_root/scripts/"
cp "$root_dir/scripts/check-doc-swift-syntax.rb" "$fixture_root/scripts/"
cp "$root_dir/scripts/check-doc-copyable-examples.rb" "$fixture_root/scripts/"
cp "$root_dir/scripts/report-doc-fence-review.rb" "$fixture_root/scripts/"

ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null

# Compiler-specific declarations must survive both source and focused inventories.
# Three newer-compiler declarations plus two common controls exercise exact counts.
python3 - "$fixture_root" <<'PY_CONDITIONAL'
import hashlib
import json
from pathlib import Path
import sys
root = Path(sys.argv[1])
full_path = root / "docs/contracts/swift-test-inventory.json"
runtime_path = root / "docs/contracts/runtime-test-inventory.json"
policy_path = root / "docs/contracts/release-evidence-policy.json"
full = json.loads(full_path.read_text())
runtime = json.loads(runtime_path.read_text())
policy = json.loads(policy_path.read_text())
relative = "Tests/InnoFlowCoreTests/IdentifiedArrayTests.swift"
source = root / relative
with source.open("a") as stream:
    stream.write("\nextension IdentifiedArrayTests {\n")
    for index in range(5):
        condition = ["#if compiler(>=6.4)"] if index < 3 else []
        name = "compilerInventoryFixture" + str(index)
        if condition:
            stream.write("#if compiler(>=6.4)\n")
        stream.write("@Test func " + name + "() {}\n")
        if condition:
            stream.write("#endif\n")
        identifier = "IdentifiedArrayTests/" + name + "()"
        full["tests"].append({"target": "InnoFlowCoreTests", "file": relative, "line": 1,
            "identifier": identifier, "displayName": name + "()", "attribute": "@Test",
            "conditionalContexts": condition})
        runtime["expectedTestIdentifiers"].append(identifier)
        if condition:
            runtime.setdefault("conditionalContextsByIdentifier", {})[identifier] = condition
    stream.write("}\n")
full["sourceFiles"][relative] = hashlib.sha256(source.read_bytes()).hexdigest()
full["tests"].sort(key=lambda test: (test["target"], test["identifier"]))
runtime["expectedTestIdentifiers"].sort()
full_path.write_text(json.dumps(full) + "\n")
runtime_path.write_text(json.dumps(runtime) + "\n")
for check in policy["checks"]:
    if check["id"] in ("swift-6.3-toolchain", "swift-6.4-toolchain", "full-principle"):
        increment = {"swift-6.3-toolchain": 2, "swift-6.4-toolchain": 5, "full-principle": 10}[check["id"]]
        for field in ("minimumTestCount", "maximumTestCount"):
            check[field] += increment
        check["swiftTestInventorySha256"] = hashlib.sha256(full_path.read_bytes()).hexdigest()
    if check["id"].startswith("runtime-"):
        check["testIdentifierInventorySha256"] = hashlib.sha256(runtime_path.read_bytes()).hexdigest()
policy_path.write_text(json.dumps(policy) + "\n")
PY_CONDITIONAL
ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null
cp "$fixture_root/docs/contracts/release-evidence-policy.json" "$fixture_root/conditional-policy.json"
cp "$fixture_root/docs/contracts/runtime-test-inventory.json" "$fixture_root/conditional-runtime.json"
for mode in old-compiler-overcount new-compiler-undercount full-principle-undercount missing-condition wrong-condition; do
  python3 - "$fixture_root" "$mode" <<'PY_MUTATION'
import hashlib
import json
from pathlib import Path
import sys
root, mode = Path(sys.argv[1]), sys.argv[2]
policy = json.loads((root / "conditional-policy.json").read_text())
runtime = json.loads((root / "conditional-runtime.json").read_text())
if mode.endswith("count"):
    check_id = {"old-compiler-overcount": "swift-6.3-toolchain", "new-compiler-undercount": "swift-6.4-toolchain", "full-principle-undercount": "full-principle"}[mode]
    check = next(check for check in policy["checks"] if check["id"] == check_id)
    for field in ("minimumTestCount", "maximumTestCount"):
        check[field] += 3 if mode.startswith("old") else -3
else:
    conditions = runtime["conditionalContextsByIdentifier"]
    key = next(iter(conditions))
    if mode == "missing-condition":
        del conditions[key]
    else:
        conditions[key] = ["#if compiler(>=6.3)"]
path = root / "docs/contracts/runtime-test-inventory.json"
path.write_text(json.dumps(runtime) + "\n")
for check in policy["checks"]:
    if check["id"].startswith("runtime-"):
        check["testIdentifierInventorySha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
(root / "docs/contracts/release-evidence-policy.json").write_text(json.dumps(policy) + "\n")
PY_MUTATION
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Conditional declaration mutation passed: $mode" >&2
    exit 1
  fi
done
cp "$root_dir/docs/contracts/"{release-evidence-policy,runtime-test-inventory,swift-test-inventory}.json "$fixture_root/docs/contracts/"
cp "$root_dir/Tests/InnoFlowCoreTests/IdentifiedArrayTests.swift" "$fixture_root/Tests/InnoFlowCoreTests/"

# The identity/cancellation regressions must remain in every platform run.
for suite in CollectionLifetimeConsistencyTests IdentifiedArrayTests ManualTestClockTests RuntimeConsistencyTests TestStoreDispatchConsistencyTests TestingLocationConsistencyTests PhaseExplorationConsistencyTests OwnedSynchronousEffectConsistencyTests; do
  ruby -rjson -e 'path, suite = ARGV; source = File.read(path); File.write(path, source.lines.reject { |line| line.include?("-only-testing:#{JSON.parse(File.read(File.join(File.dirname(path), "../docs/contracts/runtime-test-inventory.json"))).fetch("suiteTargets").fetch(suite)}/#{suite}") }.join)' \
    "$fixture_root/scripts/run-focused-platform-runtime-tests.sh" "$suite"
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Runtime suite omission passed: $suite" >&2
    exit 1
  fi
  cp "$root_dir/scripts/run-focused-platform-runtime-tests.sh" "$fixture_root/scripts/"
done

# Discovery must exclude host-only macro tests without narrowing runtime suite discovery.
for target in missing InnoFlowMacrosTests; do
  ruby -e 'path, target = ARGV; source = File.read(path); replacement = target == "missing" ? "" : "  -only-testing:#{target}\n"; File.write(path, source.sub("  -only-testing:InnoFlowTests\n", replacement))' \
    "$fixture_root/scripts/run-focused-platform-runtime-tests.sh" "$target"
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Invalid runtime discovery target passed: $target" >&2
    exit 1
  fi
  cp "$root_dir/scripts/run-focused-platform-runtime-tests.sh" "$fixture_root/scripts/"
done

# Extra or duplicate selections must not drift independently of the inventory.
for selection in UnreviewedTests IdentifiedArrayTests; do
  ruby -rjson -e 'path, suite = ARGV; source = File.read(path); File.write(path, source.sub("  test\n  -only-testing", "  test\n  -only-testing:InnoFlowTests/#{suite}\n  -only-testing"))' \
    "$fixture_root/scripts/run-focused-platform-runtime-tests.sh" "$selection"
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Unreviewed or duplicate runtime selection passed: $selection" >&2
    exit 1
  fi
  cp "$root_dir/scripts/run-focused-platform-runtime-tests.sh" "$fixture_root/scripts/"
done

expect_mutation_failure() {
  local name="$1" expression="$2"
  cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/release-evidence-policy.json"
  ruby -rjson -e "$expression" "$fixture_root/docs/contracts/release-evidence-policy.json"
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Policy mutation passed: $name" >&2
    exit 1
  fi
}

# Required status is pinned for every stage, not just the runtime matrix.
while IFS= read -r check_id; do
  export REQUIREMENT_MUTATION_ID="$check_id"
  expect_mutation_failure "changed-requirement-$check_id" \
    'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")==ENV.fetch("REQUIREMENT_MUTATION_ID") }; c["requirement"]=c.fetch("requirement")=="required" ? "optional" : "required"; File.write(p,JSON.generate(j)+"\n")'
done < <(ruby -rjson -e 'JSON.parse(File.read(ARGV[0])).fetch("checks").each { |c| puts c.fetch("id") }' \
  "$root_dir/docs/contracts/release-evidence-policy.json")
unset REQUIREMENT_MUTATION_ID
expect_mutation_failure invalid-requirement \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").first["requirement"]="advisory"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure deleted-legacy-definition \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").reject! { |c| c.fetch("id")=="runtime-ios-18.5" }; File.write(p,JSON.generate(j)+"\n")'

for check_id in swift-6.3-toolchain swift-6.4-toolchain full-principle sample-swift-6.3; do
  export COUNT_MUTATION_ID="$check_id"
  expect_mutation_failure "unreviewed-count-$check_id" \
    'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")==ENV.fetch("COUNT_MUTATION_ID") }; c["maximumTestCount"]+=1; File.write(p,JSON.generate(j)+"\n")'
done
unset COUNT_MUTATION_ID

expect_mutation_failure stale-maximum \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }; c["maximumTestCount"]=1; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure missing-test \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }; c.fetch("expectedTestNames").pop; c["minimumTestCount"]-=1; c["maximumTestCount"]-=1; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure substituted-test \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }; c.fetch("expectedTestNames")[0]="Phantom compile contract"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure partial-filter \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }; c.fetch("commandContract").fetch("exclusiveOptionValues")["--filter"]="CompileContractTests/exportedMacroFeaturesWorkAcrossTargetBoundaries"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure package-redirection \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }; c.fetch("commandContract").fetch("forbiddenArgumentPrefixes").delete("--package-path"); File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure full-principle-incorrect-run-count \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="full-principle" }; c["expectedTestRunCount"]=4; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure swift63-incorrect-run-count \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="swift-6.3-toolchain" }; c["expectedTestRunCount"]=2; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure swift64-incorrect-run-count \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="swift-6.4-toolchain" }; c["expectedTestRunCount"]=1; File.write(p,JSON.generate(j)+"\n")'
for sanitizer in tsan-focused asan-focused; do
  export SANITIZER_MUTATION_ID="$sanitizer"
  expect_mutation_failure "$sanitizer-incomplete-runs" \
    'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")==ENV.fetch("SANITIZER_MUTATION_ID") }; c["expectedTestRunCount"]=1; File.write(p,JSON.generate(j)+"\n")'
  expect_mutation_failure "$sanitizer-missing-test" \
    'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")==ENV.fetch("SANITIZER_MUTATION_ID") }; c["minimumTestCount"]-=1; c["maximumTestCount"]-=1; File.write(p,JSON.generate(j)+"\n")'
done
unset SANITIZER_MUTATION_ID

# The sanitizer selection is what `swift test --filter` selects: the filter
# searches type names and the source file name. Each control below must stop
# at the named diagnostic, not at an earlier unrelated check.
expect_mutation_diagnostic() {
  local name="$1" expression="$2" diagnostic="$3" output
  cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/release-evidence-policy.json"
  ruby -rjson -e "$expression" "$fixture_root/docs/contracts/release-evidence-policy.json"
  if output="$(ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" 2>&1)"; then
    echo "Policy mutation passed: $name" >&2
    exit 1
  fi
  if ! grep -Fq -- "$diagnostic" <<<"$output"; then
    echo "Policy mutation $name stopped at another check: $output" >&2
    exit 1
  fi
}
sanitizer_policy_mutation() {
  printf '%s' 'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").each { |c| next unless '"$1"'.include?(c.fetch("id")); '"$2"' }; File.write(p,JSON.generate(j)+"\n")'
}
both_sanitizers='%w[tsan-focused asan-focused]'
sanitizer_filter='c.fetch("commandContract").fetch("exclusiveOptionValues")["--filter"]'
# 53 declarations match by type name; the ten that match only through
# EffectRunSchedulerTests.swift are selected as well.
expect_mutation_diagnostic sanitizer-type-name-only-count \
  "$(sanitizer_policy_mutation "$both_sanitizers" 'c["minimumTestCount"]=53; c["maximumTestCount"]=53')" \
  'tests its filter selects across'
expect_mutation_diagnostic sanitizer-widened-filter \
  "$(sanitizer_policy_mutation "$both_sanitizers" "$sanitizer_filter"' += "|ManualTestClockTests"')" \
  'sanitizer filter selects unreviewed suites'
expect_mutation_diagnostic sanitizer-pattern-filter \
  "$(sanitizer_policy_mutation "$both_sanitizers" "$sanitizer_filter"' = "EffectRunScheduler.*|FlowScopeTests|DispatchDiagnosticsTests|OutputCasePathTests"')" \
  'alternation of distinct identifiers'
expect_mutation_diagnostic sanitizer-dead-alternative \
  "$(sanitizer_policy_mutation "$both_sanitizers" "$sanitizer_filter"' += "|PhantomSanitizerSuite"')" \
  'selects no declaration'
expect_mutation_diagnostic sanitizer-divergent-filter \
  "$(sanitizer_policy_mutation '%w[asan-focused]' "$sanitizer_filter"' = "FlowScopeTests"')" \
  'sanitizer checks must share one reviewed filter'
expect_mutation_diagnostic sanitizer-missing-suite-name \
  "$(sanitizer_policy_mutation "$both_sanitizers" 'c.fetch("expectedResultSuites").delete("Effect run admission after cancellation")')" \
  'suite contract differs from the reviewed selection'
expect_mutation_diagnostic sanitizer-skip-allowed \
  "$(sanitizer_policy_mutation '%w[tsan-focused]' 'c.fetch("commandContract").fetch("forbiddenArgumentPrefixes").delete("--skip")')" \
  'tsan-focused command contract changed'
# A receipt transcodes the output from bytes, so a required name outside
# ASCII could never be matched.
expect_mutation_diagnostic non-ascii-required-suite \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").find { |x| x.fetch("id")=="swift-6.3-toolchain" }.fetch("expectedResultSuites") << "Dispatch diagnostics \u2713"; File.write(p,JSON.generate(j)+"\n")' \
  'swift-6.3-toolchain requires a name outside ASCII'
expect_mutation_diagnostic non-ascii-required-test \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").find { |x| x.fetch("id")=="external-macro-consumer" }.fetch("expectedTestNames")[0] = "\uD14C\uC2A4\uD2B8"; File.write(p,JSON.generate(j)+"\n")' \
  'external-macro-consumer requires a name outside ASCII'
cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/"

# The cataloged command must run the filter the selection was resolved from.
ruby -e 'path = ARGV.fetch(0); source = File.read(path)
  changed = source.sub("EffectRunSchedulerTests|FlowScopeTests|", "FlowScopeTests|")
  abort "sanitizer catalog fixture did not change" if changed == source
  File.write(path, changed)' "$fixture_root/scripts/run-release-preflight.rb"
if catalog_output="$(ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" 2>&1)"; then
  echo "Sanitizer catalog with another filter passed" >&2
  exit 1
fi
if ! grep -Fq -- 'catalog command does not run the reviewed filter' <<<"$catalog_output"; then
  echo "Sanitizer catalog mutation stopped at another check: $catalog_output" >&2
  exit 1
fi
cp "$root_dir/scripts/run-release-preflight.rb" "$fixture_root/scripts/"

# A suite added to a file the filter names joins the sanitizer selection even
# though its type name does not match. Re-pinning the inventory and the host
# counts cannot hide it. The same suite in a file the filter does not name
# leaves the selection alone, so the checker still passes.
add_reviewed_host_suite() {
  python3 - "$fixture_root" "$1" <<'PY_SANITIZER'
import hashlib
import json
from pathlib import Path
import sys
root, relative = Path(sys.argv[1]), sys.argv[2]
full_path = root / "docs/contracts/swift-test-inventory.json"
policy_path = root / "docs/contracts/release-evidence-policy.json"
full = json.loads(full_path.read_text())
policy = json.loads(policy_path.read_text())
full["tests"].append({"target": "InnoFlowTestingTests", "file": relative, "line": 1,
    "identifier": "SanitizerSelectionFixtureTests/joinsThroughItsFileName()",
    "displayName": "joinsThroughItsFileName()", "attribute": "@Test", "conditionalContexts": []})
full["tests"].sort(key=lambda test: (test["target"], test["identifier"]))
full_path.write_text(json.dumps(full) + "\n")
for check in policy["checks"]:
    increment = {"swift-6.3-toolchain": 1, "swift-6.4-toolchain": 1, "full-principle": 2}.get(check["id"])
    if increment:
        for field in ("minimumTestCount", "maximumTestCount"):
            check[field] += increment
        check["swiftTestInventorySha256"] = hashlib.sha256(full_path.read_bytes()).hexdigest()
policy_path.write_text(json.dumps(policy) + "\n")
PY_SANITIZER
}
add_reviewed_host_suite Tests/InnoFlowTestingTests/EffectRunSchedulerTests.swift
if selection_output="$(ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" 2>&1)"; then
  echo "Suite added to a sanitizer-filtered file passed" >&2
  exit 1
fi
if ! grep -Fq -- 'sanitizer filter selects unreviewed suites unexpected=["InnoFlowTestingTests.SanitizerSelectionFixtureTests"]' <<<"$selection_output"; then
  echo "Suite added to a sanitizer-filtered file stopped at another check: $selection_output" >&2
  exit 1
fi
cp "$root_dir/docs/contracts/"{release-evidence-policy,swift-test-inventory}.json "$fixture_root/docs/contracts/"
add_reviewed_host_suite Tests/InnoFlowTestingTests/ManualTestClockTests.swift
ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null
cp "$root_dir/docs/contracts/"{release-evidence-policy,swift-test-inventory}.json "$fixture_root/docs/contracts/"
expect_mutation_failure sdk-direct-build \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="sdk-macos" }; c.fetch("commandContract")["executable"]="xcodebuild"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure sdk-unstructured-result \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("profiles").fetch("build")["resultFormat"]="command-exit"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure retired-product-check \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks") << {"id"=>"mulbyul-returned","stage"=>"local-preflight"}; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure migration-command-bypass \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="migration-consumer" }; c.fetch("commandContract")["executable"]="true"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure sample-swift63-count-bypass \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="sample-swift-6.3" }; c["minimumTestCount"]=1; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure doc-syntax-bypass \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="doc-swift-syntax" }; c.fetch("commandContract")["executable"]="true"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure doc-copyable-bypass \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="doc-copyable-examples" }; c.fetch("commandContract")["executable"]="true"; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure incomplete-doc-review \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="doc-fence-review" }; c.fetch("commandContract")["exactArguments"]=[]; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure sample-sdk-bypass \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="sample-sdk-tvos" }; c.fetch("commandContract")["requiredArguments"].delete("--sample"); File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure unpinned-runtime-inventory \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); c=j.fetch("checks").find { |x| x.fetch("id")=="runtime-ios-18.5" }; c.delete("testIdentifierInventorySha256"); File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure broad-expected-failures \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("profiles").fetch("tests")["allowsExpectedFailures"]=true; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure broad-runtime-warnings \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").find { |x| x.fetch("id")=="runtime-ios-18.5" }["allowsRuntimeWarnings"]=true; File.write(p,JSON.generate(j)+"\n")'
expect_mutation_failure inline-diagnostic-override \
  'p=ARGV.fetch(0); j=JSON.parse(File.read(p)); j.fetch("checks").find { |x| x.fetch("id")=="runtime-ios-18.5" }["expectedFailureTestIdentifiers"]=[]; File.write(p,JSON.generate(j)+"\n")'

cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/"
printf '\n// stale source mutation\n' >>"$fixture_root/Tests/InnoFlowTests/CompileContractTests.swift"
if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
  echo "Stale Swift test source inventory passed" >&2
  exit 1
fi
cp "$root_dir/Tests/InnoFlowTests/CompileContractTests.swift" "$fixture_root/Tests/InnoFlowTests/"
printf 'import Testing\n@Test func unreviewedAddition() {}\n' >"$fixture_root/Tests/InnoFlowTests/UnreviewedAddition.swift"
if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
  echo "Unreviewed added Swift test source passed" >&2
  exit 1
fi
rm "$fixture_root/Tests/InnoFlowTests/UnreviewedAddition.swift"
ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null

# A freshly re-pinned partial focused list still cannot hide a source test.
ruby -rjson -rdigest -e '
  inventory_path, policy_path = ARGV
  inventory = JSON.parse(File.read(inventory_path))
  inventory.fetch("expectedTestIdentifiers").shift
  File.write(inventory_path, JSON.generate(inventory) + "\n")
  policy = JSON.parse(File.read(policy_path))
  policy.fetch("checks").each do |check|
    check["testIdentifierInventorySha256"] = Digest::SHA256.file(inventory_path).hexdigest if check.fetch("id").start_with?("runtime-")
  end
  File.write(policy_path, JSON.generate(policy) + "\n")
' "$fixture_root/docs/contracts/runtime-test-inventory.json" "$fixture_root/docs/contracts/release-evidence-policy.json"
if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
  echo "Re-pinned partial focused source inventory passed" >&2
  exit 1
fi
cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/"
cp "$root_dir/docs/contracts/runtime-test-inventory.json" "$fixture_root/docs/contracts/"

# Re-pinning a malformed or expanded diagnostic list cannot authorize it.
for mode in missing extra substituted duplicate unsorted absent; do
  ruby -rjson -rdigest -e '
    inventory_path, policy_path, mode = ARGV
    inventory = JSON.parse(File.read(inventory_path))
    diagnostics = inventory.fetch("expectedFailureTestIdentifiers")
    case mode
    when "missing" then diagnostics.pop
    when "extra" then diagnostics << inventory.fetch("expectedTestIdentifiers").first; diagnostics.sort!
    when "substituted" then diagnostics[0] = inventory.fetch("expectedTestIdentifiers").first; diagnostics.sort!
    when "duplicate" then diagnostics << diagnostics.last
    when "unsorted" then diagnostics.reverse!
    when "absent" then inventory.delete("expectedFailureTestIdentifiers")
    end
    File.write(inventory_path, JSON.generate(inventory) + "\n")
    policy = JSON.parse(File.read(policy_path))
    policy.fetch("checks").each do |check|
      check["testIdentifierInventorySha256"] = Digest::SHA256.file(inventory_path).hexdigest if check.fetch("id").start_with?("runtime-")
    end
    File.write(policy_path, JSON.generate(policy) + "\n")
  ' "$fixture_root/docs/contracts/runtime-test-inventory.json" "$fixture_root/docs/contracts/release-evidence-policy.json" "$mode"
  if ruby "$script_dir/check-release-evidence-policy.rb" "$fixture_root" >/dev/null 2>&1; then
    echo "Re-pinned unreviewed diagnostic inventory passed: $mode" >&2
    exit 1
  fi
  cp "$root_dir/docs/contracts/release-evidence-policy.json" "$fixture_root/docs/contracts/"
  cp "$root_dir/docs/contracts/runtime-test-inventory.json" "$fixture_root/docs/contracts/"
done

command_repository="$fixture_root/command-repository"
command_snapshot="$fixture_root/command-candidate.json"
mkdir -p "$command_repository/docs/contracts" "$command_repository/Tests/InnoFlowTests"
cp "$root_dir/docs/contracts/release-evidence-policy.json" "$command_repository/docs/contracts/"
cp "$root_dir/docs/contracts/runtime-test-inventory.json" "$command_repository/docs/contracts/"
cp "$root_dir/Tests/InnoFlowTests/CompileContractTests.swift" "$command_repository/Tests/InnoFlowTests/"
git -C "$command_repository" init -q
git -C "$command_repository" config user.name selftest
git -C "$command_repository" config user.email selftest@example.invalid
git -C "$command_repository" add docs Tests
git -C "$command_repository" commit -qm candidate
"$script_dir/release-candidate-snapshot.rb" \
  --repository "innoflow=$command_repository" \
  --policy "$command_repository/docs/contracts/release-evidence-policy.json" >"$command_snapshot"
command_candidate="$(ruby -rjson -e 'puts JSON.parse(File.read(ARGV.fetch(0))).fetch("aggregateDigest")' "$command_snapshot")"

validate_external_macro_command() {
  "$script_dir/release-evidence-tool.rb" validate-command \
    --policy "$command_repository/docs/contracts/release-evidence-policy.json" \
    --check-id external-macro-consumer \
    --candidate "$command_candidate" \
    --candidate-snapshot "$command_snapshot" \
    --component-label innoflow -- "$@"
}

validate_external_macro_command swift test --filter CompileContractTests >/dev/null
if validate_external_macro_command swift test --filter CompileContractTests \
  --package-path "$fixture_root/foreign-package" >/dev/null 2>&1; then
  echo "Package redirection command passed: split option" >&2
  exit 1
fi
if validate_external_macro_command swift test --filter CompileContractTests \
  "--package-path=$fixture_root/foreign-package" >/dev/null 2>&1; then
  echo "Package redirection command passed: joined option" >&2
  exit 1
fi

validate_sdk_command() {
  "$script_dir/release-evidence-tool.rb" validate-command \
    --policy "$command_repository/docs/contracts/release-evidence-policy.json" \
    --check-id sdk-macos \
    --candidate "$command_candidate" \
    --candidate-snapshot "$command_snapshot" \
    --component-label innoflow -- "$@"
}

sdk_command=(scripts/run-sdk-platform-build.sh --platform macOS --derived-data "$fixture_root/Derived" --result-bundle "$fixture_root/build.xcresult")
validate_sdk_command "${sdk_command[@]}" >/dev/null
if validate_sdk_command scripts/run-sdk-platform-build.sh --platform iOS --derived-data "$fixture_root/Derived" --result-bundle "$fixture_root/build.xcresult" >/dev/null 2>&1; then
  echo "Wrong SDK platform command passed" >&2
  exit 1
fi
for bypass in -version -list -showBuildSettings; do
  if validate_sdk_command "${sdk_command[@]}" "$bypass" >/dev/null 2>&1; then
    echo "Non-build SDK command passed: $bypass" >&2
    exit 1
  fi
done
if validate_sdk_command scripts/run-sdk-platform-build.sh --platform macOS --derived-data "$fixture_root/Derived" >/dev/null 2>&1; then
  echo "SDK command without result bundle passed" >&2
  exit 1
fi
if validate_sdk_command "${sdk_command[@]}" --project "$fixture_root/Foreign.xcodeproj" >/dev/null 2>&1; then
  echo "Project redirection command passed" >&2
  exit 1
fi

validate_sample_sdk_command() {
  "$script_dir/release-evidence-tool.rb" validate-command \
    --policy "$command_repository/docs/contracts/release-evidence-policy.json" \
    --check-id sample-sdk-tvos \
    --candidate "$command_candidate" \
    --candidate-snapshot "$command_snapshot" \
    --component-label innoflow -- "$@"
}
sample_sdk_command=(scripts/run-sdk-platform-build.sh --sample --platform tvOS --derived-data "$fixture_root/SampleDerived" --result-bundle "$fixture_root/sample.xcresult")
validate_sample_sdk_command "${sample_sdk_command[@]}" >/dev/null
if validate_sample_sdk_command scripts/run-sdk-platform-build.sh --platform tvOS --derived-data "$fixture_root/SampleDerived" --result-bundle "$fixture_root/sample.xcresult" >/dev/null 2>&1; then
  echo "Sample SDK command without sample mode passed" >&2
  exit 1
fi
if validate_sample_sdk_command "${sample_sdk_command[@]}" --workspace "$fixture_root/Foreign.xcworkspace" >/dev/null 2>&1; then
  echo "Sample SDK workspace redirection passed" >&2
  exit 1
fi

validate_runtime_command() {
  "$script_dir/release-evidence-tool.rb" validate-command \
    --policy "$command_repository/docs/contracts/release-evidence-policy.json" \
    --check-id runtime-ios-18.5 \
    --candidate "$command_candidate" \
    --candidate-snapshot "$command_snapshot" \
    --component-label innoflow -- "$@"
}
runtime_command=(scripts/run-focused-platform-runtime-tests.sh --destination 'platform=iOS Simulator,OS=18.5,name=iPhone 16' --derived-data "$fixture_root/Derived" --result-bundle "$fixture_root/runtime.xcresult")
validate_runtime_command "${runtime_command[@]}" >/dev/null
if validate_runtime_command "${runtime_command[@]}" --package-root "$fixture_root/foreign-package" >/dev/null 2>&1; then
  echo "Runtime command accepted a foreign package root" >&2
  exit 1
fi

validate_swift_command() {
  "$script_dir/release-evidence-tool.rb" validate-command \
    --policy "$command_repository/docs/contracts/release-evidence-policy.json" \
    --check-id swift-6.4-toolchain \
    --candidate "$command_candidate" \
    --candidate-snapshot "$command_snapshot" \
    --component-label innoflow -- "$@"
}
swift_command=(scripts/run-swift-toolchain-evidence.sh --expected-prefix 6.4 -- swift test --jobs 1 --no-parallel -Xswiftc -warnings-as-errors)
validate_swift_command "${swift_command[@]}" >/dev/null
if validate_swift_command scripts/run-swift-toolchain-evidence.sh --expected-prefix 6.4 -- swift test >/dev/null 2>&1; then
  echo "Swift command without deterministic flags passed" >&2
  exit 1
fi

echo "[check-release-evidence-policy-selftest] All checks passed"
