#!/bin/bash
set -euo pipefail
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"
: "${GITHUB_REPOSITORY_OWNER:?GITHUB_REPOSITORY_OWNER must be set}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" "$GITHUB_REPOSITORY" "$GITHUB_REPOSITORY_OWNER" \
  "${GITHUB_REF_NAME:-}" "${RELEASE_ASSET:-}" "${RELEASE_ASSET_PATH:-}" \
  "${RELEASE_MODE:-stable}" "${RELEASE_VERSION:-}" \
  "${CHECKSUMS_BASE_FILES:-${CHECKSUMS_BASE_FILE:-}}" \
  "${SHA256SUMS_PATH:-build/SHA256SUMS.txt}" "${SITE_BASE_URL:-}" <<'PY'
import datetime
import hashlib
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import quote, urlsplit

(root_arg, repository, owner, ref, asset, asset_path, mode,
 version_override, checksums_base_files, sums_path, site_base_url) = sys.argv[1:]
root = Path(root_arg)
if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
    raise SystemExit("GITHUB_REPOSITORY must be an owner/repository pair.")
if repository.split("/", 1)[0].casefold() != owner.casefold():
    raise SystemExit("GITHUB_REPOSITORY_OWNER does not match GITHUB_REPOSITORY.")
if mode not in {"stable", "nightly"}:
    raise SystemExit("RELEASE_MODE must be 'stable' or 'nightly'.")


def rooted_path(value):
    path = Path(value)
    return path if path.is_absolute() else root / path


def xcconfig_value(path, key):
    prefix = f"{key} ="
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip().startswith(prefix):
            return line.split("=", 1)[1].strip().strip('"')
    return ""


brand_file = root / "config/Brand.xcconfig"
brand_name = xcconfig_value(brand_file, "APP_DISPLAY_NAME") or "KagiStore"
bundle_id = xcconfig_value(brand_file, "BASE_BUNDLE_ID") or "com.kagistore.app"
tag = ref or "latest"
version = version_override or ref.lstrip("v") or "1.0.0"
site_base_url = site_base_url or f"https://{owner}.github.io/{repository.split('/', 1)[1]}/"
site_parts = urlsplit(site_base_url)
if (
    site_parts.scheme != "https"
    or not site_parts.hostname
    or site_parts.username is not None
    or site_parts.password is not None
    or site_parts.query
    or site_parts.fragment
):
    raise SystemExit("SITE_BASE_URL must be an HTTPS URL without userinfo, query, or fragment.")
site_base_url = site_base_url.rstrip("/") + "/"
asset_name = asset or f"KagiStore-{ref}.ipa"
if (
    Path(asset_name).name != asset_name
    or "/" in asset_name
    or "\\" in asset_name
    or not asset_name.lower().endswith(".ipa")
):
    raise SystemExit("RELEASE_ASSET must be a basename ending in .ipa.")
asset_file = rooted_path(asset_path) if asset_path else root / "build" / asset_name
if not asset_file.is_file():
    raise SystemExit(f"Release IPA not found: {asset_file}")

hasher = hashlib.sha256()
with asset_file.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        hasher.update(chunk)
sha256 = hasher.hexdigest()
size = asset_file.stat().st_size
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
asset_url = (
    f"https://github.com/{repository}/releases/download/"
    f"{quote(tag, safe='')}/{quote(asset_name, safe='')}"
)
release_record = {
    "tag": tag,
    "version": version,
    "name": asset_name,
    "downloadURL": asset_url,
    "sha256": sha256,
    "size": size,
    "updatedAt": now,
    "channel": mode,
}

site = root / "docs/website"
checksums_path = site / "checksums.json"
records = []
base_paths = checksums_base_files.split(os.pathsep) if checksums_base_files else [str(checksums_path)]
for base_value in base_paths:
    if not base_value:
        continue
    try:
        previous = json.loads(rooted_path(base_value).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        continue
    previous_records = previous.get("releases", []) if isinstance(previous, dict) else []
    if isinstance(previous_records, list):
        records.extend(item for item in previous_records if isinstance(item, dict))

current_key = (tag, asset_name)
unique_records = {}
for item in records:
    key = (item.get("tag"), item.get("name"))
    if key == current_key or not all(isinstance(value, str) and value for value in key):
        continue
    previous_item = unique_records.get(key)
    if previous_item is None or str(item.get("updatedAt", "")) > str(previous_item.get("updatedAt", "")):
        unique_records[key] = item
unique_records[current_key] = release_record
records = sorted(
    unique_records.values(),
    key=lambda item: str(item.get("updatedAt", "")),
    reverse=True,
)[:30]
checksums = {
    "schemaVersion": 1,
    "repository": repository,
    "updatedAt": now,
    "releases": records,
}

feed_versions = [
    {
        "version": record["version"],
        "date": record["updatedAt"],
        "downloadURL": record["downloadURL"],
        "sha256": record["sha256"],
        "size": record["size"],
        "channel": record["channel"],
    }
    for record in records
]
feed = {
    "name": f"{brand_name} Source",
    "identifier": repository.replace("/", "."),
    "sourceURL": f"{site_base_url}app-repo.json",
    "repositoryURL": f"https://github.com/{repository}",
    "updatedAt": now,
    "apps": [{
        "name": brand_name,
        "bundleIdentifier": bundle_id,
        "developerName": owner,
        "subtitle": "A private iOS storefront and signing toolkit.",
        "localizedDescription": "Discover trusted sources, organize app archives, and manage signing locally.",
        "iconURL": f"{site_base_url}assets/favicon.png",
        "tintColor": "#007AFF",
        "version": release_record["version"],
        "downloadURL": release_record["downloadURL"],
        "sha256": release_record["sha256"],
        "size": size,
        "channel": mode,
        "versions": feed_versions,
    }],
}


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    temporary.replace(path)


sums_file = rooted_path(sums_path)
sums_file.parent.mkdir(parents=True, exist_ok=True)
sums_file.write_text(
    f"# SHA-256 checksums for {brand_name} {version} ({tag})\n"
    f"{sha256}  {asset_name}\n",
    encoding="utf-8",
)
write_json(checksums_path, checksums)
write_json(site / "app-repo.json", feed)
print(f"Wrote {sums_file}, {site / 'app-repo.json'}, and {checksums_path} for {tag} ({sha256}).")
PY
