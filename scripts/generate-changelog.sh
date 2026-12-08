#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
python3 - "$ROOT" <<'PY'
import hashlib
import os
import re
import subprocess
import sys
import unicodedata
import zipfile
from pathlib import Path
from urllib.parse import quote
import plistlib

root = Path(sys.argv[1])
repo = os.environ.get("GITHUB_REPOSITORY", "")
if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
    remote = subprocess.run(
        ["git", "config", "--get", "remote.origin.url"],
        check=False,
        capture_output=True,
        text=True,
    ).stdout.strip()
    match = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", remote)
    repo = match.group(1) if match else "KagiStore/KagiStore"

ref = os.environ.get("GITHUB_REF_NAME", "") or subprocess.run(
    ["git", "rev-parse", "--abbrev-ref", "HEAD"], check=True, capture_output=True, text=True
).stdout.strip()
sha = os.environ.get("GITHUB_SHA", "HEAD")
channel = os.environ.get("RELEASE_MODE", "stable").lower()
version_override = os.environ.get("RELEASE_VERSION", "").strip()
asset_value = os.environ.get("RELEASE_ASSET_PATH", "") or os.environ.get("RELEASE_ASSET", "")
asset_path = Path(asset_value) if asset_value else None
if asset_path and not asset_path.is_absolute():
    asset_path = root / asset_path
if asset_path is None or not asset_path.is_file():
    candidates = sorted((root / "build").glob("*.ipa"))
    if not candidates:
        raise SystemExit("No packaged IPA was found for release-note metadata.")
    asset_path = candidates[-1]

if not re.fullmatch(r"[A-Za-z0-9_.-]+", ref):
    raise SystemExit("Release ref contains unsupported characters.")
if channel not in {"stable", "beta", "rc", "nightly", "dev"}:
    raise SystemExit("RELEASE_MODE must be stable, beta, rc, nightly, or dev.")

with zipfile.ZipFile(asset_path) as archive:
    info_name = next((name for name in archive.namelist() if name.endswith(".app/Info.plist") and name.count("/") == 2), None)
    if info_name is None:
        info_name = next((name for name in archive.namelist() if name.endswith(".app/Info.plist")), None)
    if info_name is None:
        raise SystemExit("The packaged IPA does not contain an application Info.plist.")
    info = plistlib.loads(archive.read(info_name))

app_version = str(info.get("CFBundleShortVersionString", ""))
version = version_override or app_version
build_number = str(info.get("CFBundleVersion", ""))
bundle_id = str(info.get("CFBundleIdentifier", ""))
display_name = str(info.get("CFBundleDisplayName", "KagiStore"))
minimum_os = str(info.get("MinimumOSVersion", "17.0"))
if not app_version or not version or not build_number or not bundle_id:
    raise SystemExit("The IPA metadata is missing its version, build number, or bundle identifier.")

hasher = hashlib.sha256()
with asset_path.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        hasher.update(chunk)
digest = hasher.hexdigest()
size = asset_path.stat().st_size
architecture = os.environ.get("RELEASE_ARCHITECTURE", "arm64")

def clean_text(value):
    cleaned = []
    for char in value:
        codepoint = ord(char)
        category = unicodedata.category(char)
        if category in {"So", "Sk", "Cf"} or codepoint in {0xFE0E, 0xFE0F, 0x20E3}:
            continue
        if category.startswith("C") and char not in "\t ":
            continue
        cleaned.append(char)
    return re.sub(r"\s+", " ", "".join(cleaned)).strip()

query_ref = sha
if os.environ.get("GITHUB_REF_TYPE") == "tag":
    parent = subprocess.run(
        ["git", "rev-parse", "--verify", f"{ref}^"], check=False, capture_output=True, text=True
    )
    if parent.returncode == 0:
        query_ref = f"{ref}^"
previous_tag = os.environ.get("RELEASE_BASE_TAG", "").strip()
if not previous_tag:
    described = subprocess.run(
        ["git", "describe", "--tags", "--abbrev=0", query_ref],
        check=False,
        capture_output=True,
        text=True,
    )
    previous_tag = described.stdout.strip() if described.returncode == 0 else ""
if previous_tag:
    revision_range = f"{previous_tag}..{sha}"
    log_args = ["git", "log", "--no-merges", "--format=%H%x09%s", revision_range]
else:
    log_args = ["git", "log", "--no-merges", "-30", "--format=%H%x09%s", sha]
log = subprocess.run(log_args, check=False, capture_output=True, text=True)
if log.returncode != 0:
    log_args = ["git", "log", "--no-merges", "-30", "--format=%H%x09%s", "HEAD"]
    log = subprocess.run(log_args, check=True, capture_output=True, text=True)

sections = {"What's New": [], "Improvements": [], "Bug Fixes": []}
pattern = re.compile(r"^([a-z][a-z0-9_-]*)(?:\([^)]*\))?(!)?:\s*(.*)$", re.IGNORECASE)
for line in log.stdout.splitlines():
    commit, separator, subject = line.partition("\t")
    if not separator or not subject.strip():
        continue
    match = pattern.match(subject.strip())
    if match:
        kind = match.group(1).lower()
        title = match.group(3)
    else:
        kind = ""
        title = subject
    title = clean_text(title)
    if not title:
        continue
    if kind in {"feat", "feature"}:
        heading = "What's New"
    elif kind in {"fix", "bugfix"}:
        heading = "Bug Fixes"
    else:
        heading = "Improvements"
    url = f"https://github.com/{repo}/commit/{commit}"
    sections[heading].append(f"- [{title}]({url})")

image_ref = quote(os.environ.get("GITHUB_SHA", ref), safe="")
raw_base = f"https://raw.githubusercontent.com/{repo}/{image_ref}/docs/assets"
channel_label = {"stable": "Stable", "beta": "Beta", "rc": "Release Candidate", "nightly": "Nightly", "dev": "Development"}[channel]
release_date = subprocess.run(
    ["date", "-u", "+%Y-%m-%d %H:%M UTC"], check=True, capture_output=True, text=True
).stdout.strip()

lines = [
    f"![{clean_text(display_name)} logo]({raw_base}/repo-icon.png)",
    "",
    f"![{clean_text(display_name)} release banner]({raw_base}/banner.png)",
    "",
    f"# {clean_text(display_name)} Release Notes",
    "",
    f"> {channel_label} · Version {version} · Tag `{clean_text(ref)}` · Published {release_date}",
    "",
]
for heading, items in sections.items():
    lines.extend([f"## {heading}", ""])
    lines.extend(items or ["- No changes were recorded in this section."])
    lines.append("")
lines.extend([
    "## Known Issues",
    "",
    "No release-specific issues were listed.",
    "",
    "## Package Information",
    "",
    "| Property | Value |",
    "|---|---|",
    f"| Package | `{asset_path.name}` |",
    f"| App version | `{version}` |",
    f"| Build | `{build_number}` |",
    f"| Channel | `{channel_label}` |",
    f"| Bundle identifier | `{bundle_id}` |",
    f"| Minimum iOS | `{minimum_os}` |",
    f"| Architecture | `{architecture}` |",
    f"| Package size | `{size:,} bytes` |",
    "",
    "## SHA-256 Verification",
    "",
    "Verify the downloaded package against this SHA-256 value before installation.",
    "",
    f"`{digest}`",
    "",
])
notes = root / "build/RELEASE_NOTES.md"
notes.parent.mkdir(parents=True, exist_ok=True)
notes.write_text("\n".join(lines), encoding="utf-8")
print(f"Generated emoji-free release notes at {notes} for {asset_path.name} ({digest}).")
PY
