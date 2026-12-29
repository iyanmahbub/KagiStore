# Anisette

On-device Anisette v3 generation, endpoint selection, provisioning identity storage,
and validation.

## Signed endpoint catalog contract

`AnisetteVerifiedCatalog.swift` defines the version 1 signed-catalog payload and
its detached Ed25519 envelope. The signature is checked over
`JSONEncoder` output using `.sortedKeys` and `.withoutEscapingSlashes`.
A catalog key ID is only an identifier; it is trusted only when the matching
32-byte public key is supplied by the app's own signed Info.plist.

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

## Owner provisioning (required before production activation)

The application reads the dictionary `KagiStoreAnisetteTrustedPublicKeys`
and the catalog URL `KagiStoreAnisetteCatalogURL` from its own Info.plist. The
catalog URL must be HTTPS and is ignored unless at least one valid pinned key
is present. Each dictionary key is a key ID and each value is the
Base64 encoding of exactly 32 raw Ed25519 public-key bytes. The loader accepts
at most four keys to permit a bounded overlap during rotation. If the
dictionary is missing, empty, malformed, or contains any invalid entry, the
entire trust set is empty and remote catalog discovery remains disabled.

No production key is currently provisioned in this repository. The trust
loader, signature verifier, endpoint validation, and rotation overlap are
implemented, but `AnisetteGenerator.serverManifestURL` remains nil and no
community endpoint is enabled. Do not treat this as production pinning until
the owner supplies the real public key to the app's signed Info.plist and the
matching private key to GitHub Actions.

The signed app's Info.plist must contain the HTTPS `KagiStoreAnisetteCatalogURL`
and the public-key dictionary described above. The signing workflow requires
these repository settings:
- Secret `ANISETTE_CATALOG_SIGNING_KEY_BASE64`: Base64 of the 32-byte Ed25519
  private seed. Keep it in GitHub Actions secrets only.
- Variable `ANISETTE_CATALOG_PINNED_PUBLIC_KEY_BASE64`: Base64 of the matching
  32-byte raw public key. This is public material, not a secret.
- Variable `ANISETTE_CATALOG_KEY_ID`: the active key ID; it must match the
  app's Info.plist dictionary entry and the payload's `key_id`.
- Variable `ANISETTE_CATALOG_SIGNING_ENABLED=true`: explicit owner opt-in.

The signer verifies that the private key derives exactly the public key
provided through the repository variable before it writes a catalog. Missing
or mismatched material fails closed. The workflow is restricted to `dev`.

## First-time key generation

On an owner-controlled machine with the pinned `cryptography` dependency
installed, run:

```sh
python3 scripts/provision_anisette_signing_key.py
```

The helper creates a private seed file with mode `0600` and a public-key file
inside `~/.config/kagistore/anisette-signing/`. It refuses to overwrite an
existing pair. Keep a separately encrypted offline backup of the private seed.
The script prints only the public key and its SHA-256 fingerprint, never the
private seed.

After reviewing the fingerprint out-of-band, provision the private seed to
GitHub without copying it into the repository:

```sh
gh secret set ANISETTE_CATALOG_SIGNING_KEY_BASE64 \\\
  < ~/.config/kagistore/anisette-signing/anisette-catalog-ed25519.private.b64
gh variable set ANISETTE_CATALOG_PINNED_PUBLIC_KEY_BASE64 \\\
  --body "$(cat ~/.config/kagistore/anisette-signing/anisette-catalog-ed25519.public.b64)"
gh variable set ANISETTE_CATALOG_KEY_ID --body "kagistore-anisette-2026-12"
gh variable set ANISETTE_CATALOG_SIGNING_ENABLED --body "true"
```

The same public key must be added to the signed app's Info.plist dictionary
`KagiStoreAnisetteTrustedPublicKeys`, with the matching key ID. Set
`KagiStoreAnisetteCatalogURL` only to the HTTPS URL where the signed catalog
will be published. Do not enable the workflow until the app release containing
the matching public key is ready. The helper does not configure GitHub or
modify an app bundle automatically.

## Key rotation

1. Generate a new Ed25519 keypair in an owner-controlled secure environment.
2. Add the new public key under a new key ID to the app's Info.plist while
   retaining the old public key. Ship that app update before signing with the
   new key.
3. Update the GitHub public-key variable, active key-ID variable, and private
   signing secret as one controlled release operation; update payload key ID.
4. Confirm the new app build verifies a catalog signed by the new key.
5. Keep the old public key only for the maximum catalog lifetime plus rollout
   allowance. Then remove it in a later app release. Emergency compromise
   response removes the compromised key and disables catalog fetch until the
   updated app is deployed.

Never place a private key in Git, app bundles, logs, artifacts, or the website.
Never claim that deleting a public key remotely revokes trust in already
installed app versions; trust-root removal requires an app update.

The initial catalog intentionally contains no public endpoints. KagiStore does
not nominate unreviewed community Anisette servers. User-configured endpoints
remain a separate, explicit choice and are not silently replaced by the catalog.

The machine-readable contract is
`docs/website/data/anisette-catalog.schema.json`.
