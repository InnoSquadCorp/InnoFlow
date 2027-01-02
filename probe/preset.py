"""Diagnostic on an otherwise empty GitHub-hosted simulator, before first boot."""
from pathlib import Path
import os,uuid,plistlib,sys
assert os.environ.get("RUNNER_ENVIRONMENT")=="github-hosted" and os.environ.get('GITHUB_ACTIONS')=="true"
device=str(uuid.UUID(sys.argv[1])).upper()
assert device==sys.argv[1]
profile=os.environ["PROFILE"]
prefs=Path("/private/var/tmp")/("com.apple.CoreSimulator.SimDevice."+device)
prefs.mkdir(mode=0o700,exist_ok=True)
assert prefs.is_dir() and not prefs.is_symlink() and prefs.stat().st_uid==os.getuid()
services=["chronod"]
if profile in ("index","analysis"):
    services+=["siriactionsd","siriinferenced","siriknowledged","assistantd","intelligenceflowd","intelligenceplatformd","intelligencecontextd","intelligencetasksd","suggestd","corespotlightservice","spotlightknowledged","spotlightknowledged.updater","generativeexperiencesd","photoanalysisd","mediaanalysisd","searchd","parsecd"]
if profile=="analysis":
    services+=["textunderstandingd","knowledgeconstructiond","sirittsd","corespeechd","biomed","biomesyncd","naturallanguaged","assistant_service","assistant_cdmd","hybridsearchd","searchtoold","mediaanalysisd.service","GenerativeFunctions.agentstored"]
labels={"com.apple."+s:True for s in services}
with (prefs/"disabled.plist").open("xb") as f: plistlib.dump(labels,f)
print("non-UI indexing profile",profile,len(labels),device,flush=True)
