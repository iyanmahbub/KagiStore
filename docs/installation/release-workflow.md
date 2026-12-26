# Release workflow

The `Release` workflow (`.github/workflows/release.yml`) runs on a `v*` tag. It
builds a signed package, generates the OTA manifest, records checksums, updates
the site's release metadata and attaches the artifacts to the GitHub release.

## Secrets the workflow needs

Nothing else in the repository requires Apple credentials; the app itself takes
them from the user at runtime.

| Secret | Purpose |
| --- | --- |
| `APPLE_TEAM_ID` | The team the export signs with. |
| `APPLE_CERT_P12_BASE64` | Base64 of the distribution `.p12`. |
| `APPLE_CERT_PASSWORD` | Password for that `.p12`. |
| `APPLE_PROFILE_BASE64` | Base64 of the Ad Hoc (or distribution) `.mobileprovision`. |
| `APPLE_KEYCHAIN_PASSWORD` | Password for the temporary CI keychain. |

Without a signing identity the workflow stops at **Check signing
configuration** with a message saying so. That is deliberate: an archive that
cannot be exported is not a release, and the repository will not publish an
unsigned package as installable.

## What a run does

1. Verifies the Swift toolchain and installs `xcodegen`.
2. Resolves the version from the tag and the IPA filename from
   `config/branding.json`.
3. Builds and exports the archive (`scripts/build_ipa.sh`), naming the OTA
   manifest's `software-package` asset as the tagged IPA URL.
4. Computes the SHA-256 (`scripts/release_checksums.py`) and writes
   `build/checksums.txt`.
5. Updates `docs/website/data/releases.json` with the artifact, its URL and its
   digest, then runs `scripts/check_release_metadata.py`.
6. Creates the release if needed and uploads the IPA, the manifest, the checksum
   statement and the source feed.
7. Commits the refreshed feed and release metadata.

## How a release becomes `verified`

The workflow records `"status": "unverified"` and `"verified": false` on the
artifact, because a green build is not evidence that the package installs. A
release moves to `verified` only when someone has:

1. installed the published artifact on a device through the channel it names;
2. confirmed the signature and the profile that the device accepted;
3. checked the published digest against the artifact that was served.

Then edit `docs/website/data/releases.json`:

```json
"status": "verified",
"artifacts": [
  { "name": "KagiStore.ipa", "kind": "ipa", "url": "https://...", "sha256": "<64 hex>", "verified": true }
]
```

`scripts/check_release_metadata.py` (run by `make check` and by CI) rejects a
verified release without a verified artifact, an artifact URL outside the
project's own release hosts, a short or non-hex digest, a duplicate version and
any credential-shaped value. The site's release page renders the same status, so
"verified" on the website and in the metadata cannot disagree.

## Verifying a downloaded artifact

```sh
python3 scripts/release_checksums.py --check-metadata KagiStore.ipa 1.0.0
```

## Local equivalent

Everything except the signed build runs anywhere:

```sh
python3 docs/website/build.py --check      # pages match the builder
python3 scripts/check_website.py          # links, shell, metadata, JS syntax
python3 scripts/check_release_metadata.py # release claims
python3 -m unittest discover -s scripts/tests
```
