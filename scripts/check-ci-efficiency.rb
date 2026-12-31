#!/usr/bin/env ruby
# frozen_string_literal: true

require "yaml"

def check(condition, message)
  abort "[ci-efficiency] #{message}" unless condition
end

root = ARGV.fetch(0, File.expand_path("..", __dir__))
workflow_dir = File.join(root, ".github", "workflows")
load_yaml = ->(path) { YAML.safe_load(File.read(path), aliases: false) }
ci = load_yaml.call(File.join(workflow_dir, "ci.yml"))
ci_trigger = ci["on"] || ci[true]
check(Array(ci_trigger.dig("pull_request", "types")).sort == %w[opened synchronize reopened labeled unlabeled edited].sort,
  "CI must replan current changes and opt-in labels for every supported PR transition")
%w[push pull_request].each do |event|
  check((ci_trigger.fetch(event).keys & %w[paths paths-ignore]).empty?,
    "#{event}: required CI cannot disappear behind path filters")
end
check(ci_trigger.key?("workflow_dispatch") && ci_trigger.dig("merge_group", "types") == ["checks_requested"],
  "manual recovery and merge queues must produce full CI")
metadata_only = "(github.event_name == 'pull_request' && (((github.event.action == 'labeled' || github.event.action == 'unlabeled') && github.event.label.name && github.event.label.name != 'release-validation' && github.event.label.name != 'run-asan') || (github.event.action == 'edited' && !github.event.changes.base)))"
check(ci.dig("concurrency", "cancel-in-progress") == "${{ !#{metadata_only} }}",
  "Code/validation events must cancel superseded runs; metadata must wait")
check(ci.dig("concurrency", "group").to_s.include?("github.event.pull_request.number") && ci.dig("concurrency", "group").to_s.include?("'metadata'"),
  "CI concurrency must be scoped to a pull request or ref")

jobs = ci.fetch("jobs")
required_job_names = %w[
  ci-plan policy docs-required documentation coverage lint tests release-tests api-compatibility thread-sanitizer
  sample-tests package-builds focused-runtime-tests principle-gates
  sample-package-builds sample-build address-sanitizer sample-ui-tests swift-syntax-compatibility
]
check((jobs.keys - ["ci-required"]).sort == required_job_names.sort,
  "CI Required inventory must classify every non-aggregate CI job")
# Native jobs share no generated artifacts. Run them independently after the
# exact plan; CI Required still rejects every selected failure/cancellation.
prior_dependencies = %w[
  documentation coverage lint tests release-tests api-compatibility thread-sanitizer
  sample-tests package-builds focused-runtime-tests principle-gates sample-package-builds
  sample-build address-sanitizer sample-ui-tests swift-syntax-compatibility
].to_h { |name| [name, []] }
# The jobs main may skip with a verified exact-tree proof
# (REUSED_JOBS in scripts/main-ci-reuse-policy.py). Every other job reads the
# logical plan, which a proof never changes.
reusable = %w[
  tests release-tests thread-sanitizer address-sanitizer package-builds swift-syntax-compatibility
  sample-tests sample-package-builds sample-build sample-ui-tests focused-runtime-tests
]
prior_dependencies.each do |name, prior|
  job = jobs.fetch(name)
  check(Array(job["needs"]).sort == (["ci-plan"] + prior).sort,
    "#{name}: independent job must depend only on CI Plan")
  expected_condition = reusable.include?(name) ? "needs.ci-plan.outputs.#{name} == 'true'" : "fromJSON(needs.ci-plan.outputs.plan).jobs.#{name}"
  check(job["if"] == expected_condition,
    "#{name}: selection must use exactly its fail-closed planned boolean")
end
jobs.each do |name, job|
  check(!job.key?("continue-on-error"), "#{name}: job cannot ignore failures")
  check(Array(job["steps"]).none? { |step| step.key?("continue-on-error") },
    "#{name}: steps cannot ignore failures")
end

plan = jobs.fetch("ci-plan")
check(plan["name"] == "CI Plan" && plan["if"] == "${{ !#{metadata_only} }}" && !plan.key?("needs"),
  "CI Plan must run independently for validation events")
check(plan.dig("outputs", "plan") == '${{ steps.plan.outputs.plan }}', "CI Plan output must come from the planner")
plan_step = plan.fetch("steps").find { |step| step["id"] == "plan" }
check(plan_step && !plan_step.key?("if") &&
  plan_step["run"] == 'python3 -B scripts/ci-policy.py plan --event "$GITHUB_EVENT_PATH" --output .build/ci-plan.json',
  "CI Plan must execute exact changed-path planning unconditionally")
