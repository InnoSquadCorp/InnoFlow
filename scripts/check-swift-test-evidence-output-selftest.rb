#!/usr/bin/env ruby
# frozen_string_literal: true

# Negative controls for scripts/check-swift-test-evidence-output.rb, the CI
# step that applies the release evidence output parser to captured test
# output. Every log here is synthetic or a reduced excerpt; none of it is
# release evidence.

require "json"
require "open3"
require "tmpdir"

GATE = File.expand_path("check-swift-test-evidence-output.rb", __dir__)
REPOSITORY_POLICY = File.expand_path("../docs/contracts/release-evidence-policy.json", __dir__)
HOST_CHECK = "swift-6.3-toolchain"
# What `swift --version` printed on GitHub's macos-26 image (CI run 47537138429).
SWIFT_63 = "Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101)\nTarget: arm64-apple-macosx26.0\n"
SWIFT_64 = "Apple Swift version 6.4 (swiftlang-6.4.0.1.2 clang-2200.0.1.1)\nTarget: arm64-apple-macosx27.0\n"
LABEL = "[swift-test-evidence-output]"
NOT_EVIDENCE = "not release evidence"
POLICY_VERDICT = "pass the release evidence output parser with the policy entry"

def run_gate(policy:, check:, selection:, compiler:, log:)
  output, error, status = Open3.capture3("ruby", GATE, "--policy", policy, "--check-id", check,
                                         "--selection", selection, "--compiler-identity", compiler, "--log", log)
  # The gate prints UTF-8 whatever the locale of the job is.
  [status.exitstatus, output.force_encoding(Encoding::UTF_8), error.force_encoding(Encoding::UTF_8)]
end

def gate(root, log, selection: "full", check: "host", compiler: SWIFT_63, policy: File.join(root, "policy.json"))
  path = File.join(root, "captured.log")
  File.write(path, log)
  before = Dir.children(root).sort
  result = run_gate(policy: policy, check: check, selection: selection, compiler: compiler, log: path)
  # The gate reads two files. A receipt, manifest or copy next to its input
  # would be the start of a second evidence path.
  abort "gate wrote files: #{(Dir.children(root).sort - before).inspect}" unless Dir.children(root).sort == before
  abort "gate changed the captured output" unless File.binread(path) == log.b
  result
end

def expect_pass(name, root, log, includes:, excludes: [], **arguments)
  code, output, error = gate(root, log, **arguments)
  # Interpreter warnings may share standard error; the gate itself reports a pass on standard output only.
  abort "#{name}: expected a pass, got exit #{code}: #{output}#{error}" unless code.zero? && !error.include?(LABEL)
  ([NOT_EVIDENCE] + Array(includes)).each do |text|
    abort "#{name}: pass output lacks #{text.inspect}: #{output}" unless output.include?(text)
  end
  Array(excludes).each do |text|
    abort "#{name}: pass output must not contain #{text.inspect}: #{output}" if output.include?(text)
  end
end

def expect_failure(name, root, log, includes:, exit_code: 1, **arguments)
  code, output, error = gate(root, log, **arguments)
  abort "#{name}: expected exit #{exit_code}, got #{code}: #{output}#{error}" unless code == exit_code
  abort "#{name}: a rejected log printed a verdict on standard output: #{output}" unless output.empty?
  Array(includes).each do |text|
    abort "#{name}: failure output lacks #{text.inspect}: #{error}" unless error.include?(text)
  end
end

