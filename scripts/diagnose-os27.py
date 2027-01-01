"""Observe the candidate's focused runtime test script. Never produce release evidence."""
from pathlib import Path
import datetime
import os
import re
import signal
import subprocess
import sys
import time

SETUP = r"""
require_relative "scripts/hosted-release-preflight"
$stdout.sync = true
runner = HostedReleasePreflight.new(Dir.pwd)
runner.hosted_environment!
id = ENV.fetch("CHECK_ID")
raise "unexpected check" unless %w[runtime-ios-27.0 runtime-visionos-27.0].include?(id)
root = ENV.fetch("DIAG_PATH")
policy = JSON.parse(File.read("docs/contracts/release-evidence-policy.json"))
check = policy.fetch("checks").find { |c| c.fetch("id") == id }
runtime, types, platform = ReleaseRuntimeCatalog.runtime_info(check)
runner.with_provisioning_diagnostics(id, root) do
  puts "[stage] repair fallback mounts"
  runner.repair_runtime_fallback_mounts!(check)
  puts "[stage] provision #{runtime}"
  runner.provision_runtime!(check)
end
puts "[stage] create simulator #{runtime}"
types.each do |type|
  out, err, status = Open3.capture3("xcrun", "simctl", "create", "InnoFlow-Diagnostic", type, runtime)
  if status.success? && out.strip.match?(/\A[0-9a-fA-F-]{36}\z/)
    File.write(File.join(root, "device"), out.strip)
    File.write(File.join(root, "destination"), "platform=#{platform},id=#{out.strip}")
    puts "[stage] created #{type} #{out.strip}"
    break
  end
  warn err
end
raise "No simulator created" unless File.file?(File.join(root, "device"))
"""

# Keep the candidate's scheme, destinations, selection, commands and validators.
# Remove only -quiet for this diagnostic invocation.
TEST = r"""
set -euo pipefail
xcodebuild() {
  local args=() arg stage=test
  for arg in "$@"; do
    case "$arg" in
      -quiet) continue ;;
      -enumerate-tests) stage=discovery-and-build ;;
      build-for-testing) stage=build-for-testing ;;
      -version) stage=version ;;
    esac
    args+=("$arg")
  done
  echo "[stage] xcodebuild $stage start"
  local status=0
  command xcodebuild "${args[@]}" || status=$?
  echo "[stage] xcodebuild $stage end exit=$status"
  return "$status"
}
source scripts/run-focused-platform-runtime-tests.sh "$@"
"""

def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%SZ")

def emit(line):
    print(f"[{now()}] {line}", flush=True)
    with (out / "progress.log").open("a") as f:
        f.write(f"[{now()}] {line}\n")

def resources(stage, elapsed, size, idle):
    disk = os.statvfs(out)
    free = disk.f_bavail * disk.f_frsize // 1048576
    emit(f"{stage} elapsed={elapsed}s log={size}B idle={idle}s free={free}MiB")
    for command in (["sysctl", "vm.swapusage"], ["ps","-axo","pid,pcpu,rss,comm"]):
        try:
            lines = subprocess.check_output(command, text=True, timeout=8).splitlines()
            if command[0] == "ps":
                lines = sorted(lines[1:], key=lambda l: int(l.split()[2]), reverse=True)[:5]
                lines = [" ".join(line.split()[:3]) + " " + Path(line.split(None, 3)[3]).name
                         for line in lines if len(line.split(None, 3)) == 4]
            emit(" | ".join(lines)[:500])
        except Exception as e:
            emit(f"sample unavailable: {type(e).__name__}")

def run(stage, args, limit):
    emit(f"[stage] {stage} start")
    start = changed = report = time.monotonic()
    log = out / (stage + ".log")
    last_size = 0
    with log.open("wb") as stream:
        p = subprocess.Popen(args, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            while True:
                result = p.poll()
                t = time.monotonic()
                size = log.stat().st_size
                if size != last_size:
                    last_size = size
                    changed = t
                if t >= report or result is not None:
                    resources(stage, int(t-start), size, int(t-changed))
                    with log.open("rb") as f:
                        f.seek(max(0, size-65536))
                        lines = f.read().decode("utf8", "replace").splitlines()
                    marks = [s for s in lines if re.search(r"\[stage\]|\[focused-runtime\]|Test (Suite|Case)|Test run|[✓✔✘]|error:|Testing started|Testing failed|Test session|SwiftCompile|^Compile|^Build |^Testing |^Resolve ",s)]
                    for s in (marks[-4:] or lines[-2:]):
                        emit(s.replace("::", ": :").replace("##[", "# #[").strip()[:280])
                    report = t + 60
                if result is not None:
                    emit(f"[stage] {stage} finished exit={result} elapsed={int(t-start)}s")
                    if result:
                        raise SystemExit(result)
                    return
                if t-start > limit or t-changed > 900:
                    emit(f"{stage} diagnostic deadline or 15 min without output")
                    raise SystemExit(124)
                time.sleep(3)
        finally:
            if p.poll() is None:
                os.killpg(p.pid,signal.SIGTERM)
                try:
                    p.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(p.pid,signal.SIGKILL)
                    p.wait()

if __name__ == "__main__":
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted" or os.environ.get("GITHUB_ACTIONS") != "true":
        sys.exit("GitHub-hosted diagnostics only")
    out = Path(os.environ["RUNNER_TEMP"]) / "os27-diagnostic"
    out.mkdir(mode=0o700, exist_ok=True)
    os.environ["DIAG_PATH"] = str(out)
    emit(f"diagnostic-only {os.environ['CHECK_ID']} candidate={os.environ['CANDIDATE']} image={os.environ.get('ImageVersion')}")
    if sys.argv[1] == "prebuild":
        run("toolchain", ["bash","-ec","sw_vers; xcodebuild -version; xcrun swift --version; sysctl hw.memsize"], 90)
        run("provision", ["ruby", "-e", SETUP], 720)
        run("prebuild", ["bash","-c",TEST,"probe","--destination",(out/"destination").read_text(),
                         "--derived-data",str(out/"DerivedData"),"--build-for-testing"],1500)
        sys.exit(0)
    if sys.argv[1] != "test":
        sys.exit("Expected prebuild or test")
    device = (out / "device").read_text()
    try:
        run("boot",["xcrun","simctl","boot",device],120)
        run("bootstatus",["xcrun","simctl","bootstatus",device,"-b"],300)
        run("focused",["bash","-c",TEST,"probe","--destination",(out/"destination").read_text(),
                       "--derived-data",str(out/"DerivedData"),"--result-bundle",str(out/"raw.xcresult")],3000)
    finally:
        subprocess.run(["xcrun","simctl","delete",device],timeout=30,check=False)
