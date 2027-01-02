"""Keeps the feature-parity matrix tied to files that exist.

`docs/engineering/sources/feature-parity.md` is a claim per row: "this repository does
this, here". A claim whose file has been renamed away is worse than no claim, because it
reads as evidence. This module parses the matrix's last column, resolves every backticked
path, and fails if any of them is missing — so the document cannot drift away from the
tree it describes. It also checks the two rows that record an *absence*: they must not
name a file, and they must still be described as absent.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
MATRIX = REPO_ROOT / "docs" / "engineering" / "sources" / "feature-parity.md"

STATUSES = ("implemented", "partial", "absent")

#: A backticked cell can name a repository path, a page or a registry id. Only the
#: first is a file claim: it contains a slash, and the matrix writes it from the
#: repository root.
def is_path(value: str) -> bool:
    return "/" in value


def rows() -> list[tuple[str, str]]:
    """Return (feature, KagiStore cell) for every matrix row that has a status."""
    parsed = []
    for line in MATRIX.read_text(encoding="utf-8").splitlines():
        if not line.startswith("| ") or line.startswith("| Feature ") or line.startswith("| ---"):
            continue
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(cells) != 6:
            continue
        if not any(cells[5].startswith(status) for status in STATUSES):
            continue
        parsed.append((cells[0], cells[5]))
    return parsed


class FeatureParityTests(unittest.TestCase):
    def test_the_matrix_has_rows_for_the_behaviours_it_claims_to_compare(self) -> None:
        self.assertGreaterEqual(len(rows()), 20)

    def test_every_implemented_row_names_a_file_that_exists(self) -> None:
        missing = []
        for feature, cell in rows():
            for path in re.findall(r"`([^`]+)`", cell):
                if is_path(path) and not (REPO_ROOT / path).exists():
                    missing.append(f"{feature}: {path}")
        self.assertEqual(missing, [])

    def test_every_implemented_row_actually_names_a_file(self) -> None:
        nameless = [feature for feature, cell in rows()
                    if cell.startswith("implemented")
                    and not any(is_path(value) for value in re.findall(r"`([^`]+)`", cell))]
        self.assertEqual(nameless, [])

    def test_a_row_recorded_as_absent_names_no_file(self) -> None:
        wrong = [feature for feature, cell in rows()
                 if cell.startswith("absent")
                 and any(is_path(value) for value in re.findall(r"`([^`]+)`", cell))]
        self.assertEqual(wrong, [])

    def test_the_known_gaps_are_recorded_as_gaps(self) -> None:
        status = dict(rows())
        for feature in ("Direct connection without a VPN", "In-app self-update"):
            self.assertIn(feature, status)
            self.assertTrue(status[feature].startswith("absent"), feature)

    def test_the_matrix_states_that_nothing_was_executed(self) -> None:
        document = MATRIX.read_text(encoding="utf-8")
        self.assertIn("not a run of the product", document)
        self.assertIn("no Swift toolchain", document)


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
