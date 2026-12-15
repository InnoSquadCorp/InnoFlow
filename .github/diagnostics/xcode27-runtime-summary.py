#!/usr/bin/env python3
"""Diagnostic only: print one line that summarizes a simulator-state snapshot.

Branch diag/xcode27-volume-runtimes. It never produces release evidence.
Usage: xcode27-runtime-summary.py <snapshot-prefix> <runtime-id> <device-udid|-> <label>
"""
import json
import os
import sys


def load(path):
    try:
        with open(path, encoding="utf-8") as stream:
            return json.load(stream)
    except Exception as error:  # A diagnostic snapshot must never stop the run.
        return {"__error__": type(error).__name__}


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as stream:
            return stream.read()
    except OSError:
        return ""


def runtime_part(runtimes, runtime):
    if not isinstance(runtimes, dict) or "__error__" in runtimes:
        return "runtime ?(%s)" % (runtimes.get("__error__") if isinstance(runtimes, dict) else "invalid")
    entries = [item for item in runtimes.get("runtimes", []) if item.get("identifier") == runtime]
    if not entries:
        return "runtime MISSING"
    parts = []
    for item in entries:
        bundle = item.get("bundlePath") or ""
        text = "runtime avail=%s build=%s bundle_exists=%s" % (
            item.get("isAvailable"), item.get("buildversion"), os.path.exists(bundle) if bundle else "-")
        if item.get("availabilityError"):
            text += " err=" + item["availabilityError"]
        parts.append(text)
    return " / ".join(parts)


def device_part(devices, runtime, udid):
    if udid == "-":
        return None
    if not isinstance(devices, dict) or "__error__" in devices:
        return "device ?"
    for key, items in (devices.get("devices") or {}).items():
        for item in items:
            if item.get("udid") == udid:
                text = "device state=%s avail=%s runtime=%s" % (
                    item.get("state"), item.get("isAvailable"), "same" if key == runtime else key)
                if item.get("availabilityError"):
                    text += " err=" + item["availabilityError"]
                return text
    return "device MISSING"


def image_part(listing, runtime):
    if not isinstance(listing, dict) or "__error__" in listing:
        return "image ?"
    images = [value for value in listing.values()
              if isinstance(value, dict) and value.get("runtimeIdentifier") == runtime]
    if not images:
        return "image MISSING"
    parts = []
    for image in images:
        mount = image.get("mountPath") or ""
        text = "image state=%s kind=%s build=%s mounted=%s" % (
            image.get("state"), image.get("kind"), image.get("build"), os.path.exists(mount) if mount else "-")
        if mount:
            text += " at=" + mount[-60:]
        parts.append(text)
    return " / ".join(parts)


def main():
    prefix, runtime, udid, label = sys.argv[1:5]
    parts = [label, runtime_part(load(prefix + "-runtimes.json"), runtime)]
    device = device_part(load(prefix + "-devices.json"), runtime, udid)
    if device:
        parts.append(device)
    parts.append(image_part(load(prefix + "-runtime-list.json"), runtime))
    volumes = []
    for line in read_text(prefix + "-mount.txt").splitlines():
        if "/CoreSimulator/Volumes/" in line and " on " in line:
            volumes.append(line.split(" on ", 1)[1].split(" (", 1)[0].rsplit("/", 1)[-1])
    parts.append("volumes=" + (",".join(volumes) or "none"))
    pids = [line.split()[0] for line in read_text(prefix + "-service.txt").splitlines()
            if line.split() and line.split()[0].isdigit()]
    parts.append("service=" + (",".join(pids) or "none"))
    print("[diag-state] " + " | ".join(parts), flush=True)


if __name__ == "__main__":
    main()
