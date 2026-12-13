#!/bin/bash
set -euo pipefail
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"
: "${GITHUB_REPOSITORY_OWNER:?GITHUB_REPOSITORY_OWNER must be set}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" "$GITHUB_REPOSITORY" "$GITHUB_REPOSITORY_OWNER" \
  "${GITHUB_REF_NAME:-}" "${RELEASE_ASSET:-}" "${RELEASE_ASSET_PATH:-}" \
  "${RELEASE_MODE:-stable}" "${RELEASE_VERSION:-}" \
  "${CHECKSUMS_BASE_FILES:-${CHECKSUMS_BASE_FILE:-}}" \
  "${SHA256SUMS_PATH:-build/SHA256SUMS.txt}" "${SITE_BASE_URL:-}" \
  "${RELEASE_MANIFEST:-}" "${RELEASE_NOTES_ASSET:-RELEASE_NOTES.md}" \
  "${RELEASE_NOTES_PATH:-build/RELEASE_NOTES.md}" "${RELEASE_ARCHITECTURE:-arm64}" <<'PY'
import datetime
import hashlib
import json
import os
import plistlib
import re
import sys
import zipfile
from pathlib import Path
from urllib.parse import quote, urlsplit

(root_arg, repository, owner, tag, asset_name, asset_path, channel,
 version_override, checksums_base_files, sums_path, site_base_url,
 manifest_name, notes_asset_name, notes_path, architecture) = sys.argv[1:]
root = Path(root_arg)
if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
    raise SystemExit("GITHUB_REPOSITORY must be an owner/repository pair.")
if repository.split("/", 1)[0].casefold() != owner.casefold():
    raise SystemExit("GITHUB_REPOSITORY_OWNER does not match GITHUB_REPOSITORY.")
if not re.fullmatch(r"[A-Za-z0-9_.-]+", tag):
    raise SystemExit("GITHUB_REF_NAME must be a safe release tag.")
channel = channel.lower()
if channel not in {"stable", "beta", "rc", "nightly", "dev"}:
    raise SystemExit("RELEASE_MODE must be stable, beta, rc, nightly, or dev.")
expected_binary_channel = {"nightly": "dev", "dev": "dev"}.get(channel, channel)
if not architecture or len(architecture) > 100:
    raise SystemExit("RELEASE_ARCHITECTURE must be a non-empty short label.")


def rooted_path(value):
    path = Path(value)
    return path if path.is_absolute() else root / path


def safe_basename(value, extension):
    if Path(value).name != value or "/" in value or "\\" in value or not value.lower().endswith(extension):
        raise SystemExit(f"Release asset must be a basename ending in {extension}.")
    return value


brand_file = root / "config/Brand.xcconfig"
def xcconfig_value(key):
    prefix = f"{key} ="
    for line in brand_file.read_text(encoding="utf-8").splitlines():
        if line.strip().startswith(prefix):
            return line.split("=", 1)[1].strip().strip('"')
    return ""

brand_name = xcconfig_value("APP_BASE_DISPLAY_NAME") or xcconfig_value("APP_DISPLAY_NAME") or "KagiStore"
asset_name = safe_basename(asset_name or f"KagiStore-{tag}.ipa", ".ipa")
manifest_name = safe_basename(manifest_name or f"KagiStore-{tag}.plist", ".plist")
notes_asset_name = safe_basename(notes_asset_name, ".md")
asset_file = rooted_path(asset_path) if asset_path else root / "build" / asset_name
if not asset_file.is_file():
    raise SystemExit(f"Release IPA not found: {asset_file}")
notes_file = rooted_path(notes_path)
if not notes_file.is_file():
    raise SystemExit(f"Release notes not found: {notes_file}")
release_notes = notes_file.read_text(encoding="utf-8").strip()
if not release_notes or len(release_notes) > 100_000:
    raise SystemExit("Release notes must contain between 1 and 100,000 characters.")

