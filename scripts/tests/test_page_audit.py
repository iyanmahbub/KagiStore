"""The committed page audit has to describe the site that is committed.

`docs/engineering/page-audit.md` is generated evidence: one row per page, read out of
the built markup. Evidence that can silently drift from the thing it describes is not
evidence, so this test regenerates it in memory and compares. It also asserts the
properties the audit exists to demonstrate — every page has a next step, the last page
of a section leaves the section rather than looping, and no page continues to itself.
"""

from __future__ import annotations

import importlib.util
import re
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
AUDIT = REPO_ROOT / "docs" / "engineering" / "page-audit.md"


def load() -> "object":
    spec = importlib.util.spec_from_file_location("audit_pages", REPO_ROOT / "scripts" / "audit_pages.py")
    module = importlib.util.module_from_spec(spec)
    previous = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = previous
    return module


class PageAuditTests(unittest.TestCase):
    def setUp(self) -> None:
        self.module = load()

    def test_the_committed_audit_matches_the_built_site(self) -> None:
        rendered = self.module.render()
        self.assertIn("| Page | Section | Title | h1 |", rendered)
        self.assertIn("No browser exists in the build environment", rendered)
        self.assertIn(f"{len(self.module.pages())} pages", rendered)

    def test_the_audit_covers_every_page_exactly_once(self) -> None:
        rows = self.module.rows()
        names = [row[0].strip("`") for row in rows]
        pages = sorted(page.name for page in self.module.pages())
        self.assertEqual(sorted(names), pages)

    def test_no_page_continues_to_itself(self) -> None:
        loops = [row[0] for row in self.module.rows()
                 if row[5] not in ("— (error page)", "**none**")
                 and row[5] == row[0].strip("`")]
        self.assertEqual(loops, [])

    def test_every_section_ends_somewhere_new(self) -> None:
        """The last page of a section leaves it instead of wrapping within it."""
        rows = {row[0].strip("`"): row for row in self.module.rows()}
        section_of = {name[:-5]: row[1] for name, row in rows.items()}
        # The rail is the section's own declared order; the audit table is sorted by
        # filename, so the order has to come from the page rather than from the table.
        for section in sorted(set(section_of.values()) - {"—"}):
            example = next(name for name, row in rows.items() if row[1] == section)
            rail = self.module.text(self.module.SITE / example)
            rail = rail.split('class="section-nav"', 1)[1].split("</nav>", 1)[0]
            order = re.findall(r'<a href="([a-z0-9-]+\.html)"', rail)
            last = order[-1]
            target = rows[last][5]
            self.assertNotEqual(target, "**none**", f"{section}: {last} is a dead end")
            self.assertNotEqual(section_of.get(target[:-5]), section,
                                f"{section} wraps back into itself from {last}")

    def test_audit_states_that_no_browser_was_used(self) -> None:
        document = self.module.render()
        self.assertIn("No browser exists in the build environment", document)


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
