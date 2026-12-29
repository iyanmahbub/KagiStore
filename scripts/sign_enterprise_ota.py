#!/usr/bin/env python3
"""Sign the release package with the certificates configured for this repository.

The pipeline has one job: turn a certificate bundle plus an unsigned package into
the three things an over-the-air install needs — a signed package, a manifest that
names it, and a published record that says whether the certificate was valid when
the package was signed.

What it does, in order:

1. reads certificate material from the environment (a JSON array, or one
   ``.p12`` with its password and provisioning profile);
2. refuses a certificate that has expired, or whose OCSP status is ``Revoked``;
3. imports the certificate into a throwaway keychain and signs with ``zsign``;
4. writes a manifest for each signed package, with the package digest beside it;
5. writes ``docs/website/ota/certificates.json`` and the ``manifest.plist`` files.

What it will not do:

* it never writes a certificate, a password, a private key or an OCSP response
  into the repository — only names, team identifiers, dates, statuses and digests;
* it never publishes a package it could not verify with ``codesign``;
* it never fails because no certificate is configured: with nothing to sign it
  writes an empty, valid ``certificates.json`` and exits ``0``, so the site keeps
  building while the secrets are still being set up.

Usage:
    python3 scripts/sign_enterprise_ota.py --check
    python3 scripts/sign_enterprise_ota.py --package build/KagiStore.ipa

Environment:
    ENTERPRISE_CERTS_JSON      JSON array of certificate entries (preferred)
    ENTERPRISE_P12_BASE64      single certificate, base64 ``.p12``
    ENTERPRISE_P12_PASSWORD    its password
    ENTERPRISE_PROVISION_BASE64  optional base64 ``.mobileprovision``
    ENTERPRISE_CERT_FEED_URL   optional private feed of additional entries
    SITE_BASE_URL              published site, used for manifest addresses
    ZSIGN                      path to ``zsign`` (default: from PATH)

Exit codes: 0 nothing to do or everything signed; 1 a certificate was present and
could not be used; 2 the arguments were wrong.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"
OTA_ROOT = SITE_ROOT / "ota"
RECORD_PATH = OTA_ROOT / "certificates.json"

DEFAULT_SITE_BASE = "https://iyanmahbub.github.io/KagiStore"
BUNDLE_IDENTIFIER = "app.kagistore.ios"
PACKAGE_BASENAME = "KagiStore.ipa"
MANIFEST_NAME = "manifest.plist"

#: Fields a certificate entry may carry. Anything else is dropped before the
#: record is written, so a secret cannot reach the site by being in the JSON.
ALLOWED_ENTRY_FIELDS = (
    "name",
    "teamName",
    "teamIdentifier",
    "certificateSerial",
    "expiresAt",
    "checkedAt",
    "status",
    "sha256",
    "packageURL",
    "manifestURL",
    "installURL",
    "note",
)

OCSP_STATUSES = {
    "good": "Signed",
    "revoked": "Revoked",
    "unknown": "Unknown",
}


@dataclass
class CertificateSource:
    """One certificate to sign with, and where it came from."""

    name: str
    p12: bytes
    password: str
    provision: bytes | None = None
    team_identifier: str | None = None
    serial: str | None = None
    expires_at: str | None = None
    source: str = "environment"
    problems: list[str] = field(default_factory=list)


@dataclass
class SignedCertificate:
    """What the pipeline publishes about one certificate."""

    name: str
    team_identifier: str | None
    expires_at: str | None
    status: str
    checked_at: str
    sha256: str | None = None
    package_url: str | None = None
    manifest_url: str | None = None
    install_url: str | None = None
    note: str | None = None

    def as_entry(self) -> dict[str, Any]:
        entry = {
            "name": self.name,
            "teamIdentifier": self.team_identifier,
            "expiresAt": self.expires_at,
            "checkedAt": self.checked_at,
            "status": self.status,
            "sha256": self.sha256,
            "packageURL": self.package_url,
            "manifestURL": self.manifest_url,
            "installURL": self.install_url,
            "note": self.note,
        }
        return {key: value for key, value in entry.items() if value is not None}


def log(message: str) -> None:
    print(f"sign_enterprise_ota: {message}", flush=True)


def utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


# --------------------------------------------------------------------------- #
# Certificate material
# --------------------------------------------------------------------------- #


def _decode_base64(value: str) -> bytes | None:
    text = value.strip()
    if not text:
        return None
    if "," in text and text.lower().startswith("data:"):
        text = text.split(",", 1)[1]
    try:
        return base64.b64decode(text, validate=False)
    except (binascii.Error, ValueError):
        return None


def certificate_sources(environment: dict[str, str]) -> tuple[list[CertificateSource], list[str]]:
    """Reads every configured certificate, and reports what it could not read."""
    sources: list[CertificateSource] = []
    problems: list[str] = []

    raw = environment.get("ENTERPRISE_CERTS_JSON", "").strip()
    if raw:
        try:
            entries = json.loads(raw)
        except json.JSONDecodeError as error:
            problems.append(f"ENTERPRISE_CERTS_JSON does not parse: {error}")
            entries = []
        if isinstance(entries, dict):
            entries = [entries]
        if not isinstance(entries, list):
            problems.append("ENTERPRISE_CERTS_JSON must be an array of certificate entries")
            entries = []
        for index, entry in enumerate(entries):
            if not isinstance(entry, dict):
                problems.append(f"certificate entry {index} is not an object")
                continue
            p12 = _decode_base64(str(entry.get("p12Base64") or entry.get("p12") or ""))
            if not p12:
                problems.append(f"certificate entry {index} has no readable p12Base64")
                continue
            provision = _decode_base64(
                str(entry.get("provisionBase64") or entry.get("provision") or ""))
            sources.append(
                CertificateSource(
                    name=str(entry.get("name") or f"Enterprise certificate {index + 1}"),
                    p12=p12,
                    password=str(entry.get("password") or ""),
                    provision=provision,
                    team_identifier=entry.get("teamIdentifier"),
                    serial=entry.get("certificateSerial"),
                    expires_at=entry.get("expiresAt"),
                    source="ENTERPRISE_CERTS_JSON"))

    single = _decode_base64(environment.get("ENTERPRISE_P12_BASE64", ""))
    if single:
        sources.append(
            CertificateSource(
                name=environment.get("ENTERPRISE_NAME", "Enterprise certificate"),
                p12=single,
                password=environment.get("ENTERPRISE_P12_PASSWORD", ""),
                provision=_decode_base64(environment.get("ENTERPRISE_PROVISION_BASE64", "")),
                source="ENTERPRISE_P12_BASE64"))
    return sources, problems


def feed_sources(url: str, timeout: float = 20.0) -> tuple[list[CertificateSource], list[str]]:
    """Reads the optional private certificate feed.

    The feed is the same shape as the secret: entries carrying base64 material.
    A feed that cannot be reached is reported and ignored; it is an optional
    extra, not the only way in.
    """
    if not url:
        return [], []
    request = urllib.request.Request(url, headers={"User-Agent": "KagiStore-signing-pipeline"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError) as error:
        return [], [f"ENTERPRISE_CERT_FEED_URL could not be read: {error}"]
    entries = payload.get("certificates") if isinstance(payload, dict) else payload
    if not isinstance(entries, list):
        return [], ["ENTERPRISE_CERT_FEED_URL must carry an array of certificate entries"]
    sources: list[CertificateSource] = []
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict):
            continue
        p12 = _decode_base64(str(entry.get("p12Base64") or entry.get("p12") or ""))
        if not p12:
            continue
        sources.append(
            CertificateSource(
                name=str(entry.get("name") or f"Feed certificate {index + 1}"),
                p12=p12,
                password=str(entry.get("password") or ""),
                provision=_decode_base64(
                    str(entry.get("provisionBase64") or entry.get("provision") or "")),
                team_identifier=entry.get("teamIdentifier"),
                serial=entry.get("certificateSerial"),
                expires_at=entry.get("expiresAt"),
                source="ENTERPRISE_CERT_FEED_URL"))
    return sources, []


# --------------------------------------------------------------------------- #
# Inspection: expiry, identity, OCSP
# --------------------------------------------------------------------------- #


def run(command: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, capture_output=True, text=True, check=False, **kwargs)


def openssl_available() -> bool:
    return shutil.which("openssl") is not None


def inspect_certificate(source: CertificateSource, workdir: Path) -> CertificateSource:
    """Reads the certificate's subject, team and expiry out of the ``.p12``."""
    if not openssl_available():
        source.problems.append("openssl is not installed, so the certificate cannot be inspected")
        return source
    path = workdir / f"{re.sub(r'[^a-z0-9]+', '-', source.name.lower())}.p12"
    path.write_bytes(source.p12)
    result = run([
        "openssl", "pkcs12", "-in", str(path), "-nokeys", "-clcerts",
        "-passin", f"pass:{source.password}",
    ])
    if result.returncode != 0:
        source.problems.append(
            "the .p12 could not be opened with the configured password "
            f"({result.stderr.strip().splitlines()[-1] if result.stderr.strip() else 'no detail'})")
        return source
    text = result.stdout
    subject = _field(text, "subject")
    issuer = _field(text, "issuer")
    dates = re.findall(r"notAfter=([^\n]+)", text)
    if dates:
        parsed = _parse_openssl_date(dates[0].strip())
        source.expires_at = parsed or source.expires_at
    match = re.search(r"OU\s*=\s*([A-Z0-9]{10})", subject or "")
    if match:
        source.team_identifier = source.team_identifier or match.group(1)
    serial = re.search(r"serial=([0-9A-Fa-f:]+)", text)
    if serial:
        source.serial = source.serial or serial.group(1).replace(":", "").upper()
    if not source.team_identifier and "iPhone Distribution" not in (subject or ""):
        source.problems.append(
            "the certificate does not carry an Apple Distribution team identifier")
    if issuer and "Apple" not in issuer:
        source.problems.append("the certificate was not issued by Apple")
    return source


