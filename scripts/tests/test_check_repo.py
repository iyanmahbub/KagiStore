"""Unit tests for scripts/check_repo.py."""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check_repo = _load_module("check_repo", REPO_ROOT / "scripts" / "check_repo.py")


class FixtureTree(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self._original_root = check_repo.REPO_ROOT
        check_repo.REPO_ROOT = self.root

    def tearDown(self) -> None:
        check_repo.REPO_ROOT = self._original_root
        self._tmp.cleanup()

    def write(self, relative: str, content: str) -> Path:
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path


class LayoutTests(FixtureTree):
    def test_clean_layout_passes(self) -> None:
        for required in check_repo.REQUIRED_LAYOUT if hasattr(check_repo, "REQUIRED_LAYOUT") else [
            "docs/website/index.html",
            "docs/website/install.html",
            "docs/website/source.json",
            "docs/website/assets/styles.css",
            "KagiStoreKit/Package.swift",
            "project.yml",
            "README.md",
            ".github/workflows/ci.yml",
            ".github/workflows/pages.yml",
        ]:
            self.write(required, "placeholder")
        self.assertEqual(check_repo.check_layout(), [])

    def test_root_website_is_rejected(self) -> None:
        (self.root / "website").mkdir()
        problems = check_repo.check_layout()
        self.assertTrue(any("root-level website/" in problem for problem in problems))

    def test_missing_required_file_is_reported(self) -> None:
        problems = check_repo.check_layout()
        self.assertTrue(any("missing required file" in problem for problem in problems))


class TokenTests(FixtureTree):
    def test_forbidden_token_is_caught(self) -> None:
        self.write("docs/note.md", "This mentions SideInstaller in passing.")
        violations = check_repo.check_tokens()
        self.assertEqual(len(violations), 1)
        self.assertIn("sideinstaller", str(violations[0]))

    def test_clean_file_passes(self) -> None:
        self.write("docs/note.md", "KagiStore merges sources and signs packages.")
        self.assertEqual(check_repo.check_tokens(), [])

    def test_case_insensitive_detection(self) -> None:
        self.write("app.py", "label = 'BARIStore'")
        violations = check_repo.check_tokens()
        self.assertEqual(len(violations), 1)


class RootWebsiteReferenceTests(FixtureTree):
    def test_docs_website_is_allowed(self) -> None:
        self.write("docs/page.md", "See docs/website/index.html for the site.")
        self.assertEqual(check_repo.check_root_website_refs(), [])

    def test_bare_website_path_is_rejected(self) -> None:
        self.write("docs/page.md", "Deploy from website/index.html please.")
        violations = check_repo.check_root_website_refs()
        self.assertEqual(len(violations), 1)

    def test_readme_tree_line_is_exempt(self) -> None:
        # README documents the layout, including the docs/website entry.
        self.write("README.md", "  website/           the only website")
        self.assertEqual(check_repo.check_root_website_refs(), [])


class LegacyMetadataTests(FixtureTree):
    def test_legacy_bundle_identifier_is_rejected(self) -> None:
        self.write("Info.plist", "<string>com.kagistore.app</string>")
        violations = check_repo.check_legacy_metadata()
        self.assertEqual(len(violations), 1)

    def test_current_bundle_identifier_is_accepted(self) -> None:
        self.write("Info.plist", "<string>app.kagistore.ios</string>")
        self.assertEqual(check_repo.check_legacy_metadata(), [])


class RealRepositoryTests(unittest.TestCase):
    """The checks must pass against the actual checkout."""

    def test_repository_passes(self) -> None:
        problems = check_repo.check_layout()
        violations = (check_repo.check_tokens()
                      + check_repo.check_root_website_refs()
                      + check_repo.check_legacy_metadata())
        self.assertEqual(problems, [])
        self.assertEqual(violations, [])


if __name__ == "__main__":
    unittest.main()