check(plan.dig("outputs", "post_merge") == "${{ github.ref == 'refs/heads/main' && (github.event_name == 'push' || (github.event_name == 'workflow_dispatch' && inputs.dependabot_merge_pr != '')) }}",
  "Pages artifact eligibility must be limited to successful main push/recovery plans")
check(jobs.dig("documentation", "with", "publish_pages") == "${{ needs.ci-plan.outputs.post_merge == 'true' }}",
  "documentation publication eligibility must come from the successful CI Plan")
check(plan.dig("permissions") == {"contents" => "read", "pull-requests" => "read", "actions" => "read", "checks" => "read"},
  "Reuse planning must remain read-only")
check(plan.dig("outputs", "reuse-proof") == '${{ steps.reuse.outputs.proof }}' &&
  plan_step.dig("env", "CI_REUSE") == '${{ steps.reuse.outputs.proof }}', "Plan must bind its admitted proof")
reuse_step = plan.fetch("steps").find { |step| step["id"] == "reuse" }
check(reuse_step && !reuse_step.key?("if") && reuse_step["run"] == 'python3 -B scripts/main-ci-reuse-policy.py --event "$GITHUB_EVENT_PATH"',
  "Reuse admission must be unconditional and metadata-only")
reusable.each do |name|
  check(plan.dig("outputs", name) == "${{ steps.plan.outputs.#{name} }}", "#{name}: exact physical planner output missing")
end
check(jobs.dig("ci-required", "permissions") == {"contents" => "read", "actions" => "read", "checks" => "read", "pull-requests" => "read"},
  "Final proof revalidation must remain read-only")
checkout = plan.fetch("steps").find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
check(checkout && checkout.dig("with", "fetch-depth") == 0 && checkout.dig("with", "persist-credentials") == false,
  "CI Plan must fetch exact diff history without persisting credentials")

policy = jobs.fetch("policy")
check(Array(policy["needs"]) == ["ci-plan"] && !policy.key?("if"), "policy contracts must run for every valid plan")
policy_runs = policy.fetch("steps").filter_map { |step| step["run"] }.join("\n")
["python3 -B -m unittest discover -s scripts/tests -p 'test_*.py'", "python3 -B scripts/check-public-operations.py",
 "python3 -B scripts/check-ci-workflows.py", "scripts/check-workflow-action-pins.sh", "scripts/check-workflow-job-timeouts.sh",
 "ruby scripts/check-workflow-shell-checks.rb", "ruby scripts/check-workflow-shell-checks-selftest.rb",
 "scripts/check-macro-operations.sh", "scripts/check-community-health.sh"].each do |command|
  check(policy_runs.lines.map(&:strip).include?(command), "policy must run #{command}")
end

%w[api-compatibility principle-gates].each do |name|
  baseline_checkout = jobs.fetch(name).fetch("steps").find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
  check(baseline_checkout && baseline_checkout.dig("with", "fetch-depth") == 0 &&
    baseline_checkout.dig("with", "persist-credentials") == false,
    "#{name}: API baseline checks require full tag history without persisted credentials")
end
api_runs = jobs.fetch("api-compatibility").fetch("steps").filter_map { |step| step["run"] }
check(api_runs.include?('"$GITHUB_WORKSPACE/scripts/check-migration-consumer.sh"'),
  "CI must run the exact 5.1.1 to 6.0 external migration consumer")
principle_runs = jobs.fetch("principle-gates").fetch("steps").filter_map { |step| step["run"] }
check(principle_runs.any? { |run| run.include?("principle-gates.sh\" --static") },
  "CI principle gates must use static mode without repeating the full runtime suites")
check(principle_runs.include?('"$GITHUB_WORKSPACE/scripts/principle-gates-selftest.sh"'),
  "CI must retain gate negative controls")
check(principle_runs.include?('"$GITHUB_WORKSPACE/scripts/check-independent-consumers.sh"'),
  "CI principle gates must execute the independent public API and AST migration consumers")
check(jobs.fetch("principle-gates").fetch("steps").any? { |step|
  step["run"] == '"$GITHUB_WORKSPACE/scripts/check-independent-consumers.sh"' &&
    !step.key?("if") && !step.key?("continue-on-error")
}, "CI independent consumers cannot be conditional or ignore failures")
compatibility_steps = jobs.fetch("swift-syntax-compatibility").fetch("steps")
selective_run = <<~'BASH'
  set -euo pipefail
  python3 -B scripts/ci-test-targets.py verify
  # Regular fixture modules must also compile without product testability.
  swift build --configuration release --jobs 1 -Xswiftc -warnings-as-errors
  selected="$RUNNER_TEMP/innoflow-inspector-${{ matrix.swift }}"
  python3 -B scripts/ci-test-targets.py prepare \
    --targets InnoFlowInspectorTests --destination "$selected"
  swift test --package-path "$selected" --jobs 1 --no-parallel \
    -Xswiftc -warnings-as-errors
