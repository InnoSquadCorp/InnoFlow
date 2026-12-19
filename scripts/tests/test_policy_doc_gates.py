"""Every pull request runs the text-only documentation gates.

A prose-only pull request gets the fast lane, which skips `principle-gates`,
the job that runs the documentation link and seven-language parity checks
locally and for code changes. The `policy` job runs for every plan, so those
two checks run there too; otherwise a dead relative link or a parity contract
change merges green and fails main's Principle Gates afterwards.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHECKS = ("scripts/check-doc-links.py", "scripts/check-doc-parity.sh")


def job_block(workflow, job):
    match = re.search(
        rf"^  {re.escape(job)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", workflow, re.S | re.M
    )
    if match is None:
        raise AssertionError(f"job {job!r} not found")
    return match.group(1)


class PolicyJobRunsDocumentationGatesTests(unittest.TestCase):
    def setUp(self):
        self.workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

    def test_policy_job_runs_for_every_plan(self):
        block = job_block(self.workflow, "policy")
        self.assertNotRegex(block, r"(?m)^    if:")
        self.assertRegex(block, r"(?m)^    needs: ci-plan$")

    def test_policy_job_runs_the_text_only_documentation_gates(self):
        block = job_block(self.workflow, "policy")
        for check in CHECKS:
            self.assertIn(check, block)

    def test_principle_gates_keep_running_them_locally(self):
        library = (ROOT / "scripts/principle-gates-lib.sh").read_text(encoding="utf-8")
        for check in CHECKS:
            self.assertIn(check.split("/")[-1], library)

    def test_scripts_exist(self):
        for check in CHECKS:
            self.assertTrue((ROOT / check).is_file(), check)


if __name__ == "__main__":
    unittest.main()
