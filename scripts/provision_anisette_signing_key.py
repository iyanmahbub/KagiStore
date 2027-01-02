#!/usr/bin/env python3
"""Generate an owner-controlled Ed25519 keypair for KagiStore's Anisette catalog.

The private seed is written only to a user-owned directory with restrictive
permissions. It is never printed, committed, or uploaded by this script.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import os
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def generate_keypair(directory: Path) -> tuple[Path, Path, str, str]:
    directory = directory.expanduser()
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        directory.chmod(0o700)
    except OSError:
        pass

    private_path = directory / "anisette-catalog-ed25519.private.b64"
    public_path = directory / "anisette-catalog-ed25519.public.b64"
    if private_path.exists() or public_path.exists():
        raise FileExistsError(
            "An Anisette signing key already exists in this directory; "
            "choose another directory or back up the existing key securely."
        )

    private_key = Ed25519PrivateKey.generate()
    private_seed = private_key.private_bytes_raw()
    public_key = private_key.public_key().public_bytes_raw()
    private_b64 = base64.b64encode(private_seed).decode("ascii")
    public_b64 = base64.b64encode(public_key).decode("ascii")
    fingerprint = hashlib.sha256(public_key).hexdigest()

    # Exclusive creation prevents accidental overwrite and follows the process
    # umask; chmod is applied explicitly because callers may have a permissive umask.
    descriptor = os.open(private_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="ascii") as handle:
        handle.write(private_b64 + "\n")
    private_path.chmod(0o600)

    try:
        descriptor = os.open(public_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        with os.fdopen(descriptor, "w", encoding="ascii") as handle:
            handle.write(public_b64 + "\n")
    except Exception:
        private_path.unlink(missing_ok=True)
        raise

    return private_path, public_path, public_b64, fingerprint


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--directory",
        type=Path,
        default=Path.home() / ".config" / "kagistore" / "anisette-signing",
        help="Owner-controlled local directory (default: ~/.config/kagistore/anisette-signing)",
    )
    args = parser.parse_args()
    private_path, public_path, public_b64, fingerprint = generate_keypair(args.directory)
    print("Created a new Anisette Ed25519 keypair.")
    print(f"Private seed file (keep secret): {private_path}")
    print(f"Public key file: {public_path}")
    print(f"Public key Base64 (app Info.plist + GitHub variable): {public_b64}")
    print(f"SHA-256 public-key fingerprint: {fingerprint}")
    print()
    print("Never commit or share the private seed file.")
    print("Provision the public key in the signed app Info.plist under key ID:")
    print("  kagistore-anisette-2026-12")
    print("Provision the private seed as GitHub Actions secret:")
    print("  ANISETTE_CATALOG_SIGNING_KEY_BASE64")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