# Test and case lines copied from the Swift 6.3 host suite of main af19929
# (CI run 47537138429, job "Package Tests (Core)", 2026-12-05); the suite and
# run summaries are reduced to these three declarations. One display name is
# used by a parameterized test and by a plain test in another suite, and one
# argument holds a line break. Release Preflight run 47614099825 rejected
# these events until the parser was corrected, so this log fails on the
# earlier parser as well.
complete = <<~OUTPUT
  Building for debugging...
  Build complete! (244.45s)
  ◇ Test run started.
  ↳ Testing Library Version: 1902
  ↳ Target Platform: arm64e-apple-macos14.0
  ◇ Suite "Reducer-returned cancellation is accepted in the reduction turn" started.
  ◇ Test "A latest request accepted for a closed lane holds the lane until it is admitted" started.
  ◇ Test case passing 1 argument concatenated → false to "A latest request accepted for a closed lane holds the lane until it is admitted" started.
  ◇ Test case passing 1 argument concatenated → true to "A latest request accepted for a closed lane holds the lane until it is admitted" started.
  ✔ Test "A latest request accepted for a closed lane holds the lane until it is admitted" with 2 test cases passed after 0.268 seconds.
  ✔ Suite "Reducer-returned cancellation is accepted in the reduction turn" passed after 0.268 seconds.
  ◇ Suite "Effect run admission after cancellation" started.
  ◇ Test "A latest request accepted for a closed lane holds the lane until it is admitted" started.
  ✔ Test "A latest request accepted for a closed lane holds the lane until it is admitted" passed after 0.001 seconds.
  ✔ Suite "Effect run admission after cancellation" passed after 0.001 seconds.
  ◇ Suite "TestStore deadline defaults" started.
  ◇ Test "An empty override counts as unset" started.
  ◇ Test case passing 1 argument rawValue → "" to "An empty override counts as unset" started.
  ◇ Test case passing 1 argument rawValue → " " to "An empty override counts as unset" started.
  ◇ Test case passing 1 argument rawValue → "\t
  " to "An empty override counts as unset" started.
  ✔ Test "An empty override counts as unset" with 3 test cases passed after 0.001 seconds.
  ✔ Suite "TestStore deadline defaults" passed after 0.001 seconds.
  ✔ Test run with 3 tests in 3 suites passed after 0.270 seconds.
OUTPUT
# The second physical line of the case whose argument holds the line break.
case_closing = /^" to "An empty override counts as unset" started\.\n/
abort "fixture lost its argument line break" unless
  complete.scan(case_closing).length == 1 && complete.include?("rawValue → \"\t\n\" to \"An empty")
plain_suite = complete[/^◇ Suite "Effect run admission after cancellation" started\.\n.*?^✔ Suite "Effect run admission after cancellation" passed[^\n]*\n/m]
abort "fixture lost its plain suite" unless plain_suite && plain_suite.lines.length == 4
subset = complete.sub(plain_suite) { "" }.sub("with 3 tests in 3 suites", "with 2 tests in 2 suites")
abort "subset fixture did not change" unless subset.lines.length == complete.lines.length - 4 && subset.include?("2 tests in 2 suites")
extra_test = "◇ Test \"A new test\" started.\n✔ Test \"A new test\" passed after 0.001 seconds.\n"
one_more = complete.sub(plain_suite) { plain_suite.sub("✔ Suite") { extra_test + "✔ Suite" } }
  .sub("with 3 tests in 3 suites", "with 4 tests in 3 suites")
abort "extra-test fixture did not change" unless one_more.lines.length == complete.lines.length + 2

policy = {
  "schema" => "inno-flow-release-evidence-policy-v3",
  "profiles" => {
    "swift-tests" => { "evidenceKind" => "automated", "resultFormat" => "swift-test-output", "minimumTestCount" => 1 },
    "command" => { "evidenceKind" => "automated", "resultFormat" => "command-exit" },
  },
  "checks" => [
    { "id" => "host", "profile" => "swift-tests", "minimumTestCount" => 3, "maximumTestCount" => 3,
      "expectedTestRunCount" => 1, "environment" => { "swift" => "6.3" },
      "expectedResultSuites" => ["TestStore deadline defaults", "Effect run admission after cancellation"] },
    { "id" => "host-6.4", "profile" => "swift-tests", "environment" => { "swift" => "6.4" } },
    { "id" => "unpinned", "profile" => "swift-tests" },
    { "id" => "command", "profile" => "command", "environment" => { "swift" => "6.3" } },
  ],
}

