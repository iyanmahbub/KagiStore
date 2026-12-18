#!/usr/bin/env python3
"""Validate the static KagiStore site without downloading or building dependencies."""

from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "website"


class SiteParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.ids: set[str] = set()
        self.fragments: list[str] = []
        self.assets: list[str] = []
        self.scripts = 0

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        attributes = dict(attrs)
        if identifier := attributes.get("id"):
            self.ids.add(identifier)
        href = attributes.get("href") or ""
        if tag == "a" and href.startswith("#"):
            self.fragments.append(href[1:])
        if tag == "script":
            self.scripts += 1
            source = attributes.get("src")
            if source:
                self.assets.append(source)
        if tag in {"img", "link"}:
            source = attributes.get("src") if tag == "img" else attributes.get("href")
            rel = (attributes.get("rel") or "").lower().split()
            if tag == "img" or "stylesheet" in rel:
                if source:
                    self.assets.append(source)


def main() -> int:
    page = SITE / "index.html"
    stylesheet = SITE / "styles.css"
    if not page.is_file() or not stylesheet.is_file():
        raise SystemExit("website/index.html and website/styles.css are required")

    parser = SiteParser()
    parser.feed(page.read_text(encoding="utf-8"))
    parser.close()

    missing_fragments = sorted(set(parser.fragments) - parser.ids)
    if missing_fragments:
        raise SystemExit("Broken in-page links: " + ", ".join(missing_fragments))

    for asset in parser.assets:
        parsed = urlsplit(asset)
        if parsed.scheme or parsed.netloc:
            raise SystemExit(f"External runtime asset is not allowed: {asset}")
        local_path = (SITE / unquote(parsed.path)).resolve()
        if SITE.resolve() not in local_path.parents or not local_path.is_file():
            raise SystemExit(f"Missing or out-of-folder website asset: {asset}")

    if parser.scripts:
        raise SystemExit("The website should remain static and script-free")

    forbidden_suffixes = {".swift", ".c", ".h", ".m", ".mm", ".rs", ".py"}
    copied_sources = sorted(
        path.relative_to(SITE).as_posix()
        for path in SITE.rglob("*")
        if path.is_file() and path.suffix.lower() in forbidden_suffixes
    )
    if copied_sources:
        raise SystemExit("Source files must stay out of the website: " + ", ".join(copied_sources))

    required_terms = ("Repository JSON", "Choose an IPA", "kagistore://renew", "When something")
    markup = page.read_text(encoding="utf-8")
    missing_terms = [term for term in required_terms if term not in markup]
    if missing_terms:
        raise SystemExit("Website content is missing: " + ", ".join(missing_terms))

    print(
        f"Website check passed: {len(parser.ids)} section IDs, "
        f"{len(parser.fragments)} valid in-page links, {len(parser.assets)} local assets, "
        "no scripts or copied source files."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
