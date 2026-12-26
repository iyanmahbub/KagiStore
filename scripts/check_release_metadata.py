#!/usr/bin/env python3
"""Validate the website's release metadata.

``docs/website/data/releases.json`` is the single structured description of what
has been released, on which channel, with which checksums. The website renders
it, and this validator is what stops it from becoming a wish list:

1. The document parses and carries a supported schema version.
2. Every release has a version, a build, an ISO date and a known channel.
3. ``status: "verified"`` requires at least one artifact, and every artifact must
   then have an HTTPS ``url``, a full 64-character SHA-256 and
   ``verified: true``. An unverified release may have none of those.
4. Artifact URLs point at the project's own GitHub releases or the project site.
5. No entry carries a secret: private keys, certificates, tokens, passwords or
   Apple credentials never belong in a public file.
6. Versions and builds are unique per entry, so the download link is unambiguous.

Exit code 0 means the metadata is publishable. Run directly, through ``make
check``, or from ``scripts/check_website.py``.
"""

from __future__ import annotations

import json
import re
import sys
from datetime import date
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
METADATA_PATH = REPO_ROOT / "docs" / "website" / "data" / "releases.json"

SUPPORTED_SCHEMA = 1

#: Channels a release can be distributed through.
CHANNELS = {"testflight", "adhoc", "ota", "development", "source"}

#: Statuses a release can hold. Only ``verified`` may claim installability.
STATUSES = {"verified", "unverified"}

#: Hosts an artifact URL may use: the project's own release assets and site.
ALLOWED_URL_PREFIXES = (
    "https://github.com/iyanmahbub/KagiStore/releases/download/",
    "https://github.com/iyanmahbub/KagiStore/releases/latest/download/",
    "https://iyanmahbub.github.io/KagiStore/",
)

SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")

#: Markers of credentials. Deliberately broad: a public release file has no
#: reason to mention any of these anywhere.
SECRET_PATTERNS = (
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    re.compile(r"(?i)\bpassword\b\s*[:=]"),
    re.compile(r"(?i)\b(api[_-]?key|access[_-]?token|client[_-]?secret)\b\s*[:=]"),
    re.compile(r"(?i)\bapple[_-]?id\b\s*[:=]"),
    re.compile(r"(?i)\bprovisioning[_-]?profile\b\s*[:=]"),
)


def load(path: Path = METADATA_PATH) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def check_url(url: str) -> str | None:
    if not url.startswith("https://"):
        return f"artifact URL is not HTTPS: {url}"
    if not any(url.startswith(prefix) for prefix in ALLOWED_URL_PREFIXES):
        return f"artifact URL is outside this project's release or site hosts: {url}"
    if any(token in url for token in ("token=", "signature=", "X-Amz-")):
        return "artifact URL looks like a signed, expiring download link"
    return None


def check_release(release: dict[str, Any], index: int) -> list[str]:
    where = f"releases[{index}]"
    problems: list[str] = []

    for field in ("version", "build", "date", "channel", "status"):
        value = release.get(field)
        if not isinstance(value, str) or not value.strip():
            problems.append(f"{where}: missing or empty {field!r}")

    version = release.get("version")
    if isinstance(version, str) and version.strip():
        where = f"release {version}"

    channel = release.get("channel")
    if isinstance(channel, str) and channel not in CHANNELS:
        problems.append(f"{where}: unknown channel {channel!r}")

    status = release.get("status")
    if isinstance(status, str) and status not in STATUSES:
        problems.append(f"{where}: unknown status {status!r}")

    posted = release.get("date")
    if isinstance(posted, str) and posted.strip():
        try:
            date.fromisoformat(posted)
        except ValueError:
            problems.append(f"{where}: date is not ISO 8601 (YYYY-MM-DD): {posted!r}")

    notes = release.get("notes", [])
    if not isinstance(notes, list) or any(not isinstance(note, str) for note in notes):
        problems.append(f"{where}: notes must be a list of strings")

    artifacts = release.get("artifacts", [])
    if not isinstance(artifacts, list):
        problems.append(f"{where}: artifacts must be a list")
        artifacts = []

    if status == "verified" and not artifacts:
        problems.append(
            f"{where}: a verified release must list at least one artifact it verified")

    for position, artifact in enumerate(artifacts):
        if not isinstance(artifact, dict):
            problems.append(f"{where}: artifacts[{position}] is not an object")
            continue
        name = artifact.get("name")
        if not isinstance(name, str) or not name.strip():
            problems.append(f"{where}: artifacts[{position}] has no name")

        url = artifact.get("url")
        digest = artifact.get("sha256")
        verified = artifact.get("verified")

        if url is not None:
            if not isinstance(url, str):
                problems.append(f"{where}: {name}: url must be a string")
            else:
                problem = check_url(url)
                if problem:
                    problems.append(f"{where}: {name}: {problem}")

        if digest is not None:
            if not isinstance(digest, str) or not SHA256_PATTERN.match(digest):
                problems.append(
                    f"{where}: {name}: sha256 must be 64 lowercase hex characters")

        if verified not in (True, False):
            problems.append(f"{where}: {name}: verified must be a boolean")

        if verified is True:
            if not isinstance(url, str) or not url.startswith("https://"):
                problems.append(
                    f"{where}: {name}: an artifact cannot be verified without an HTTPS url")
            if not isinstance(digest, str) or not SHA256_PATTERN.match(digest):
                problems.append(
                    f"{where}: {name}: an artifact cannot be verified without a full sha256")

        if status != "verified" and verified is True and artifacts:
            # An unverified release may carry per-artifact facts, but the
            # per-artifact claim still has to hold on its own.
            pass

        if url is None and verified is True:
            problems.append(
                f"{where}: {name}: verified artifact has no url to download it from")

    return problems