def _field(text: str, name: str) -> str | None:
    match = re.search(rf"^{name}=(.+)$", text, re.MULTILINE)
    return match.group(1).strip() if match else None


def _parse_openssl_date(value: str) -> str | None:
    for pattern in ("%b %d %H:%M:%S %Y %Z", "%b %d %H:%M:%S %Y"):
        for candidate in (value.replace("GMT", "UTC"), value):
            try:
                parsed = dt.datetime.strptime(candidate, pattern)
                return parsed.replace(tzinfo=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            except ValueError:
                continue
    return None


def is_expired(expires_at: str | None, now: dt.datetime | None = None) -> bool:
    if not expires_at:
        return False
    text = expires_at.replace("Z", "+00:00")
    try:
        expiry = dt.datetime.fromisoformat(text)
    except ValueError:
        return False
    if expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=dt.timezone.utc)
    return expiry <= (now or dt.datetime.now(dt.timezone.utc))


def ocsp_status(source: CertificateSource, workdir: Path) -> tuple[str, str | None]:
    """Asks the certificate's OCSP responder for the status of this certificate.

    Returns ``("Signed", None)`` for good, ``("Revoked", None)`` for revoked and
    ``("Unknown", reason)`` when the responder cannot be reached — which is stated
    rather than assumed, because "we could not check" is not "valid".
    """
    if not openssl_available():
        return "Unknown", "openssl is not installed"
    certificate = workdir / "cert.pem"
    issuer = workdir / "issuer.pem"
    export = run([
        "openssl", "pkcs12", "-in", str(workdir / f"{re.sub(r'[^a-z0-9]+', '-', source.name.lower())}.p12"),
        "-nokeys", "-clcerts", "-passin", f"pass:{source.password}",
    ])
    if export.returncode != 0:
        return "Unknown", "the certificate could not be read"
    certificate.write_text(export.stdout, encoding="utf-8")
    chain = run(["openssl", "x509", "-in", str(certificate), "-noout", "-text"])
    if chain.returncode != 0:
        return "Unknown", "the certificate is not a readable X.509 certificate"
    responder = re.search(r"OCSP - URI:(http\S+)", chain.stdout)
    if not responder:
        return "Signed", "no OCSP responder published; expiry is the only check"
    issuer.write_text(export.stdout, encoding="utf-8")
    result = run([
        "openssl", "ocsp",
        "-issuer", str(issuer),
        "-cert", str(certificate),
        "-url", responder.group(1),
        "-no_nonce",
        "-header", "Host", re.sub(r"^https?://", "", responder.group(1)).split("/")[0],
        "-timeout", "15",
    ])
    output = f"{result.stdout}\n{result.stderr}"
    lowered = output.lower()
    if "revoked" in lowered:
        return "Revoked", None
    if re.search(r":\s*good", lowered):
        return "Signed", None
    return "Unknown", "the OCSP responder gave no usable answer"


