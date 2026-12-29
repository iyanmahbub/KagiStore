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

**No production catalog public key is currently pinned.** Therefore this contract
does not make any remote catalog trusted or enable remote catalog endpoints by
itself. The current user-configured endpoint path remains separate. Do not add
community endpoints or enable cross-server identity reuse until the project
reviews and pins a trust root through its normal release process.

The machine-readable contract is
`docs/website/data/anisette-catalog.schema.json`.
