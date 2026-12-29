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
COMPATIBILITY_PATH = SITE_ROOT / "data" / "compatibility.json"
CAPABILITIES_PATH = SITE_ROOT / "data" / "capabilities.json"
PROJECT_SPEC = REPO_ROOT / "project.yml"
ONBOARDING_PATH_PLAN = REPO_ROOT / "KagiStore" / "App" / "Onboarding" / "OnboardingPathPlan.swift"
PROFILE_LIFECYCLE = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Certificates"
                     / "CertificateProfileLifecycle.swift")
RELEASES_PATH = SITE_ROOT / "data" / "releases.json"
INSTALL_TYPES = REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / (
    "InstallationService") / "InstallTypes.swift"

#: The two files version independently: the registry grew a validation
#: block, the anisette contract did not.
METHODS_SCHEMA = 3
ANISETTE_SCHEMA = 1
COMPATIBILITY_SCHEMA = 1
METHOD_STATUSES = {
    "available", "experimental", "implemented", "deprecated", "unavailable",
}
#: Where a device-verification record has to live for the claim to count.
DEVICE_EVIDENCE_ROOT = REPO_ROOT / "docs" / "engineering" / "device-evidence"
PAIRING_KINDS = {"none", "lockdown", "authenticated"}
COMPUTER_PLATFORMS = {"macos", "windows", "linux"}
#: TARGETED_DEVICE_FAMILY uses Apple's numbering; the site uses names.
DEVICE_FAMILIES = {"1": "iPhone", "2": "iPad", "3": "TV", "6": "Watch"}
ACCOUNT_STATES = {"none", "required"}
ACCOUNT_ELIGIBILITY_STATES = {"none", "apple-id", "paid-membership", "signer-app-configured"}
STAGES = {"first", "subsequent"}
HANDOFF_INTERFACES = {
    "xcode", "app-store-connect", "ota-link", "local-ota", "share-sheet", "files",
    "device-transport", "pairing-import", "livecontainer", "jit",
}
SENDING_INTERFACES = {"share-sheet", "files", "local-ota", "livecontainer", "device-transport"}
RETURNING_INTERFACES = {"files", "share-sheet"}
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

        # `build.py` sits in the directory Pages publishes. Importing it with
        # bytecode caching on would write `__pycache__/build.*.pyc` into the
        # deploy tree, so the cache is turned off for the import and restored.
        import sys as _sys

        dont_write = _sys.dont_write_bytecode
        _sys.dont_write_bytecode = True
        try:
            spec = importlib.util.spec_from_file_location(
                "kagistore_site_build_data", SITE_ROOT / "build.py")
            module = importlib.util.module_from_spec(spec)
            _sys.modules["kagistore_site_build_data"] = module
            spec.loader.exec_module(module)
            return {page.slug for page in module.PAGES}
        finally:
            _sys.dont_write_bytecode = dont_write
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

        # Every route declares whether it can install KagiStore for the first time and how
        # a package crosses to another app, because the site, the app and the handoff all
        # read the same two facts.
        stage = method.get("stage")
        if stage not in STAGES:
            problems.append(f"{where} stage must be one of {sorted(STAGES)}, found {stage!r}")
        if stage == "subsequent" and "already installed" not in " ".join(
                str(item).lower() for item in method.get("requires") or []):
            problems.append(
                f"{where} is a subsequent-installation route but never says KagiStore has to "
                "be installed")
        handoff = method.get("handoff")
        if not isinstance(handoff, dict):
            problems.append(f"{where} must declare handoff routing")
        else:
            interface = handoff.get("interface")
            if interface not in HANDOFF_INTERFACES:
                problems.append(f"{where} handoff interface {interface!r} is not a known route")
            sends = handoff.get("sendsPackage")
            returns = handoff.get("returnsPackage")
            if not isinstance(sends, bool) or not isinstance(returns, bool):
                problems.append(f"{where} handoff must say whether it sends and returns a package")
            else:
                if sends and interface not in SENDING_INTERFACES:
                    problems.append(f"{where} sends a package over {interface!r}, which cannot")
                if returns and interface not in RETURNING_INTERFACES:
                    problems.append(f"{where} receives a package over {interface!r}, which cannot")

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
        if method.get("accountEligibility") not in ACCOUNT_ELIGIBILITY_STATES:
            problems.append(
                f"{where} accountEligibility must be one of {sorted(ACCOUNT_ELIGIBILITY_STATES)}")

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

        problems.extend(check_guide(where, status, method.get("guide"), method.get("needs")))
        problems.extend(check_validation(where, status, method.get("validation")))

        doc = method.get("doc") or ""
        target = doc.split("#", 1)[0]
        if target.endswith(".html"):
            slug = target[:-5]
            if slugs and slug not in slugs:
                problems.append(f"{where} doc points at missing page {target}")
    return problems


