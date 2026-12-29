#!/usr/bin/env python3
"""Fetch a published KagiStore package and verify it before anyone opens it.

This is the downloadable half of the no-computer route: it resolves release
metadata, refuses anything the metadata does not call verified, downloads the
package, and checks the published SHA-256 and size before writing the file where
the installer expects it. It never claims the app was installed — it cannot.

Usage:
    python3 bootstrap.py --metadata releases.json --output KagiStore.ipa
    python3 bootstrap.py --metadata https://…/data/releases.json --output out/

Policy, mirroring the app:
    * HTTPS only, except loopback and private-LAN hosts (a server on your own
      network), and never a URL with embedded credentials or a query string.
    * `status` and the artifact's `verified` flag must both say verified; an
      unverified release is refused with the reason, not downloaded "to try".
    * The listed size and SHA-256 must match what arrived, or nothing is written.
    * Output is staged in the destination directory and renamed into place, so a
      failed verification cannot leave a half-written package behind.
"""

from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import os
import re
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

MAXIMUM_METADATA_BYTES = 256 * 1024
MAXIMUM_PACKAGE_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB

#: Seconds to wait for the connection, and between reads.
DOWNLOAD_TIMEOUT = 60
DIGEST_PATTERN = re.compile(r"^[0-9a-f]{64}$")


class BootstrapError(Exception):
    """A refusal with a message meant for the person running this."""


def is_lan_host(host: str) -> bool:
    """Loopback and RFC 1918 hosts may use plain HTTP, as in the app."""
    normalized = host.lower().strip("[]")
    if normalized in {"localhost", "::1"} or normalized.endswith(".local"):
        return True
    if normalized.startswith(("127.", "10.", "192.168.", "169.254.")):
        return True
    parts = normalized.split(".")
    if len(parts) == 4 and parts[0] == "172":
        try:
            return 16 <= int(parts[1]) <= 31
        except ValueError:
            return False
    return False


def validate_url(url: str) -> str:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in {"https", "http"}:
        raise BootstrapError(f"{url} is not an HTTP(S) URL")
    if not parsed.hostname:
        raise BootstrapError(f"{url} has no host")
    if parsed.username or parsed.password:
        raise BootstrapError(f"{url} embeds credentials, which are never used")
    if parsed.query or parsed.fragment:
        raise BootstrapError(
            f"{url} carries a query or fragment; a signed download URL is not used")
    if parsed.scheme == "http" and not is_lan_host(parsed.hostname):
        raise BootstrapError(
            f"{url} is plain HTTP on a public host; the package must come over HTTPS")
    return url


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_metadata(source: str) -> dict[str, Any]:
    if source.startswith(("http://", "https://")):
        validate_url(source)
        try:
            with urllib.request.urlopen(source, timeout=30) as response:
                payload = response.read(MAXIMUM_METADATA_BYTES + 1)
        except (urllib.error.URLError, OSError) as error:
            raise BootstrapError(f"the release metadata could not be fetched: {error}")
    else:
        try:
            payload = Path(source).read_bytes()
        except OSError as error:
            raise BootstrapError(f"{source} could not be read: {error}")
    if len(payload) > MAXIMUM_METADATA_BYTES:
        raise BootstrapError("the release metadata is larger than metadata can be")
    try:
        data = json.loads(payload)
    except json.JSONDecodeError as error:
        raise BootstrapError(f"the release metadata does not parse: {error}")
    if not isinstance(data, dict):
        raise BootstrapError("the release metadata is not a JSON object")
    if data.get("schema") != 1:
        raise BootstrapError(f"unsupported release metadata schema {data.get('schema')}")
    return data


def newest_release(metadata: dict[str, Any]) -> dict[str, Any]:
    releases = metadata.get("releases")
    if not isinstance(releases, list) or not releases:
        raise BootstrapError("no release is published yet")
    dated = [release for release in releases if isinstance(release, dict)]
    if not dated:
        raise BootstrapError("the release metadata contains no release entry")
    return max(dated, key=lambda release: str(release.get("date", "")))


def verified_package(release: dict[str, Any]) -> dict[str, Any]:
    if release.get("status") != "verified":
        raise BootstrapError(
            "release "
            f"{release.get('version')} is {release.get('status')!r}: nothing is downloaded "
            "from a release that has not been verified on a device")
    artifacts = [item for item in release.get("artifacts") or [] if isinstance(item, dict)]
    packages = [
        item for item in artifacts
        if item.get("verified") is True and str(item.get("name", "")).lower().endswith((".ipa", ".tipa"))
    ]
    if not packages:
        raise BootstrapError(
            f"release {release.get('version')} publishes no verified package")
    artifact = packages[0]
    digest = artifact.get("sha256")
    if not isinstance(digest, str) or not DIGEST_PATTERN.match(digest):
        raise BootstrapError("the published SHA-256 is missing or malformed")
    validate_url(str(artifact.get("url", "")))
    return artifact


SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.(?:ipa|tipa)$", re.IGNORECASE)


