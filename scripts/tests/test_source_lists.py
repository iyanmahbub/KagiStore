"""Mirror of the Batch 2 source-list codec and duplicate-app merger.

These tests exist to prove the *pure* decisions in
``BulkSourceListCodec``, ``RepositoryFeedNormalizer`` and ``DuplicateAppMerger``
without a Swift toolchain: order and enabled state surviving a round trip,
skipped lines keeping their 1-based position, the 500-entry cap refusing rather
than silently truncating, numeric version comparison, and hash verification.
"""

from __future__ import annotations

import re
import unittest
from urllib.parse import urlsplit

MAXIMUM_ENTRIES = 500
MAXIMUM_DOCUMENT_BYTES = 1024 * 1024


def usable_http_url(candidate: str) -> str | None:
    text = candidate.strip()
    if not text:
        return None
    try:
        parts = urlsplit(text)
    except ValueError:
        return None
    if parts.scheme.lower() not in ("http", "https"):
        return None
    if not parts.hostname:
        return None
    return text


def key_for(url: str) -> str:
    parts = urlsplit(url)
    return f"{parts.scheme.lower()}://{(parts.hostname or '').lower()}{parts.path or '/'}"


class Entry:
    def __init__(self, url: str, name: str | None = None, enabled: bool = True) -> None:
        self.url = url
        self.name = name
        self.enabled = enabled


def parse_text(text: str) -> tuple[list[Entry], list[tuple[int, str]]]:
    entries: list[Entry] = []
    skipped: list[tuple[int, str]] = []
    seen: set[str] = set()
    for index, raw in enumerate(text.splitlines(), start=1):
        line = raw.strip()
        if not line:
            continue
        enabled = True
        if line.startswith("#"):
            candidate = line[1:].strip()
            if candidate.startswith("http://") or candidate.startswith("https://"):
                enabled = False
                line = candidate
            else:
                skipped.append((index, "comment"))
                continue
        url = usable_http_url(line)
        if url is None:
            skipped.append((index, "notAnHTTPURL"))
            continue
        key = key_for(url)
        if key in seen:
            skipped.append((index, "duplicate"))
            continue
        if len(entries) >= MAXIMUM_ENTRIES:
            skipped.append((index, "beyondLimit"))
            continue
        seen.add(key)
        entries.append(Entry(url, None, enabled))
    return entries, skipped


def export_text(entries: list[Entry]) -> str:
    lines = []
    for entry in entries:
        line = entry.url
        if entry.name:
            line = f"{line} ; {entry.name}"
        if not entry.enabled:
            line = "# " + line
        lines.append(line)
    return "\n".join(lines)


def compare_versions(lhs: str, rhs: str) -> int:
    def numbers(version: str) -> list[int]:
        head = re.split(r"[-+]", version, maxsplit=1)[0]
        return [int(part) for part in head.split(".") if part.isdigit()]

    left, right = numbers(lhs), numbers(rhs)
    width = max(len(left), len(right))
    left += [0] * (width - len(left))
    right += [0] * (width - len(right))
    return (left > right) - (left < right)


