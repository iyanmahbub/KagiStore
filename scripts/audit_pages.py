#!/usr/bin/env python3
"""Produce the page-by-page audit of the built site.

`docs/engineering/integration-report.md` is supposed to answer "did you check every
page, and what did you find" without the reader having to trust a sentence. This
script produces that answer from the files themselves: one row per document, with
the facts that can be read out of the markup — where the page sits in the
navigation, what it calls itself, what its first heading is, whether its rail marks
the current page, where its next step points, whether its links resolve, whether it
carries a content policy, and how much it says.

Two honest limits, stated in the output as well as here:

* no browser ran. These are the same static checks the test suite performs, laid out
  per page, not a rendering result. `scripts/tests/site_harness.mjs` is the rendering
  claim and it is jsdom, not a browser.
* "links resolve" means the target file and fragment exist on disk. It cannot know
  whether a link points at the *right* page.

Usage::

    python3 scripts/audit_pages.py            # markdown to stdout
    python3 scripts/audit_pages.py --write    # rewrite docs/engineering/page-audit.md
    python3 scripts/audit_pages.py --check    # fail if the committed file is stale
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE = REPO_ROOT / "docs" / "website"
OUTPUT = REPO_ROOT / "docs" / "engineering" / "page-audit.md"

#: The `data-section` value on each page's rail, with the label the site uses for it.
SECTIONS = {
    "overview": "Overview",
    "discover": "Discover",
    "install": "Install",
    "developer": "Signing & Developer",
    "manage": "Manage",
    "tools": "Tools & Help",
    "download": "Download",
}

#: Pages that are not part of a section: the error page, which has no rail and
#: deliberately offers no "next" — a reader who reached it took a wrong turn.
OUTSIDE_SECTIONS = {"404"}


def pages() -> list[Path]:
    return sorted(SITE.glob("*.html"))


def text(page: Path) -> str:
    return page.read_text(encoding="utf-8")


def ids(page: Path) -> set[str]:
    return set(re.findall(r'\bid="([^"]+)"', text(page)))


def one(document: str, pattern: str) -> str:
    found = re.search(pattern, document, re.S)
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", found.group(1))).strip() if found else ""


def section_of(document: str) -> str:
    found = re.search(r'<nav class="section-nav"[^>]*data-section="([a-z]+)"', document)
    if not found:
        return "—"
    return SECTIONS.get(found.group(1), found.group(1))


def current_page(document: str) -> str:
    rail = document.split('class="section-nav"', 1)[-1].split("</nav>", 1)[0]
    found = re.search(r'<a href="([a-z0-9-]+\.html)" aria-current="page"', rail)
    return found.group(1) if found else "**none**"


def next_step(document: str) -> str:
    block = document.split('class="continue"', 1)
    if len(block) == 1:
        return "**none**"
    found = re.search(r'<a\b[^>]*\bhref="([^"]+)"', block[1])
    return found.group(1) if found else "**no link**"


def links(page: Path, known: dict[str, set[str]]) -> str:
    broken = []
    for target, fragment in re.findall(r'href="([a-z0-9-]+\.html)(?:#([^"]+))?"', text(page)):
        slug = target[:-5]
        if slug not in known:
            broken.append(target)
        elif fragment and fragment not in known[slug]:
            broken.append(f"{target}#{fragment}")
    relative = [src for src in re.findall(r'(?:href|src)="(assets/[^"]+)"', text(page))
                if not (SITE / src).exists()]
    broken.extend(relative)
    return "ok" if not broken else ", ".join(sorted(set(broken)))


def policy(document: str) -> str:
    return "yes" if 'http-equiv="Content-Security-Policy"' in document else "**no**"


def words(document: str) -> int:
    body = document.split("<main", 1)[-1].split("</main>", 1)[0]
    return len(re.sub(r"<[^>]+>", " ", body).split())


def images(document: str) -> str:
    everything = re.findall(r"<img\b[^>]*>", document)
    missing = [tag for tag in everything if 'alt="' not in tag]
    return f"{len(everything)}" if not missing else f"{len(everything)} (**{len(missing)} no alt**)"


def rows() -> list[list[str]]:
    known = {page.stem: ids(page) for page in pages()}
    table = []
    for page in pages():
        document = text(page)
        outside = page.stem in OUTSIDE_SECTIONS
        table.append([
            f"`{page.name}`",
            section_of(document),
            one(document, r"<title>(.*?)</title>"),
            one(document, r"<h1[^>]*>(.*?)</h1>") or "**none**",
            "—" if outside else current_page(document),
            "— (error page)" if outside else next_step(document),
            links(page, known),
            policy(document),
            str(words(document)),
            images(document),
        ])
    return table


def render() -> str:
    table = rows()
    header = ("| Page | Section | Title | h1 | Rail marks | Next step | Links | CSP | Words | Images |",
              "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    lines = [
        "# Page-by-page audit",
        "",
        "Generated by `python3 scripts/audit_pages.py`; do not edit by hand. `--check` in",
        "`scripts/tests/test_page_audit.py` fails when this file and the built site disagree.",
        "",
        "What this is: the facts that can be read out of each document — its place in the",
        "navigation, its title and first heading, whether its rail marks it current, where its",
        "next step goes, whether every link target and fragment exists on disk, whether it",
        "carries a content policy, and its size in words.",
        "",
        "What this is not: a rendering result. No browser exists in the build environment; the",
        "pages were exercised under jsdom (`scripts/tests/site_harness.mjs`), which executes the",
        "scripts but lays nothing out. Nothing here was measured on a phone or a desktop.",
        "",
        *header,
    ]
    lines.extend("| " + " | ".join(row) + " |" for row in table)
    lines.extend([
        "",
        f"{len(table)} pages, {sum(1 for row in table if row[5] == '**none**')} without a next step, "
        f"{sum(1 for row in table if row[6] != 'ok')} with a broken link, "
        f"{sum(1 for row in table if row[7] != 'yes')} without a content policy.",
        "",
        "`404.html` is outside the section map by design: it has no rail and no next step,",
        "because a reader who lands there has taken a wrong turn.",
        "",
    ])
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    rendered = render()
    if "--write" in argv:
        OUTPUT.write_text(rendered, encoding="utf-8")
        print(f"wrote {OUTPUT.relative_to(REPO_ROOT)} ({len(rows())} pages)")
        return 0
    if "--check" in argv:
        committed = OUTPUT.read_text(encoding="utf-8") if OUTPUT.exists() else ""
        if committed != rendered:
            print("page audit is stale: run python3 scripts/audit_pages.py --write")
            return 1
        print(f"page audit: {len(rows())} pages, up to date")
        return 0
    sys.stdout.write(rendered)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
