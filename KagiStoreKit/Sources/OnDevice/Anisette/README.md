# Anisette

On-device Anisette v3 generation, endpoint selection, provisioning identity storage,
and validation.

## Signed endpoint catalog contract

`AnisetteVerifiedCatalog.swift` defines the version 1 signed-catalog payload and
its detached Ed25519 envelope. The signature is checked over
`JSONEncoder` output using `.sortedKeys` and `.withoutEscapingSlashes`.
Catalog key IDs are identifiers only: verification succeeds only when the caller
supplies the matching pinned 32-byte Ed25519 public key.

A verified entry must:
- use HTTPS and a valid endpoint URL without credentials, query, or fragment;
- declare protocol v3 and the complete client-info, provisioning, and headers
  capability set;
- use unique server IDs and endpoint URLs;
- declare a bounded ADI implementation identifier;
- remain within the signed catalog's bounded validity window.

An ADI compatibility group is meaningful only inside a successfully verified
catalog. Identity reuse across endpoints additionally requires the same declared
ADI implementation and the same non-empty compatibility group. An unsigned
catalog, a user-entered label, or a server response cannot establish compatibility.

**Production trust root:** KagiStore pins Ed25519 key ID
`kagistore-anisette-2026-12` in `AnisetteCatalogTrust`. The matching private
key is not committed. Release automation reads it only from the
`ANISETTE_CATALOG_SIGNING_KEY_BASE64` GitHub Actions secret and refuses to sign
if its public key does not match the app-pinned key. The key fingerprint is
`SHA-256 7aeab5f45efebb48ca474237fb425d2ffa891f0abf520f48e3ca2a684f1f1534`.

The catalog is fetched from the stable `dev` release branch. Its signing
workflow refreshes a 36-hour envelope daily. The initial catalog intentionally
contains no public endpoints: KagiStore does not nominate unreviewed community
Anisette servers. User-configured endpoints remain usable independently. Add a
server only after its operator, ADI implementation, privacy behaviour and
availability have been reviewed; then update the payload and sign it through
the protected release secret.

Key rotation requires shipping the new public key in the app before signing
catalogs with its key ID. Retain the old key until every catalog signed by it
has expired. Never place the private key in Git, app bundles, logs or artifacts.

The machine-readable contract is
`docs/website/data/anisette-catalog.schema.json`.
