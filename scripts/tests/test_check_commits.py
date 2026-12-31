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

    def test_conventional_commit_subject_with_scope_is_accepted(self) -> None:
        self.assertEqual(
            check_commits.conventional_subject_violations(
                "fix(signing): validate the returned package"),
            [],
        )

    def test_conventional_commit_subject_without_scope_is_accepted(self) -> None:
        self.assertEqual(
            check_commits.conventional_subject_violations("ci: validate workflow files"),
            [],
        )

    def test_style_commit_subject_is_accepted(self) -> None:
        self.assertEqual(
            check_commits.conventional_subject_violations(
                "style(swift): format changed source files"),
            [],
        )

    def test_non_conventional_subject_is_rejected(self) -> None:
        self.assertTrue(
            check_commits.conventional_subject_violations("fixed the build"))

    def test_subject_longer_than_72_characters_is_rejected(self) -> None:
        subject = "fix(signing): " + "x" * 70
        self.assertTrue(check_commits.conventional_subject_violations(subject))


if __name__ == "__main__":
    unittest.main()