Dir.mktmpdir("innoflow-swift-test-evidence-output") do |root|
  File.write(File.join(root, "policy.json"), JSON.generate(policy))
  other_schema = File.join(root, "policy-v2.json")
  File.write(other_schema, JSON.generate(policy.merge("schema" => "inno-flow-release-evidence-policy-v2")))

  expect_pass("complete suite", root, complete,
    includes: ["host: 3 tests in 1 run and 3 suites on Swift 6.3 #{POLICY_VERDICT}",
               "(tests 3, runs 1, 2 required suites, 0 required test names)"],
    excludes: "NOT evaluated")

  # The release parser's two defects were both a difference between the cases
  # a test started and the count its terminal event reports.
  expect_failure("case count mismatch", root,
    complete.sub('unset" with 3 test cases', 'unset" with 4 test cases'),
    includes: ["FAILED for host (complete suite)",
               'test case count mismatch run=1 test="An empty override counts as unset" started=3 terminal=4',
               "Release Preflight applies the same parser and policy entry", NOT_EVIDENCE])
  expect_failure("case start that is never completed", root, complete.sub(case_closing, ""),
    includes: "unterminated test case start at line=20")

  # The policy pins the declarations of the complete suite exactly.
  expect_failure("more tests than the policy", root, one_more, includes: "testCount=4 maximum=3")
  expect_failure("fewer tests than the policy", root, subset,
    includes: ["testCount=2 minimum=3", "missingSuite=Effect run admission after cancellation"])
  expect_failure("another run", root, complete + subset, includes: ["testCount=5 maximum=3", "testRunCount=2"])
  expect_failure("renamed required suite", root,
    complete.gsub("TestStore deadline defaults", "TestStore deadlines"),
    includes: "missingSuite=TestStore deadline defaults")
  expect_failure("skipped test", root,
    complete.sub("admitted\" passed after 0.001 seconds.", "admitted\" skipped."), includes: "skipped test")
  expect_failure("failed test", root,
    complete.sub("admitted\" passed after 0.001 seconds.", "admitted\" failed after 0.001 seconds."),
    includes: "failed test leaf")
  expect_failure("no test run", root, "Building for debugging...\nBuild complete! (1.00s)\n",
    includes: ["missing Swift Testing pass summary", "zero discovered tests"])
  expect_failure("empty output", root, "", includes: "missing Swift Testing pass summary")

  # A selected subset is checked for its events only. Whatever its counts
  # are, it is never reported as the policy entry.
  expect_pass("selected subset", root, subset, selection: "selected",
    includes: ["host was NOT evaluated", "Lifecycle and test-case events of 2 tests in 1 run and 2 suites",
               "were not checked"],
    excludes: POLICY_VERDICT)
  expect_pass("selected subset without the required suites", root,
    subset.gsub("TestStore deadline defaults", "TestStore deadlines"), selection: "selected",
    includes: "host was NOT evaluated", excludes: POLICY_VERDICT)
  expect_pass("complete output under the selected mode", root, complete, selection: "selected",
    includes: "host was NOT evaluated", excludes: POLICY_VERDICT)
  expect_failure("selected subset keeps the event checks", root,
    subset.sub('unset" with 3 test cases', 'unset" with 2 test cases'), selection: "selected",
    includes: ["FAILED for host (selected subset: lifecycle and test-case events only)",
               'test case count mismatch run=1 test="An empty override counts as unset" started=3 terminal=2',
               "Release Preflight applies the same parser to the complete suite", NOT_EVIDENCE])
  expect_failure("selected subset with a skipped test", root,
    subset.sub("unset\" with 3 test cases passed after 0.001 seconds.", "unset\" with 3 test cases skipped."),
    selection: "selected", includes: "skipped test")
  expect_failure("selected subset without a test run", root, "Build complete! (1.00s)\n", selection: "selected",
    includes: "missing Swift Testing pass summary")
  # Naming the full mode for a subset cannot claim the policy either.
  expect_failure("subset under the full mode", root, subset, includes: "testCount=2 minimum=3")

  # Modes, entries and compilers that were not reviewed stop the step. An
  # unknown mode in particular must not fall back to the weaker check.
  captured = File.join(root, "captured.log")
  File.write(captured, complete)
  ["", "partial", "FULL", "full ", "selected,full"].each do |mode|
    code, output, error = run_gate(policy: File.join(root, "policy.json"), check: "host", selection: mode,
                                   compiler: SWIFT_63, log: captured)
    abort "selection #{mode.inspect}: expected a usage error, got #{code}: #{output}#{error}" unless
      code == 64 && output.empty? && error.include?("--selection")
  end
  expect_failure("unknown entry", root, complete, check: "missing", exit_code: 64, includes: "Unknown evidence check ID")
  expect_failure("entry with another result format", root, complete, check: "command", exit_code: 64,
    includes: "command is not a Swift test output check")
  expect_failure("entry without a compiler", root, complete, check: "unpinned", exit_code: 64,
    includes: "unpinned does not pin a Swift compiler")
  expect_failure("output of another compiler", root, complete, compiler: SWIFT_64,
    includes: "host is the policy entry for Swift 6.3, but this output comes from Swift 6.4")
  expect_failure("entry of another compiler", root, complete, check: "host-6.4",
    includes: "host-6.4 is the policy entry for Swift 6.4, but this output comes from Swift 6.3")
  expect_failure("unreviewed compiler", root, complete,
    compiler: "Apple Swift version 7.0 (swiftlang-7.0.0.1.1)\n", includes: "unreviewed Swift compiler identity")
  expect_failure("missing compiler identity", root, complete, compiler: "Target: arm64-apple-macosx26.0\n",
    includes: "missing or conflicting Swift compiler identity")
  expect_failure("other policy schema", root, complete, policy: other_schema,
    includes: "Unsupported release evidence policy schema")
  code, output, error = run_gate(policy: File.join(root, "policy.json"), check: "host", selection: "full",
                                 compiler: SWIFT_63, log: File.join(root, "absent.log"))
  abort "missing log: expected exit 66, got #{code}: #{output}#{error}" unless
    code == 66 && output.empty? && error.include?("cannot be read")

  # ci.yml names the repository's own entry. Build a log with the shape of the
  # complete Swift 6.3 host suite from that entry, so the count and the
  # required suites are the policy's and not numbers repeated here.
  entry = JSON.parse(File.read(REPOSITORY_POLICY, encoding: "UTF-8")).fetch("checks")
    .find { |check| check.fetch("id") == HOST_CHECK }
  abort "#{HOST_CHECK} is missing from the repository policy" unless entry
  required_suites = entry.fetch("expectedResultSuites")
  count = entry.fetch("maximumTestCount")
  abort "#{HOST_CHECK} must pin one exact count in one run" unless
    count == entry.fetch("minimumTestCount") && count > required_suites.length && entry.fetch("expectedTestRunCount") == 1
  host_log = lambda do |tests|
    lines = ["◇ Test run started."]
    required_suites.each_with_index do |suite, index|
      lines += ["◇ Suite #{suite.inspect} started.", "◇ Test required#{index}() started.",
                "✔ Test required#{index}() passed after 0.001 seconds.",
                "✔ Suite #{suite.inspect} passed after 0.001 seconds."]
    end
    lines << "◇ Suite \"Remaining declarations\" started."
    (tests - required_suites.length).times do |index|
      lines += ["◇ Test declaration#{index}() started.", "✔ Test declaration#{index}() passed after 0.001 seconds."]
    end
    lines += ["✔ Suite \"Remaining declarations\" passed after 0.001 seconds.",
              "✔ Test run with #{tests} tests in #{required_suites.length + 1} suites passed after 1.000 seconds."]
    lines.join("\n") + "\n"
  end
  repository = { check: HOST_CHECK, policy: REPOSITORY_POLICY }
  expect_pass("repository entry", root, host_log.call(count),
    includes: "#{HOST_CHECK}: #{count} tests in 1 run and #{required_suites.length + 1} suites on Swift 6.3 #{POLICY_VERDICT}",
    **repository)
  expect_failure("repository entry with one test more", root, host_log.call(count + 1),
    includes: "testCount=#{count + 1} maximum=#{count}", **repository)
  expect_failure("repository entry with one test less", root, host_log.call(count - 1),
    includes: "testCount=#{count - 1} minimum=#{count}", **repository)
  expect_failure("repository entry without a required suite", root,
    host_log.call(count).gsub(required_suites.first.inspect) { "\"Another suite\"" },
    includes: "missingSuite=#{required_suites.first}", **repository)
  expect_failure("repository entry on Swift 6.4", root, host_log.call(count), compiler: SWIFT_64,
    includes: "#{HOST_CHECK} is the policy entry for Swift 6.3, but this output comes from Swift 6.4", **repository)
  expect_pass("repository entry under the selected mode", root, host_log.call(count - 1), selection: "selected",
    includes: "#{HOST_CHECK} was NOT evaluated", excludes: POLICY_VERDICT, **repository)
end

puts "[swift-test-evidence-output-selftest] All checks passed"
