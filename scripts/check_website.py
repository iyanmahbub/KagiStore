#!/usr/bin/env python3
"""Static-site validation for ``docs/website``.

Checks that the distribution surface is complete and self-consistent:

1. Required pages and assets exist.
2. Every local ``href``/``src`` resolves to a file inside the site root.
3. ``source.json`` parses, carries the required keys, and points at the
   repository's release assets.
4. No page links outside the site root, to a retired ``website/`` path, or to localhost.
5. JavaScript files are syntactically valid (via ``node --check`` when
   node is available).

Exit code 0 means the site passes. Run directly or through ``make website``.
"""

from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import sys
from html.parser import HTMLParser
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"

REQUIRED_FILES = [
    "index.html",
    "download.html",
    "install.html",
    "releases.html",
    "docs.html",
    "sources.html",
    "faq.html",
    "support.html",
    "404.html",
    "sitemap.xml",
    "robots.txt",
    "source.json",
    "data/releases.json",
    "assets/site.css",
    "assets/site.js",
    "assets/favicon.png",
    "assets/branding.json",
    # The progressive web app: a manifest, an offline worker and the scripts the
    # pages hydrate from.
    "manifest.webmanifest",
    "sw.js",
    "app-repo.json",
    "assets/theme.js",
    "assets/qr.js",
    "assets/i18n.json",
    # The tools the sequenced install hub links to.
    "signer.html",
    "loopback.html",
    "shortcuts.html",
    "verify.html",
    "links.html",
    "open.html",
    "help.html",
    "bootstrapper.html",
    "ota-install.html",
    # The bootstrapper, served from the site as copies of the repository scripts.
    "bootstrap/install.sh",
    "bootstrap/kagiboot.py",
    "bootstrap/kagiboot.js",
    # The published certificate record the install cards read.
    "ota/certificates.json",
]

REQUIRED_SOURCE_KEYS = ["name", "identifier", "apps", "news"]

#: Addresses the site may link to without a file behind them. A custom scheme is
#: external by definition: the app answers it, not the server, and the forwarding
#: page is the address a reader can copy when their client refuses the scheme.
EXTERNAL_PREFIXES = ("http://", "https://", "//", "mailto:", "itms-services",
                     "kagistore:", "clashmi:", "#", "data:")


