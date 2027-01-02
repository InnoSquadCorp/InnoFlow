#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "pathname"
require "securerandom"
require "shellwords"
require "time"
require_relative "release-runtime-catalog"

$stdout.sync = true

ROOT = File.realpath(File.expand_path("..", __dir__))
LOCAL_STAGE = "local-preflight"
# `simctl boot` can report success for a simulator that then fails to boot:
# Release Preflight job 145973536228 (runtime-tvos-27.0) got SimError 401
# "runtime is not available" from `simctl bootstatus -b` for a runtime simctl
# had just listed as available. A failed boot or bootstatus deletes that
# simulator, and the next one is created from the next reviewed device type,
# wrapping around to the first, for at most this many boots per check. A type
# simctl cannot create for the runtime is not tried again. The runtime, its OS
# version and the device types never change.
SIMULATOR_BOOT_ATTEMPTS = 3
# The pause before the next boot gives a passing CoreSimulator failure time to clear.
SIMULATOR_RETRY_SECONDS = 10
XCODE_MANAGED_RUNTIME = "runtime-visionos-27.0"

def abort_preflight(message)
  abort "[release-preflight] #{message}"
end

def capture!(*command, env: {})
  output, error, status = Open3.capture3(env, *command, chdir: ROOT)
  abort_preflight("#{command.join(' ')} failed: #{error.strip}") unless status.success?
  output
end

def inside?(parent, child)
  child == parent || child.start_with?(parent + File::SEPARATOR)
end

def catalog(check, raw, derived, destination = nil)
  id = check.fetch("id")
  case id
  when "static-format"
    %w[swift format lint --strict --recursive Sources Tests Examples]
  when "static-innoflow-diff"
    %w[git diff --check]
  when "static-principle", "doc-swift-syntax", "doc-fence-review", "doc-copyable-examples", "coverage", "full-principle", "catalyst-macro-consumer", "migration-consumer"
    [check.fetch("commandContract").fetch("executable"), *check.fetch("commandContract").fetch("exactArguments")]
  when "tsan-focused", "asan-focused"
    sanitizer = id.start_with?("tsan") ? "thread" : "address"
    %w[swift test --jobs 1 --no-parallel -Xswiftc -warnings-as-errors] +
      ["--sanitize=#{sanitizer}", "--filter", "EffectRunSchedulerTests|FlowScopeTests|DispatchDiagnosticsTests|OutputCasePathTests"]
  when "external-macro-consumer"
    %w[swift test --jobs 1 --no-parallel -Xswiftc -warnings-as-errors --filter CompileContractTests]
  when "swift-6.3-toolchain", "swift-6.4-toolchain"
    ["scripts/run-swift-toolchain-evidence.sh", "--expected-prefix", id.include?("6.3") ? "6.3" : "6.4",
      "--", "swift", "test", "--jobs", "1", "--no-parallel", "-Xswiftc", "-warnings-as-errors"]
  when "sample-swift-6.3"
    ["scripts/check-sample-swift63.sh", "--scratch-path", File.join(File.dirname(derived), "SampleBuild")]
  when /^sdk-(macos|ios|tvos|watchos|visionos)$/
    ["scripts/run-sdk-platform-build.sh", "--platform", check.fetch("environment").fetch("platform"),
      "--derived-data", derived, "--result-bundle", raw]
  when /^sample-sdk-(tvos|watchos|visionos)$/
    ["scripts/run-sdk-platform-build.sh", "--sample", "--platform", check.fetch("environment").fetch("platform"),
      "--derived-data", derived, "--result-bundle", raw]
  when /^runtime-(ios|tvos|watchos|visionos)-/
    abort_preflight("Missing destination for #{id}") unless destination
    ["scripts/run-focused-platform-runtime-tests.sh", "--destination", destination,
      "--derived-data", derived, "--result-bundle", raw]
  else
    abort_preflight("No reviewed command catalog entry for required check #{id}")
  end
end

def runtime_info(check)
  ReleaseRuntimeCatalog.runtime_info(check)
end

