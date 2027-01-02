"""Regression guards for the fixed tables in the raw DEFLATE decoder.

Both tables below were subtly wrong in this repository, and both faults are
invisible to a reviewer who trusts the shape of the code:

* The code-length transmission order was written as
  ``16, 17, 18, 0, 8, 7, 6, 5, 4, 3, 2, 1, 15, 14, 13, 12, 11, 10, 9``.
  That tail looks like a tidy descending run, but RFC 1951 §3.2.7 transmits
  ``9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15`` after ``16, 17, 18, 0, 8,
  7``. With the tidy-looking sequence every dynamic block decodes into a
  corrupt alphabet, so ``DeflateDecoder`` rejected streams that zlib and the
  system ``Compression`` framework both accept.
* ``fixedLiteralTree()`` dropped symbols 286 and 287 (they are unused) by
  zeroing their lengths. They still occupy the final two eight-bit codes, so
  zeroing them shortened the eight-bit run and moved every nine-bit code down
  by four: literals 144...255 decoded as the wrong symbol.

The reference values below come from the DEFLATE reference implementation,
``contrib/puff/puff.c`` in madler/zlib, whose ``order`` table is
``{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}``.
"""

from __future__ import annotations

import functools
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
DECODER = (REPO_ROOT / "KagiStoreKit" / "Sources" / "IPA" / "Archive"
           / "DeflateDecoder.swift")

# puff.c's `order` table: RFC 1951 §3.2.7.
REFERENCE_CODE_LENGTH_ORDER = (
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15)

# The table this repository carried before: looks descending, decodes nothing.
MISTRANSCRIBED_CODE_LENGTH_ORDER = (
    16, 17, 18, 0, 8, 7, 6, 5, 4, 3, 2, 1, 15, 14, 13, 12, 11, 10, 9)

# RFC 1951 §3.2.6 fixed literal/length alphabet: 24 seven-bit, 152 eight-bit
# and 112 nine-bit codes over 288 symbols.
REFERENCE_FIXED_LENGTH_COUNTS = {7: 24, 8: 152, 9: 112}


@functools.lru_cache(maxsize=None)
def source_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="ignore")


def code_length_order(text: str) -> tuple[int, ...]:
    """Return the integers of the `codeLengthOrder` literal in `text`."""
    match = re.search(
        r"codeLengthOrder\s*=\s*\[(?P<body>[^\]]*)\]", text, re.DOTALL)
    if match is None:
        raise AssertionError("DeflateDecoder.swift has no codeLengthOrder table")
    return tuple(int(value) for value in re.findall(r"\d+", match.group("body")))


def fixed_literal_lengths(text: str) -> list[int]:
    """Rebuild the fixed literal/length table the way `text` describes it.

    The reader mirrors `fixedLiteralTree()`: eight bits everywhere, nine bits
    for 144...255, seven bits for 256...279, then any per-symbol overrides the
    source applies (the fault this guards against).
    """
    body = re.search(
        r"func fixedLiteralTree\(\)\s*->\s*HuffmanTree\s*\{(?P<body>.*?)\n    \}",
        text, re.DOTALL)
    if body is None:
        raise AssertionError("DeflateDecoder.swift has no fixedLiteralTree()")
    code = body.group("body")
    lengths = [8] * 288
    for start, end, length in re.findall(
            r"for symbol in (\d+)\.\.\.(\d+) \{ lengths\[symbol\] = (\d+) \}", code):
        for symbol in range(int(start), int(end) + 1):
            lengths[symbol] = int(length)
    for symbol, length in re.findall(
            r"lengths\[(\d+)\]\s*=\s*(\d+)", code):
        lengths[int(symbol)] = int(length)
    return lengths


def fixed_distance_lengths(text: str) -> list[int]:
    body = re.search(r"func fixedDistanceTree\(\)\s*->\s*HuffmanTree\s*\{(?P<body>.*?)\n    \}",
                     text, re.DOTALL)
    if body is None:
        raise AssertionError("DeflateDecoder.swift has no fixedDistanceTree()")
    match = re.search(r"repeating:\s*(\d+),\s*count:\s*(\d+)", body.group("body"))
    if match is None:
        raise AssertionError("fixedDistanceTree() does not spell out its table")
    return [int(match.group(1))] * int(match.group(2))


class CodeLengthOrderTests(unittest.TestCase):
    def test_the_decoder_transmits_code_lengths_in_the_rfc_order(self) -> None:
        self.assertEqual(
            REFERENCE_CODE_LENGTH_ORDER,
            code_length_order(source_text(DECODER)))

    def test_the_order_table_is_a_full_permutation(self) -> None:
        order = code_length_order(source_text(DECODER))
        self.assertEqual(sorted(order), list(range(19)))

    def test_the_mistranscribed_order_is_rejected(self) -> None:
        sample = ("    private static let codeLengthOrder = [\n"
                  + ", ".join(str(value) for value in MISTRANSCRIBED_CODE_LENGTH_ORDER)
                  + ",\n    ]\n")
        self.assertEqual(MISTRANSCRIBED_CODE_LENGTH_ORDER,
                         code_length_order(sample))
        self.assertNotEqual(REFERENCE_CODE_LENGTH_ORDER,
                            code_length_order(sample))


class FixedTreeTests(unittest.TestCase):
    def test_the_fixed_literal_tree_keeps_every_symbol(self) -> None:
        lengths = fixed_literal_lengths(source_text(DECODER))
        self.assertEqual(288, len(lengths))
        counts: dict[int, int] = {}
        for length in lengths:
            counts[length] = counts.get(length, 0) + 1
        self.assertEqual(REFERENCE_FIXED_LENGTH_COUNTS, counts)

    def test_dropping_the_unused_symbols_is_rejected(self) -> None:
        sample = ("    private static func fixedLiteralTree() -> HuffmanTree {\n"
                  "        var lengths = [Int](repeating: 8, count: 288)\n"
                  "        for symbol in 144...255 { lengths[symbol] = 9 }\n"
                  "        for symbol in 256...279 { lengths[symbol] = 7 }\n"
                  "        lengths[286] = 0\n"
                  "        lengths[287] = 0\n"
                  "        return try! HuffmanTree(lengths: lengths)\n"
                  "    }\n")
        lengths = fixed_literal_lengths(sample)
        self.assertEqual(0, lengths[286])
        self.assertNotEqual(REFERENCE_FIXED_LENGTH_COUNTS, self._counts(lengths))

    def test_the_fixed_distance_tree_is_complete(self) -> None:
        self.assertEqual([5] * 32, fixed_distance_lengths(source_text(DECODER)))

    @staticmethod
    def _counts(lengths: list[int]) -> dict[int, int]:
        counts: dict[int, int] = {}
        for length in lengths:
            counts[length] = counts.get(length, 0) + 1
        return counts


if __name__ == "__main__":
    unittest.main()
