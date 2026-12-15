#!/usr/bin/env python3
"""Diagnostic only: print one line that summarizes a simulator-state snapshot.

Branch diag/xcode27-volume-runtimes. It never produces release evidence.
Usage: xcode27-runtime-summary.py <snapshot-prefix> <runtime-id> <device-udid|-> <label>
"""
import json
import os
import sys

RUNTIME_PREFIX = "com.apple.CoreSimulator.SimRuntime."
KINDS = {"Disk Image": "disk", "Patchable Cryptex Disk Image": "pcryptex", "Cryptex Disk Image": "cryptex"}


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


def short_runtime(identifier):
    return (identifier or "?").replace(RUNTIME_PREFIX, "")


def runtime_part(runtimes, runtime):
    if not isinstance(runtimes, dict) or "__error__" in runtimes:
        return "runtime ?"
    entries = [item for item in runtimes.get("runtimes", []) if item.get("identifier") == runtime]
    if not entries:
        return "runtime MISSING"
    parts = []
    for item in entries:
        bundle = item.get("bundlePath") or ""
        text = "runtime avail=%s build=%s bundle=%s" % (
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
                text = "device %s avail=%s%s" % (
                    item.get("state"), item.get("isAvailable"), "" if key == runtime else " runtime=" + key)
                if item.get("availabilityError"):
                    text += " err=" + item["availabilityError"]
                return text
    return "device MISSING"


def image_text(image):
    mount = image.get("mountPath") or ""
    if mount.startswith("/Library/Developer/CoreSimulator/Volumes/"):
        where = "Volumes"
    elif "cryptexd" in mount:
        where = "cryptexd"
    elif mount:
        where = "other"
    else:
        where = "-"
    if mount and not os.path.exists(mount):
        where += "(gone)"
    return "%s/%s@%s" % (image.get("state"), KINDS.get(image.get("kind"), image.get("kind")), where)


def images_part(listing, runtime):
    if not isinstance(listing, dict) or "__error__" in listing:
        return "images ?"
    images = [value for value in listing.values() if isinstance(value, dict)]
    target = [image for image in images if image.get("runtimeIdentifier") == runtime]
    others = sorted("%s:%s" % (short_runtime(image.get("runtimeIdentifier")), image.get("state"))
                    for image in images
                    if image.get("runtimeIdentifier") != runtime and image.get("state") != "Ready")
    text = "target %d: %s" % (len(target), " ".join(image_text(image) for image in target) or "none")
    return text + " | others-not-ready=" + (",".join(others) or "none")


def main():
    prefix, runtime, udid, label = sys.argv[1:5]
    parts = [label, runtime_part(load(prefix + "-runtimes.json"), runtime)]
    device = device_part(load(prefix + "-devices.json"), runtime, udid)
    if device:
        parts.append(device)
    parts.append(images_part(load(prefix + "-runtime-list.json"), runtime))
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