def simulator_command(*args)
  ["/usr/bin/python3", File.join(ROOT, "scripts/runtime-preparation.py"), args.first, "xcrun", "simctl", *args]
end

def simctl(*args)
  Open3.capture3(*simulator_command(*args))
end

def available_runtime!(check)
  runtime, = runtime_info(check)
  list = JSON.parse(capture!(*simulator_command("list", "runtimes", "-j")))
  abort_preflight("Required simulator runtime is unavailable: #{runtime}") unless
    list.fetch("runtimes").any? { |entry| entry["identifier"] == runtime && entry["isAvailable"] }
  runtime
end

# Report only fixed phase names and counts. Output can contain GitHub workflow
# commands and stays in the original log, including when the process stalls.
def runtime_progress(log)
  return "" unless log && File.file?(log)
  size = File.size(log)
  tail = File.binread(log, 65_536, [size - 65_536, 0].max).to_s
  step = tail.scan(/^\[focused-runtime\] phase=(identity|discovery|test|validation)$/).flatten.last
  " output_bytes=#{size}#{" step=#{step}" if step}"
rescue SystemCallError
  "" # Diagnostics must not change the result.
end

def runtime_phase(id, phase, log = nil)
  return yield unless id.start_with?("runtime-")
  prefix = "[release-preflight] #{id} phase=#{phase}"
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  elapsed = -> { (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start).to_i }
  puts "#{prefix} begin"
  timer = Thread.new do
    loop do
      IO.select(nil, nil, nil, 60)
      puts "#{prefix} running seconds=#{elapsed.call}#{runtime_progress(log)}"
    end
  end
  status = yield
  puts "#{prefix} status=#{status.exitstatus || "signal-#{status.termsig}"} seconds=#{elapsed.call}#{runtime_progress(log)}"
  status
ensure
  timer&.kill&.join
end

# Use the same destination and products as the recorded test command. A build
# alone can never produce a test receipt or write to the result bundle.
def prebuild_runtime!(id, destination, derived, work, boot, env)
  log = File.join(work, "build-#{boot}.log")
  status = runtime_phase(id, "build-for-testing", log) do
    File.open(log, "wx", 0o600) do |output|
      system(env, "scripts/run-focused-platform-runtime-tests.sh", "--destination", destination,
        "--derived-data", derived, "--build-for-testing", chdir: ROOT, out: output, err: [:child, :out])
      $?
    end
  end
  abort_preflight("#{id} build-for-testing failed. See #{log} in diagnostics") unless status.success?
end

# Return a failure reason if explicit boot is required and failed.
def simulator_boot_failure(id, device_id)
  # On the 7 GiB Xcode 27 runner, booting visionOS up front stalled even
  # swift --version and simctl list. Leave the created device shut down
  # through identity capture. Xcode starts it for the same pinned destination.
  if id == XCODE_MANAGED_RUNTIME
    puts "[release-preflight] #{id} boot=xcodebuild device=#{device_id}"
    return nil
  end

  [["boot", device_id], ["bootstatus", device_id, "-b"]].each do |args|
    error = nil
    status = runtime_phase(id, args.first) do
      _output, error, result = simctl(*args)
      result
    end
    return "#{args.first} failed: #{error.strip}" unless status.success?
  end
  nil
end

