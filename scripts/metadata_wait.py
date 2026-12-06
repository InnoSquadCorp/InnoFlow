#!/usr/bin/env python3
"""Wait only by repeating the existing read-only, fail-closed metadata verifier.

No verifier result is rewritten, cached as success, or bypassed. Feature-off is
exactly one invocation. A bounded wait expiration remains a failed check.

Every attempt spends API requests from the budget that all job tokens of the
repository share, and a validation can run for hours. The pause between attempts
therefore grows from `interval` to `ceiling`. It never sleeps through the end of
the bound: an expiring wait ends only after an attempt that began within the last
`interval` seconds. Only an attempt still running when the bound ends, or a
request by GitHub to stay away, can prevent that attempt. When the verifier
reports how long GitHub asked a rate-limited caller to stay away, the next
attempt waits at least that long; if that is longer than the wait has left, the
check fails at once.
"""
import argparse
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

# The verifier leaves a number of seconds in the file this variable names. It
# can only lengthen a pause or end the wait as failed; it is never a verdict.
HINT='INNO_METADATA_WAIT_HINT'


def asked(note):
    """Seconds the verifier asked to stay away, read once; anything else is no request."""
    try:text=note.read_text();note.unlink()
    except OSError:return None
    return int(text) if re.fullmatch('[0-9]{1,9}',text) else None


def run(command,enabled=False,timeout=21000,interval=30,invoke=subprocess.run,clock=time.monotonic,sleep=time.sleep,ceiling=300,growth=1.5,advice=lambda:None):
    if not command or not all(map(math.isfinite,(timeout,interval,ceiling,growth))) or timeout<0 or interval<=0 or ceiling<interval or growth<1:
        raise ValueError('finite bounded command, positive interval, ceiling not below it and growth of at least 1 required')
    deadline=clock()+timeout
    last_failure=124
    pause=interval
    while True:
        remaining=deadline-clock()
        if enabled and remaining<=0:return last_failure
        began=remaining
        try:
            result=invoke(command,check=False,**({'timeout':remaining} if enabled else {}))
        except subprocess.TimeoutExpired:
            return 124
        last_failure=result.returncode
        if result.returncode!=75 or not enabled:return result.returncode
        remaining=deadline-clock()
        if remaining<=0:return result.returncode
        requested=advice()
        if requested is not None and requested>=remaining:
            print(f'GitHub asks for no request for {requested}s, longer than the {remaining:.0f}s this wait has left; the check stays failed.',file=sys.stderr)
            return result.returncode
        wait=max(pause,requested or 0)
        # A pause must not sleep through the end of the bound: the wait ends only
        # after an attempt that began within its last `interval` seconds. `began`
        # is the time that was left when the attempt just finished was started.
        if wait>=remaining:
            if remaining>interval:wait=max(remaining-interval,requested or 0)
            # It began earlier and ended inside those seconds: one more, at once
            # unless GitHub asked to stay away. That one begins inside them.
            elif began>interval:wait=requested or 0
            else:wait=remaining
        print(f'Metadata proof is not yet valid; retrying the unchanged authoritative verifier in {wait:.0f}s.',file=sys.stderr)
        sleep(wait)
        pause=min(pause*growth,ceiling)


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('command',nargs=argparse.REMAINDER);args=parser.parse_args()
    command=args.command[1:] if args.command and args.command[0]=='--' else args.command
    enabled=os.environ.get('INNO_METADATA_WAIT', 'enabled')=='enabled' and os.environ.get('GITHUB_EVENT_NAME')=='pull_request'
    with tempfile.TemporaryDirectory(prefix='innoflow-metadata-wait-') as directory:
        note=Path(directory)/'seconds';os.environ[HINT]=str(note)
        sys.exit(run(command,enabled,advice=lambda:asked(note)))
if __name__=='__main__':main()
