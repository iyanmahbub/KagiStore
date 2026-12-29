"""Unit tests for scripts/check_pages_artifacts.py and the bytecode boundary.

Two properties matter here, and both are about what ends up *published* rather
than what is committed:

* the artifact check refuses a stray file, because `upload-pages-artifact`
  uploads the working tree and a git-ignored `__pycache__` would still be served
  from a guessable URL;
* the site checks that import `docs/website/build.py` do so without writing
  bytecode into that same directory, so the first property has nothing to catch.
"""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


artifacts = _load_module("check_pages_artifacts", REPO_ROOT / "scripts" / "check_pages_artifacts.py")
website = _load_module("check_website_bytecode", REPO_ROOT / "scripts" / "check_website.py")


class StrayFileTests(unittest.TestCase):
    def setUp(self) -> None:
        self._original = artifacts.SITE_ROOT
        self._temporary = tempfile.TemporaryDirectory()
        root = Path(self._temporary.name)
        (root / "index.html").write_text("<!DOCTYPE html><title>KagiStore</title>", encoding="utf-8")
        artifacts.SITE_ROOT = root

    def tearDown(self) -> None:
        artifacts.SITE_ROOT = self._original
        self._temporary.cleanup()

    def test_a_clean_tree_has_nothing_to_report(self) -> None:
        self.assertEqual(artifacts.check_stray_files(), [])

    def test_bytecode_beside_the_builder_is_refused(self) -> None:
        cache = artifacts.SITE_ROOT / "__pycache__"
        cache.mkdir()
        (cache / "build.cpython-311.pyc").write_bytes(b"\x00")
        problems = artifacts.check_stray_files()
        self.assertTrue(any("__pycache__" in problem for problem in problems), problems)
        self.assertTrue(any("build output" in problem for problem in problems), problems)

    def test_an_editor_leftover_is_refused(self) -> None:
        (artifacts.SITE_ROOT / ".DS_Store").write_bytes(b"\x00")
        (artifacts.SITE_ROOT / "index.html~").write_text("backup", encoding="utf-8")
        problems = artifacts.check_stray_files()
        self.assertTrue(any(".DS_Store" in problem for problem in problems), problems)
        self.assertTrue(any("index.html~" in problem for problem in problems), problems)

    def test_real_site_content_is_never_called_a_stray_file(self) -> None:
        for name in ("manifest.webmanifest", "sw.js", "sitemap.xml",
                     "profiles/Loopback.conf", "bootstrap/install.sh", "data/releases.json"):
            target = artifacts.SITE_ROOT / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("content", encoding="utf-8")
        self.assertEqual(artifacts.check_stray_files(), [])


class BytecodeBoundaryTests(unittest.TestCase):
    def test_loading_a_site_script_writes_no_bytecode_into_the_site(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            module_path = root / "builder_module.py"
            module_path.write_text("VALUE = 1\n", encoding="utf-8")

            module = website._load_script(module_path, "kagistore_test_builder")

            self.assertIsNotNone(module)
            self.assertEqual(module.VALUE, 1)
            self.assertFalse(
                (root / "__pycache__").exists(),
                "loading the builder left bytecode in the directory Pages publishes")

    def test_the_bytecode_setting_is_restored_after_loading(self) -> None:
        import sys

        before = sys.dont_write_bytecode
        with tempfile.TemporaryDirectory() as directory:
            module_path = Path(directory) / "builder_module.py"
            module_path.write_text("VALUE = 2\n", encoding="utf-8")
            website._load_script(module_path, "kagistore_test_builder_restore")
        self.assertEqual(sys.dont_write_bytecode, before)

    def test_a_script_that_raises_still_restores_the_setting(self) -> None:
        import sys

        before = sys.dont_write_bytecode
        with tempfile.TemporaryDirectory() as directory:
            module_path = Path(directory) / "broken_module.py"
            module_path.write_text("raise RuntimeError('boom')\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                website._load_script(module_path, "kagistore_test_builder_broken")
        self.assertEqual(sys.dont_write_bytecode, before)


if __name__ == "__main__":
    unittest.main()