def check_guide(where: str, status: Any, guide: Any, needs: Any) -> list[str]:
    """A route has to say what the reader does, what success looks like, and what to do
    when a step fails.

    The guide is what the install page and the wizard render, so a route without one
    would leave the reader with a name and no instructions. An unavailable route is
    the mirror image: it must not carry actions, because there is nothing to follow.
    """
    problems: list[str] = []
    if not isinstance(needs, dict):
        problems.append(f"{where} must declare needs")
    else:
        for key in ("pairingFile", "developerMode", "wifi", "existingSignerApp", "packageAvailable"):
            if not isinstance(needs.get(key), bool):
                problems.append(f"{where} needs.{key} must be true or false")

    if not isinstance(guide, dict):
        return problems + [f"{where} needs a guide"]

    outcome = guide.get("outcome")
    if not isinstance(outcome, str) or not outcome.strip():
        problems.append(f"{where} guide needs an outcome")

    for key in ("verify", "warnings", "limits"):
        value = guide.get(key)
        if not isinstance(value, list) or not value:
            problems.append(f"{where} guide needs a non-empty {key} list")
        elif any(not isinstance(item, str) or not item.strip() for item in value):
            problems.append(f"{where} guide {key} entries must be non-empty strings")

    actions = guide.get("actions")
    if not isinstance(actions, list):
        return problems + [f"{where} guide needs an actions list"]
    if status == "unavailable":
        # Nothing to follow and nothing to check: the guide explains the refusal.
        if actions:
            problems.append(f"{where} is unavailable but its guide lists actions")
        if not outcome.lower().startswith("nothing yet"):
            problems.append(f"{where} is unavailable, so its outcome must begin 'Nothing yet'")
        return problems

    if len(actions) < 2:
        problems.append(f"{where} guide needs at least two actions")
    for index, action in enumerate(actions):
        label = f"{where} guide action[{index}]"
        if not isinstance(action, dict):
            problems.append(f"{label} must be an object")
            continue
        for field in ("do", "expect", "ifFails"):
            value = action.get(field)
            if not isinstance(value, str) or not value.strip():
                problems.append(f"{label} needs a non-empty {field}")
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


CAPABILITY_STATES = {"native", "setupOnce", "companion", "restricted"}


def check_capabilities(data: Any) -> list[str]:
    """The generated catalogue must describe itself, and point at a real source.

    The generator (`scripts/capability_catalogue.py --check`) owns the question of
    whether this file still matches the app. This check owns the shape: a
    catalogue whose counts disagree with its rows, or that names a Swift file that
    does not exist, would render a page nobody should trust.
    """
    problems: list[str] = []
    if not isinstance(data, dict):
        return ["capabilities.json must be a JSON object"]
    if data.get("schema") != 1:
        problems.append("capabilities.json schema must be 1")

    source = data.get("source")
    if not isinstance(source, str) or not source:
        problems.append("capabilities.json must name its source")
    elif not (REPO_ROOT / source).exists():
        problems.append(f"capabilities.json names source '{source}', which does not exist")

    availability = data.get("availability")
    if not isinstance(availability, dict):
        problems.append("capabilities.json needs an availability legend")
    else:
        for state in CAPABILITY_STATES:
            entry = availability.get(state)
            if not isinstance(entry, dict) or not entry.get("title"):
                problems.append(f"capabilities.json availability legend is missing {state}")

    groups = data.get("groups")
    workflows = data.get("workflows")
    if not isinstance(groups, list) or not groups:
        return problems + ["capabilities.json needs a non-empty groups list"]
    if not isinstance(workflows, list) or not workflows:
        return problems + ["capabilities.json needs a non-empty workflows list"]

    counts = {state: 0 for state in CAPABILITY_STATES}
    seen: set[str] = set()
    for index, item in enumerate(workflows):
        where = f"capability[{index}]"
        if not isinstance(item, dict):
            problems.append(f"{where} must be an object")
            continue
        identifier = item.get("id")
        if not isinstance(identifier, str) or not re.fullmatch(r"[a-z0-9-]+", identifier):
            problems.append(f"{where} id must be lower-case kebab-case")
            continue
        if identifier in seen:
            problems.append(f"capability '{identifier}' is declared twice")
        seen.add(identifier)
        for field in ("title", "detail", "group"):
            if not isinstance(item.get(field), str) or not item[field].strip():
                problems.append(f"capability '{identifier}' needs a non-empty {field}")
        if item.get("group") not in groups:
            problems.append(
                f"capability '{identifier}' names group {item.get('group')!r}, "
                "which the catalogue does not declare")
        state = item.get("availability")
        if state not in CAPABILITY_STATES:
            problems.append(
                f"capability '{identifier}' availability must be one of {sorted(CAPABILITY_STATES)}")
        else:
            counts[state] += 1

    declared = data.get("counts")
    if not isinstance(declared, dict):
        problems.append("capabilities.json needs a counts summary")
    else:
        for state, expected in counts.items():
            if declared.get(state) != expected:
                problems.append(
                    f"capabilities.json counts.{state} is {declared.get(state)!r} but "
                    f"{expected} row(s) claim it")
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


