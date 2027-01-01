#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "hosted-release-preflight"
require "rbconfig"
require "yaml"

def assert(value, message)
  raise message unless value
end

def rejects(message)
  begin
    yield
  rescue StandardError => error
    raise "Wrong failure for #{message}: #{error.message}" unless error.message.include?(message)
    return
  end
  raise "Expected rejection: #{message}"
end

def command!(*command, chdir:)
  output, error, status = Open3.capture3(*command, chdir: chdir)
  raise "Fixture command failed #{command.inspect}: #{output} #{error}" unless status.success?
  output
end

def pack_shards(source, destination)
  Dir.children(source).each do |name|
    archive = File.join(destination, name, "evidence.tar.gz")
    ReleaseEvidenceArchive.pack(File.join(source, name), archive)
    File.chmod(0o644, archive) # Emulate GitHub ZIP's permission normalization.
  end
end

class RuntimeProvisioningFixture < HostedReleasePreflight
  attr_accessor :available
  attr_reader :calls, :identifiers

  def initialize(root, responses, success, failure)
    super(root)
    @responses, @success, @failure = responses, success, failure
    @available = false
    @calls, @identifiers = [], []
  end

  def runtime_available?(identifier)
    @identifiers << identifier
    @available
  end

  def run_provisioning(*command)
    @calls << command
    response = @responses.shift or raise "Unexpected provisioning command: #{command.inspect}"
    response.fetch(:output, "").each_line { |line| yield line if block_given? }
    return @failure if response[:failure]
    if command.include?("-downloadPlatform")
      image = File.join(command.last, "fixture.simruntime.dmg")
      case response[:image]
      when :missing then nil
      when :symlink then File.symlink("missing-target", image)
      when :directory then Dir.mkdir(image)
      else
        File.write(image, "fixture")
        File.write(File.join(command.last, "extra.dmg"), "fixture") if response[:image] == :multiple
      end
    elsif command.include?("-importPlatform")
      @available = response.fetch(:available, true)
    end
    @success
  end
end

# A model of CoreSimulator's runtime registrations for the fallback-mount
# repair: no real sw_vers, simctl, sudo or launchctl command runs.
class RuntimeRepairFixture < HostedReleasePreflight
  attr_reader :commands, :images, :pauses, :clones_at_add

  def initialize(root, images:, macos: "27.0.1", respawns: 0, asset_delay: 1, add_kind: "Disk Image",
    dmg: true, add_fails: false, listing_fails: false, available: true)
    super(root)
    @images, @macos, @respawns, @asset_delay, @add_kind = images.map(&:dup), macos, respawns, asset_delay, add_kind
    @dmg, @add_fails, @listing_fails, @available = dmg, add_fails, listing_fails, available
    @runtimes = images.map { |image| [image.fetch("build"), image.fetch("runtimeIdentifier")] }.to_h
    @commands, @pauses, @asset_checks, @clones_at_add = [], 0, Hash.new(0), []
  end

  def repair_pause
    @pauses += 1
  end

  def repair_command(*command)
    @commands << command
    if command == %w[sw_vers -productVersion]
      ["#{@macos}\n", true]
    elsif command == %w[xcrun simctl runtime list -j]
      @listing_fails ? ["", false] : [JSON.generate(@images.map { |image| [image.fetch("identifier"), image] }.to_h), true]
    elsif command == %w[xcrun simctl list runtimes -j]
      ready = @images.select { |image| image["state"] == "Ready" }
      [JSON.generate("runtimes" => ready.map { |image| { "identifier" => image["runtimeIdentifier"], "isAvailable" => @available } }), true]
    elsif command.take(2) == %w[sudo find]
      [@dmg ? "#{command[2]}/Restore/runtime.dmg\n" : "", true]
    elsif command.take(3) == %w[sudo cp -c]
      File.write(command[4], "clone")
      ["", true]
    elsif command.take(2) == %w[sudo chown]
      ["", command[2] == Process.uid.to_s && File.file?(command[3])]
    elsif command.take(3) == %w[sudo test -e]
      build = command[3][%r{/(\w+)\.asset/}, 1]
      ["", @images.any? { |image| image["build"] == build } || (@asset_checks[build] += 1) <= @asset_delay]
    elsif command.take(4) == %w[xcrun simctl runtime delete]
      deleted = @images.find { |image| image["identifier"] == command[4] }
      @images.delete(deleted)
      if deleted && @respawns.positive?
        @respawns -= 1
        @images << deleted.merge("identifier" => "#{deleted['identifier']}-again", "state" => "Unusable")
      end
      ["", true]
    elsif command == %w[xcrun simctl runtime scan-and-mount]
      ["", true]
    elsif command.take(4) == %w[xcrun simctl runtime add]
      return ["", false] if @add_fails
      build = File.basename(command[4], ".dmg")
      @clones_at_add << Dir.children(File.dirname(command[4])).sort
      @images << { "identifier" => "added-#{build}", "build" => build, "kind" => @add_kind, "state" => "Ready",
        "mountPath" => "#{HostedReleasePreflight::RUNTIME_FALLBACK_MOUNTS}#{build}", "runtimeIdentifier" => @runtimes.fetch(build) }
      ["", File.file?(command[4])]
    elsif command == %w[sudo launchctl kickstart -k system/com.apple.CoreSimulator.simdiskimaged]
      ["", true]
    elsif command.take(3) == %w[sudo rm -rf]
      FileUtils.rm_rf(command[3])
      ["", true]
    else
      raise "Unexpected repair command: #{command.inspect}"
    end
  end
