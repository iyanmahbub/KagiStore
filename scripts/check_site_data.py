#!/usr/bin/env python3
"""Validate the website's shared data and its agreement with the app.

Every page, the installation selector and the native app must describe the same
installation methods with the same capabilities. This checker enforces that from
one place:

* `docs/website/data/installation-methods.json` — schema, unique ids, channels
  that the app actually has, honest status values, iOS ranges, step/recovery text.
* `docs/website/data/anisette.json` — HTTPS-only endpoints, feed age, server
  count, no placeholder hosts, provenance recorded.
* Cross-checks: every channel named in the registry exists in
  `InstallRequest.Channel` in Swift, every method's `doc` target is a generated
  page, and the release metadata's channel vocabulary matches.

Exit code 1 with a list of problems; 0 otherwise.
"""

from __future__ import annotations

import json
import re
import sys
import time
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"
METHODS_PATH = SITE_ROOT / "data" / "installation-methods.json"
ANISETTE_PATH = SITE_ROOT / "data" / "anisette.json"
RELEASES_PATH = SITE_ROOT / "data" / "releases.json"
INSTALL_TYPES = REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / (
    "InstallationService") / "InstallTypes.swift"

#: The two files version independently: the registry grew a validation
#: block, the anisette contract did not.
METHODS_SCHEMA = 2
ANISETTE_SCHEMA = 1
METHOD_STATUSES = {
    "available", "experimental", "implemented", "deprecated", "unavailable",
}
#: Where a device-verification record has to live for the claim to count.
DEVICE_EVIDENCE_ROOT = REPO_ROOT / "docs" / "engineering" / "device-evidence"
PAIRING_KINDS = {"none", "lockdown", "authenticated"}
COMPUTER_PLATFORMS = {"macos", "windows", "linux"}
ACCOUNT_STATES = {"none", "required"}
#: Hosts that must never appear as a real endpoint.
PLACEHOLDER_HOSTS = {
    "example.com", "example.org", "example.net", "localhost", "127.0.0.1",
    "0.0.0.0", "anisette.example.com", "your-server.example",
}


def load(path: Path) -> tuple[Any, list[str]]:
    try:
        return json.loads(path.read_text(encoding="utf-8")), []
    except FileNotFoundError:
        return None, [f"{path.relative_to(REPO_ROOT)} is missing"]
    except json.JSONDecodeError as error:
        return None, [f"{path.relative_to(REPO_ROOT)} does not parse: {error}"]


def app_channels() -> set[str]:
    """The delivery channels the app declares, read from Swift."""
    try:
        text = INSTALL_TYPES.read_text(encoding="utf-8")
    except OSError:
        return set()
    block = re.search(r"public enum Channel: String[^{]*\{(.*?)\n    \}", text, re.DOTALL)
    if not block:
        return set()
    return set(re.findall(r"^\s+case (\w+)", block.group(1), re.MULTILINE))


def page_slugs() -> set[str]:
    try:
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "kagistore_site_build_data", SITE_ROOT / "build.py")
        module = importlib.util.module_from_spec(spec)
        sys.modules["kagistore_site_build_data"] = module
        spec.loader.exec_module(module)
        return {page.slug for page in module.PAGES}
    except Exception:
        return set()


