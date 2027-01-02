#!/usr/bin/env python3
"""Sign KagiStore's Anisette endpoint catalog with the offline Ed25519 release key."""
from __future__ import annotations
import argparse, base64, json, os, sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

KEY_ID = os.environ.get("ANISETTE_CATALOG_KEY_ID", "kagistore-anisette-2026-12")
PINNED_PUBLIC_KEY_BASE64 = os.environ.get("ANISETTE_CATALOG_PINNED_PUBLIC_KEY_BASE64", "")
MAX_SERVERS = 32
CATALOG_LIFETIME = timedelta(hours=36)

def canonical_payload_bytes(payload: dict) -> bytes:
    # Matches JSONEncoder(sortedKeys, withoutEscapingSlashes) for this ASCII payload contract.
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")

def _ascii_text(value: object, *, maximum: int, field: str, optional: bool = False) -> bool:
    if optional and value is None:
        return True
    return (
        isinstance(value, str)
        and 1 <= len(value) <= maximum
        and value.isascii()
        and not any(ord(character) < 0x20 or ord(character) == 0x7F for character in value)
    )


def validate_payload(payload: dict) -> None:
    if not isinstance(payload, dict) or set(payload) != {"schema_version", "key_id", "servers"}:
        raise ValueError("Catalog payload must contain only schema_version, key_id and servers.")
    if payload.get("schema_version") != 1:
        raise ValueError("Catalog schema_version must be 1.")
    if payload.get("key_id") != KEY_ID:
        raise ValueError(f"Catalog key_id must be {KEY_ID}.")
    servers = payload.get("servers")
    if not isinstance(servers, list) or len(servers) > MAX_SERVERS:
        raise ValueError(f"Catalog servers must be an array of at most {MAX_SERVERS} entries.")

    allowed_fields = {
        "id", "url", "protocol_version", "adi_implementation",
        "compatibility_group", "capabilities",
    }
    required_fields = allowed_fields - {"compatibility_group"}
    identifiers: set[str] = set()
    endpoints: set[str] = set()
    for server in servers:
        if not isinstance(server, dict) or not required_fields.issubset(server) or not set(server).issubset(allowed_fields):
            raise ValueError("Each server entry has missing or unsupported fields.")
        if not _ascii_text(server.get("id"), maximum=64, field="id"):
            raise ValueError("Server id must be non-empty bounded ASCII.")
        if server["id"] in identifiers:
            raise ValueError("Server ids must be unique.")
        identifiers.add(server["id"])
        if not _ascii_text(server.get("url"), maximum=2048, field="url"):
            raise ValueError("Server URL must be bounded ASCII.")
        from urllib.parse import urlsplit
        try:
            parsed = urlsplit(server["url"])
        except ValueError as exc:
            raise ValueError("Every catalog endpoint must be a valid HTTPS URL.") from exc
        if (
            parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or parsed.query or parsed.fragment
            or parsed.path not in ("", "/")
        ):
            raise ValueError("Every catalog endpoint must be a root HTTPS URL without credentials or query.")
        endpoint = server["url"].rstrip("/")
        if endpoint in endpoints:
            raise ValueError("Server endpoints must be unique.")
        endpoints.add(endpoint)
        if server.get("protocol_version") != "v3":
            raise ValueError("Only Anisette protocol v3 endpoints can be catalogued.")
        if not _ascii_text(server.get("adi_implementation"), maximum=64, field="adi_implementation"):
            raise ValueError("ADI implementation must be non-empty bounded ASCII.")
        if not _ascii_text(server.get("compatibility_group"), maximum=64, field="compatibility_group", optional=True):
            raise ValueError("Compatibility group must be bounded ASCII when present.")
        capabilities = server.get("capabilities")
        if (
            not isinstance(capabilities, list)
            or len(capabilities) != 3
            or not all(isinstance(capability, str) for capability in capabilities)
            or set(capabilities) != {"client_info_v3", "provision_v3", "headers_v3"}
        ):
            raise ValueError("A catalogued endpoint must declare the complete supported v3 capability set.")

def load_pinned_private_key(encoded: str) -> Ed25519PrivateKey:
    try:
        raw = base64.b64decode(encoded, validate=True)
    except Exception as exc:
        raise ValueError("ANISETTE_CATALOG_SIGNING_KEY_BASE64 is not valid base64.") from exc
    if len(raw) != 32:
        raise ValueError("The Anisette catalog Ed25519 private key must be exactly 32 bytes.")
    if not PINNED_PUBLIC_KEY_BASE64:
        raise ValueError("No production public key was provisioned through ANISETTE_CATALOG_PINNED_PUBLIC_KEY_BASE64.")
    try:
        pinned_public_key = base64.b64decode(PINNED_PUBLIC_KEY_BASE64, validate=True)
    except Exception as exc:
        raise ValueError("ANISETTE_CATALOG_PINNED_PUBLIC_KEY_BASE64 is not valid base64.") from exc
    if len(pinned_public_key) != 32:
        raise ValueError("The pinned Anisette Ed25519 public key must be exactly 32 bytes.")
    key = Ed25519PrivateKey.from_private_bytes(raw)
    if key.public_key().public_bytes_raw() != pinned_public_key:
        raise ValueError("The supplied private key does not match the owner-provisioned public key.")
    return key

def create_signed_catalog(payload: dict, private_key: Ed25519PrivateKey, now: datetime) -> dict:
    validate_payload(payload)
    if now.tzinfo is None:
        raise ValueError("Signing time must be timezone-aware.")
    generated = now.astimezone(timezone.utc).replace(microsecond=0)
    expires = generated + CATALOG_LIFETIME
    signed_payload = dict(payload)
    signed_payload["generated_at_utc"] = generated.isoformat(timespec="seconds").replace("+00:00", "Z")
    signed_payload["expires_at_utc"] = expires.isoformat(timespec="seconds").replace("+00:00", "Z")
    message = canonical_payload_bytes(signed_payload)
    signature = private_key.sign(message)
    private_key.public_key().verify(signature, message)
    return {"payload": signed_payload, "signature_base64": base64.b64encode(signature).decode("ascii")}

def sign_catalog(payload: dict, encoded_private_key: str, now: datetime | None = None) -> dict:
    return create_signed_catalog(payload, load_pinned_private_key(encoded_private_key), now or datetime.now(timezone.utc))

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--payload", default="docs/website/data/anisette-catalog-payload.json")
    parser.add_argument("--output", default="docs/website/data/anisette-catalog.json")
    args = parser.parse_args()
    secret = os.environ.get("ANISETTE_CATALOG_SIGNING_KEY_BASE64", "")
    if not secret:
        print("::error::Set the ANISETTE_CATALOG_SIGNING_KEY_BASE64 GitHub Actions secret.", file=sys.stderr)
        return 2
    try:
        payload = json.loads(Path(args.payload).read_text(encoding="utf-8"))
        envelope = sign_catalog(payload, secret)
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(envelope, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    except (OSError, json.JSONDecodeError, ValueError, InvalidSignature) as exc:
        print(f"::error::Anisette catalog signing failed: {exc}", file=sys.stderr)
        return 1
    print(f"Signed Anisette catalog with pinned key {KEY_ID}.")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