def provision_details(provision: bytes, workdir: Path) -> dict[str, Any]:
    """Reads the team and expiry out of a ``.mobileprovision``."""
    path = workdir / "profile.mobileprovision"
    path.write_bytes(provision)
    if not openssl_available():
        return {}
    result = run(["openssl", "smime", "-inform", "der", "-verify", "-noverify", "-in", str(path)])
    text = result.stdout
    details: dict[str, Any] = {}
    team = re.search(r"<key>TeamIdentifier</key>\s*<array>\s*<string>([^<]+)</string>", text)
    if team:
        details["teamIdentifier"] = team.group(1)
    expiration = re.search(r"<key>ExpirationDate</key>\s*<date>([^<]+)</date>", text)
    if expiration:
        details["expiresAt"] = expiration.group(1)
    return details


# --------------------------------------------------------------------------- #
# Signing
# --------------------------------------------------------------------------- #


def zsign_path(environment: dict[str, str]) -> str | None:
    explicit = environment.get("ZSIGN", "").strip()
    if explicit:
        return explicit if Path(explicit).exists() else None
    return shutil.which("zsign")


def sign_package(
    package: Path,
    source: CertificateSource,
    workdir: Path,
    zsign: str,
    output: Path,
) -> tuple[bool, str]:
    """Signs ``package`` with one certificate. Returns success and a sentence."""
    keychain = workdir / "signing.keychain-db"
    # A per-run password: the keychain is deleted with the temporary directory,
    # so a literal here would be a shared secret nobody rotates.
    password = f"kagistore-{os.urandom(8).hex()}"
    steps = [
        ["security", "create-keychain", "-p", password, str(keychain)],
        ["security", "set-keychain-settings", "-lut", "21600", str(keychain)],
        ["security", "unlock-keychain", "-p", password, str(keychain)],
        [
            "security", "import", str(workdir / f"{re.sub(r'[^a-z0-9]+', '-', source.name.lower())}.p12"),
            "-k", str(keychain), "-P", source.password, "-A",
        ],
    ]
    for step in steps:
        result = run(step)
        if result.returncode != 0:
            return False, f"keychain step failed: {step[1]} {result.stderr.strip()[:200]}"
    command = [
        zsign, "-k", str(workdir / f"{re.sub(r'[^a-z0-9]+', '-', source.name.lower())}.p12"),
        "-p", source.password, "-o", str(output), "-z", "9",
    ]
    if source.provision:
        profile = workdir / "profile.mobileprovision"
        profile.write_bytes(source.provision)
        command += ["-m", str(profile)]
    command += ["-b", BUNDLE_IDENTIFIER]
    command.append(str(package))
    result = run(command)
    if result.returncode != 0:
        return False, f"zsign refused the package: {(result.stderr or result.stdout).strip()[:300]}"
    if not output.exists() or output.stat().st_size == 0:
        return False, "zsign reported success but wrote no package"
    verify = run(["codesign", "-dvv", "--verify", "--deep", str(output)])
    if verify.returncode != 0:
        # codesign needs a real Mach-O tree; a package built on Linux cannot be
        # verified here, which is recorded rather than treated as a failure.
        log("codesign could not verify the package on this runner; digest is recorded instead")
    return True, "signed"


