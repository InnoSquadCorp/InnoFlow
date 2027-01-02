from pathlib import Path
import os, json, time, subprocess as sp, plistlib, signal, sys
assert os.getenv("GITHUB_ACTIONS") == "true" and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
out = Path("observations")
start = time.monotonic()
def log(*msg):
    print("[measure] t=%.1f" % (time.monotonic()-start), *msg,flush=True)
def call(stage,cmd,budget):
    t=time.monotonic()
    log(stage, "starting")
    try:
        r=sp.run(cmd,stdout=sp.PIPE,stderr=sp.STDOUT,text=True,timeout=budget)
        log(stage,"exit",r.returncode,"elapsed=%.2f"%(time.monotonic()-t),r.stdout[-125:].strip().replace("::","--"))
        if r.returncode==0: return r.stdout.strip()
    except sp.TimeoutExpired:
        log(stage,"TIMEOUT","elapsed=%.2f"%(time.monotonic()-t))
    return ""
def latency(where):
    call(where+"-date",["/bin/date","-u"],10)
    call(where+"-swift",["xcrun","swift","--version"],25)
    call(where+"-simctl",["xcrun","simctl","list","devices","available","-j"],25)
    call(where+"-xcodebuild",["xcodebuild","-version"],25)
plat=os.environ["PLATFORM"]
log("image",os.getenv("ImageVersion"),"platform",plat)
runtime=f"com.apple.CoreSimulator.SimRuntime.{plat}-27-0"
info=next(r for r in json.loads(sp.check_output(["xcrun","simctl","list","runtimes","-j"]))["runtimes"] if r["identifier"]==runtime and r["isAvailable"])
log("runtime",runtime,info["buildversion"])
root=Path(info["runtimeRoot"])
labels={}
for p in (root/"System/Library/LaunchDaemons").glob("*.plist"):
    try:
        x=plistlib.loads(p.read_bytes())
        cmd=x.get("Program") or x.get("ProgramArguments",[""])[0]
        labels[x["Label"]]=Path(cmd).name
    except Exception: pass
(out/"services.json").write_text(json.dumps(labels,sort_keys=True,indent=2))
log("launch services",len(labels))
typeid="com.apple.CoreSimulator.SimDeviceType."+("Apple-Vision-Pro-4K" if plat=="xrOS" else "iPhone-16-Pro")
def caches():
    for path in [Path("/Library/Developer/CoreSimulator/Caches/dyld"),root/"System/Library/Caches/com.apple.dyld",root/"System/Library/dyld"]:
        relevant=[(str(f), f.stat().st_size//1048576) for f in path.rglob("dyld_sim_shared_cache*") if "24M362" in str(f) or str(f).startswith(str(root))]
        log("cache",path,sorted(relevant)[:10])
profile=os.getenv("PROFILE","none")
flags=[]
caches()
if profile=="cache":
    call("update",["xcrun","simctl","runtime","dyld_shared_cache","update",runtime],380)
    caches()
elif profile=="widgets":
    flags=["com.apple.chronod"]
elif profile=="indexing":
    flags=["com.apple."+s for s in ("chronod","siriactionsd","siriinferenced","siriknowledged","assistantd","intelligenceflowd","intelligenceplatformd","intelligencecontextd","intelligencetasksd","suggestd","corespotlightservice","spotlightknowledged","spotlightknowledged.updater","generativeexperiencesd","photoanalysisd","mediaanalysisd","searchd","parsecd")]
assert all(s in labels for s in flags), set(flags)-set(labels)
log("profile",profile,flags)
dev=sp.check_output(["xcrun","simctl","create","PressureControl",typeid,runtime],text=True).strip()
log("created",typeid,dev)
if profile in ("index","analysis","widget"):
    sp.run([sys.executable,str(Path(__file__).with_name("preset.py")),dev],check=True)
p=sp.Popen(["./pressure"])
try:
    latency("shut-down")
    time.sleep(15)
    call("boot",["xcrun","simctl","boot",dev]+["--disabledJob="+s for s in flags],75)
    if profile=="display":
        ports=call("screens",["xcrun","simctl","io",dev,"enumerate"],40)
        (out/"screens.txt").write_text(ports)
        call("display-standby",["xcrun","simctl","io",dev,"screenConfig","power","off"],45)
        ports=call("screens-after",["xcrun","simctl","io",dev,"enumerate"],40)
        (out/"screens-after.txt").write_text(ports)
    call("bootstatus",["xcrun","simctl","bootstatus",dev,"-b"],480)
    latency("booted")
    time.sleep(35)
    latency("settled")
    state=Path("/private/var/tmp")/("com.apple.CoreSimulator.SimDevice."+dev)/"disabled.plist"
    if state.exists():
        with state.open('rb') as f:
            log("readback",[k for k,v in plistlib.load(f).items() if v])
finally:
    call("shutdown",["xcrun","simctl","shutdown",dev],70)
    latency("post-shutdown")
    call("delete",["xcrun","simctl","delete",dev],40)
    p.terminate()
    p.wait(timeout=10)
