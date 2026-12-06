#!/usr/bin/env ruby
# frozen_string_literal: true

# Applies the release evidence acceptance of a `swift test` log to output that
# CI captured, so a suite that Release Preflight would reject fails in the pull
# request that introduces the difference.
#
# The verdict comes from scripts/release-evidence-output-parser.rb and one
# entry of docs/contracts/release-evidence-policy.json: the code and the
# numbers a release receipt uses. This script only reads. It writes no receipt,
# manifest or artifact, so a pass is a CI diagnostic and never release
# evidence. A receipt also binds the command, the candidate and the compiler
# identity printed in the log; those stay with Release Preflight.
#
# --selection takes the mode that `scripts/ci-test-targets.py select` reports.
#   full      The complete suite ran, so the whole policy entry applies.
#   selected  A subset of the test targets ran. Only the events are checked:
#             every run, suite, test and parameterized case starts and ends
#             once, summaries match, and nothing failed, was skipped or was
#             cancelled. The entry's test count, run count, required suites
#             and required test names describe the complete suite, so they are
#             not applied and the entry is reported as not evaluated.

require "json"
require "optparse"
require_relative "release-evidence-output-parser"
require_relative "swift-test-conditions"

LABEL = "[swift-test-evidence-output]"
POLICY_SCHEMA = "inno-flow-release-evidence-policy-v3"
SELECTIONS = %w[full selected].freeze
REQUIRED_OPTIONS = %w[check-id selection compiler-identity log].freeze
NOT_EVIDENCE = "CI diagnostic only, not release evidence: nothing was recorded, and Release Preflight " \
               "on main still decides the release check."

def stop(message, status)
  warn "#{LABEL} #{message}"
  exit status
end

def plural(count, noun)
  "#{count} #{noun}#{count == 1 ? '' : 's'}"
end

# The receipt tool resolves an entry the same way: profile defaults, then the entry.
def resolved_check(policy_path, identifier)
  policy = JSON.parse(File.read(policy_path, encoding: "UTF-8"))
  stop("Unsupported release evidence policy schema", 1) unless
    policy.is_a?(Hash) && policy["schema"] == POLICY_SCHEMA
  entries = policy.fetch("checks").select { |entry| entry.fetch("id") == identifier }
  stop("Unknown evidence check ID: #{identifier}", 64) unless entries.length == 1
  policy.fetch("profiles").fetch(entries.first.fetch("profile")).merge(entries.first)
rescue SystemCallError, JSON::ParserError, KeyError, TypeError, NoMethodError => error
  stop("Invalid release evidence policy: #{error.message}", 1)
end

options = { "policy" => File.expand_path("../docs/contracts/release-evidence-policy.json", __dir__) }
parser = OptionParser.new do |opts|
  opts.banner = "Usage: #{File.basename($PROGRAM_NAME)} --check-id <id> --selection <full|selected> " \
                "--compiler-identity <swift --version output> --log <captured output> [--policy <json>]"
  (REQUIRED_OPTIONS + ["policy"]).each do |name|
    opts.on("--#{name} VALUE") { |value| options[name] = value }
  end
end
begin
  parser.parse!(ARGV)
rescue OptionParser::ParseError => error
  stop("#{error.message}\n#{parser.banner}", 64)
end
stop("Unexpected argument: #{ARGV.first}\n#{parser.banner}", 64) unless ARGV.empty?
REQUIRED_OPTIONS.each do |name|
  stop("Missing --#{name}\n#{parser.banner}", 64) if options[name].to_s.empty?
end
selection = options.fetch("selection")
# An unknown mode must not fall back to the weaker selected check.
stop("Unknown --selection #{selection.inspect}; expected full or selected", 64) unless SELECTIONS.include?(selection)