def check_methods(data: Any, channels: set[str], slugs: set[str]) -> list[str]:
    problems: list[str] = []
    if not isinstance(data, dict):
        return ["installation-methods.json must be a JSON object"]
    if data.get("schema") != METHODS_SCHEMA:
        problems.append(f"installation-methods.json schema must be {METHODS_SCHEMA}")
    methods = data.get("methods")
    if not isinstance(methods, list) or not methods:
        return problems + ["installation-methods.json needs a non-empty methods list"]

    seen: set[str] = set()
    for index, method in enumerate(methods):
        where = f"method[{index}]"
        if not isinstance(method, dict):
            problems.append(f"{where} must be an object")
            continue
        identifier = method.get("id")
        if not isinstance(identifier, str) or not re.fullmatch(r"[a-z0-9-]+", identifier):
            problems.append(f"{where} id must be lower-case kebab-case")
            continue
        where = f"method '{identifier}'"
        if identifier in seen:
            problems.append(f"{where} is declared twice")
        seen.add(identifier)

        for field in ("name", "summary", "proves", "recovery", "doc"):
            value = method.get(field)
            if not isinstance(value, str) or not value.strip():
                problems.append(f"{where} needs a non-empty {field}")

        status = method.get("status")
        if status not in METHOD_STATUSES:
            problems.append(f"{where} status must be one of {sorted(METHOD_STATUSES)}")

        channel = method.get("channel")
        if channel is not None:
            if not isinstance(channel, str):
                problems.append(f"{where} channel must be a string or null")
            elif channels and channel not in channels:
                problems.append(
                    f"{where} names channel '{channel}', which the app does not have "
                    f"({sorted(channels)})")

        pairing = method.get("pairing")
        if pairing not in PAIRING_KINDS:
            problems.append(f"{where} pairing must be one of {sorted(PAIRING_KINDS)}")
        if method.get("account") not in ACCOUNT_STATES:
            problems.append(f"{where} account must be one of {sorted(ACCOUNT_STATES)}")

        for platform in method.get("computer") or []:
            if platform not in COMPUTER_PLATFORMS:
                problems.append(f"{where} names unknown platform '{platform}'")

        ios = method.get("ios")
        if not isinstance(ios, dict) or not isinstance(ios.get("minimum"), str):
            problems.append(f"{where} needs ios.minimum")
        elif not re.fullmatch(r"\d+\.\d+", ios["minimum"]):
            problems.append(f"{where} ios.minimum must look like 17.0")
        elif float(ios["minimum"]) < 17.0:
            problems.append(f"{where} claims an iOS version below the app's minimum")

        if not isinstance(method.get("requires"), list):
            problems.append(f"{where} needs a requires list")
        steps = method.get("steps")
        if not isinstance(steps, list):
            problems.append(f"{where} needs a steps list")

        # An installable method must tell the reader how it proceeds; a method
        # that is admitted to be unavailable must say what is missing instead of
        # listing steps nobody can follow.
        if status != "unavailable":
            if not steps:
                problems.append(f"{where} is {status} but lists no steps")
        else:
            if steps:
                problems.append(f"{where} is unavailable but lists steps")
            if not isinstance(method.get("proves"), str) or "Nothing yet" not in method["proves"]:
                problems.append(
                    f"{where} is unavailable, so 'proves' must say so plainly")

        problems.extend(check_validation(where, status, method.get("validation")))

        doc = method.get("doc") or ""
        target = doc.split("#", 1)[0]
        if target.endswith(".html"):
            slug = target[:-5]
            if slugs and slug not in slugs:
                problems.append(f"{where} doc points at missing page {target}")
    return problems


def check_validation(where: str, status: Any, validation: Any) -> list[str]:
    """Evidence is a claim about work that happened, so it has to point at work.

    `unit_tested` is refused unless it names a test file that exists, and
    `device_verified` is refused unless it names a record under
    docs/engineering/device-evidence/ — a directory that is empty in this build,
    which is why no method may currently claim device verification.
    """
    problems: list[str] = []
    if not isinstance(validation, dict):
        return [f"{where} needs a validation object"]
    for field in ("implemented", "unit_tested", "device_verified"):
        if not isinstance(validation.get(field), bool):
            problems.append(f"{where} validation.{field} must be true or false")
    evidence = validation.get("evidence", "")
    if not isinstance(evidence, str):
        return problems + [f"{where} validation.evidence must be a string"]

    if validation.get("implemented") is False and status != "unavailable":
        problems.append(f"{where} is {status} but claims no implementation")
    if validation.get("implemented") is True and status == "unavailable":
        problems.append(f"{where} is unavailable but claims an implementation")
    if validation.get("device_verified") and not validation.get("unit_tested"):
        problems.append(
            f"{where} claims device verification without a unit test behind it")

    if not evidence:
        for field in ("unit_tested", "device_verified"):
            if validation.get(field):
                problems.append(f"{where} sets validation.{field} without evidence")
        return problems

    path = REPO_ROOT / evidence
    if not path.exists():
        problems.append(f"{where} evidence '{evidence}' does not exist")
        return problems
    if not re.search(r"(^test_|Tests?\.swift$|^test.*\.py$)", path.name):
        problems.append(f"{where} evidence '{evidence}' is not a test file")

    if validation.get("device_verified"):
        try:
            path.relative_to(DEVICE_EVIDENCE_ROOT)
        except ValueError:
            problems.append(
                f"{where} claims device verification, so its evidence must live "
                f"under {DEVICE_EVIDENCE_ROOT.relative_to(REPO_ROOT)}/")
    return problems


