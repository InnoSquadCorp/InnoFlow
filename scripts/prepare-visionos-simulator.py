"""Limit first-launch background work on a disposable visionOS 27 simulator."""

import os
from pathlib import Path
import plistlib
import sys
import uuid


# CoreSimulator reads this per-UDID launchd override at boot. These are guest
# services, not the host's launch agents. Keep rendering, SwiftUI, input,
# accessibility, networking, security and the XCTest stack running.
SIMULATOR_TEMP = Path("/private/var/tmp")
BACKGROUND_JOBS = """
chronod siriactionsd siriinferenced siriknowledged assistantd intelligenceflowd
intelligenceplatformd intelligencecontextd intelligencetasksd suggestd
corespotlightservice spotlightknowledged spotlightknowledged.updater
generativeexperiencesd photoanalysisd mediaanalysisd searchd parsecd
textunderstandingd knowledgeconstructiond sirittsd corespeechd biomed biomesyncd
naturallanguaged assistant_service assistant_cdmd hybridsearchd searchtoold
mediaanalysisd.service GenerativeFunctions.agentstored

activityawardsd activitysharingd amsengagementd avatarsd bookdatastored calaccessd
cloudphotod contacts.postersyncd CopresenceUI.FaceTimeSupportService email.maild
exchangesyncd facetimemessagestored financed fitcore fitcore.session fitnesscoachingd
gamesaved healthcontentd healthrecordsd homed icloudmailagent imageplaygroundd
itunescloudd itunesstored Maps.mapssyncd Maps.mapspushd maps.destinationd
mediaartworkd medialibraryd mediastream.mstreamd newsd remindd routined
SafariBookmarksSyncAgent shazamd shazameventsd sleepd stickersd tipsd togetherd
tvremoted videosubscriptionsd WebBookmarks.webbookmarksd
""".split()


def prepare(udid):
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Simulator preparation requires a GitHub-hosted runner")
    if str(uuid.UUID(udid)).upper() != udid:
        raise SystemExit("Expected a canonical simulator UDID")

    directory = SIMULATOR_TEMP / ("com.apple.CoreSimulator.SimDevice." + udid)
    directory.mkdir(mode=0o700, exist_ok=True)
    # Refuse a redirected directory or an existing configuration. Never merge
    # overrides into another device's settings or change global preferences.
    device = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        if os.fstat(device).st_uid != os.getuid():
            raise SystemExit("Unexpected simulator directory owner")
        fd = os.open("disabled.plist", os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600, dir_fd=device)
        with os.fdopen(fd, "wb") as stream:
            plistlib.dump({"com.apple." + job: True for job in BACKGROUND_JOBS}, stream)
    finally:
        os.close(device)
    print(f"[release-preflight] visionOS device={udid} disabled-background-jobs={len(BACKGROUND_JOBS)}")


if __name__ == "__main__":
    prepare(sys.argv[1])