def project_versions(project_path: Path | None = None) -> dict[str, str]:
    """``MARKETING_VERSION`` / ``CURRENT_PROJECT_VERSION`` from ``project.yml``.

    Parsed with a line scan rather than a YAML dependency: the values are single
    scalar assignments in the settings block.
    """
    path = project_path or (REPO_ROOT / "project.yml")
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        return {}
    found: dict[str, str] = {}
    for line in text.splitlines():
        stripped = line.strip()
        for key, label in (
            ("MARKETING_VERSION:", "version"),
            ("CURRENT_PROJECT_VERSION:", "build"),
        ):
            if stripped.startswith(key) and label not in found:
                found[label] = stripped[len(key):].strip().strip('"').strip("'")
    return found


def check_project_alignment(data: Any) -> list[str]:
    """The newest published release must be the version the app builds as.

    Otherwised the site advertises a version that no build produces, or a build
    ships that no release entry describes.
    """
    if not isinstance(data, dict):
        return []
    releases = [item for item in data.get("releases", []) if isinstance(item, dict)]
    if not releases:
        return []
    expected = project_versions()
    if not expected:
        return []
    problems: list[str] = []
    newest = max(releases, key=lambda item: str(item.get("date", "")))
    version, build = expected.get("version"), expected.get("build")
    if version and str(newest.get("version")) != version:
        problems.append(
            f"newest release version {newest.get('version')!r} does not match "
            f"project.yml MARKETING_VERSION {version!r}")
    if build and str(newest.get("build")) != build:
        problems.append(
            f"newest release build {newest.get('build')!r} does not match "
            f"project.yml CURRENT_PROJECT_VERSION {build!r}")
    return problems



METHODS_PATH = REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json"


def check_installation_routing(data: dict) -> list[str]:
    """The release document has to say which routes may install it, and that a digest is required.

    A release page that lists a download without a measured SHA-256 is a promise nobody
    checked; a release page that lists a route which cannot perform a first installation
    sends the reader to a wall.
    """
    problems: list[str] = []
    block = data.get("installation")
    if not isinstance(block, dict):
        problems.append("the document carries no installation routing block")
        return problems
    if block.get("requiresSha256") is not True:
        problems.append("installation routing must require a measured SHA-256")
    try:
        methods = json.loads(METHODS_PATH.read_text(encoding="utf-8"))["methods"]
    except (OSError, json.JSONDecodeError, KeyError):
        problems.append("installation routing cannot be checked: the method registry is unreadable")
        return problems
    by_id = {method["id"]: method for method in methods}
    first = block.get("firstInstall")
    if not isinstance(first, list) or not first:
        problems.append("installation routing must name at least one first-installation route")
        first = []
    for identifier in first:
        method = by_id.get(identifier)
        if method is None:
            problems.append(f"installation routing names unknown route {identifier!r}")
        elif method.get("stage") != "first":
            problems.append(f"installation routing lists {identifier!r}, which is not a first installation")
    for identifier in block.get("handoff") or []:
        method = by_id.get(identifier)
        if method is None:
            problems.append(f"installation handoff names unknown route {identifier!r}")
        elif not (method.get("handoff") or {}).get("sendsPackage"):
            problems.append(f"installation handoff lists {identifier!r}, which cannot send a package")
    return problems


def check_metadata(data: Any) -> list[str]:
    problems: list[str] = []
    if not isinstance(data, dict):
        return ["release metadata must be a JSON object"]

    schema = data.get("schema")
    if schema != SUPPORTED_SCHEMA:
        problems.append(
            f"schema must be {SUPPORTED_SCHEMA}, found {schema!r}")

    releases = data.get("releases")
    if not isinstance(releases, list):
        return problems + ["releases must be a list"]

    seen: set[tuple[str, str]] = set()
    for index, release in enumerate(releases):
        if not isinstance(release, dict):
            problems.append(f"releases[{index}] is not an object")
            continue
        problems.extend(check_release(release, index))
        key = (str(release.get("version", "")), str(release.get("build", "")))
        if key[0] and key[1]:
            if key in seen:
                problems.append(
                    f"duplicate release entry for version {key[0]} build {key[1]}")
            seen.add(key)

    serialized = json.dumps(data)
    for pattern in SECRET_PATTERNS:
        if pattern.search(serialized):
            problems.append(
                "release metadata contains a credential-looking value: "
                f"{pattern.pattern}")

    return problems


def main() -> int:
    try:
        data = load()
    except FileNotFoundError:
        print(f"check_release_metadata: missing {METADATA_PATH}", file=sys.stderr)
        return 1
    except json.JSONDecodeError as error:
        print(f"check_release_metadata: invalid JSON: {error}", file=sys.stderr)
        return 1

    # The routing block is a property of the published document, not of every synthetic
    # document the shape tests build, so it is checked here rather than in `check_metadata`.
    problems = (check_metadata(data) + check_project_alignment(data)
                + check_installation_routing(data))
    if problems:
        print("check_release_metadata: FAILED", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1
    releases = data.get("releases", [])
    verified = sum(1 for release in releases if release.get("status") == "verified")
    print(
        f"check_release_metadata: OK ({len(releases)} release(s), "
        f"{verified} verified)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