class LinkCollector(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.refs: list[tuple[int, str]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        for name, value in attrs:
            if name in {"href", "src"} and value:
                self.refs.append((self.getpos()[0], value))


def check_required_files() -> list[str]:
    problems = []
    for relative in REQUIRED_FILES:
        if not (SITE_ROOT / relative).exists():
            problems.append(f"missing: docs/website/{relative}")
    return problems


#: The primary bar: the six product destinations, in the order the builder writes
#: them. Every other page stays one tap away in the section rail and the footer.
NAV_SLUGS = ["index", "install", "loopback", "shortcuts", "help", "terms"]

#: Every section hub, which the footer must keep reachable from every page now that
#: the bar no longer lists the sections themselves.
SECTION_HUBS = ["apps", "developer", "library", "download"]

#: Documents that must describe the site's own release state.
RELEASE_PAGES = ["releases.html"]


def check_page_shells() -> list[str]:
    """Every page must carry the shared document shell and navigation."""
    problems: list[str] = []
    for html_file in sorted(SITE_ROOT.glob("*.html")):
        if html_file.name == "404.html":
            continue
        text = html_file.read_text(encoding="utf-8")
        name = f"website/{html_file.name}"
        for marker, label in (
            ('<meta name="viewport"', "viewport meta"),
            ('<meta name="description" content="', "description meta"),
            ('<link rel="stylesheet" href="assets/site.css">', "stylesheet link"),
            ('<main id="main">', "main landmark"),
            ('<a class="skip-link" href="#main">', "skip link"),
            ('id="site-nav"', "navigation landmark"),
        ):
            if marker not in text:
                problems.append(f"{name}: missing {label}")
        for slug in NAV_SLUGS:
            if f'href="{slug}.html"' not in text:
                problems.append(f"{name}: navigation does not link to {slug}.html")
        for slug in SECTION_HUBS:
            if f'href="{slug}.html"' not in text:
                problems.append(f"{name}: no link reaches the {slug}.html hub")
        # Every page is inside a section, so every page carries the rail and
        # exactly one rail entry is marked current. The bar marks a destination:
        # the page itself, or the one bar entry that stands for its section — and
        # never more than one, and never a destination from another section.
        rail = text.count('class="section-nav"')
        if rail != 1:
            problems.append(f"{name}: expected 1 section rail, found {rail}")
        if text.count('class="section-nav"') and 'data-section="' not in text:
            problems.append(f"{name}: section rail has no section key")
        exact = len(re.findall(r'<a href="[a-z0-9-]+\.html" aria-current="page">', text))
        section_marks = len(re.findall(r'aria-current="(?:page|true)"', text))
        if exact != 1:
            problems.append(f"{name}: expected exactly one current page link, found {exact}")
        bar_marks = section_marks - exact
        if bar_marks not in (0, 1):
            problems.append(
                f"{name}: expected at most one marked destination in the bar, found "
                f"{bar_marks}")
        for href, section_key in re.findall(
                r'<a href="([a-z0-9-]+)\.html" aria-current="true"([^>]*)>', text):
            if "data-section" in section_key:
                problems.append(f"{name}: bar marker carries a section attribute")
            if href not in NAV_SLUGS:
                problems.append(f"{name}: bar marks {href}, which is not a bar entry")
        if "data-branding-text" not in text:
            problems.append(f"{name}: no branded text hooks")
    sitemap = (SITE_ROOT / "sitemap.xml").read_text(encoding="utf-8")
    for page in sorted(SITE_ROOT.glob("*.html")):
        if page.name == "404.html":
            if f"/{page.name}<" in sitemap:
                problems.append("website/sitemap.xml lists the 404 page")
            continue
        # The index is advertised as the site root, not as index.html.
        listed = "/<" in sitemap if page.name == "index.html" else page.name in sitemap
        if not listed:
            problems.append(f"website/sitemap.xml does not list {page.name}")
    for name in RELEASE_PAGES:
        text = (SITE_ROOT / name).read_text(encoding="utf-8")
        if "data-release-list" not in text:
            problems.append(f"website/{name}: no release list hook")
    return problems


def _load_script(module_path: Path, name: str):
    import importlib.util

    spec = importlib.util.spec_from_file_location(name, module_path)
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    # Register before executing: dataclasses resolve their module through
    # sys.modules, and the builder declares one.
    sys.modules[name] = module
    # The builder lives inside `docs/website`, which is the directory Pages
    # publishes, so a cached `.pyc` written beside it would ship a compiled
    # binary to the site. This check is read-only: it leaves the tree it inspects
    # exactly as it found it.
    dont_write = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    finally:
        sys.dont_write_bytecode = dont_write
    return module


def check_build_is_current() -> list[str]:
    """The committed pages must match what ``docs/website/build.py`` produces."""
    builder = _load_script(SITE_ROOT / "build.py", "kagistore_site_build")
    if builder is None:
        return ["docs/website/build.py could not be loaded"]
    stale = []
    for name, rendered in builder.generated_files().items():
        target = SITE_ROOT / name
        current = target.read_text(encoding="utf-8") if target.exists() else None
        if current != rendered:
            stale.append(name)
    if stale:
        return [
            "generated page(s) out of date: " + ", ".join(sorted(stale))
            + " — run python3 docs/website/build.py"
        ]
    return []


def check_release_metadata() -> list[str]:
    """Release metadata must be publishable before the site renders it."""
    validator = _load_script(
        REPO_ROOT / "scripts" / "check_release_metadata.py", "kagistore_release_metadata")
    if validator is None:
        return ["scripts/check_release_metadata.py could not be loaded"]
    try:
        data = validator.load()
    except FileNotFoundError:
        return ["data/releases.json is missing"]
    except json.JSONDecodeError as error:
        return [f"data/releases.json does not parse: {error}"]
    return validator.check_metadata(data)


def _fragments() -> dict[Path, set[str]]:
    """Every `id` on every page, so a link to a fragment can be checked.

    A page that links to `other.html#section` and finds no such id sends the reader
    to the top of a page that does not answer them — the same failure as a 404, but
    quieter, because the page does load.
    """
    found: dict[Path, set[str]] = {}
    for html_file in sorted(SITE_ROOT.glob("*.html")):
        found[html_file.resolve()] = set(
            re.findall(r'\bid="([^"]+)"', html_file.read_text(encoding="utf-8")))
    return found


def check_links() -> list[str]:
    problems: list[str] = []
    fragments = _fragments()
    for html_file in sorted(SITE_ROOT.glob("*.html")):
        parser = LinkCollector()
        parser.feed(html_file.read_text(encoding="utf-8"))
        for line_no, ref in parser.refs:
            if ref.startswith(EXTERNAL_PREFIXES):
                if "localhost" in ref or "127.0.0.1" in ref:
                    problems.append(
                        f"website/{html_file.name}:{line_no}: localhost link: {ref}")
                continue
            if ref.startswith("/website") or ref.startswith("../website"):
                problems.append(
                    f"website/{html_file.name}:{line_no}: stale root website link: {ref}")
                continue
            target = (html_file.parent / ref.split("#")[0]).resolve()
            if not target.exists():
                problems.append(
                    f"website/{html_file.name}:{line_no}: broken local link: {ref}")
                continue
            if "#" in ref and target.suffix == ".html":
                fragment = ref.split("#", 1)[1]
                if fragment and fragment not in fragments.get(target, set()):
                    problems.append(
                        f"website/{html_file.name}:{line_no}: link to a missing fragment: {ref}")
    return problems


def check_source_feed() -> list[str]:
    problems: list[str] = []
    feed_path = SITE_ROOT / "source.json"
    if not feed_path.exists():
        return ["website/source.json missing"]
    try:
        feed = json.loads(feed_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"source.json does not parse: {error}"]

    branding_path = SITE_ROOT / "assets" / "branding.json"
    branding = {}
    if branding_path.exists():
        try:
            branding = json.loads(branding_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            problems.append(f"branding.json does not parse: {error}")
    for key in REQUIRED_SOURCE_KEYS:
        if key not in feed:
            problems.append(f"source.json missing key '{key}'")
    if not isinstance(feed.get("apps"), list):
        problems.append("source.json 'apps' must be a list")
    for app in feed.get("apps", []):
        for key in ("name", "bundleIdentifier", "version", "downloadURL"):
            if not app.get(key):
                problems.append(f"source.json app missing '{key}'")
        download = app.get("downloadURL", "")
        if download and not download.startswith("https://"):
            problems.append(f"source.json downloadURL must be https: {download}")
        if "releases" not in download:
            problems.append(f"source.json downloadURL should point at releases: {download}")
    app_identifiers = [app.get("bundleIdentifier") for app in feed.get("apps", [])]
    if app_identifiers and feed.get("identifier") != f"{app_identifiers[0]}.feed":
        problems.append("source.json identifier does not match the app bundle identifier")
    if feed.get("apps") and feed.get("name") != feed["apps"][0].get("name"):
        problems.append("source.json app name does not match feed name")
    if branding:
        if feed.get("name") != branding.get("displayName"):
            problems.append("source.json name does not match branding.json")
        if app_identifiers and app_identifiers[0] != branding.get("bundleIdentifier"):
            problems.append("source.json bundle identifier does not match branding.json")
    return problems


def check_javascript() -> list[str]:
    if not shutil.which("node"):
        print("check_website: node not available; skipping JS syntax check")
        return []
    problems: list[str] = []
    for js_file in sorted(SITE_ROOT.rglob("*.js")):
        result = subprocess.run(
            ["node", "--check", str(js_file)],
            capture_output=True, text=True, check=False)
        if result.returncode != 0:
            problems.append(
                f"website/{js_file.relative_to(SITE_ROOT)}: {result.stderr.strip()}")
    return problems


def check_no_inline_secrets() -> list[str]:
    pattern = re.compile(r"(api[_-]?key|secret|password)\s*[:=]\s*['\"][^'\"]{8,}", re.I)
    problems: list[str] = []
    for path in SITE_ROOT.rglob("*"):
        if path.suffix.lower() not in {".html", ".js", ".css", ".json"}:
            continue
        for line_no, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                problems.append(
                    f"website/{path.relative_to(SITE_ROOT)}:{line_no}: possible embedded secret")
    return problems




#: Sideloading projects the site may not name, stored as digests so this script
#: does not repeat the names it forbids. A distribution page that lists another
#: project advertises it or implies a relationship that does not exist; attribution
#: belongs in NOTICE and LICENSE, where it is legally meaningful.
UNPUBLISHED_NAME_DIGESTS = {
    (7, "b52115ea553c55b7f70ceb81a97870163e02cb159d7d4717abb82d4e606e2465"),
    (9, "c42065a50fed272244071d15b07eb5de93f49e1d0c56f8523d390abddffeffc9"),
    (8, "bc45c35c97d24be39453d899240f3e8abffa5dde8cee537b15053e097795c6b6"),
    (8, "42478540afc8207f0ad23b91030cc1ee4beeb2a661754e10a9036d534aec19d3"),
    (8, "a4f69f05a14b45279351d25de2576a1b571f3a1af29d2b8f214335b4fbc4ee79"),
    (6, "4de870c9ef5012f23e0554e183798503cc4a28102f229959429d96a0cfe47d40"),
    (10, "0d36314668c5855e2f4ec3070dc79632425ce9fa548982b80dde5704ca548838"),
    (10, "6bb5439788a97b7741701870fcd2390701bd257f2ba039e5e548370e52ec7f14"),
    (5, "008177bebac1e9dbf2a4a03944eedbf465b1d713dbd817fd1fdedb026cc7914e"),
    (5, "5c8a214130bf11fef3409ac1a2ab0bb8225eb5cc255e8608feffc40c95048488"),
}


def retired_identifiers():
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import check_repo

    def is_unpublished(token: str) -> bool:
        lowered = token.lower()
        digest = hashlib.sha256(lowered.encode("utf-8")).hexdigest()
        if (len(lowered), digest) in UNPUBLISHED_NAME_DIGESTS:
            return True
        return check_repo.is_retired_identifier(token)

    return is_unpublished


#: Text files the rule applies to.
TEXT_SUFFIXES = {".html", ".js", ".css", ".json", ".xml", ".txt", ".svg", ".webmanifest"}


def check_no_third_party_names() -> list[str]:
    is_retired = retired_identifiers()
    problems: list[str] = []
    for path in sorted(SITE_ROOT.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in TEXT_SUFFIXES:
            continue
        if "__pycache__" in path.parts:
            continue
        relative = path.relative_to(SITE_ROOT)
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for match in re.finditer(r"[A-Za-z][A-Za-z0-9]{3,}", text):
            if not is_retired(match.group(0)):
                continue
            line = text.count("\n", 0, match.start()) + 1
            problems.append(
                f"website/{relative}:{line}: names another project "
                "(attribution belongs in NOTICE, not on the site)")
    return problems


def check_control_labels() -> list[str]:
    """Every control needs a name a screen reader can read out.

    Three ways count: a `<label>` wrapping the control, an `aria-label`, or a
    `for="…"` that points at the control's id.
    """
    problems: list[str] = []
    for page in sorted(SITE_ROOT.glob("*.html")):
        text = page.read_text(encoding="utf-8")
        labelled_by_for = set(re.findall(r'<label[^>]*\bfor="([^"]+)"', text))
        stripped = re.sub(r"<label\b[^>]*>.*?</label>", "<label></label>", text, flags=re.S)
        for match in re.finditer(r"<(input|select|textarea)\b[^>]*>", stripped):
            tag = match.group(0)
            if 'type="hidden"' in tag or "aria-label" in tag:
                continue
            identifier = re.search(r'id="([^"]+)"', tag)
            if identifier and identifier.group(1) in labelled_by_for:
                continue
            problems.append(f"website/{page.name}: unlabelled control {tag[:60]}")
    return problems


def check_styles_cover_markup() -> list[str]:
    """A class the pages use but the stylesheet never mentions is an odd-looking box."""
    # One stylesheet, one vocabulary.
    stylesheet = SITE_ROOT / "assets" / "site.css"
    if not stylesheet.exists():
        return ["assets/site.css is missing"]
    defined = set(re.findall(r"\.([A-Za-z][\w-]*)", stylesheet.read_text(encoding="utf-8")))
    problems: list[str] = []
    for page in sorted(SITE_ROOT.glob("*.html")):
        text = page.read_text(encoding="utf-8")
        used = set()
        for match in re.finditer(r'class="([^"{}]+)"', text):
            used.update(name for name in match.group(1).split())
        unknown = sorted(used - defined)
        if unknown:
            problems.append(f"website/{page.name}: no style for " + ", ".join(unknown))
    return problems


def check_manifest() -> list[str]:
    path = SITE_ROOT / "manifest.webmanifest"
    if not path.exists():
        return ["website/manifest.webmanifest is missing"]
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"website/manifest.webmanifest does not parse: {error}"]
    problems: list[str] = []
    for key in ("name", "short_name", "start_url", "display", "icons", "theme_color"):
        if key not in manifest:
            problems.append(f"manifest.webmanifest lacks '{key}'")
    if manifest.get("display") not in {"standalone", "fullscreen", "minimal-ui"}:
        problems.append("manifest.webmanifest display is not an installed-app mode")
    for icon in manifest.get("icons", []):
        source = icon.get("src")
        if not source:
            problems.append("manifest.webmanifest has an icon without a src")
            continue
        if not (SITE_ROOT / source).exists():
            problems.append(f"manifest.webmanifest icon is missing: {source}")
        if not icon.get("sizes"):
            problems.append(f"manifest.webmanifest icon has no sizes: {source}")
    start = manifest.get("start_url", "")
    if start and not (SITE_ROOT / start).exists():
        problems.append(f"manifest.webmanifest start_url does not exist: {start}")
    return problems


def check_service_worker() -> list[str]:
    path = SITE_ROOT / "sw.js"
    if not path.exists():
        return ["website/sw.js is missing"]
    text = path.read_text(encoding="utf-8")
    problems: list[str] = []
    precache = re.findall(r'^\s*"([^"]+)",?$', text.split("PRECACHE = [", 1)[-1].split("];", 1)[0],
                          re.MULTILINE)
    if not precache:
        problems.append("sw.js has no precache list")
    for name in precache:
        if not (SITE_ROOT / name).exists():
            problems.append(f"sw.js precaches a file that does not exist: {name}")
    pages = {page.name for page in SITE_ROOT.glob("*.html")} - {"404.html"}
    missing = sorted(pages - set(precache))
    if missing:
        problems.append(
            "sw.js does not precache every page (" + ", ".join(missing) + ")")
    if "skipWaiting" not in text:
        problems.append("sw.js never calls skipWaiting, so an update waits for every tab")
    return problems


def check_languages() -> list[str]:
    path = SITE_ROOT / "assets" / "i18n.json"
    if not path.exists():
        return ["website/assets/i18n.json is missing"]
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"website/assets/i18n.json does not parse: {error}"]
    problems: list[str] = []
    languages = data.get("languages")
    if not isinstance(languages, list):
        return ["assets/i18n.json has no languages array"]
    if len(languages) < 45:
        problems.append(f"assets/i18n.json lists {len(languages)} languages; the selector needs 45")
    codes = [language.get("code") for language in languages]
    if len(set(codes)) != len(codes):
        problems.append("assets/i18n.json repeats a language code")
    keys = set(data.get("keys") or [])
    for language in languages:
        code = language.get("code")
        if not code or not language.get("name") or not language.get("english"):
            problems.append(f"assets/i18n.json entry {code or '?'} is incomplete")
        if language.get("dir") not in {"ltr", "rtl"}:
            problems.append(f"assets/i18n.json entry {code} has no direction")
        unknown = set((language.get("strings") or {}).keys()) - keys
        if unknown:
            problems.append(
                f"assets/i18n.json entry {code} translates unknown key(s): "
                + ", ".join(sorted(unknown)))
    for code in ("ar", "he", "fa", "ur"):
        entry = next((item for item in languages if item.get("code") == code), None)
        if entry and entry.get("dir") != "rtl":
            problems.append(f"assets/i18n.json marks {code} as left-to-right")
    return problems


def check_bootstrap_copies() -> list[str]:
    """The served bootstrapper must be the repository's script, plus a banner."""
    problems: list[str] = []
    for name in ("install.sh", "kagiboot.py", "kagiboot.js"):
        source = REPO_ROOT / "scripts" / "bootstrap" / name
        served = SITE_ROOT / "bootstrap" / name
        if not source.exists():
            problems.append(f"scripts/bootstrap/{name} is missing")
            continue
        if not served.exists():
            problems.append(f"website/bootstrap/{name} is missing")
            continue
        body = served.read_text(encoding="utf-8")
        original = source.read_text(encoding="utf-8")
        # Every original line must survive in order; only the banner is added.
        cursor = 0
        for line in original.splitlines():
            found = body.find(line, cursor)
            if found < 0:
                problems.append(
                    f"website/bootstrap/{name} has drifted from scripts/bootstrap/{name}")
                break
            cursor = found + len(line)
    return problems


def main() -> int:
    if not SITE_ROOT.is_dir():
        print("check_website: docs/website/ is missing")
        return 1

    problems = (
        check_required_files()
        + check_build_is_current()
        + check_page_shells()
        + check_release_metadata()
        + check_links()
        + check_source_feed()
        + check_javascript()
        + check_no_inline_secrets()
        + check_no_third_party_names()
        + check_control_labels()
        + check_styles_cover_markup()
        + check_manifest()
        + check_service_worker()
        + check_languages()
        + check_bootstrap_copies()
    )
    for problem in problems:
        print(f"[site] {problem}")
    if problems:
        print(f"\ncheck_website: {len(problems)} problem(s)")
        return 1
    print("check_website: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
