#!/usr/bin/env python3
"""Diagnostic only (branch diag/xcode27-volume-runtimes): query `simctl runtime list -j`.

Every subcommand reads that JSON from stdin.
  fallback-builds        builds of cryptex runtimes that run from a disk-image fallback
                         mount under /Library/Developer/CoreSimulator/Volumes
  registrations <build>  image identifiers registered for <build>
  dmg-paths <build>      image file paths registered for <build>
  verify <build>...      exit 0 when every build is registered once, as a Ready plain disk image
The fallback rule and the verification follow actions/runner-images PR 15416.
"""
import json
import sys

FALLBACK_PREFIX = "/Library/Developer/CoreSimulator/Volumes/"


def main():
    command, arguments = sys.argv[1], sys.argv[2:]
    data = json.load(sys.stdin)
    images = [value for value in data.values() if isinstance(value, dict)]
    if command == "fallback-builds":
        builds = sorted({
            image.get("build") for image in images
            if "Cryptex" in (image.get("kind") or "")
            and (image.get("mountPath") or "").startswith(FALLBACK_PREFIX)
            and image.get("build")
        })
        print("\n".join(builds))
    elif command == "registrations":
        print("\n".join(image["identifier"] for image in images
                        if image.get("build") == arguments[0] and image.get("identifier")))
    elif command == "dmg-paths":
        print("\n".join(image["path"] for image in images
                        if image.get("build") == arguments[0] and image.get("path")))
    elif command == "verify":
        failed = False
        for build in arguments:
            registrations = [image for image in images if image.get("build") == build]
            if (len(registrations) != 1 or registrations[0].get("kind") != "Disk Image"
                    or registrations[0].get("state") != "Ready"):
                failed = True
                for image in registrations or [{}]:
                    print("%s %s kind=%s state=%s mount=%s" % (
                        build, image.get("identifier"), image.get("kind"), image.get("state"),
                        image.get("mountPath")))
        sys.exit(1 if failed else 0)
    else:
        sys.exit("unknown command: " + command)


if __name__ == "__main__":
    main()