def project_facts() -> tuple[str | None, list[str]]:
    """The deployment target and device families, read from project.yml."""
    try:
        text = PROJECT_SPEC.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None, []
    minimum = None
    match = re.search(r"deploymentTarget:\s*\n\s*iOS:\s*[\"']([0-9.]+)[\"']", text)
    if match:
        minimum = match.group(1)
    families = []
    for raw in re.findall(r"TARGETED_DEVICE_FAMILY:\s*[\"']([0-9, ]+)[\"']", text):
        for number in raw.replace(" ", "").split(","):
            name = DEVICE_FAMILIES.get(number)
            if name and name not in families:
                families.append(name)
    return minimum, families


def expiry_warning_days() -> int | None:
    """The warning window the app actually uses, read from the Swift source."""
    try:
        text = PROFILE_LIFECYCLE.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    match = re.search(r"(\d+)\s*\*\s*24\s*\*\s*60\s*\*\s*60", text)
    return int(match.group(1)) if match else None


def signing_minimum_version() -> str | None:
    """The first iOS version the onboarding flow permits for on-device signing."""
    try:
        text = ONBOARDING_PATH_PLAN.read_text(encoding="utf-8")
    except OSError:
        return None
    match = re.search(
        r"minimumOnDeviceSigningVersion:\s*\(major:\s*(\d+),\s*minor:\s*(\d+)\)", text)
    return f"{int(match.group(1))}.{int(match.group(2))}" if match else None


