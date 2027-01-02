"""Real subprocess boundaries for the release-only simulator watchdog."""
from pathlib import Path
import signal
import subprocess
import sys
import unittest


WATCHDOG = Path(__file__).resolve().parents[1] / "runtime-preparation.py"


class RuntimePreparationTests(unittest.TestCase):
    def test_exit_status_and_output(self):
        for code in (0, 70, 124):
            result = subprocess.run(
                [sys.executable, str(WATCHDOG), "discovery", sys.executable,
                 "-c", f"print('finished'); raise SystemExit({code})"],
                text=True, capture_output=True, timeout=10,
            )
            self.assertEqual(result.returncode, code)
            self.assertEqual(result.stdout, "finished\n")
            self.assertEqual(result.stderr, "")

    def test_hung_query_releases_inherited_output_pipes(self):
        # Give the fixture a one-second limit. If the grandchild survives,
        # communicate() keeps waiting for the other writer and the test fails.
        run = """
import runpy, sys
module = runpy.run_path(sys.argv[1])
module['LIMITS']['identity'] = 1
raise SystemExit(module['run']('identity', sys.argv[2:]))
"""
        client = """
import subprocess, sys, time
subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(12)'])
print('started', flush=True)
time.sleep(12)
"""
        result = subprocess.run(
            [sys.executable, "-c", run, str(WATCHDOG), sys.executable, "-c", client],
            text=True, capture_output=True, timeout=8,
        )
        self.assertEqual(result.returncode, 124)
        self.assertEqual(result.stdout, "started\n")
        self.assertEqual(result.stderr.strip(), "[runtime-preparation] timeout phase=identity")

    def test_exited_client_releases_descendant_output_pipes(self):
        client = """
import subprocess, sys
subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(8)'])
print('ready', flush=True)
"""
        result = subprocess.run(
            [sys.executable, str(WATCHDOG), "list", sys.executable, "-c", client],
            text=True, capture_output=True, timeout=4,
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "ready\n")
        self.assertEqual(result.stderr, "")

    def test_cancellation_is_not_a_timeout(self):
        client = "import time; print('ready', flush=True); time.sleep(12)"
        with subprocess.Popen([sys.executable, str(WATCHDOG), "identity", sys.executable,
                               "-c", client], text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as command:
            self.assertEqual(command.stdout.readline(), "ready\n")
            command.terminate()
            _, errors = command.communicate(timeout=5)
            self.assertEqual(command.returncode, 128 + signal.SIGTERM)
            self.assertEqual(errors, "")