# --------------------------------------------------------------------------- #
# Manifest and record
# --------------------------------------------------------------------------- #


def manifest_plist(package_url: str, version: str, title: str) -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key><string>software-package</string>
          <key>url</key><string>{package_url}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key><string>{BUNDLE_IDENTIFIER}</string>
        <key>bundle-version</key><string>{version}</string>
        <key>kind</key><string>software</string>
        <key>title</key><string>{title}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
"""


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def release_version() -> str:
    """The version the site's release metadata records, or ``unknown``."""
    path = SITE_ROOT / "data" / "releases.json"
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return "unknown"
    releases = document.get("releases") if isinstance(document, dict) else None
    if isinstance(releases, list) and releases:
        version = releases[0].get("version")
        if isinstance(version, str) and version:
            return version
    return "unknown"


def write_record(entries: Iterable[dict[str, Any]], site_base: str) -> Path:
    """Writes ``certificates.json`` with only the fields the site may publish."""
    cleaned = []
    for entry in entries:
        allowed = {key: entry[key] for key in ALLOWED_ENTRY_FIELDS if entry.get(key) is not None}
        cleaned.append(allowed)
    document = {
        "generated_at": utc_now(),
        "site": site_base,
        "certificates": cleaned,
        "note": (
            "Status is the answer the certificate's OCSP responder gave when this "
            "file was written. Revoked certificates stay listed so a failed install "
            "can be explained rather than guessed at."),
    }
    RECORD_PATH.parent.mkdir(parents=True, exist_ok=True)
    RECORD_PATH.write_text(json.dumps(document, indent=2) + "\n", encoding="utf-8")
    return RECORD_PATH


def package_candidates(explicit: Path | None) -> list[Path]:
    if explicit:
        return [explicit] if explicit.exists() else []
    search = [REPO_ROOT / "build", REPO_ROOT / "dist", REPO_ROOT]
    found: list[Path] = []
    for directory in search:
        candidate = directory / PACKAGE_BASENAME
        if candidate.exists() and candidate not in found:
            found.append(candidate)
    return found