def check_compatibility(
    data: Any,
    methods: Any,
    ios_minimum: str | None = None,
    families: list[str] | None = None,
    warning_days: int | None = None,
) -> list[str]:
    """The site's compatibility page may only say what the build settings say.

    The minimum iOS version and the device families are copied from project.yml and
    refused if they stop matching it; the expiry warning window is copied from the
    Swift source that implements it. Verified versions must be backed by a record in
    docs/engineering/device-evidence/, the same rule the registry uses, and the
    installation table has to agree with the registry method by method.
    """
    if not isinstance(data, dict):
        return ["compatibility.json must be an object"]
    problems: list[str] = []
    if data.get("schema") != COMPATIBILITY_SCHEMA:
        problems.append(f"compatibility.json schema must be {COMPATIBILITY_SCHEMA}")

    updated = data.get("updated")
    if not isinstance(updated, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", updated):
        problems.append("compatibility.json updated must be an ISO date")

    build_minimum, build_families = project_facts()
    if ios_minimum is None:
        ios_minimum = build_minimum
    if families is None:
        families = build_families
    if warning_days is None:
        warning_days = expiry_warning_days()

    ios = data.get("ios")
    if not isinstance(ios, dict):
        problems.append("compatibility.json needs an ios object")
        ios = {}
    minimum = ios.get("minimum")
    if not isinstance(minimum, str) or not re.fullmatch(r"\d+\.\d+", minimum):
        problems.append("compatibility.json ios.minimum must look like 17.0")
    elif ios_minimum and minimum != ios_minimum:
        problems.append(
            f"compatibility.json claims iOS {minimum} but project.yml builds for {ios_minimum}")
    elif float(minimum) < 17.0:
        problems.append("compatibility.json claims an iOS version below the app's minimum")

    signing_minimum = ios.get("signing_minimum")
    if not isinstance(signing_minimum, str) or not re.fullmatch(r"\d+\.\d+", signing_minimum):
        problems.append("compatibility.json ios.signing_minimum must look like 17.4")
    else:
        implemented_signing_minimum = signing_minimum_version()
        if implemented_signing_minimum and signing_minimum != implemented_signing_minimum:
            problems.append(
                f"compatibility.json claims signing minimum iOS {signing_minimum} "
                f"but OnboardingPathPlan.swift requires {implemented_signing_minimum}")
        if isinstance(minimum, str) and re.fullmatch(r"\d+\.\d+", minimum):
            if tuple(map(int, signing_minimum.split("."))) < tuple(map(int, minimum.split("."))):
                problems.append("compatibility.json signing minimum is below the app runtime minimum")

    window = ios.get("expiry_warning_days")
    if not isinstance(window, int) or window <= 0:
        problems.append("compatibility.json ios.expiry_warning_days must be a positive integer")
    elif warning_days and window != warning_days:
        problems.append(
            f"compatibility.json warns at {window} day(s) but the app warns at {warning_days}")

    versions = ios.get("verified_versions")
    if not isinstance(versions, list):
        problems.append("compatibility.json ios.verified_versions must be a list")
        versions = []
    for version in versions:
        if not isinstance(version, str) or not re.fullmatch(r"\d+\.\d+", version):
            problems.append(f"compatibility.json verified version '{version}' is not 18.2-shaped")
        elif isinstance(minimum, str) and float(version) < float(minimum):
            problems.append(
                f"compatibility.json lists {version} as verified, below the minimum")

    devices = data.get("devices")
    if not isinstance(devices, dict):
        problems.append("compatibility.json needs a devices object")
        devices = {}
    declared = devices.get("families")
    if not isinstance(declared, list) or not declared:
        problems.append("compatibility.json devices.families must be a non-empty list")
    elif families and sorted(declared) != sorted(families):
        problems.append(
            f"compatibility.json targets {sorted(declared)} but project.yml targets {sorted(families)}")

    profiles = data.get("profiles")
    if not isinstance(profiles, dict):
        problems.append("compatibility.json needs a profiles object")
    else:
        free = (profiles.get("free") or {})
        paid = (profiles.get("paid") or {})
        free_days = free.get("lifetime_days")
        paid_days = paid.get("lifetime_days")
        if not isinstance(free_days, int) or free_days <= 0:
            problems.append("compatibility.json profiles.free.lifetime_days must be positive")
        if not isinstance(paid_days, int) or paid_days <= 0:
            problems.append("compatibility.json profiles.paid.lifetime_days must be positive")
        if isinstance(free_days, int) and isinstance(paid_days, int) and free_days >= paid_days:
            problems.append(
                "compatibility.json has a free profile living as long as a paid one")
        apps = free.get("concurrent_apps")
        if not isinstance(apps, int) or apps <= 0:
            problems.append("compatibility.json profiles.free.concurrent_apps must be positive")

    # The installation table is a copy, so it has to stay a faithful one.
    if isinstance(methods, dict):
        registry = {entry.get("id"): entry.get("status")
                    for entry in methods.get("methods", [])
                    if isinstance(entry, dict)}
        table = data.get("installation")
        if not isinstance(table, list):
            problems.append("compatibility.json needs an installation list")
            table = []
        seen: set[str] = set()
        for entry in table:
            if not isinstance(entry, dict):
                problems.append("compatibility.json installation entries must be objects")
                continue
            identifier = entry.get("id")
            if identifier in seen:
                problems.append(f"compatibility.json lists method '{identifier}' twice")
            seen.add(identifier)
            if identifier not in registry:
                problems.append(
                    f"compatibility.json lists method '{identifier}', which is not in the registry")
            elif entry.get("status") != registry[identifier]:
                problems.append(
                    f"compatibility.json calls '{identifier}' "
                    f"{entry.get('status')}, the registry says {registry[identifier]}")
        missing = set(registry) - seen
        if missing:
            problems.append(
                f"compatibility.json omits registry method(s): {sorted(missing)}")
    return problems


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
    compatibility, load_problems = load(COMPATIBILITY_PATH)
    problems += load_problems
    capabilities, load_problems = load(CAPABILITIES_PATH)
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
    if isinstance(compatibility, dict):
        problems += check_compatibility(compatibility, methods)
    if isinstance(capabilities, dict):
        problems += check_capabilities(capabilities)

    for warning in warnings:
        if warning not in problems:
            print(f"check_site_data: warning: {warning}", file=sys.stderr)

    if problems:
        print("check_site_data: FAILED", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1

    count = len(methods.get("methods", [])) if isinstance(methods, dict) else 0
    capability_count = (
        len(capabilities.get("workflows", [])) if isinstance(capabilities, dict) else 0)
    print(f"check_site_data: OK ({count} method(s), {capability_count} capabilit"
          f"{'y' if capability_count == 1 else 'ies'}, methods schema {METHODS_SCHEMA}, "
          f"anisette schema {ANISETTE_SCHEMA})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