end

def runtime_image(identifier, build, kind, state, mount, runtime)
  { "identifier" => identifier, "build" => build, "kind" => kind, "state" => state, "mountPath" => mount,
    "path" => "/System/Library/AssetsV2/#{build}.asset/AssetData",
    "runtimeIdentifier" => "com.apple.CoreSimulator.SimRuntime.#{runtime}" }
end

source = File.expand_path("..", __dir__)
matrix = HostedReleasePreflight.new(source).matrix.fetch("include")
legacy_ids = %w[runtime-ios-18.5 runtime-tvos-18.5 runtime-watchos-11.5 runtime-visionos-2.5]
matrix_ids = matrix.map { |row| row.fetch("check") }
policy_checks = JSON.parse(File.read(File.join(source, "docs/contracts/release-evidence-policy.json"))).fetch("checks")
expected_ids = policy_checks.select { |check| check["stage"] == "local-preflight" }
  .map { |check| check.fetch("id") } - legacy_ids
assert(matrix_ids.length == 28 && matrix_ids.uniq.length == 28 && matrix_ids == expected_ids, "Missing required matrix check")
assert((matrix_ids & legacy_ids).empty?, "Optional legacy runtime entered required matrix")
assert(matrix_ids.grep(/\Aruntime-/) == %w[runtime-ios-27.0 runtime-tvos-27.0 runtime-watchos-27.0 runtime-visionos-27.0], "Current runtime gates changed")
assert(matrix.count { |row| row["runner"] == "macos-26" && row["swift"] == "6.3" && row["xcode"] == "26.6" } == 2, "Wrong minimum toolchain jobs")
assert(matrix.count { |row| row["runner"] == "xcode-27" && row["swift"] == "6.4" && row["xcode"] == "27.0" } == 26, "Wrong current toolchain jobs")
workflow = YAML.safe_load(File.read(File.join(source, ".github/workflows/release-preflight.yml")))
plan_script = workflow.fetch("jobs").fetch("plan").fetch("steps").filter_map { |step| step["run"] }.join("\n")
assert(plan_script.include?("INNOFLOW_REQUIRE_RELEASE_DATE=1 scripts/check-release-sync.sh"), "Missing pre-tag candidate date gate")
assert(plan_script.index("INNOFLOW_REQUIRE_RELEASE_DATE=1") < plan_script.index("hosted-release-preflight.rb matrix"), "Candidate date gate must precede the matrix")
diagnostics = workflow.fetch("jobs").fetch("preflight").fetch("steps").find do |step|
  step["name"] == "Preserve failed or cancelled diagnostics separately"
end
assert(diagnostics.fetch("if") == "${{ failure() || cancelled() }}", "Lost failure/cancellation diagnostics")
assert(diagnostics.fetch("with").fetch("path").lines.map(&:strip) ==
  ["${{ steps.evidence.outputs.root }}", "${{ steps.evidence.outputs.root }}-provisioning",
   "${{ steps.evidence.outputs.root }}.work/*/build-*.log"], "Expected evidence, provisioning and isolated build logs only")
