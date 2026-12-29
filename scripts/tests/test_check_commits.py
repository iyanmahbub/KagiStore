from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_commits.py"
spec = importlib.util.spec_from_file_location("check_commits", SCRIPT)
check_commits = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_commits)


class CommitMessageTests(unittest.TestCase):
    def test_disallowed_marker_is_detected(self) -> None:
        marker = "-".join(("Co", "authored", "by"))
        message = f"fix: protect transfer boundary\n\n{marker}: Example <example@example.invalid>\n"
        self.assertIsNotNone(check_commits.FORBIDDEN_COMMIT_MARKERS.search(message))

    def test_normal_body_is_allowed(self) -> None:
        message = "fix: protect transfer boundary\n\nKeep validation before the atomic move.\n"
        self.assertEqual(check_commits.commit_message_violations(message), [])

    def test_every_coauthor_trailer_is_rejected(self) -> None:
        marker = "Co-authored-by: Example <example@example.invalid>"
        self.assertEqual(check_commits.commit_message_violations(marker), [marker])


if __name__ == "__main__":
    unittest.main()