with zipfile.ZipFile(asset_file) as archive:
    info_name = next((name for name in archive.namelist() if name.endswith(".app/Info.plist") and name.count("/") == 2), None)
    if info_name is None:
        info_name = next((name for name in archive.namelist() if name.endswith(".app/Info.plist")), None)
    if info_name is None:
        raise SystemExit("The release IPA does not contain an application Info.plist.")
    app_info = plistlib.loads(archive.read(info_name))

bundle_id = str(app_info.get("CFBundleIdentifier", ""))
display_name = str(app_info.get("CFBundleDisplayName", brand_name))
app_version = str(app_info.get("CFBundleShortVersionString", ""))
build_number = str(app_info.get("CFBundleVersion", ""))
binary_channel = str(app_info.get("KagiStoreChannel", "")).lower()
minimum_os = str(app_info.get("MinimumOSVersion", "17.0"))
if not bundle_id or not app_version or not build_number:
    raise SystemExit("IPA metadata is missing its bundle identifier, version, or build number.")
if binary_channel and binary_channel != expected_binary_channel:
    raise SystemExit(f"IPA channel {binary_channel!r} does not match release channel {channel!r}.")
version = version_override or app_version
if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version):
    raise SystemExit("RELEASE_VERSION must be a numeric marketing version.")

hasher = hashlib.sha256()
with asset_file.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        hasher.update(chunk)
sha256 = hasher.hexdigest()
size = asset_file.stat().st_size
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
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
asset_url = (
    f"https://github.com/{repository}/releases/download/"
    f"{quote(tag, safe='')}/{quote(asset_name, safe='')}"
)
manifest_url = (
    f"https://github.com/{repository}/releases/download/"
    f"{quote(tag, safe='')}/{quote(manifest_name, safe='')}"
)
install_url = f"kagistore://install?url={quote(asset_url, safe='')}"
release_notes_url = (
    f"https://github.com/{repository}/releases/download/"
    f"{quote(tag, safe='')}/{quote(notes_asset_name, safe='')}"
)
slug = re.sub(r"[^A-Za-z0-9._-]+", "-", tag).strip("-._") or "release"
website_notes_path = f"releases/{slug}.md"
website_manifest_path = f"manifests/{slug}.plist"
website_notes_url = f"{site_base_url}{website_notes_path}"