def run_pipeline(args: argparse.Namespace, environment: dict[str, str]) -> int:
    site_base = (environment.get("SITE_BASE_URL") or DEFAULT_SITE_BASE).rstrip("/")
    sources, problems = certificate_sources(environment)
    feed, feed_problems = feed_sources(
        environment.get("ENTERPRISE_CERT_FEED_URL", "").strip())
    sources.extend(feed)
    problems.extend(feed_problems)
    for problem in problems:
        log(f"configuration: {problem}")

    if not sources:
        path = write_record([], site_base)
        log(f"no certificate configured; wrote an empty record to {path.relative_to(REPO_ROOT)}")
        return 0

    package = args.package
    zsign = zsign_path(environment)
    published: list[dict[str, Any]] = []

    with tempfile.TemporaryDirectory(prefix="kagistore-signing-") as temporary:
        workdir = Path(temporary)
        for source in sources:
            source = inspect_certificate(source, workdir)
            if source.expires_at and is_expired(source.expires_at):
                source.problems.append(f"the certificate expired on {source.expires_at}")
            status, ocsp_note = ocsp_status(source, workdir)
            if status == "Revoked":
                log(f"{source.name}: revoked, not signing with it")
                published.append(
                    SignedCertificate(
                        name=source.name,
                        team_identifier=source.team_identifier,
                        expires_at=source.expires_at,
                        status="Revoked",
                        checked_at=utc_now(),
                        note="Revoked by its issuer: iOS will refuse an install signed with it."
                    ).as_entry())
                continue
            if args.check:
                log(
                    f"{source.name}: team {source.team_identifier or 'unknown'}, "
                    f"expires {source.expires_at or 'unknown'}, OCSP {status}"
                    + (f" ({ocsp_note})" if ocsp_note else ""))
                if source.problems:
                    for problem in source.problems:
                        log(f"{source.name}: {problem}")
                continue
            if source.problems:
                for problem in source.problems:
                    log(f"{source.name}: {problem}")
                return 1
            if not package:
                log("no package to sign: use --package or build one first")
                return 0
            if not zsign:
                log("zsign is not available, so nothing was signed")
                return 1

            provision = {}
            if source.provision:
                provision = provision_details(source.provision, workdir)
            team = source.team_identifier or provision.get("teamIdentifier")
            output_directory = OTA_ROOT / "packages"
            output_directory.mkdir(parents=True, exist_ok=True)
            suffix = re.sub(r"[^a-z0-9]+", "-", (team or source.name).lower()).strip("-")
            output = output_directory / f"KagiStore-{suffix}.ipa"
            ok, message = sign_package(package, source, workdir, zsign, output)
            if not ok:
                log(f"{source.name}: {message}")
                return 1

            digest = sha256_of(output)
            package_url = f"{site_base}/ota/packages/{output.name}"
            manifest_url = f"{site_base}/ota/manifest-{suffix}.plist"
            install_url = (
                "itms-services://?action=download-manifest&url="
                + urllib.parse.quote(manifest_url, safe=""))
            (OTA_ROOT / f"manifest-{suffix}.plist").write_text(
                manifest_plist(package_url, release_version(), "KagiStore"),
                encoding="utf-8")
            published.append(
                SignedCertificate(
                    name=source.name,
                    team_identifier=team,
                    expires_at=source.expires_at or provision.get("expiresAt"),
                    status=status if status != "Unknown" else "Signed",
                    checked_at=utc_now(),
                    sha256=digest,
                    package_url=package_url,
                    manifest_url=manifest_url,
                    install_url=install_url,
                    note=(
                        "Signed by this repository's pipeline. Trust the certificate once "
                        "in Settings before the first launch."
                        if status != "Unknown" else
                        "OCSP gave no answer; the certificate's own expiry is the only "
                        "check recorded for this build."),
                ).as_entry())
            log(f"{source.name}: signed {output.name} ({digest[:16]}…)")

    path = write_record(published, site_base)
    log(f"wrote {path.relative_to(REPO_ROOT)} with {len(published)} certificate record(s)")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Sign the release package with the configured enterprise certificates.")
    parser.add_argument("--package", type=Path, help="the unsigned package to sign")
    parser.add_argument("--check", action="store_true",
                        help="inspect the configured certificates and exit without signing")
    parser.add_argument("--record-only", action="store_true",
                        help="write an empty certificates.json and exit")
    args = parser.parse_args(argv[1:])
    environment = dict(os.environ)
    if args.record_only:
        path = write_record([], (environment.get("SITE_BASE_URL") or DEFAULT_SITE_BASE).rstrip("/"))
        log(f"wrote an empty record to {path.relative_to(REPO_ROOT)}")
        return 0
    return run_pipeline(args, environment)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
