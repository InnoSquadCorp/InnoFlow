from collections import Counter
from pathlib import Path
import uuid,sys,re,os
dev=str(uuid.UUID(sys.argv[1])).upper()
assert dev==sys.argv[1] and os.getenv("RUNNER_ENVIRONMENT")=="github-hosted"
for label,root in (("host",Path.home()/"Library/Logs/DiagnosticReports"),("sim",Path.home()/"Library/Developer/CoreSimulator/Devices"/dev/"data/Library/Logs/CrashReporter")):
    counts=Counter()
    for report in root.glob("*.ips"):
        name=re.split("-[0-9]{4}-",report.name)[0]
        if re.fullmatch("[A-Za-z0-9_. ]{1,80}",name): counts[name]+=1
    print("[reports]",label,counts.most_common(12),flush=True)