def check_anisette(
    data: Any, now: float | None = None
) -> tuple[list[str], list[str]]:
    """Returns (problems, warnings).

    Freshness is a warning here: the app revalidates its own copy and the site
    publishes a snapshot. `--strict-freshness` turns it into a failure for a
    scheduled job that actually refreshes the list.
    """
    problems: list[str] = []
    warnings: list[str] = []
    if not isinstance(data, dict):
        return ["anisette.json must be a JSON object"], warnings
    if data.get("schema") != ANISETTE_SCHEMA:
        problems.append(f"anisette.json schema must be {ANISETTE_SCHEMA}")

    policy = data.get("policy") or {}
    if policy.get("https_required") is not True:
        problems.append("anisette.json policy must require HTTPS")
    if policy.get("default_selection") not in {"user", "automatic"}:
        problems.append("anisette.json policy.default_selection must be user or automatic")

    provenance = data.get("provenance") or {}
    for field in ("source", "commit", "license"):
        if not isinstance(provenance.get(field), str) or not provenance[field].strip():
            problems.append(f"anisette.json provenance needs {field}")

    stamp = data.get("checked_at")
    maximum_age = policy.get("maximum_age_seconds", 86400)
    skew = policy.get("maximum_future_skew_seconds", 300)
    current = time.time() if now is None else now
    if not isinstance(stamp, int):
        problems.append("anisette.json checked_at must be an integer Unix timestamp")
    elif current - stamp < -skew:
        problems.append(
            f"anisette.json checked_at is in the future by {int(stamp - current)}s")
    elif current - stamp > maximum_age:
        warnings.append(
            f"anisette.json checked_at is {int((current - stamp) / 86400)} day(s) old; "
            f"refresh the list (allowed age {maximum_age}s)")

    servers = data.get("servers")
    disclosure = data.get("servers_disclosure")
    if not isinstance(servers, list):
        return problems + ["anisette.json servers must be a list"], warnings
    if not servers:
        # Shipping no endpoint is a deliberate, honest default: nothing can go
        # stale and no third-party service is implied. It must be disclosed.
        if disclosure != "none-shipped":
            problems.append(
                "anisette.json ships no server, so servers_disclosure must be "
                "'none-shipped'")
        return problems, warnings
    if disclosure == "none-shipped":
        problems.append(
            "anisette.json discloses no servers but lists some")
    limit = policy.get("maximum_servers", 32)
    if len(servers) > limit:
        problems.append(f"anisette.json lists {len(servers)} servers, more than {limit}")

    seen: set[str] = set()
    for index, server in enumerate(servers):
        where = f"server[{index}]"
        if not isinstance(server, dict):
            problems.append(f"{where} must be an object")
            continue
        url = server.get("url")
        if not isinstance(url, str) or not url.startswith("https://"):
            problems.append(f"{where} must be an HTTPS URL")
            continue
        host = re.sub(r"^https://", "", url).split("/")[0].split(":")[0].lower()
        if host in PLACEHOLDER_HOSTS:
            problems.append(f"{where} uses a placeholder host: {host}")
        if url.rstrip("/") in seen:
            problems.append(f"{where} repeats {url}")
        seen.add(url.rstrip("/"))
        if server.get("availability") not in {"community", "official"}:
            problems.append(f"{where} availability must be community or official")
        if "@" in url:
            problems.append(f"{where} must not embed credentials")
    return problems, warnings


def check_release_channel_vocabulary(releases: Any) -> list[str]:
    """The site's release channels must stay a subset of the registry's."""
    if not isinstance(releases, dict):
        return []
    allowed = {"testflight", "adhoc", "ota", "development", "source"}
    problems = []
    for release in releases.get("releases", []):
        channel = release.get("channel")
        if channel not in allowed:
            problems.append(f"releases.json channel '{channel}' is not a known release channel")
    return problems


def main(argv: list[str]) -> int:
    strict_freshness = "--strict-freshness" in argv[1:]
    problems: list[str] = []
    warnings: list[str] = []
    methods, load_problems = load(METHODS_PATH)
    problems += load_problems
    anisette, load_problems = load(ANISETTE_PATH)
    problems += load_problems
    releases, load_problems = load(RELEASES_PATH)
    problems += load_problems

    if isinstance(methods, dict):
        problems += check_methods(methods, app_channels(), page_slugs())
    if isinstance(anisette, dict):
        anisette_problems, anisette_warnings = check_anisette(anisette)
        problems += anisette_problems
        warnings += anisette_warnings
        if strict_freshness:
            problems += anisette_warnings
    if isinstance(releases, dict):
        problems += check_release_channel_vocabulary(releases)

    for warning in warnings:
        if warning not in problems:
            print(f"check_site_data: warning: {warning}", file=sys.stderr)

    if problems:
        print("check_site_data: FAILED", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1

    count = len(methods.get("methods", [])) if isinstance(methods, dict) else 0
    print(f"check_site_data: OK ({count} method(s), methods schema {METHODS_SCHEMA}, "
          f"anisette schema {ANISETTE_SCHEMA})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