def safe_package_name(name: str) -> str:
    """A downloaded artifact may only land under a name we would have written."""
    if not name or name in {".", ".."} or "/" in name or "\\" in name:
        raise BootstrapError(f"refusing to use '{name}' as a package name")
    if not SAFE_NAME.match(name):
        raise BootstrapError(f"refusing to use '{name}' as a package name")
    return name


def download(url: str, destination_directory: Path, name: str) -> Path:
    """Streams to a temp file beside the destination, never beyond the cap.

    The verified-but-unproven file keeps the temporary name on purpose: the
    destination is only replaced after its digest and size have been checked, so a
    bad download cannot destroy a good package that already sits there.
    """
    safe_package_name(name)
    try:
        destination_directory.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise BootstrapError(f"cannot create {destination_directory}: {error}") from error
    handle, temporary_path = tempfile.mkstemp(
        dir=destination_directory, prefix=".kagistore-", suffix=".partial")
    os.close(handle)
    temporary = Path(temporary_path)
    written = 0
    try:
        try:
            response = urllib.request.urlopen(url, timeout=DOWNLOAD_TIMEOUT)
        except urllib.error.HTTPError as error:
            raise BootstrapError(
                f"the package URL answered {error.code}; nothing was downloaded") from error
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError,
                OSError) as error:
            reason = getattr(error, "reason", error)
            raise BootstrapError(f"cannot reach the package URL: {reason}") from error
        with response, temporary.open("wb") as sink:
            declared = response.headers.get("Content-Length")
            try:
                while True:
                    chunk = response.read(1024 * 256)
                    if not chunk:
                        break
                    written += len(chunk)
                    if written > MAXIMUM_PACKAGE_BYTES:
                        raise BootstrapError(
                            "the package is larger than any KagiStore build")
                    sink.write(chunk)
            except (http.client.HTTPException, TimeoutError, OSError) as error:
                raise BootstrapError(
                    f"the transfer stopped after {written} byte(s): {error}") from error
        if written == 0:
            raise BootstrapError("the package download was empty")
        if declared is not None:
            try:
                expected = int(declared)
            except ValueError:
                expected = -1
            if expected >= 0 and expected != written:
                raise BootstrapError(
                    f"the transfer stopped after {written} of {expected} byte(s)")
        if not temporary.stat().st_size == written:
            raise BootstrapError("the temporary file is not the size that was received")
        return temporary
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


def run(
    metadata_source: str,
    output: Path,
    expected_version: str | None = None,
    fetch=None,
) -> dict[str, Any]:
    """Resolves, downloads and verifies. Returns what was verified."""
    metadata = load_metadata(metadata_source)
    release = newest_release(metadata)
    if expected_version and str(release.get("version")) != expected_version:
        raise BootstrapError(
            f"the newest release is {release.get('version')}, not {expected_version}")
    artifact = verified_package(release)

    name = Path(urllib.parse.urlparse(artifact["url"]).path).name or "KagiStore.ipa"
    if not name.lower().endswith((".ipa", ".tipa")):
        raise BootstrapError(f"the artifact URL does not name a package: {artifact['url']}")

    # --output is a file only when it names one; anything else is a directory.
    if output.suffix.lower() in {".ipa", ".tipa"}:
        directory = output.parent if str(output.parent) else Path(".")
        name = output.name
    else:
        directory = output

    safe_package_name(name)
    final = directory / name
    if final.is_dir():
        raise BootstrapError(f"{final} is a directory, so the package cannot go there")

    staged = download(artifact["url"], directory, name) if fetch is None else fetch(
        artifact["url"], directory, name)

    digest = sha256_of(staged)
    if digest.lower() != artifact["sha256"].lower():
        staged.unlink(missing_ok=True)
        raise BootstrapError(
            "the downloaded package does not match the published SHA-256; it was deleted")
    size = artifact.get("size")
    if isinstance(size, int) and size > 0:
        actual = staged.stat().st_size
        if actual != size:
            staged.unlink(missing_ok=True)
            raise BootstrapError(
                f"the downloaded package is {actual} bytes, not the published {size}")

    # Only a package whose digest and length match the publication may take the
    # destination's name, and it takes it in one step.
    os.replace(staged, final)
    package = final

    return {
        "package": str(package),
        "version": release.get("version"),
        "build": release.get("build"),
        "channel": release.get("channel"),
        "sha256": digest,
        "bytes": package.stat().st_size,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metadata", required=True,
                        help="path or HTTPS URL of data/releases.json")
    parser.add_argument("--output", required=True, type=Path,
                        help="destination directory, or a path ending in .ipa")
    parser.add_argument("--version", help="require this version to be the newest release")
    arguments = parser.parse_args(argv)

    try:
        result = run(arguments.metadata, arguments.output, arguments.version)
    except BootstrapError as error:
        print(f"bootstrap: {error}", file=sys.stderr)
        return 1

    print(f"bootstrap: verified {result['package']}")
    print(f"  version {result['version']} (build {result['build']}), channel {result['channel']}")
    print(f"  sha256 {result['sha256']}")
    print(f"  {result['bytes']} bytes")
    print(
        "bootstrap: the file is verified, not installed. Hand it to a signed "
        "installation route; iOS will refuse it unless its signature and profile "
        "match your device.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