BASH
selective_steps = compatibility_steps.select { |step| step["name"] == "Verify selective test package on the audited compiler" }
check(selective_steps.length == 1 && selective_steps.first["run"] == selective_run &&
  !selective_steps.first.key?("if") && !selective_steps.first.key?("continue-on-error"),
  "Compatibility must verify the actual graph, plain Release build and fresh selective tests unconditionally")
check(compatibility_steps.any? { |step|
  step["run"] == '"$GITHUB_WORKSPACE/Tools/innoflow-migrate/scripts/check.sh"' &&
    step["env"] == {"INNOFLOW_MIGRATE_SWIFT_SYNTAX_VERSION" => '${{ matrix.syntax }}'} &&
    !step.key?("if") && !step.key?("continue-on-error")
}, "SwiftSyntax compatibility must exercise the AST migration consumer on its exact matrix line")
check(jobs.fetch("release-tests").fetch("steps").any? { |step| step["run"] == '"$GITHUB_WORKSPACE/scripts/check-release-configuration.sh"' },
  "Release tests must execute the Release-only configuration gate")

# Release Preflight accepts the host suite only through the release evidence
# output parser and the swift-6.3-toolchain policy entry. The Debug job applies
# both to the output of the suite it just ran, so a suite the policy or the
# parser does not fit fails in the pull request. Comments may change; the
# capture, the entry, the mode and the order may not.
commands = ->(step) { step["run"].to_s.lines.reject { |line| line.strip.start_with?("#") }.join }
host_suite_capture = <<~'BASH'
  set -eo pipefail
  host_suite_output="$RUNNER_TEMP/ci-host-suite-output.log"
  if [[ '${{ steps.test-selection.outputs.mode }}' == 'full' ]]; then
    swift test \
      --package-path "$GITHUB_WORKSPACE" \
      --jobs 1 \
      --no-parallel \
      -Xswiftc -warnings-as-errors 2>&1 | tee "$host_suite_output"
  else
    python3 -B scripts/ci-test-targets.py run 2>&1 | tee "$host_suite_output"
  fi
BASH
host_suite_evidence = <<~'BASH'
  set -euo pipefail
  ruby scripts/check-swift-test-evidence-output.rb \
    --check-id swift-6.3-toolchain \
    --selection '${{ steps.test-selection.outputs.mode }}' \
    --compiler-identity "$(swift --version 2>&1)" \
    --log "$RUNNER_TEMP/ci-host-suite-output.log"
BASH
test_steps = jobs.fetch("tests").fetch("steps")
test_step_names = test_steps.map { |step| step["name"] }
host_suite_order = [
  "Select dependency-complete package tests",
  "Run package tests including output lifetime and composition contracts",
  "Check host suite output with the release evidence parser (CI diagnostic, not release evidence)",
  "Require complete package suite for main reuse",
]
check(host_suite_order.all? { |name| test_step_names.count(name) == 1 } &&
  host_suite_order.map { |name| test_step_names.index(name) }.each_cons(2).all? { |first, second| first < second },
  "Debug tests must select, run, check the captured output and only then admit main reuse")
host_suite_run, host_suite_check = host_suite_order[1, 2].map { |name| test_steps.find { |step| step["name"] == name } }
check(commands.call(host_suite_run) == host_suite_capture && (host_suite_run.keys - %w[name env run]).empty? &&
  host_suite_run["env"] == {"CI_PLAN" => '${{ needs.ci-plan.outputs.plan }}'},
  "Debug tests must capture the merged output of the complete or selected host suite")
check(commands.call(host_suite_check) == host_suite_evidence && (host_suite_check.keys - %w[name run]).empty?,
  "Debug tests must apply the release evidence parser to the captured host suite output unconditionally")
{
  "package-builds" => %w[macOS iOS tvOS watchOS visionOS],
  "focused-runtime-tests" => %w[iOS tvOS watchOS visionOS],
  "sample-package-builds" => %w[tvOS watchOS visionOS],
}.each do |name, platforms|
  check(jobs.dig(name, "strategy", "matrix", "platform") == platforms && jobs.dig(name, "strategy", "fail-fast") == false,
    "#{name}: original complete platform matrix must be preserved")
end

