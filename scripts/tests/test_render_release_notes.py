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
        with self.assertRaisesRegex(ValueError, r"no ## \[Unreleased\]"):
            renderer.parse_unreleased("# Changelog\n\n## [1.0.0]\n")

    def test_rejects_unknown_technical_changelog_category(self) -> None:
        with self.assertRaisesRegex(ValueError, "unsupported changelog category"):
            renderer.parse_unreleased(
                "## [Unreleased]\n\n### Miscellaneous\n\n- Change\n")

    def test_rendered_notes_have_clear_user_facing_sections(self) -> None:
        sections = [
            {"id": "new", "title": "What's New",
             "items": [{"title": "A new source manager.",
                        "description": "Manage trusted sources more clearly."}]},
            {"id": "improved", "title": "Improvements",
             "items": [{"title": "Faster navigation.",
                        "description": "Move between app areas more smoothly."}]},
            {"id": "fixed", "title": "Bug Fixes",
             "items": [{"title": "A launch issue.",
                        "description": "Corrected a reported startup problem."}]},
        ]
        output = renderer.render_markdown(
            "1.4.0", "A clearer and more dependable experience.", sections)
        self.assertIn("# KagiStore 1.4.0", output)
        self.assertIn("## What's New", output)
        self.assertIn("## Improvements", output)
        self.assertIn("## Bug Fixes", output)
        self.assertIn("### A new source manager.", output)

    def test_flattened_notes_preserve_category_title_and_description(self) -> None:
        sections = [
            {"title": "What's New", "items": [
                {"title": "New source manager.", "description": "Manage sources clearly."}]},
            {"title": "Bug Fixes", "items": [
                {"title": "Launch issue.", "description": "Corrected startup behavior."}]},
        ]
        self.assertEqual(
            renderer.flattened_notes(sections),
            [
                "What's New: New source manager. — Manage sources clearly.",
                "Bug Fixes: Launch issue. — Corrected startup behavior.",
            ],
        )

    def test_structured_source_rejects_duplicate_sections(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "notes.json"
            source.write_text(json.dumps({
                "schema": 1,
                "summary": "A summary.",
                "sections": [
                    {"id": "new", "title": "What's New",
                     "items": [{"title": "A.", "description": "B."}]},
                    {"id": "new", "title": "What's New",
                     "items": [{"title": "C.", "description": "D."}]},
                ],
            }), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "duplicate release-note section"):
                renderer.load_source(source)

    def test_cli_writes_markdown_and_metadata_from_the_same_source(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "unreleased.json"
            markdown = root / "release-notes.md"
            notes_json = root / "notes.json"
            source.write_text(json.dumps({
                "schema": 1,
                "summary": "A clearer app experience.",
                "sections": [
                    {"id": "new", "title": "What's New",
                     "items": [{"title": "New capability.",
                                "description": "A useful improvement."}]}
                ],
            }), encoding="utf-8")
            result = renderer.main([
                "--version", "1.4.0",
                "--source-json", str(source),
                "--output", str(markdown),
                "--notes-json", str(notes_json),
            ])
            self.assertEqual(result, 0)
            self.assertIn("# KagiStore 1.4.0", markdown.read_text(encoding="utf-8"))
            self.assertEqual(
                json.loads(notes_json.read_text(encoding="utf-8"))["notes"],
                ["What's New: New capability. — A useful improvement."],
            )

    def test_cli_rejects_non_semantic_version(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "unreleased.json"
            source.write_text(json.dumps({
                "schema": 1,
                "summary": "A summary.",
                "sections": [
                    {"id": "new", "title": "What's New",
                     "items": [{"title": "New capability.",
                                "description": "A useful improvement."}]}
                ],
            }), encoding="utf-8")
            result = renderer.main([
                "--version", "latest",
                "--source-json", str(source),
                "--output", str(root / "notes.md"),
                "--notes-json", str(root / "notes.json"),
            ])
            self.assertEqual(result, 2)


if __name__ == "__main__":
    unittest.main()
