"""Tests for the ColorOS-inspired release-notes renderer."""

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "render_release_notes", ROOT / "scripts" / "render_release_notes.py")
renderer = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(renderer)


class ReleaseNotesParserTests(unittest.TestCase):
    def test_parses_unreleased_categories_and_multiline_bullets(self) -> None:
        text = """# Changelog

## [Unreleased]

### Added

- A new feature
  with a supporting detail.

### Changed

- Faster navigation.

### Fixed

- A startup crash.

## [1.0.0]

### Added

- Older release content.
"""
        self.assertEqual(
            renderer.parse_unreleased(text),
            [
                ("Added", ["A new feature with a supporting detail."]),
                ("Changed", ["Faster navigation."]),
                ("Fixed", ["A startup crash."]),
            ],
        )

    def test_rejects_missing_unreleased_section(self) -> None:
        with self.assertRaisesRegex(ValueError, "no ## \[Unreleased\]"):
            renderer.parse_unreleased("# Changelog\n\n## [1.0.0]\n")

    def test_rejects_unknown_category_instead_of_silently_dropping_it(self) -> None:
        with self.assertRaisesRegex(ValueError, "unsupported changelog category"):
            renderer.parse_unreleased(
                "## [Unreleased]\n\n### Miscellaneous\n\n- Change\n")

    def test_rendered_notes_have_clear_user_facing_sections(self) -> None:
        sections = [
            ("Added", ["A new source manager."]),
            ("Changed", ["Faster app navigation."]),
            ("Fixed", ["A launch issue."]),
        ]
        output = renderer.render_markdown("1.4.0", sections)
        self.assertIn("# KagiStore 1.4.0", output)
        self.assertIn("## What's New", output)
        self.assertIn("## Improvements", output)
        self.assertIn("## Bug Fixes", output)

    def test_flattened_notes_preserve_category_for_release_metadata(self) -> None:
        sections = [("Added", ["New source manager."]), ("Fixed", ["Launch issue."])]
        self.assertEqual(
            renderer.flattened_notes(sections),
            ["Added: New source manager.", "Fixed: Launch issue."],
        )

    def test_cli_writes_markdown_and_metadata_from_the_same_source(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            changelog = root / "CHANGELOG.md"
            markdown = root / "release-notes.md"
            notes_json = root / "notes.json"
            changelog.write_text(
                "## [Unreleased]\n\n### Added\n\n- New capability.\n",
                encoding="utf-8",
            )
            result = renderer.main([
                "--version", "1.4.0",
                "--changelog", str(changelog),
                "--output", str(markdown),
                "--notes-json", str(notes_json),
            ])
            self.assertEqual(result, 0)
            self.assertIn("# KagiStore 1.4.0", markdown.read_text(encoding="utf-8"))
            self.assertEqual(
                json.loads(notes_json.read_text(encoding="utf-8"))["notes"],
                ["Added: New capability."],
            )

    def test_cli_rejects_non_semantic_version(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            changelog = root / "CHANGELOG.md"
            changelog.write_text(
                "## [Unreleased]\n\n### Added\n\n- New capability.\n",
                encoding="utf-8",
            )
            result = renderer.main([
                "--version", "latest",
                "--changelog", str(changelog),
                "--output", str(root / "notes.md"),
                "--notes-json", str(root / "notes.json"),
            ])
            self.assertEqual(result, 2)


if __name__ == "__main__":
    unittest.main()
