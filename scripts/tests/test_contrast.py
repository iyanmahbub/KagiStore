"""Contrast and colour-token checks for the site's two themes.

The design system is written as custom properties, so the colour pairs a reader
actually sees are enumerable: every text token on every surface token. This module
reads the stylesheet, resolves both themes, and computes the WCAG 2.2 contrast
ratio for each pair, so a palette edit that makes the site unreadable fails the
offline suite instead of waiting for someone to notice.

The same ratios are checked in `site_harness.mjs` for the *runtime* accent, which
is repainted per theme from the brand colour; here the concern is the static
tokens the stylesheet ships.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
STYLES = REPO_ROOT / "docs" / "website" / "assets" / "site.css"

#: Text tokens that appear over the four surface tokens. `--accent` is a fill,
#: not an ink: text that has to be read uses `--accent-strong`, which is the
#: darker twin that clears 4.5:1 on every light surface.
INK_TOKENS = ("text", "text-2", "muted", "accent-strong", "warn", "ok")
SURFACE_TOKENS = ("bg", "bg-alt", "surface", "surface-2")

#: WCAG 2.2: 4.5:1 for normal text. Body copy gets the AAA 7:1 it already meets.
MINIMUM = 4.5
BODY_MINIMUM = 7.0


def _block(text: str, start: int) -> str:
    return text[start:text.index("}", start)]


def tokens(sheet: str) -> tuple[dict[str, str], dict[str, str]]:
    """Return (light, dark) custom properties, each as ``name -> #rrggbb``."""
    # One stylesheet, two token blocks: the light palette on `:root`, the dark
    # palette on the theme attribute the appearance script writes before paint.
    light_start = sheet.index(":root {")
    dark_start = sheet.index('[data-theme="dark"] {')
    pattern = r"--([a-z0-9-]+):\s*(#[0-9a-fA-F]{6})\b"
    return (
        dict(re.findall(pattern, _block(sheet, light_start))),
        dict(re.findall(pattern, _block(sheet, dark_start))),
    )


def channels(hex_colour: str) -> tuple[float, float, float]:
    value = hex_colour.lstrip("#")
    return tuple(int(value[i:i + 2], 16) for i in (0, 2, 4))  # type: ignore[return-value]


def luminance(hex_colour: str) -> float:
    def linear(channel: float) -> float:
        value = channel / 255
        return value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4

    red, green, blue = (linear(channel) for channel in channels(hex_colour))
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


def contrast(one: str, other: str) -> float:
    first, second = luminance(one), luminance(other)
    return (max(first, second) + 0.05) / (min(first, second) + 0.05)


class ContrastTests(unittest.TestCase):
    def setUp(self) -> None:
        self.light, self.dark = tokens(STYLES.read_text(encoding="utf-8"))

    def test_both_themes_define_the_same_tokens(self) -> None:
        self.assertTrue(self.light and self.dark)
        self.assertEqual(sorted(set(self.light) - set(self.dark)), [])
        self.assertEqual(sorted(set(self.dark) - set(self.light)), [])

    def test_every_text_token_reads_on_every_surface(self) -> None:
        failures = []
        for theme, palette in (("light", self.light), ("dark", self.dark)):
            for ink in INK_TOKENS:
                for surface in SURFACE_TOKENS:
                    if ink not in palette or surface not in palette:
                        continue
                    ratio = contrast(palette[ink], palette[surface])
                    if ratio < MINIMUM:
                        failures.append(
                            f"{theme}: --{ink} on --{surface} is {ratio:.2f}:1")
        self.assertEqual(failures, [])

    def test_body_copy_meets_the_higher_standard(self) -> None:
        for theme, palette in (("light", self.light), ("dark", self.dark)):
            ratio = contrast(palette["text"], palette["bg"])
            self.assertGreaterEqual(ratio, BODY_MINIMUM, f"{theme}: {ratio:.2f}:1")

    def test_text_placed_on_a_filled_control_is_its_own_token(self) -> None:
        """White on a filled button is the pair most likely to be forgotten.

        The fill is `--accent-fill`, not `--accent`: the brand accent is chosen to
        read *as text on a surface*, and the fill is chosen to carry white text.
        """
        for theme, palette in (("light", self.light), ("dark", self.dark)):
            self.assertIn("on-accent", palette)
            self.assertIn("accent-fill", palette)
            ratio = contrast(palette["on-accent"], palette["accent-fill"])
            self.assertGreaterEqual(ratio, MINIMUM, f"{theme}: {ratio:.2f}:1")

    def test_no_rule_paints_white_text_on_the_accent(self) -> None:
        """A literal white would ignore the dark theme, where the accent is light."""
        sheet = STYLES.read_text(encoding="utf-8")
        offenders = []
        for rule in re.findall(r"\{[^}]*\}", sheet):
            if not any(background in rule for background in (
                    "background: var(--accent)",
                    "background: var(--accent-strong)",
                    "background: var(--accent-fill)")):
                continue
            if re.search(r"color:\s*#fff\b", rule):
                offenders.append(rule.strip()[:80])
        self.assertEqual(offenders, [])


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