def toolchain_identity(check)
  # CI selects the reviewed Xcode per matrix job. Never assume a toolchain or
  # SDK installed on a developer's Mac exists on an ephemeral hosted runner.
  env = {}
  swift = capture!("swift", "--version", env: env).lines.first.to_s.strip
  expected = check.dig("environment", "swift")
  abort_preflight("Swift #{expected} toolchain is unavailable: #{swift}") if expected && !swift.match?(/\bversion #{Regexp.escape(expected)}(?:\.|\b)/)
  xcode = capture!("xcodebuild", "-version").lines.map(&:strip).join("/")
  ["#{swift}; #{xcode}; #{RUBY_PLATFORM}", env]
end

def snapshot!(policy, evidence, clean:)
  status = capture!("git", "status", "--porcelain=v1", "--untracked-files=all")
  abort_preflight("A clean isolated candidate is required for execute/resume") if clean && !status.empty?
  snapshot = File.join(evidence, "candidate.json")
  generated = capture!("scripts/release-candidate-snapshot.rb", "--repository", "innoflow=#{ROOT}", "--policy", policy)
  if File.exist?(snapshot)
    abort_preflight("Candidate snapshot changed; start a new evidence root") unless File.binread(snapshot) == generated
  else
    File.write(snapshot, generated)
  end
  [snapshot, JSON.parse(generated).fetch("aggregateDigest")]
end

def check_receipt?(check, policy, evidence, snapshot, candidate, toolchain)
  id = check.fetch("id")
  manifest = File.join(evidence, "manifest.tsv")
  return false unless File.file?(manifest) && File.file?(File.join(evidence, "attempts.tsv"))
  row = File.readlines(manifest, chomp: true).find { |line| line.start_with?("#{id}\t") }
  return false unless row
  fields = row.split("\t", -1)
  return false unless fields.length == 4 && fields[1] == "PASS" && fields[2] == candidate
  relative = Pathname.new(fields[3]).cleanpath
  return false if relative.absolute? || relative.to_s == ".." || relative.to_s.start_with?("../")
  receipt_path = File.join(evidence, relative.to_s)
  return false if File.symlink?(receipt_path) || !inside?(evidence, File.realpath(receipt_path))
  receipt = JSON.parse(File.read(receipt_path))
  return false unless receipt["toolchain"] == toolchain
  _output, _error, status = Open3.capture3(
    File.join(ROOT, "scripts/release-evidence-tool.rb"), "verify", "--policy", policy,
    "--stage", LOCAL_STAGE, "--only-check-id", id, "--candidate", candidate,
    "--candidate-snapshot", snapshot, "--evidence-root", evidence,
    "--manifest", manifest, "--attempt-index", "attempts.tsv", chdir: ROOT
  )
  status.success?
rescue JSON::ParserError, Errno::ENOENT, KeyError, ArgumentError
  false
end

def preflight_environment!(checks, evidence)
  heavy = checks.any? do |check|
    %w[build tests swift-tests].include?(check.fetch("profile")) ||
      %w[coverage migration-consumer catalyst-macro-consumer].include?(check["id"])
  end
  available_kib = capture!("df", "-Pk", evidence).lines.last.to_s.split.fetch(3).to_i
  minimum_kib = heavy ? 10 * 1024 * 1024 : 1024 * 1024
  abort_preflight("Insufficient free space: #{available_kib / 1024} MiB; minimum #{minimum_kib / 1024} MiB") if available_kib < minimum_kib
  sdk_output = capture!("xcodebuild", "-showsdks") if checks.any? { |check| check["id"].match?(/\A(?:sample-)?sdk-/) }
  sdk_names = { "macos" => "macosx", "ios" => "iphoneos", "tvos" => "appletvos", "watchos" => "watchos", "visionos" => "xros" }
  checks.each do |check|
    toolchain_identity(check)
    if check["id"].match?(/\A(?:sample-)?sdk-/)
      token = sdk_names.fetch(check.fetch("id").delete_prefix("sample-").delete_prefix("sdk-"))
      abort_preflight("Required SDK is unavailable: #{token}") unless sdk_output.include?(token)
    end
    available_runtime!(check) if runtime_info(check)
  end
end

def run_recorder(env, command)
  Open3.popen3(env, *command, chdir: ROOT, pgroup: true) do |input, output, error, waiter|
    input.close
    readers = [Thread.new { output.read }, Thread.new { error.read }]
    previous_handlers = {}
    %w[INT TERM HUP].each do |signal|
      previous_handlers[signal] = Signal.trap(signal) do
        begin
          Process.kill(signal, -waiter.pid)
        rescue Errno::ESRCH
          nil
        end
      end
    end
    begin
      status = waiter.value
      [readers[0].value, readers[1].value, status]
    ensure
      previous_handlers.each { |signal, handler| Signal.trap(signal, handler) }
    end
  end
end

# Only a recorded, pre-test infrastructure failure can consume another boot.
# A test, an inventory mismatch, a signal or an incomplete receipt is terminal.
def retryable_setup_failure?(code, raw, attempt, evidence, id, candidate)
  return false unless [70, 124].include?(code)
  return false if File.exist?(raw) || File.symlink?(raw)
  index = File.join(evidence, "attempts.tsv")
  return false unless File.file?(index) && File.foreach(index).any? { |line|
    line.split("\t", 5).first(4) == [attempt, id, "FAIL", candidate]
  }
  log = File.join(File.dirname(raw), "output.log")
  return false unless File.file?(log)
  phase = nil
  retryable = false
  File.foreach(log, mode: "rb") do |line|
    case line.chomp
    when "[focused-runtime] phase=test", "[focused-runtime] phase=validation"
      return false
    when "[focused-runtime] phase=identity" then phase = "identity"
    when "[focused-runtime] phase=discovery" then phase = "discovery"
    when "[runtime-preparation] timeout phase=#{phase}"
      retryable = true if code == 124 && phase
    when "xcodebuild: error: Unable to find a device matching the provided destination specifier:"
      retryable = true if code == 70 && phase == "discovery"
    end
  end
  retryable
end

def record_check(check, policy, evidence, snapshot, candidate, toolchain, env, attempt, derived, destination)
  id = check.fetch("id")
  raw = File.join(evidence, "runs", attempt, "raw.xcresult")
  command = catalog(check, raw, derived, destination)
  recorder = [File.join(ROOT, "scripts/record-release-evidence.sh"),
    "--check-id", id, "--candidate-hash", candidate, "--candidate-snapshot", snapshot,
    "--repository", "innoflow=#{ROOT}", "--component-label", "innoflow",
    "--evidence-root", evidence, "--manifest", "manifest.tsv",
    "--attempt-id", attempt, "--attempt-index", "attempts.tsv",
    "--artifact", "runs/#{attempt}/output.log", "--receipt", "runs/#{attempt}/receipt.json",
    "--toolchain", toolchain, "--environment-json", JSON.generate(check.fetch("environment", {})),
    "--policy", policy]
  recorder += ["--raw-artifact", "runs/#{attempt}/raw.xcresult"] if %w[build tests].include?(check.fetch("profile"))
  recorder += ["--", *command]
  puts "[release-preflight] RUN #{id} attempt=#{attempt}"
  env = env.merge("INNOFLOW_PREFLIGHT_RUNTIME" => "1") if destination
  error = nil
  status = runtime_phase(id, "discover-and-test", File.join(File.dirname(raw), "output.log")) do
    _output, error, result = run_recorder(env, recorder)
    result
  end
  unless status.success?
    if destination && retryable_setup_failure?(status.exitstatus, raw, attempt, evidence, id, candidate)
      return "simulator unavailable before testing (attempt #{attempt})"
    end
    # The recorder's own lines come last: they end with the command's last
    # output lines and the token that resumes workflow commands. Those lines
    # are bytes and can end inside a character cut at the width bound. Read
    # them as UTF-8, whatever the locale, with U+FFFD in place of invalid
    # bytes: Ruby 3 refuses to strip a string that holds any.
    detail = error.dup.force_encoding(Encoding::UTF_8).scrub.strip
    abort_preflight("#{id} failed (attempt #{attempt}); see runs/#{attempt}/output.log#{"\n#{detail}" unless detail.empty?}")
  end
  abort_preflight("#{id} receipt failed independent verification") unless
    check_receipt?(check, policy, evidence, snapshot, candidate, toolchain)
  puts "[release-preflight] PASS #{id} attempt=#{attempt}"
  nil
end

def execute_check(check, policy, evidence, snapshot, candidate, toolchain, env)
  id = check.fetch("id")
  attempt = "#{id}-#{SecureRandom.hex(8)}"
  work = File.join("#{evidence}.work", attempt)
  FileUtils.mkdir_p(work)
  derived = File.join(work, "DerivedData")
  record = ->(destination) do
    record_check(check, policy, evidence, snapshot, candidate, toolchain, env, attempt, derived, destination)
  end
  device_id = nil
  begin
    if runtime_info(check)
      runtime, device_types, platform = runtime_info(check)
      available_runtime!(check)
      device_failures = []
      types = device_types.dup
      boots = 0
      until device_id || types.empty? || boots == SIMULATOR_BOOT_ATTEMPTS
        type = types.first
        output, error, created = simctl("create", "InnoFlow-Preflight-#{attempt}", type, runtime)
        unless created.success? && output.strip.match?(/\A[0-9A-Fa-f-]{36}\z/)
          device_failures << "#{type}: create failed: #{error.strip}"
          types.shift
          next
        end
        # The ensure clause deletes this simulator if the check stops while it boots.
        device_id = output.strip
        boots += 1
        destination = "platform=#{platform},id=#{device_id}"
        if id == XCODE_MANAGED_RUNTIME
          puts capture!("/usr/bin/python3", "scripts/prepare-visionos-simulator.py", device_id)
        end
        prebuild_runtime!(id, destination, derived, work, boots, env)
        failure = simulator_boot_failure(id, device_id)
        unless failure
          failure = record.call(destination)
          break unless failure
          # Keep the failed attempt and its log. The next recorder must use
          # a fresh receipt and xcresult path even for the same OS version.
          attempt = "#{id}-#{SecureRandom.hex(8)}"
        end
        device_failures << "#{type}: #{failure}"
        simctl("shutdown", device_id)
        _delete_output, delete_error, deleted = simctl("delete", device_id)
        abort_preflight("Failed to clean up unbootable simulator #{device_id}: #{delete_error.strip}") unless deleted.success?
        device_id = nil
        types.rotate!
        next if boots == SIMULATOR_BOOT_ATTEMPTS
        warn "[release-preflight] #{id}: simulator boot #{boots} of at most #{SIMULATOR_BOOT_ATTEMPTS} failed, " \
          "booting another in #{SIMULATOR_RETRY_SECONDS}s: #{type}: #{failure}"
        sleep(SIMULATOR_RETRY_SECONDS)
      end
      abort_preflight("No simulator ready for #{id} after #{boots} of at most #{SIMULATOR_BOOT_ATTEMPTS} boots: " \
        "#{device_failures.join('; ')}") unless device_id
    else
      record.call(nil)
    end
    FileUtils.remove_entry(work)
  ensure
    if device_id
      simctl("shutdown", device_id)
      simctl("delete", device_id)
    end
  end
end

mode = ARGV.shift
abort_preflight("Usage: run-release-preflight.sh plan|execute|resume|report --evidence-root <outside-repo-dir> [--check-id <id>]") unless
  %w[plan execute resume report].include?(mode)
options = { policy: File.join(ROOT, "docs/contracts/release-evidence-policy.json") }
OptionParser.new do |parser|
  parser.on("--evidence-root PATH") { |value| options[:evidence] = value }
  parser.on("--check-id ID") { |value| options[:check_id] = value }
end.parse!(ARGV)
abort_preflight("Unexpected arguments: #{ARGV.join(' ')}") unless ARGV.empty?
if %w[execute resume].include?(mode) && ENV["GITHUB_ACTIONS"] != "true"
  abort_preflight("Release preflight execution is CI-only; dispatch Release Preflight on main. Local plan/report and focused non-release diagnostics remain available.")
end
abort_preflight("--evidence-root is required") unless options[:evidence]
evidence = File.expand_path(options.fetch(:evidence))
abort_preflight("Evidence must be outside the candidate repository") if inside?(ROOT, evidence)
policy = options.fetch(:policy)
checks = JSON.parse(File.read(policy)).fetch("checks").select do |check|
  check["stage"] == LOCAL_STAGE && check["requirement"] == "required"
end
abort_preflight("Unknown local-preflight check: #{options[:check_id]}") if
  options[:check_id] && checks.none? { |check| check["id"] == options[:check_id] }
checks.select! { |check| check["id"] == options[:check_id] } if options[:check_id]

if mode == "plan"
  checks.each do |check|
    command = catalog(check, "<evidence>/raw.xcresult", "<work>/DerivedData", "platform=#{check.dig('environment', 'platform')},id=<created-device>")
    puts [check.fetch("id"), check.fetch("profile"), JSON.generate(check.fetch("environment", {})), Shellwords.join(command)].join("\t")
  end
  exit
end

abort_preflight("Evidence root does not exist") if mode == "report" && !File.directory?(evidence)
FileUtils.mkdir_p(evidence) unless mode == "report"
abort_preflight("Evidence root must not be a symlink") if File.symlink?(evidence)
evidence = File.realpath(evidence)
abort_preflight("Evidence root resolves inside candidate repository") if inside?(ROOT, evidence)
  if mode == "report"
    snapshot = File.join(evidence, "candidate.json")
    candidate = File.file?(snapshot) ? JSON.parse(File.read(snapshot)).fetch("aggregateDigest") : nil
    current_candidate = capture!("scripts/release-candidate-snapshot.rb", "--repository", "innoflow=#{ROOT}",
      "--policy", policy, "--digest-only").strip rescue nil
    attempts = File.file?(File.join(evidence, "attempts.tsv")) ? File.readlines(File.join(evidence, "attempts.tsv"), chomp: true) : []
    checks.each do |check|
      id = check.fetch("id")
      relevant = attempts.filter_map do |row|
        fields = row.split("\t", -1)
        next unless fields.length == 5 && fields[1] == id
        relative = Pathname.new(fields[4]).cleanpath
        next if relative.absolute? || relative.to_s == ".." || relative.to_s.start_with?("../")
        receipt = File.join(evidence, relative.to_s)
        next unless File.file?(receipt) && !File.symlink?(receipt)
        JSON.parse(File.read(receipt))
      end
      current_toolchain = toolchain_identity(check).first rescue nil
      valid = candidate && candidate == current_candidate && current_toolchain &&
        check_receipt?(check, policy, evidence, snapshot, candidate, current_toolchain)
      seconds = relevant.sum do |entry|
        Time.iso8601(entry.fetch("finishedAt")) - Time.iso8601(entry.fetch("startedAt"))
      end
      state = if valid
        "PASS_VERIFIED"
      elsif candidate && current_candidate != candidate
        "STALE_CANDIDATE"
      else
        relevant.empty? ? "MISSING" : "FAILED_OR_STALE"
      end
      puts [id, state,
        "attempts=#{relevant.length}", "seconds=#{seconds.to_i}",
        "artifacts=#{relevant.filter_map { |entry| entry.dig('artifact', 'path') }.join(',')}"].join("\t")
    end
    exit
end

lock = File.join(evidence, ".runner.lock")
abort_preflight("Runner lock is a symlink") if File.symlink?(lock)
File.open(lock, File::RDWR | File::CREAT, 0o600) do |file|
  abort_preflight("Another preflight runner owns this evidence root") unless file.flock(File::LOCK_EX | File::LOCK_NB)
  snapshot, candidate = snapshot!(policy, evidence, clean: true)
  preflight_environment!(checks, evidence)
  checks.each do |check|
    toolchain, env = toolchain_identity(check)
    if mode == "resume"
      if check_receipt?(check, policy, evidence, snapshot, candidate, toolchain)
        puts "[release-preflight] REUSED #{check.fetch('id')}"
        next
      end
      manifest = File.join(evidence, "manifest.tsv")
      if File.file?(manifest) && File.readlines(manifest).any? { |row| row.start_with?("#{check.fetch('id')}\t") }
        abort_preflight("Recorded #{check.fetch('id')} evidence is stale or damaged; preserve it and start a new evidence root")
      end
    end
    execute_check(check, policy, evidence, snapshot, candidate, toolchain, env)
  end
  if options[:check_id].nil?
    puts capture!("scripts/verify-release-evidence.sh", "--candidate-hash", candidate,
      "--candidate-snapshot", snapshot, "--evidence-root", evidence,
      "--manifest", File.join(evidence, "manifest.tsv"), "--policy", policy).strip
  end
end