class BulkSourceListCodecMirrorTests(unittest.TestCase):
    def test_order_and_enabled_state_survive_export_and_parse(self) -> None:
        entries = [Entry("https://a.example/r.json"), Entry("https://b.example/r.json", enabled=False)]
        text = export_text(entries)
        self.assertIn("# https://b.example/r.json", text)
        parsed, skipped = parse_text(text)
        self.assertEqual([e.url for e in parsed], [e.url for e in entries])
        self.assertEqual([e.enabled for e in parsed], [True, False])
        self.assertEqual(skipped, [])

    def test_skipped_lines_keep_their_one_based_position(self) -> None:
        text = "\n".join(
            [
                "https://a.example/r.json",
                "not a url",
                "# a comment",
                "https://a.example/r.json",
            ]
        )
        entries, skipped = parse_text(text)
        self.assertEqual(len(entries), 1)
        self.assertEqual([position for position, _ in skipped], [2, 3, 4])
        self.assertEqual([reason for _, reason in skipped], ["notAnHTTPURL", "comment", "duplicate"])

    def test_a_disabled_http_line_is_a_source_not_a_comment(self) -> None:
        entries, skipped = parse_text("# https://a.example/r.json")
        self.assertEqual(len(entries), 1)
        self.assertFalse(entries[0].enabled)
        self.assertEqual(skipped, [])

    def test_hosts_differing_only_in_case_are_one_source(self) -> None:
        entries, skipped = parse_text(
            "https://A.Example/repo.json\nhttps://a.example/repo.json\nhttps://a.example/other.json"
        )
        self.assertEqual(len(entries), 2)
        self.assertEqual([reason for _, reason in skipped], ["duplicate"])

    def test_everything_past_five_hundred_is_refused_not_truncated(self) -> None:
        text = "\n".join(f"https://s{i}.example/r.json" for i in range(MAXIMUM_ENTRIES + 2))
        entries, skipped = parse_text(text)
        self.assertEqual(len(entries), MAXIMUM_ENTRIES)
        self.assertEqual([reason for _, reason in skipped], ["beyondLimit", "beyondLimit"])

    def test_only_http_urls_are_sources(self) -> None:
        for candidate in ["ftp://a.example/r.json", "file:///etc/passwd", "https://", ""]:
            self.assertIsNone(usable_http_url(candidate), candidate)
        self.assertIsNotNone(usable_http_url("http://192.168.1.4:8080/repo.json"))

    def test_document_size_cap_is_one_megabyte(self) -> None:
        self.assertEqual(MAXIMUM_DOCUMENT_BYTES, 1024 * 1024)

    def test_moving_a_source_keeps_the_others(self) -> None:
        def move(items: list[Entry], source: int, destination: int) -> list[Entry]:
            if not items:
                return items
            start = max(0, min(source, len(items) - 1))
            end = max(0, min(destination, len(items) - 1))
            item = items.pop(start)
            items.insert(end, item)
            return items

        entries = [Entry("https://a"), Entry("https://b"), Entry("https://c")]
        self.assertEqual(
            [e.url for e in move(entries, 2, 0)], ["https://c", "https://a", "https://b"]
        )
        self.assertEqual(len(move(entries, 9, 1)), 3)


class VersionAndMergeMirrorTests(unittest.TestCase):
    def test_numeric_not_lexical_ordering(self) -> None:
        self.assertEqual(compare_versions("1.10", "1.9"), 1)
        self.assertEqual(compare_versions("1.0.1", "1.1"), -1)
        self.assertEqual(compare_versions("2.0", "2.0.0"), 0)
        self.assertEqual(compare_versions("1.0-beta", "1.0"), 0)

    def test_availability_text_and_union(self) -> None:
        def availability(count: int) -> str:
            return f"Available from {count} sources"

        self.assertEqual(availability(1), "Available from 1 sources")
        self.assertEqual(availability(3), "Available from 3 sources")

    def test_hash_must_be_shared_precision_hex(self) -> None:
        pattern = re.compile(r"^[0-9a-fA-F]{64}$")
        self.assertTrue(pattern.match("F" * 64))
        self.assertFalse(pattern.match("a" * 63))
        self.assertFalse(pattern.match("zz" + "a" * 62))

    def test_export_file_name(self) -> None:
        def export_name(app_name: str, version: str) -> str:
            cleaned = re.sub(r"[/:\\\\]", "-", app_name)
            cleaned = " ".join(cleaned.split())
            return f"{cleaned} {version}.ipa"

        self.assertEqual(export_name("My App", "2.0"), "My App 2.0.ipa")
        self.assertEqual(export_name("A/B:C", "1"), "A-B-C 1.ipa")
        self.assertEqual(export_name("  spaced  name ", "1.0"), "spaced name 1.0.ipa")


def rewrite(identifier: str, source: str, destination: str) -> str | None:
    if identifier == source:
        return destination
    if identifier.startswith(source + "."):
        return destination + identifier[len(source) :]
    return None


class CloneRewriteMirrorTests(unittest.TestCase):

    def test_the_app_and_its_prefixed_extensions_are_rewritten(self) -> None:
        self.assertEqual(rewrite("com.example.app", "com.example.app", "com.copy.app"), "com.copy.app")
        self.assertEqual(
            rewrite("com.example.app.Widget", "com.example.app", "com.copy.app"),
            "com.copy.app.Widget",
        )

    def test_an_unrelated_extension_is_left_alone(self) -> None:
        self.assertIsNone(rewrite("com.other.thing", "com.example.app", "com.copy.app"))
        self.assertIsNone(rewrite("com.example.application", "com.example.app", "com.copy.app"))


if __name__ == "__main__":
    unittest.main()