identifier = options.fetch("check-id")
check = resolved_check(options.fetch("policy"), identifier)
stop("#{identifier} is not a Swift test output check", 64) unless check["resultFormat"] == "swift-test-output"
expected_compiler = check.dig("environment", "swift")
stop("#{identifier} does not pin a Swift compiler, so CI output cannot be matched to it", 64) unless
  expected_compiler.is_a?(String) && !expected_compiler.empty?

# On another compiler a matching count would be a false pass, and a differing
# one would read as a test count problem. Compare the compiler first, with the
# resolver the receipt tool uses.
begin
  # Arguments carry the locale's encoding; the resolver exchanges UTF-8 JSON.
  compiler_identity = options.fetch("compiler-identity").dup.force_encoding(Encoding::UTF_8).scrub("?")
  actual_compiler = SwiftTestConditions.resolve("compiler-version", compiler_output: compiler_identity)
rescue ArgumentError, JSON::ParserError, SystemCallError => error
  stop("Swift compiler identity was not accepted for #{identifier}: #{error.message}", 1)
end
unless actual_compiler == expected_compiler
  stop("#{identifier} is the policy entry for Swift #{expected_compiler}, but this output comes from " \
       "Swift #{actual_compiler}. Name the entry of the compiler that ran the suite.", 1)
end

log_path = options.fetch("log")
begin
  # Read bytes and let the parser transcode them, as release-evidence-tool.rb
  # does for a receipt. Decoding the log as UTF-8 here would accept a name
  # outside ASCII that a receipt cannot match; the policy check keeps required
  # names ASCII for that reason.
  output = File.read(log_path, mode: "rb")
rescue SystemCallError => error
  stop("Captured test output cannot be read: #{error.message}", 66)
end

complete = selection == "full"
parsed = ReleaseEvidenceOutputParser.parse(complete ? check : { "id" => identifier }, output)
failures = parsed.fetch("failures")
result = parsed.fetch("result")
observed = "#{plural(result.fetch('testCount'), 'test')} in #{plural(result.fetch('testRunCount'), 'run')} " \
           "and #{plural(result.fetch('suiteCount'), 'suite')} on Swift #{actual_compiler}"
scope = complete ? "complete suite" : "selected subset: lifecycle and test-case events only"

unless failures.empty?
  warn "#{LABEL} FAILED for #{identifier} (#{scope}): #{log_path} does not pass the release evidence output parser."
  failures.each { |failure| warn "  - #{failure}" }
  consequence = if complete
    "Release Preflight applies the same parser and policy entry to this suite, so it would reject this output " \
      "too. Fix the test output, scripts/release-evidence-output-parser.rb or the #{identifier} entry of " \
      "docs/contracts/release-evidence-policy.json in this change."
  else
    "Release Preflight applies the same parser to the complete suite, which contains these events, so it " \
      "would reject them too. Fix the test output or scripts/release-evidence-output-parser.rb in this change."
  end
  warn "#{LABEL} Observed #{observed}. #{consequence}"
  warn "#{LABEL} #{NOT_EVIDENCE}"
  exit 1
end

if complete
  minimum = check.fetch("minimumTestCount", 1)
  maximum = check["maximumTestCount"]
  tests = if maximum.nil?
    "at least #{minimum}"
  else
    minimum == maximum ? minimum.to_s : "#{minimum}..#{maximum}"
  end
  puts "#{LABEL} #{identifier}: #{observed} pass the release evidence output parser with the policy entry " \
       "(tests #{tests}, runs #{check.fetch('expectedTestRunCount', 'any')}, " \
       "#{plural(Array(check['expectedResultSuites']).length, 'required suite')}, " \
       "#{plural(Array(check['expectedTestNames']).length, 'required test name')})."
else
  puts "#{LABEL} #{identifier} was NOT evaluated: this job ran a selected subset of the test targets."
  puts "#{LABEL} Lifecycle and test-case events of #{observed} pass the release evidence output parser. " \
       "The policy's test count, run count, required suites and required test names describe the complete " \
       "suite and were not checked."
end
puts "#{LABEL} #{NOT_EVIDENCE}"
