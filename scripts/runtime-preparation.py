"""Bound simulator setup on the release runner. Never wrap the test process."""

import os
import signal
import subprocess
import sys


LIMITS = {
    "list": 90, "create": 120, "boot": 120, "bootstatus": 600,
    "shutdown": 60, "delete": 90, "identity": 180, "discovery": 900,
}


def interrupt(signum, _frame):
    raise SystemExit(128 + signum)


def run(phase, command):
    limit = LIMITS[phase]
    child = subprocess.Popen(command, start_new_session=True)
    try:
        status = child.wait(timeout=limit)
        return status if status >= 0 else 128 - status
    except subprocess.TimeoutExpired:
        print(f"[runtime-preparation] timeout phase={phase}", file=sys.stderr, flush=True)
        return 124
    finally:
        if child.returncode is None:
            # A simulator client can have children holding stdout open. Stop
            # only this invocation, even when the recorder received a signal.
            for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
                signal.signal(sig, signal.SIG_IGN)
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            child.wait()


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupt)
    sys.exit(run(sys.argv[1], sys.argv[2:]))