release_record = {
    "tag": tag,
    "version": version,
    "buildNumber": build_number,
    "name": asset_name,
    "downloadURL": asset_url,
    "installURL": install_url,
    "manifestURL": manifest_url,
    "releaseNotesURL": release_notes_url,
    "websiteReleaseNotesURL": website_notes_url,
    "releaseNotes": release_notes,
    "sha256": sha256,
    "size": size,
    "updatedAt": now,
    "channel": channel,
    "bundleIdentifier": bundle_id,
    "displayName": display_name,
    "minimumOSVersion": minimum_os,
    "architecture": architecture,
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
channels = {
    name: {"channel": name, "release": None}
    for name in ("stable", "beta", "nightly")
}
for item in records:
    name = str(item.get("channel", "")).lower()
    if name in channels and channels[name]["release"] is None:
        channels[name]["release"] = {
            key: item.get(key)
            for key in (
                "tag", "version", "name", "downloadURL", "installURL", "manifestURL",
                "sha256", "size", "updatedAt"
            )
        }
checksums = {
    "schemaVersion": 2,
    "repository": repository,
    "updatedAt": now,
    "channels": channels,
    "releases": records,
}

def is_https_url(value):
    if not isinstance(value, str) or not value:
        return False
    try:
        parts = urlsplit(value)
    except ValueError:
        return False
    return (
        parts.scheme == "https"
        and bool(parts.hostname)
        and parts.username is None
        and parts.password is None
    )


feed_versions = []
channel_suffixes = {"stable": "", "beta": ".beta", "rc": ".rc", "nightly": ".dev", "dev": ".dev"}
for record in records:
    version_value = record.get("version")
    channel_value = str(record.get("channel", "stable")).lower()
    digest_value = record.get("sha256")
    download_value = record.get("downloadURL")
    manifest_value = record.get("manifestURL")
    if (
        not isinstance(version_value, str)
        or not version_value
        or channel_value not in channel_suffixes
        or not is_https_url(download_value)
        or not is_https_url(manifest_value)
        or not isinstance(digest_value, str)
        or not re.fullmatch(r"[0-9a-fA-F]{64}", digest_value)
    ):
        continue
    feed_versions.append({
        "version": version_value,
        "date": record.get("updatedAt", ""),
        "downloadURL": download_value,
        "manifestURL": manifest_value,
        "sha256": digest_value.lower(),
        "size": record.get("size", 0),
        "channel": channel_value,
        "tag": record.get("tag", ""),
        "name": record.get("name", ""),
        "buildNumber": record.get("buildNumber", ""),
        "bundleIdentifier": record.get("bundleIdentifier") or f"{bundle_id}{channel_suffixes[channel_value]}",
        "displayName": record.get("displayName") or brand_name,
        "minimumOSVersion": record.get("minimumOSVersion", minimum_os),
        "architecture": record.get("architecture", architecture),
        "releaseNotes": record.get("releaseNotes", ""),
        "releaseNotesURL": record.get("releaseNotesURL", ""),
        "websiteReleaseNotesURL": record.get("websiteReleaseNotesURL", ""),
    })
stable_releases = [record for record in feed_versions if record.get("channel") == "stable"]
primary_release = stable_releases[0] if stable_releases else feed_versions[0]
icon_url = f"https://raw.githubusercontent.com/{repository}/{quote(tag, safe='')}/docs/assets/repo-icon.png"
feed = {
    "name": f"{brand_name} Source",
    "identifier": repository.replace("/", "."),
    "sourceURL": f"{site_base_url}app-repo.json",
    "repositoryURL": f"https://github.com/{repository}",
    "updatedAt": now,
    "apps": [{
        "name": brand_name,
        "bundleIdentifier": primary_release.get("bundleIdentifier", bundle_id),
        "developerName": owner,
        "subtitle": "A private iOS storefront and signing toolkit.",
        "localizedDescription": "Discover trusted sources, organize app archives, and manage signing locally.",
        "iconURL": icon_url,
        "tintColor": "#007AFF",
        "version": primary_release.get("version", version),
        "buildNumber": primary_release.get("buildNumber", build_number),
        "downloadURL": primary_release.get("downloadURL", asset_url),
        "manifestURL": primary_release.get("manifestURL", manifest_url),
        "sha256": primary_release.get("sha256", sha256),
        "size": primary_release.get("size", size),
        "channel": primary_release.get("channel", channel),
        "releaseNotes": primary_release.get("releaseNotes", release_notes),
        "releaseNotesURL": primary_release.get("releaseNotesURL", release_notes_url),
        "versions": feed_versions,
    }],
}

manifest = {
    "items": [{
        "assets": [
            {"kind": "software-package", "url": asset_url},
            {"kind": "display-image", "url": icon_url},
            {"kind": "full-size-image", "url": icon_url},
        ],
        "metadata": {
            "bundle-identifier": bundle_id,
            "bundle-version": build_number,
            "kind": "software",
            "title": display_name,
        },
    }],
}
manifest_data = plistlib.dumps(manifest, fmt=plistlib.FMT_XML, sort_keys=False)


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
write_json(site / "site-config.json", {"repositoryURL": f"https://github.com/{repository}"})
notes_output = site / website_notes_path
notes_output.parent.mkdir(parents=True, exist_ok=True)
notes_output.write_text(release_notes + "\n", encoding="utf-8")
manifest_output = site / website_manifest_path
manifest_output.parent.mkdir(parents=True, exist_ok=True)
manifest_output.write_bytes(manifest_data)
build_manifest = root / "build" / manifest_name
build_manifest.parent.mkdir(parents=True, exist_ok=True)
build_manifest.write_bytes(manifest_data)
print(
    f"Wrote {sums_file}, {site / 'app-repo.json'}, {checksums_path}, "
    f"{notes_output}, and {build_manifest} ({sha256})."
)
PY