hosted_source = File.read(File.join(source, "scripts/hosted-release-preflight.rb"))
assert(hosted_source.include?("repair_runtime_fallback_mounts!(check)\n      provision_runtime!(check)\n    end\n" \
  "    run!(File.join(@root, \"scripts/run-release-preflight.sh\")"), "The fallback-mount repair must run right before runtime provisioning and execution")

Dir.mktmpdir("innoflow-hosted-selftest-") do |fixture|
  repo = File.join(fixture, "repo")
  FileUtils.mkdir_p(File.join(repo, "scripts"))
  FileUtils.mkdir_p(File.join(repo, "docs/contracts"))
  %w[release-candidate-snapshot.rb release-evidence-tool.rb release-evidence-output-parser.rb
    swift-test-conditions.rb swift_test_conditions.py
    record-release-evidence.sh verify-release-evidence.sh].each do |name|
    FileUtils.cp(File.join(source, "scripts", name), File.join(repo, "scripts", name))
  end
  checks = %w[first-check second-check].map do |id|
    { "id" => id, "stage" => "local-preflight", "requirement" => "required", "profile" => "command",
      "component" => "innoflow", "allowedCommand" => "ruby -e", "commandContract" => {
        "executable" => "ruby", "exactArguments" => ["-e", "puts '#{id}'"] } }
  end
  optional = checks.first.merge("id" => "optional-check", "requirement" => "optional")
  policy = { "schema" => "inno-flow-release-evidence-policy-v3",
    "stageOrder" => %w[local-preflight pre-publication post-publication],
    "profiles" => { "command" => { "evidenceKind" => "automated", "resultFormat" => "command-exit", "artifactContent" => "non-empty" } },
    "checks" => checks + [optional], "matrices" => [] }
  policy_path = File.join(repo, "docs/contracts/release-evidence-policy.json")
  File.write(policy_path, JSON.pretty_generate(policy) + "\n")
  command!("git", "init", "-q", chdir: repo)
  command!("git", "config", "user.name", "Hosted fixture", chdir: repo)
  command!("git", "config", "user.email", "fixture@example.invalid", chdir: repo)
  command!("git", "add", "scripts", "docs", chdir: repo)
  command!("git", "commit", "-qm", "fixture", chdir: repo)
  sha = command!("git", "rev-parse", "HEAD", chdir: repo).strip
  # CI emulation is confined to this disposable fixture process and never
  # executes the production release matrix or installs a real runtime.
  ENV.update("GITHUB_ACTIONS" => "true", "RUNNER_ENVIRONMENT" => "github-hosted",
    "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => sha, "RUNNER_TEMP" => fixture)
  runner = HostedReleasePreflight.new(repo)
  assert(runner.matrix.fetch("include").map { |row| row.fetch("check") } == %w[first-check second-check], "Optional fixture entered required matrix")
  ENV["RUNNER_ENVIRONMENT"] = "self-hosted"
  rejects("CI-only") { runner.hosted! }
  ENV["RUNNER_ENVIRONMENT"] = "github-hosted"
  ENV["GITHUB_ACTIONS"] = "false"
  rejects("CI-only") { runner.hosted! }
  ENV["GITHUB_ACTIONS"] = "true"
  ENV["GITHUB_REF"] = "refs/heads/feature"
  rejects("Only exact main") { runner.hosted! }
  ENV["GITHUB_REF"] = "refs/heads/main"
  ENV["GITHUB_SHA"] = "0" * 40
  rejects("Only exact main") { runner.hosted! }
  ENV["GITHUB_SHA"] = sha

  shards = File.join(fixture, "shards")
  FileUtils.mkdir_p(shards)
  checks.each do |check|
    id = check.fetch("id")
    shard = File.join(shards, "innoflow-preflight-shard-#{sha}-#{id}")
    FileUtils.mkdir_p(shard)
    snapshot_path = File.join(shard, "candidate.json")
    snapshot = command!("scripts/release-candidate-snapshot.rb", "--repository", "innoflow=#{repo}", "--policy", policy_path, chdir: repo)
    File.write(snapshot_path, snapshot)
    old_mask = File.umask(0o077)
    command!("scripts/record-release-evidence.sh", "--check-id", id, "--candidate-hash", JSON.parse(snapshot).fetch("aggregateDigest"),
      "--candidate-snapshot", snapshot_path, "--repository", "innoflow=#{repo}", "--component-label", "innoflow",
      "--evidence-root", shard, "--manifest", "manifest.tsv", "--attempt-id", id, "--attempt-index", "attempts.tsv",
      "--artifact", "runs/#{id}/output.log", "--receipt", "runs/#{id}/receipt.json", "--toolchain", "fixture",
      "--policy", policy_path, "--", "ruby", "-e", "puts '#{id}'", chdir: repo)
    File.umask(old_mask)
  end
  archives = File.join(fixture, "archives")
  pack_shards(shards, archives)
  runner.merge(archives, File.join(fixture, "complete"))
  optional_archives = File.join(fixture, "optional-archives")
  FileUtils.cp_r(archives, optional_archives)
  FileUtils.cp_r(File.join(archives, "innoflow-preflight-shard-#{sha}-first-check"),
    File.join(optional_archives, "innoflow-preflight-shard-#{sha}-optional-check"))
  rejects("Missing or unexpected shard artifacts") do
    runner.merge(optional_archives, File.join(fixture, "optional-rejected"))
  end
  original = File.join(shards, "innoflow-preflight-shard-#{sha}-first-check")
  %w[receipt.json output.log].each do |name|
    assert(File.binread(File.join(original, "runs/first-check", name)) == File.binread(File.join(fixture, "complete/runs/first-check", name)), "Evidence bytes changed")
    assert((File.stat(File.join(fixture, "complete/runs/first-check", name)).mode & 0o777) == 0o600, "Evidence mode changed by transport")
  end
  rejects("already exists") { runner.merge(archives, File.join(fixture, "complete")) }
  rejects("outside checkout") { runner.merge(archives, File.join(repo, "inside")) }

  mutations = {
    "Missing or unexpected" => ->(copy) { FileUtils.remove_entry(File.join(copy, "innoflow-preflight-shard-#{sha}-second-check")) },
    "Shard snapshot mismatch" => ->(copy) { File.write(File.join(copy, File.basename(original), "candidate.json"), "{}") },
    "exactly its PASS" => ->(copy) { path = File.join(copy, File.basename(original), "manifest.tsv"); File.write(path, File.read(path).sub("\tPASS\t", "\tFAIL\t")) },
    "Unexpected shard attempts" => ->(copy) { path = File.join(copy, File.basename(original), "attempts.tsv"); File.write(path, File.read(path).sub("\tfirst-check\t", "\tsecond-check\t")) },
    "Unsafe" => ->(copy) { File.symlink("/tmp", File.join(copy, File.basename(original), "external")) },
    "Command failed" => ->(copy) { File.write(File.join(copy, File.basename(original), "runs/first-check/output.log"), "tampered") },
  }
  mutations.each_with_index do |(message, mutation), index|
    copy = File.join(fixture, "mutation-#{index}")
    FileUtils.cp_r(shards, copy)
    mutation.call(copy)
    rejects(message) do
      packed = File.join(fixture, "packed-mutation-#{index}")
      pack_shards(copy, packed)
      runner.merge(packed, File.join(fixture, "rejected-#{index}"))
    end
  end

  ["../escape", "/tmp/innoflow-escape", "nested/../../escape"].each_with_index do |name, index|
    archive = File.join(fixture, "unsafe-#{index}.tar.gz")
    Zlib::GzipWriter.open(archive) do |gzip|
      Gem::Package::TarWriter.new(gzip) do |tar|
        tar.add_file_simple(name, 0o644, 1) { |entry| entry.write("x") }
      end
    end
    rejects("Unsafe archive path") { ReleaseEvidenceArchive.unpack(archive, File.join(fixture, "unsafe-output-#{index}")) }
  end
  link_archive = File.join(fixture, "link.tar.gz")
  Zlib::GzipWriter.open(link_archive) do |gzip|
    Gem::Package::TarWriter.new(gzip) { |tar| tar.add_symlink("link", "/tmp", 0o777) }
  end
  rejects("Unsafe archive type") { ReleaseEvidenceArchive.unpack(link_archive, File.join(fixture, "link-output")) }

  # Runtime command fixtures: no actual xcodebuild download/import is called.
  success = Open3.capture3(RbConfig.ruby, "-e", "exit 0").last
  failure = Open3.capture3(RbConfig.ruby, "-e", "exit 65").last
  runtime = { "id" => "runtime-tvos-18.5", "environment" => { "os" => "18.5", "platform" => "tvOS Simulator" } }
  unavailable = { failure: true, output: "tvOS 18.5 (arm64Only) is not available for download.\n" }
  runtime_runner = RuntimeProvisioningFixture.new(repo, [{}, {}], success, failure)
  runtime_runner.provision_runtime!(runtime)
  calls = runtime_runner.calls
  assert(calls.length == 2 && calls.first.take(7) == %w[xcodebuild -downloadPlatform tvOS -buildVersion 18.5 -architectureVariant arm64], "Runtime version not pinned")
  assert(!File.exist?(calls.first.last), "Runtime download not cleaned up")
  runtime_runner.provision_runtime!(runtime)
  assert(calls.length == 2, "Installed runtime downloaded again")
  fallback = RuntimeProvisioningFixture.new(repo, [unavailable, {}, {}], success, failure)
  fallback.provision_runtime!(runtime)
  downloads = fallback.calls.select { |call| call.include?("-downloadPlatform") }
  assert(downloads.map { |call| call.take(7) } == %w[arm64 universal].map { |variant|
    ["xcodebuild", "-downloadPlatform", "tvOS", "-buildVersion", "18.5", "-architectureVariant", variant]
  }, "Fallback changed the OS version/platform or was not bounded")
  assert(downloads.map(&:last).uniq.length == 2 && downloads.none? { |call| File.exist?(call.last) }, "Fallback reused or leaked a download directory")
  assert(fallback.identifiers == ["com.apple.CoreSimulator.SimRuntime.tvOS-18-5"] * 2, "Exact runtime identifier not verified")
  # Cover every policy runtime, including Apple's visionOS download name vs
  # CoreSimulator's xrOS identifier. These are command fixtures, not OS tests.
  JSON.parse(File.read(File.join(source, "docs/contracts/release-evidence-policy.json"))).fetch("checks").each do |check|
    info = ReleaseRuntimeCatalog.runtime_info(check)
    next unless info
    platform, version = check.fetch("id").delete_prefix("runtime-").split("-", 2)
    platform = { "ios" => "iOS", "tvos" => "tvOS", "watchos" => "watchOS", "visionos" => "visionOS" }.fetch(platform)
    response = { failure: true, output: "#{platform} #{version} (arm64Only) is not available for download.\n" }
    mapped = RuntimeProvisioningFixture.new(repo, [response, {}, {}], success, failure)
    mapped.provision_runtime!(check)
    assert(mapped.calls[1].take(7) == ["xcodebuild", "-downloadPlatform", platform, "-buildVersion", version, "-architectureVariant", "universal"], "Runtime fallback mapping drifted")
    assert(mapped.identifiers == [info.first] * 2, "Runtime identifier drifted")
  end

  ["Network unavailable", "iOS 18.5 (arm64Only) is not available for download.",
    "tvOS 27.0 (arm64Only) is not available for download.",
    "tvOS 18.5 (universal) is not available for download."].each do |output|
    rejected = RuntimeProvisioningFixture.new(repo, [{ failure: true, output: output }], success, failure)
    rejects("Runtime download failed") { rejected.provision_runtime!(runtime) }
    assert(rejected.calls.length == 1 && !File.exist?(rejected.calls.first.last), "Unrelated failure retried or leaked files")
  end
  rejected = RuntimeProvisioningFixture.new(repo, [unavailable, unavailable], success, failure)
  rejects("(universal)") { rejected.provision_runtime!(runtime) }
  assert(rejected.calls.length == 2, "Unavailable universal retried again or imported")
  [{ failure: true }, { available: false }].each do |response|
    rejected = RuntimeProvisioningFixture.new(repo, [{}, response], success, failure)
    rejects(response[:failure] ? "Runtime import failed" : "Exact runtime unavailable") { rejected.provision_runtime!(runtime) }
    assert(rejected.calls.length == 2 && !File.exist?(rejected.calls.first.last), "Import failure retried or leaked download")
  end
  { missing: "exactly one", multiple: "exactly one", symlink: "symlink", directory: "Unsafe runtime image" }.each do |kind, message|
    rejected = RuntimeProvisioningFixture.new(repo, [{ image: kind }], success, failure)
    rejects(message) { rejected.provision_runtime!(runtime) }
    assert(rejected.calls.length == 1, "Unsafe image imported")
  end

  # macOS 27 fallback-mount repair (actions/runner-images#14946, PR 15416):
  # registration models only, never a real simctl, sudo or launchctl call.
  volumes = HostedReleasePreflight::RUNTIME_FALLBACK_MOUNTS
  cryptex = "/private/var/run/com.apple.security.cryptexd/mnt/"
  patchable = "Patchable Cryptex Disk Image"
  duplicated = [
    runtime_image("tv-ready", "24J360", patchable, "Ready", "#{volumes}tvOS_24J360", "tvOS-27-0"),
    runtime_image("tv-unusable", "24J360", patchable, "Unusable", "#{volumes}tvOS_24J360", "tvOS-27-0"),
    runtime_image("watch-ready", "24R362", patchable, "Ready", "#{volumes}watchOS_24R362", "watchOS-27-0"),
    runtime_image("ios", "24A434", patchable, "Ready", "#{cryptex}iOS_24A434", "iOS-27-0"),
    runtime_image("tv-plain", "24K150", "Disk Image", "Ready", "#{volumes}tvOS_24K150", "tvOS-27-2"),
  ]
  tvos = { "id" => "runtime-tvos-27.0", "environment" => { "os" => "27.0", "platform" => "tvOS Simulator" } }
  ios = { "id" => "runtime-ios-27.0", "environment" => { "os" => "27.0", "platform" => "iOS Simulator" } }
  untouched = RuntimeRepairFixture.new(repo, images: duplicated)
  untouched.repair_runtime_fallback_mounts!({ "id" => "first-check" })
  assert(untouched.commands.empty?, "Runtime repair ran for a check that boots no simulator")
  untouched = RuntimeRepairFixture.new(repo, images: duplicated, macos: "26.6")
  untouched.repair_runtime_fallback_mounts!(tvos)
  assert(untouched.commands == [%w[sw_vers -productVersion]], "Runtime repair ran before macOS 27")
  clean = duplicated.reject { |image| image["kind"] == patchable && image["mountPath"].start_with?(volumes) }
  untouched = RuntimeRepairFixture.new(repo, images: clean)
  untouched.repair_runtime_fallback_mounts!(tvos)
  assert(untouched.commands == [%w[sw_vers -productVersion], %w[xcrun simctl runtime list -j]] && untouched.images == clean,
    "Runtime repair changed an image without fallback mounts")

  repaired = RuntimeRepairFixture.new(repo, images: duplicated, respawns: 1, asset_delay: 3)
  repaired.repair_runtime_fallback_mounts!(tvos)
  commands = repaired.commands
  clones = commands.select { |command| command.take(3) == %w[sudo cp -c] }
  assert(clones.map { |command| [command[3], File.basename(command[4])] } ==
    %w[24J360 24R362].map { |build| ["/System/Library/AssetsV2/#{build}.asset/AssetData/Restore/runtime.dmg", "#{build}.dmg"] },
    "Runtime repair did not clone each fallback build's own image once, in order")
  assert(clones.all? { |command| command[4].start_with?(fixture + "/") && !File.exist?(File.dirname(command[4])) },
    "Runtime repair clone left outside or behind in RUNNER_TEMP")
  deletes = commands.each_index.select { |index| commands[index].take(4) == %w[xcrun simctl runtime delete] }
  assert(commands.map { |command| command[4] if command.take(4) == %w[xcrun simctl runtime delete] }.compact ==
    %w[tv-ready tv-unusable tv-ready-again watch-ready], "Runtime repair left a registration or deleted another runtime")
  assert(deletes.first > commands.index(clones.first), "Runtime repair deleted a runtime before cloning its image")
  adds = commands.each_index.select { |index| commands[index].take(4) == %w[xcrun simctl runtime add] }
  assert(adds.map { |index| File.basename(commands[index][4]) } == %w[24J360.dmg 24R362.dmg], "Runtime repair did not add each clone once")
  assert(commands.count { |command| command == %w[xcrun simctl runtime scan-and-mount] } == 2, "Runtime repair did not rescan while its MobileAsset was left")
  kickstarts = commands.each_index.select { |index| commands[index].include?("kickstart") }
  assert(kickstarts.length == 1 && kickstarts.first > adds.last, "simdiskimaged was not restarted once after every add")
  assert(repaired.clones_at_add == [%w[24J360.dmg], %w[24R362.dmg]], "Runtime repair kept an added clone while cloning the next image")
  assert(commands.last == %w[xcrun simctl list runtimes -j], "Runtime repair did not wait for the check's own runtime to be available")
  %w[24J360 24R362].each do |build|
    registrations = repaired.images.select { |image| image["build"] == build }
    assert(registrations.length == 1 && registrations.first["kind"] == "Disk Image", "Runtime #{build} is not registered once as a disk image")
  end
  assert(repaired.images.map { |image| image["identifier"] }.include?("ios") && repaired.images.map { |image| image["identifier"] }.include?("tv-plain"),
    "Runtime repair touched a runtime that is not on a fallback mount")
  machine = RuntimeRepairFixture.new(repo, images: duplicated)
  machine.repair_runtime_fallback_mounts!(ios)
  assert(machine.images.count { |image| image["kind"] == "Disk Image" && %w[24J360 24R362].include?(image["build"]) } == 2,
    "A runtime check must repair every fallback runtime, whatever its own runtime")
  assert(machine.commands.none? { |command| command == %w[xcrun simctl list runtimes -j] },
    "Runtime repair required another check's runtime to be available")

  missing = RuntimeRepairFixture.new(repo, images: duplicated, dmg: false)
  rejects("Simulator runtime 24J360 has no DMG") { missing.repair_runtime_fallback_mounts!(tvos) }
  assert(missing.commands.none? { |command| command.include?("delete") || command.include?("add") }, "Runtime repair deleted a runtime it could not restore")
  stubborn = RuntimeRepairFixture.new(repo, images: duplicated, respawns: 1000)
  rejects("Simulator runtime 24J360 is still registered or its MobileAsset is left") { stubborn.repair_runtime_fallback_mounts!(tvos) }
  assert(stubborn.pauses == 30 && stubborn.commands.none? { |command| command.include?("add") }, "Runtime repair deletion was unbounded or added a duplicate")
  refused = RuntimeRepairFixture.new(repo, images: duplicated, add_fails: true)
  rejects("xcrun simctl runtime add") { refused.repair_runtime_fallback_mounts!(tvos) }
  clone = refused.commands.find { |command| command.take(3) == %w[sudo cp -c] }
  assert(!File.exist?(File.dirname(clone[4])) && refused.commands.none? { |command| command.include?("kickstart") },
    "A failed runtime add leaked its clone or continued")
  unverified = RuntimeRepairFixture.new(repo, images: duplicated, add_kind: patchable)
  rejects("Simulator runtimes 24J360, 24R362 are not registered once as a ready disk image") { unverified.repair_runtime_fallback_mounts!(tvos) }
  verification = unverified.commands.drop(unverified.commands.index { |command| command.include?("kickstart") } + 1)
  assert(verification.count { |command| command == %w[xcrun simctl runtime list -j] } == 13, "Runtime repair verification was not bounded")
  unavailable = RuntimeRepairFixture.new(repo, images: duplicated, available: false)
  rejects("Simulator runtime com.apple.CoreSimulator.SimRuntime.tvOS-27-0 is not available after its repair") do
    unavailable.repair_runtime_fallback_mounts!(tvos)
  end
  assert(unavailable.commands.count { |command| command == %w[xcrun simctl list runtimes -j] } == 13, "Runtime availability wait was not bounded")
  unreadable = RuntimeRepairFixture.new(repo, images: duplicated, listing_fails: true)
  rejects("Simulator runtime images cannot be listed") { unreadable.repair_runtime_fallback_mounts!(tvos) }

  # A rejected local invocation must not write even setup diagnostics.
  early = File.join(fixture, "early-failure")
  ENV["GITHUB_ACTIONS"] = "false"
  rejects("CI-only") { runner.execute("first-check", early) }
  assert(!File.exist?("#{early}-provisioning"), "Local invocation wrote diagnostics")
  ENV["GITHUB_ACTIONS"] = "true"
  ENV["RUNNER_ENVIRONMENT"] = "self-hosted"
  rejects("CI-only") { runner.execute("first-check", early) }
  assert(!File.exist?("#{early}-provisioning"), "Self-hosted invocation wrote diagnostics")
  ENV["RUNNER_ENVIRONMENT"] = "github-hosted"

  # Real Git command failures in disposable fixtures must retain diagnostics
  # without reaching Xcode, runtime provisioning, or release execution.
  { "missing-git" => "git rev-parse HEAD failed", "broken-index" => "git status" }.each do |name, message|
    broken = File.join(fixture, name)
    if name == "missing-git"
      FileUtils.mkdir_p(File.join(broken, "docs/contracts"))
      FileUtils.cp(policy_path, File.join(broken, "docs/contracts/release-evidence-policy.json"))
    else
      FileUtils.cp_r(repo, broken)
      File.write(File.join(broken, ".git/index"), "broken-index")
    end
    failed_evidence = File.join(fixture, "evidence-#{name}")
    rejects(message) { HostedReleasePreflight.new(broken).execute("first-check", failed_evidence) }
    path = "#{failed_evidence}-provisioning/provisioning.log"
    assert(File.file?(path), "#{name} failure lost diagnostics")
    log = File.read(path)
    assert(log.include?(sha) && log.include?(message) && log.include?("status=pid"), "Git command output/status missing")
    assert(!File.exist?(failed_evidence) && !log.include?("xcodebuild"), "Invalid Git candidate reached execution")
  end
  { "GITHUB_REF" => "refs/heads/feature", "GITHUB_SHA" => "0" * 40 }.each do |key, value|
    original = ENV.fetch(key)
    ENV[key] = value
    failed_evidence = File.join(fixture, "invalid-#{key}")
    rejects("Only exact main") { runner.execute("first-check", failed_evidence) }
    assert(File.read("#{failed_evidence}-provisioning/provisioning.log").include?("Only exact main"), "Candidate guard failure lost diagnostics")
    assert(!File.exist?(failed_evidence), "Invalid candidate produced evidence")
    ENV[key] = original
  end
  dirty_file = File.join(repo, "dirty-guard.txt")
  File.write(dirty_file, "must be preserved")
  failed_evidence = File.join(fixture, "dirty-candidate")
  rejects("Candidate must be clean") { runner.execute("first-check", failed_evidence) }
  assert(File.read("#{failed_evidence}-provisioning/provisioning.log").include?("dirty-guard.txt"), "Dirty status output missing")
  assert(File.read(dirty_file) == "must be preserved" && !File.exist?(failed_evidence), "Dirty candidate changed or executed")
  File.unlink(dirty_file) # Task-owned fixture only, never the user's checkout.
  ENV["DEVELOPER_DIR"] = "deliberately-wrong-xcode"
  rejects("Unexpected selected Xcode") { runner.execute("first-check", early) }
  log = File.read("#{early}-provisioning/provisioning.log")
  assert(log.include?(sha) && log.include?("first-check") && log.include?("Unexpected selected Xcode"), "Early failure lost metadata/error")
  assert(!File.exist?(early), "Setup failure produced a success evidence directory")
  rejects("File exists") { runner.execute("first-check", early) }
  rejects("outside checkout") { runner.execute("first-check", File.join(repo, "early")) }

  # Exercise real streaming/exit status using a harmless child process; never
  # fake hosted state around production downloads or preflight execution.
  streamed = File.join(fixture, "streamed")
  ENV["INNOFLOW_FIXTURE_SECRET"] = "must-not-appear-in-log"
  rejects("stream failure") do
    runner.with_provisioning_diagnostics("first-check", streamed) do
      result = runner.run_provisioning(RbConfig.ruby, "-e", '$stdout.sync = true; puts "stdout-marker"; warn "stderr-marker"; exit 65')
      assert(!result.success? && result.exitstatus == 65, "Streaming lost child exit status")
      raise "stream failure"
    end
  end
  ENV.delete("INNOFLOW_FIXTURE_SECRET")
  log = File.read("#{streamed}-provisioning/provisioning.log")
  assert(%w[stdout-marker stderr-marker stream\ failure].all? { |text| log.include?(text) }, "Streaming failure lost diagnostics")
  assert(!log.include?("must-not-appear-in-log"), "Diagnostics dumped unrestricted environment")
  assert(!File.exist?(streamed), "Diagnostics mixed with verified receipts")
end
puts "[hosted-release-preflight-selftest] 28-required-check mapping, optional legacy exclusion, hosted/main/SHA guards, immutable receipt merge, adversarial evidence, exact-version bounded runtime fallback, macOS 27 fallback-mount runtime repair and durable early diagnostics passed"
