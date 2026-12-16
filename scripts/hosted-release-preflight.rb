#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "find"
require "json"
require "open3"
require "optparse"
require "time"
require "tmpdir"
require_relative "release-runtime-catalog"
require_relative "release-evidence-archive"

# Isolate each check to avoid accumulating eight runtime images and all SDK /
# sanitizer build products on one ephemeral Mac. Aggregate only unchanged bytes.
class HostedReleasePreflight
  MANIFEST_HEADER = "check_id\tstatus\tcandidate_hash\treceipt_path"
  ATTEMPT_HEADER = "attempt_id\tcheck_id\tstatus\tcandidate_hash\tattempt_receipt_path"

  def initialize(root)
    @root = File.realpath(root)
    @policy = File.join(@root, "docs/contracts/release-evidence-policy.json")
    @checks = JSON.parse(File.read(@policy)).fetch("checks").select do |check|
      check["stage"] == "local-preflight" && check["requirement"] == "required"
    end
    ids = @checks.map { |check| check.fetch("id") }
    raise "Invalid check inventory" if ids.empty? || ids.uniq != ids || ids.any? { |id| !id.match?(/\A[a-z0-9.-]+\z/) }
  end

  def matrix
    { "include" => @checks.map do |check|
      minimum = %w[swift-6.3-toolchain sample-swift-6.3].include?(check.fetch("id"))
      { "check" => check.fetch("id"), "runner" => minimum ? "macos-26" : "xcode-27",
        "xcode" => minimum ? "26.6" : "27.0", "swift" => minimum ? "6.3" : "6.4" }
    end }
  end

  def capture!(*command)
    output, error, status = Open3.capture3(*command, chdir: @root)
    @provision_log&.write("$ #{JSON.generate(command)}\n#{output}#{error}\nstatus=#{status}\n")
    raise "#{command.join(' ')} failed: #{error.strip}" unless status.success?
    output
  end

  def run!(*command)
    raise "Command failed: #{command.join(' ')}" unless system(*command, chdir: @root)
  end

  def hosted_environment!
    raise "Execution is GitHub-hosted CI-only" unless ENV["GITHUB_ACTIONS"] == "true" && ENV["RUNNER_ENVIRONMENT"] == "github-hosted"
  end

  def hosted!
    hosted_environment!
    raise "Only exact main candidates are accepted" unless ENV["GITHUB_REF"] == "refs/heads/main" &&
      ENV["GITHUB_SHA"] == capture!("git", "rev-parse", "HEAD").strip
    raise "Candidate must be clean" unless capture!("git", "status", "--porcelain=v1", "--untracked-files=all").empty?
  end

  def runtime_available?(identifier)
    JSON.parse(capture!("xcrun", "simctl", "list", "runtimes", "-j")).fetch("runtimes").any? do |runtime|
      runtime["identifier"] == identifier && runtime["isAvailable"] == true
    end
  end

  # Stream both channels to CI and durable diagnostics without buffering a
  # potentially large download/import log in memory. Never invoke a shell.
  def run_provisioning(*command)
    @provision_log&.puts("$ #{JSON.generate(command)}")
    Open3.popen2e(*command, chdir: @root) do |input, output, wait|
      input.close
      output.each_line do |line|
        $stdout.write(line)
        @provision_log&.write(line)
        yield line if block_given?
      end
      status = wait.value
      @provision_log&.puts("\nstatus=#{status}")
      status
    end
  end

  def with_provisioning_diagnostics(id, evidence)
    diagnostics = outside!("#{evidence}-provisioning")
    # A fresh sibling keeps setup failures out of successful receipt archives.
    # mkdir/exclusive open refuse reuse, including dangling symlinks.
    Dir.mkdir(diagnostics, 0o700)
    File.open(File.join(diagnostics, "provisioning.log"), "wx", 0o600) do |log|
      @provision_log = log
      log.sync = true
      log.puts(JSON.generate({ "check" => id, "started_at" => Time.now.utc.iso8601,
        "environment" => ENV.to_h.slice("GITHUB_SHA", "GITHUB_REF", "GITHUB_RUN_ID",
          "GITHUB_RUN_ATTEMPT", "RUNNER_ENVIRONMENT", "RUNNER_OS", "RUNNER_ARCH",
          "ImageOS", "ImageVersion", "DEVELOPER_DIR") }))
      begin
        yield
      rescue StandardError => error
        log.puts("ERROR #{error.class}: #{error.message}")
        raise
      ensure
        @provision_log = nil
      end
    end
  end

  def provision_runtime!(check)
    info = ReleaseRuntimeCatalog.runtime_info(check)
    return unless info
    identifier = info.first
    return if runtime_available?(identifier)
    platform, version = check.fetch("id").delete_prefix("runtime-").split("-", 2)
    platform = { "ios" => "iOS", "tvos" => "tvOS", "watchos" => "watchOS", "visionos" => "visionOS" }.fetch(platform)
    # Some older versions lack the arm64Only distribution. Retry once using
    # Apple's universal format, but only for that exact availability response.
    # Network/auth/import failures remain failures; the OS version never moves.
    %w[arm64 universal].each do |variant|
      imported = Dir.mktmpdir("innoflow-runtime-", ENV.fetch("RUNNER_TEMP")) do |download|
        unavailable = false
        status = run_provisioning("xcodebuild", "-downloadPlatform", platform, "-buildVersion", version,
          "-architectureVariant", variant, "-exportPath", download) do |line|
          unavailable ||= line.strip == "#{platform} #{version} (arm64Only) is not available for download."
        end
        next false if !status.success? && variant == "arm64" && unavailable
        raise "Runtime download failed: #{platform} #{version} (#{variant}), #{status}" unless status.success?
        images = Dir.glob(File.join(download, "**", "*.dmg"))
        raise "Expected exactly one #{platform} #{version} image" unless images.one?
        image = images.first
        raise "Runtime image is a symlink" if File.symlink?(image)
        raise "Unsafe runtime image" unless File.file?(image) && File.realpath(image).start_with?(File.realpath(download) + "/")
        status = run_provisioning("xcodebuild", "-importPlatform", image)
        raise "Runtime import failed: #{platform} #{version}, #{status}" unless status.success?
        true
      end
      break if imported
    end
    raise "Exact runtime unavailable after import: #{identifier}" unless runtime_available?(identifier)
  end

  RUNTIME_FALLBACK_MOUNTS = "/Library/Developer/CoreSimulator/Volumes/"

  # One command of the runtime repair. Its output and status go to the
  # provisioning log; the caller decides what a failure means.
  def repair_command(*command)
    output, error, status = Open3.capture3(*command, chdir: @root)
    @provision_log&.write("$ #{JSON.generate(command)}\n#{output}#{error}\nstatus=#{status}\n")
    [output, status.success?]
  end

  def repair_command!(*command)
    output, success = repair_command(*command)
    raise "#{command.join(' ')} failed" unless success
    output
  end

  def repair_pause
    sleep(10)
  end

  # Registered runtime disk images, or nil while simdiskimaged cannot list them.
  def runtime_images
    output, success = repair_command("xcrun", "simctl", "runtime", "list", "-j")
    return nil unless success
    images = JSON.parse(output)
    images.is_a?(Hash) ? images.values.select { |image| image.is_a?(Hash) } : nil
  rescue JSON::ParserError
    nil
  end

  def repaired_runtime_available?(identifier)
    output, success = repair_command("xcrun", "simctl", "list", "runtimes", "-j")
    success && JSON.parse(output).fetch("runtimes", []).any? do |runtime|
      runtime["identifier"] == identifier && runtime["isAvailable"] == true
    end
  rescue JSON::ParserError
    false
  end

  # actions/runner-images#14946, Apple 191574717: on macOS 27 hosted images a
  # simulator runtime can be registered twice and run from a disk-image
  # fallback mount. simdiskimaged then remounts it as a cryptex about every ten
  # minutes, which drops the runtime for up to a minute and shuts down booted
  # simulators, whatever their runtime. Before a runtime check boots one,
  # register every such runtime once, as a plain disk image from its own DMG,
  # as the image fix (actions/runner-images PR 15416) does. The build never
  # changes; a runtime that is not then registered once as a ready disk image,
  # or the check's own runtime not then available, fails the check.
  def repair_runtime_fallback_mounts!(check)
    runtime, = ReleaseRuntimeCatalog.runtime_info(check)
    return unless runtime
    return if repair_command!("sw_vers", "-productVersion").split(".").first.to_i < 27
    images = runtime_images or raise "Simulator runtime images cannot be listed"
    builds = images.select do |image|
      image["kind"].to_s.include?("Cryptex") && image["mountPath"].to_s.start_with?(RUNTIME_FALLBACK_MOUNTS)
    end.map { |image| image.fetch("build") }.uniq.sort
    @provision_log&.puts("Runtimes on a disk-image fallback mount: #{builds.empty? ? 'none' : builds.join(' ')}")
    return if builds.empty?
    # Provisioning that does not find the check's own runtime downloads a second copy.
    own = images.any? { |image| builds.include?(image["build"]) && image["runtimeIdentifier"] == runtime }
    directory = Dir.mktmpdir("innoflow-runtime-repair-", ENV.fetch("RUNNER_TEMP"))
    begin
      builds.each { |build| reregister_runtime!(images, build, directory) }
    ensure
      # A clone that sudo created but could not hand over is root-owned.
      repair_command("sudo", "rm", "-rf", directory)
    end
    # Like a VM boot, the restart makes simdiskimaged read its registrations again.
    repair_command!("sudo", "launchctl", "kickstart", "-k", "system/com.apple.CoreSimulator.simdiskimaged")
    verify_disk_image_runtimes!(builds, own ? runtime : nil)
  end

  def reregister_runtime!(images, build, directory)
    paths = images.select { |image| image["build"] == build }.map { |image| image["path"].to_s }.reject(&:empty?).uniq
    source = nil
    paths.each do |path|
      output, = repair_command("sudo", "find", path, "-name", "*.dmg", "-size", "+100M")
      source = output.lines.map(&:strip).find { |line| !line.empty? }
      break if source
    end
    raise "Simulator runtime #{build} has no DMG" unless source
    # Deleting the runtime also deletes its MobileAsset; an APFS clone keeps the image.
    copy = File.join(directory, "#{build}.dmg")
    repair_command!("sudo", "cp", "-c", source, copy)
    repair_command!("sudo", "chown", Process.uid.to_s, copy)
    # simdiskimaged registers the MobileAsset again until its DMG is gone, and
    # the clone cannot be added while a registration of its build is left.
    rounds = 0
    asset_waits = 0
    loop do
      registrations = runtime_images&.select { |image| image["build"] == build }
      _, asset_left = repair_command("sudo", "test", "-e", source)
      break if registrations&.empty? && !asset_left
      raise "Simulator runtime #{build} is still registered or its MobileAsset is left" if rounds == 30
      rounds += 1
      if registrations&.any?
        registrations.each { |image| repair_command("xcrun", "simctl", "runtime", "delete", image.fetch("identifier")) }
      elsif registrations && ((asset_waits += 1) % 3).zero?
        repair_command("xcrun", "simctl", "runtime", "scan-and-mount")
      end
      repair_pause
    end
    repair_command!("xcrun", "simctl", "runtime", "add", copy)
    # simdiskimaged keeps its own copy; one clone at a time bounds the disk space.
    FileUtils.rm_f(copy)
  end

  def verify_disk_image_runtimes!(builds, runtime)
    unfixed = builds
    13.times do
      repair_pause
      images = runtime_images || []
      unfixed = builds.reject do |build|
        registrations = images.select { |image| image["build"] == build }
        registrations.length == 1 && registrations.first["kind"] == "Disk Image" && registrations.first["state"] == "Ready"
      end
      return if unfixed.empty? && (runtime.nil? || repaired_runtime_available?(runtime))
    end
    raise "Simulator runtimes #{unfixed.join(', ')} are not registered once as a ready disk image" unless unfixed.empty?
    raise "Simulator runtime #{runtime} is not available after its repair"
  end

  def execute(id, evidence)
    hosted_environment!
    entry = matrix.fetch("include").find { |item| item.fetch("check") == id }
    raise "Unknown check: #{id}" unless entry
    evidence = outside!(evidence)
    raise "Evidence root already exists" if File.exist?(evidence)
    with_provisioning_diagnostics(id, evidence) do
      hosted!
      xcode = "/Applications/Xcode_#{entry.fetch('xcode')}.app/Contents/Developer"
      raise "Unexpected selected Xcode" unless ENV["DEVELOPER_DIR"] == xcode && File.directory?(xcode)
      raise "Unexpected Xcode version" unless capture!("xcodebuild", "-version").lines.first.to_s.strip == "Xcode #{entry.fetch('xcode')}"
      swift = capture!("swift", "--version").lines.first.to_s
      raise "Swift #{entry.fetch('swift')} is required: #{swift}" unless swift.match?(/\bversion #{Regexp.escape(entry.fetch('swift'))}(?:\.|\b)/)
      raise "Inherited toolchain/SDK override" unless ENV["TOOLCHAINS"].to_s.empty? && ENV["SDKROOT"].to_s.empty?
      check = @checks.find { |item| item.fetch("id") == id }
      repair_runtime_fallback_mounts!(check)
      provision_runtime!(check)
    end
    run!(File.join(@root, "scripts/run-release-preflight.sh"), "execute", "--check-id", id, "--evidence-root", evidence)
  end

  def outside!(path)
    expanded = File.expand_path(path)
    resolved = File.exist?(expanded) ? File.realpath(expanded) : File.join(File.realpath(File.dirname(expanded)), File.basename(expanded))
    raise "Evidence must be outside checkout" if resolved == @root || resolved.start_with?(@root + "/")
    raise "Evidence path is a symlink" if File.symlink?(expanded)
    resolved
  end

  def rows!(path, header, columns)
    lines = File.readlines(path, chomp: true)
    raise "Invalid header: #{path}" unless lines.shift == header
    lines.map do |line|
      fields = line.split("\t", -1)
      raise "Malformed evidence row: #{path}" unless fields.length == columns && fields.none?(&:empty?)
      fields
    end
  end

  def merge(shards, evidence)
    hosted!
    shards = outside!(shards)
    evidence = outside!(evidence)
    raise "Evidence root already exists" if File.exist?(evidence)
    raise "Evidence overlaps shard input" if evidence.start_with?(shards + "/") || shards.start_with?(evidence + "/")
    expected = @checks.to_h { |check| ["innoflow-preflight-shard-#{ENV.fetch('GITHUB_SHA')}-#{check.fetch('id')}", check.fetch("id")] }
    raise "Missing or unexpected shard artifacts" unless Dir.children(shards).sort == expected.keys.sort
    Find.find(shards) do |path|
      stat = File.lstat(path)
      raise "Unsafe shard entry: #{path}" unless stat.file? || stat.directory?
    end
    # Artifact transport carries exactly one archive per job so ZIP permission
    # normalization cannot invalidate raw-evidence digests. Decode separately.
    Dir.mktmpdir("innoflow-decoded-", File.dirname(evidence)) do |decoded|
      expected.each_key do |name|
        directory = File.join(shards, name)
        raise "Unexpected shard archive files" unless Dir.children(directory) == ["evidence.tar.gz"]
        ReleaseEvidenceArchive.unpack(File.join(directory, "evidence.tar.gz"), File.join(decoded, name))
      end
      merge_decoded(decoded, evidence, expected)
    end
  end

  def merge_decoded(shards, evidence, expected)
    snapshot = capture!(File.join(@root, "scripts/release-candidate-snapshot.rb"),
      "--repository", "innoflow=#{@root}", "--policy", @policy)
    candidate = JSON.parse(snapshot).fetch("aggregateDigest")
    manifests = []
    attempts = []
    FileUtils.mkdir_p(File.join(evidence, "runs"))
    File.write(File.join(evidence, "candidate.json"), snapshot)
    expected.each do |name, id|
      shard = File.join(shards, name)
      raise "Shard snapshot mismatch: #{id}" unless File.binread(File.join(shard, "candidate.json")) == snapshot
      rows = rows!(File.join(shard, "manifest.tsv"), MANIFEST_HEADER, 4)
      raise "Shard must contain exactly its PASS: #{id}" unless rows.one? && rows.first.take(3) == [id, "PASS", candidate]
      shard_attempts = rows!(File.join(shard, "attempts.tsv"), ATTEMPT_HEADER, 5)
      raise "Unexpected shard attempts: #{id}" unless !shard_attempts.empty? && shard_attempts.all? { |row| row[1] == id && row[3] == candidate }
      manifests.concat(rows)
      attempts.concat(shard_attempts)
      # Preserve relative paths, digests, toolchains and raw receipt bytes.
      %w[runs attempts].each do |collection|
        FileUtils.mkdir_p(File.join(evidence, collection))
        Dir.children(File.join(shard, collection)).each do |entry|
          target = File.join(evidence, collection, entry)
          raise "Colliding evidence entry: #{collection}/#{entry}" if File.exist?(target)
          # Both directories are task-owned on RUNNER_TEMP. Move decoded data
          # without a second full raw-xcresult copy on the hosted disk.
          FileUtils.mv(File.join(shard, collection, entry), target)
        end
      end
    end
    raise "Duplicate attempt IDs" unless attempts.map(&:first).uniq.length == attempts.length
    File.write(File.join(evidence, "manifest.tsv"), ([MANIFEST_HEADER] + manifests.map { |row| row.join("\t") }).join("\n") + "\n")
    File.write(File.join(evidence, "attempts.tsv"), ([ATTEMPT_HEADER] + attempts.map { |row| row.join("\t") }).join("\n") + "\n")
    run!(File.join(@root, "scripts/verify-release-evidence.sh"), "--candidate-hash", candidate,
      "--candidate-snapshot", File.join(evidence, "candidate.json"), "--evidence-root", evidence,
      "--manifest", File.join(evidence, "manifest.tsv"), "--attempt-index", "attempts.tsv", "--policy", @policy,
      "--stage", "local-preflight")
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true
  begin
    mode = ARGV.shift
    options = {}
    OptionParser.new do |parser|
      parser.on("--check-id ID") { |value| options[:check] = value }
      parser.on("--shards PATH") { |value| options[:shards] = value }
      parser.on("--evidence-root PATH") { |value| options[:evidence] = value }
    end.parse!(ARGV)
    raise "Unexpected arguments" unless ARGV.empty?
    runner = HostedReleasePreflight.new(File.expand_path("..", __dir__))
    case mode
    when "matrix" then puts JSON.generate(runner.matrix)
    when "execute" then runner.execute(options.fetch(:check), options.fetch(:evidence))
    when "merge" then runner.merge(options.fetch(:shards), options.fetch(:evidence))
    else raise "Usage: hosted-release-preflight.rb matrix|execute|merge [--check-id ID] [--shards PATH] [--evidence-root PATH]"
    end
  rescue StandardError => error
    abort "[hosted-release-preflight] #{error.message}"
  end
end