asan = load_yaml.call(File.join(workflow_dir, "asan.yml"))
asan_trigger = asan["on"] || asan[true]
check(asan_trigger.keys == ["workflow_dispatch"],
  "standalone ASan is manual-only; planned CI owns source, bot and run-asan label checks")

# Swift 6.2, the minimum compiler, has an advisory lane. A pull_request trigger
# would make it required for Dependabot, whose merge policy needs every check on
# the head to succeed. Advisory is not ignored: a failing lane must show as red.
minimum = load_yaml.call(File.join(workflow_dir, "swift-6-2.yml"))
minimum_trigger = minimum["on"] || minimum[true]
check(minimum_trigger.keys.sort == %w[push workflow_dispatch] &&
  minimum_trigger.dig("push", "branches") == ["main", "**swift-6.2-**"] &&
  (%w[Sources/** Tests/** Package.swift Package.resolved Examples/InnoFlowSampleApp/**] -
    Array(minimum_trigger.dig("push", "paths"))).empty?,
  "Swift 6.2 lane must follow source and sample changes on main and stay off pull requests")
minimum_job = minimum.fetch("jobs").fetch("core-package")
minimum_steps = minimum_job.fetch("steps")
check(minimum.fetch("jobs").length == 1 && minimum["permissions"] == {"contents" => "read"} &&
  !minimum_job.key?("if") && !minimum_job.key?("continue-on-error") &&
  minimum_steps.none? { |step| step.key?("if") || step.key?("continue-on-error") },
  "Swift 6.2 lane must report every failure")
check(minimum_job["runs-on"] == "macos-15" &&
  minimum_job["env"] == {"DEVELOPER_DIR" => "/Applications/Xcode_26.3.app/Contents/Developer"} &&
  minimum_steps.any? { |step| step["name"] == "Verify pinned minimum toolchain" &&
    step["run"].include?('$2 == "26.3"') && step["run"].include?('== "6.2"') },
  "Swift 6.2 lane must verify its exact toolchain")
check(minimum_steps.last(4).map { |step| step["run"] } == [
  "swift build --build-tests --jobs 1 -Xswiftc -warnings-as-errors",
  "swift test --skip-build --no-parallel -Xswiftc -warnings-as-errors",
  "swift build --configuration release --jobs 1 -Xswiftc -warnings-as-errors",
  "swift test --package-path Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage " \
    "--disable-automatic-resolution --jobs 1 --no-parallel -Xswiftc -warnings-as-errors",
], "Swift 6.2 lane must build and run the complete core and sample package tests and build Release")

# A hosted runner that never takes a queued job leaves it cancelled with
# GitHub's capacity annotation. ci-capacity-rerun.yml reruns such jobs of the
# newest CI and Swift 6.2 runs a bounded number of times, and a release run's
# completion only wakes it for reruns it deferred: it never reruns a release
# run. It follows the workflows by their names, so a renamed one must be
# renamed there too. Every workflow with a job off the Ubuntu runners is
# covered, a release workflow, or reviewed here as outside the rerun: manual
# or tag-only (asan, runtime-provisioning-probe, docs on a tag), called by
# ci.yml, whose run is the one rerun (coverage, docs), or a non-blocking
# measurement (benchmark-trend, contract-fixture-measurement). A new one
# needs that decision.
rerun = load_yaml.call(File.join(workflow_dir, "ci-capacity-rerun.yml"))
rerun_trigger = rerun["on"] || rerun[true]
rerun_covered = %w[ci.yml swift-6-2.yml]
rerun_releases = %w[release-preflight.yml release-evidence.yml cd.yml]
rerun_outside = %w[asan.yml benchmark-trend.yml contract-fixture-measurement.yml coverage.yml docs.yml runtime-provisioning-probe.yml]
followed_names = (rerun_covered + rerun_releases).map { |file| load_yaml.call(File.join(workflow_dir, file)).fetch("name") }
check(rerun_trigger.keys.sort == %w[schedule workflow_dispatch workflow_run] &&
  rerun_trigger["workflow_run"] == {"workflows" => followed_names, "types" => ["completed"]},
  "capacity rerun must wake for every completed covered or release run, under the workflows' current names")
followed_paths = rerun.fetch("jobs").fetch("capacity-rerun")["if"].to_s.scan(/github\.event\.workflow_run\.path == '([^']+)'/).flatten
check(followed_paths == (rerun_covered + rerun_releases).map { |file| ".github/workflows/#{file}" },
  "capacity rerun must admit exactly the covered and release workflows by their files")
off_ubuntu = Dir.glob(File.join(workflow_dir, "*.yml")).map { |path| File.basename(path) }.sort.select do |file|
  load_yaml.call(File.join(workflow_dir, file)).fetch("jobs", {}).values.any? do |job|
    job.key?("runs-on") && Array(job["runs-on"]).any? { |label| !label.to_s.start_with?("ubuntu-") }
  end
end
check(off_ubuntu == (rerun_covered + rerun_releases + rerun_outside).sort,
  "every workflow with a macOS job must be rerun after a capacity loss, be a release workflow, or be reviewed as outside the rerun")

# Both existing protected contexts run for validation events. A skipped selected job
# is an error, never a successful no-op, including reused workflow/matrix jobs.
{
  "ci-required" => ["CI Required", required_job_names, "Require every planned CI result", "evaluate"],
  "docs-required" => ["Build Documentation", %w[ci-plan documentation], "Require planned documentation result", "evaluate-documentation"],
}.each do |id, (name, dependencies, step_name, command)|
  final_gate = jobs.fetch(id)
  check(final_gate["name"] == name && final_gate["if"] == "${{ always() }}",
    "#{name} must retain its protected name and always verify evidence")
  check(Array(final_gate["needs"]).sort == dependencies.sort,
    "#{name}: dependencies must match its complete result inventory")
  steps = final_gate.fetch("steps")
  verifier = steps.find { |step| step["name"] == step_name }
  check(verifier && verifier["if"] == "${{ !#{metadata_only} }}" &&
    verifier["run"] == "python3 -B scripts/ci-policy.py #{command}" &&
    verifier["env"] == ({"CI_PLAN" => '${{ needs.ci-plan.outputs.plan }}', "CI_NEEDS" => '${{ toJSON(needs) }}'}.merge(id == "ci-required" ? {"GH_TOKEN" => '${{ github.token }}', "CI_REUSE" => '${{ needs.ci-plan.outputs.reuse-proof }}'} : {})),
    "#{name}: validation verifier must consume the exact plan and dependency results")
  metadata = steps.last
  check(metadata["name"] == "Verify prior validation for metadata" &&
    metadata["if"] == "${{ #{metadata_only} }}" &&
    metadata["run"] == "python3 -B scripts/metadata_wait.py -- python3 -B scripts/verify-ci-metadata.py --check '#{name}'" &&
    metadata["env"] == ({"GH_TOKEN" => '${{ github.token }}'}.merge(id == "ci-required" ? {"INNO_METADATA_WAIT" => "${{ needs.docs-required.result == 'success' && 'enabled' || 'disabled' }}"} : {})),
    "#{name}: metadata must revalidate the latest exact native CI evidence")
  check(final_gate["permissions"] == {"contents" => "read", "actions" => "read", "checks" => "read", "pull-requests" => "read"},
    "#{name}: metadata verification must remain read-only")
end

cd = load_yaml.call(File.join(workflow_dir, "cd.yml"))
release_gate_runs = cd.fetch("jobs").fetch("release-gate").fetch("steps").filter_map { |step| step["run"] }
check(release_gate_runs.include?('"$GITHUB_WORKSPACE/scripts/check-migration-consumer.sh"'),
  "tag Release Gate must rerun the previous-stable migration consumer")
check(release_gate_runs.any? { |run| run.include?("principle-gates.sh\" --static") },
  "release workflow must avoid repeating the Debug and sample suites inside principle gates")
check(release_gate_runs.include?('"$GITHUB_WORKSPACE/scripts/check-release-configuration.sh"'),
  "release workflow must retain Release configuration validation")
check(release_gate_runs.include?('"$GITHUB_WORKSPACE/scripts/principle-gates-selftest.sh"'),
  "release workflow must retain gate negative controls")

check(release_gate_runs.include?('"$GITHUB_WORKSPACE/scripts/check-independent-consumers.sh"'),
  "tag Release Gate must rerun the independent public API and AST migration consumers")

check(cd.fetch("jobs").fetch("release-gate").fetch("steps").any? { |step|
  step["run"] == '"$GITHUB_WORKSPACE/scripts/check-independent-consumers.sh"' &&
    !step.key?("if") && !step.key?("continue-on-error")
}, "tag independent consumers cannot be conditional or ignore failures")

dependabot = load_yaml.call(File.join(root, ".github", "dependabot.yml"))
updates = dependabot.fetch("updates")
%w[github-actions swift].each do |ecosystem|
  update = updates.find { |entry| entry["package-ecosystem"] == ecosystem }
  groups = update&.fetch("groups", {}) || {}
  check(groups.values.any? { |group| Array(group["patterns"]).include?("*") },
    "Dependabot #{ecosystem} updates must be grouped")
end

puts "[ci-efficiency] Change-aware selection, protected contexts and complete existing gates passed"
