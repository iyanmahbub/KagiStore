# KagiStore architecture

KagiStore is one product in two build units: a Swift package
(`KagiStoreKit`) that contains every behavior worth testing, and an iOS
app target (`KagiStore`) that is almost entirely SwiftUI and wiring.

```
┌─────────────────────────── KagiStore (app) ───────────────────────────┐
│  KagiStoreApp → AppEnvironment (composition root)                    │
│  Navigation/  RootTabView, deep-link router                          │
│  State/       SourceStore · LibraryStore · DownloadStore ·            │
│               SigningStore · SettingsStore · PairingStore            │
│  Features/    Discover · Library · Certificates · Tools · Settings    │
│  Intents/     App Intents (refresh, download, queue status)           │
└───────────────────────────────┬───────────────────────────────────────┘
                                │ import KagiStoreKit
┌───────────────────────────────▼───────────────────────────────────────┐
│                       KagiStoreKit (package)                         │
│  Support       SHA-256, logging, version parsing, expiry math        │
│  Models        StoreApp · AppVersion · AppSource · LibraryEntry       │
│  Configuration StoreConfiguration + file store, credential vault     │
│  Networking    HTTPClient, SourceClient (ETag cache), DownloadManager │
│  Sources       manifest parsing, catalog merge, list import/export   │
│  Archives      ZIP reader/writer, DEFLATE, CRC-32, IPA inspection    │
│  Signing       DER, profiles, PKCS#12, entitlements, code directory,  │
│                CMS, native code signer                               │
│  Sideload      install pipeline, queue, refresh engine, OTA          │
│  Device        pairing records, loopback tunnel, device link, JIT,   │
│                GPX location playback                                 │
│  Account       session, relay authorizer, certificate issuance,      │
│                profile provisioning                                  │
└───────────────────────────────────────────────────────────────────────┘
```

## Data flow: one install

1. **Discover** renders `SourceCatalog`, the merge of every enabled
   `AppSource`, deduplicated by bundle identifier with versions unioned
   across publishers.
2. Tapping Get builds an `InstallRequest` and hands it to `InstallQueue`.
3. The queue runs `InstallPipeline`, a single ordered state machine:
   `validating → downloading → inspecting → signing → packaging →
   delivering → finished`, reporting `InstallProgress` at each stage.
4. Signing draws `InstallPipeline.SigningMaterial` (identity + profile)
   from `SigningStore`, which matches a profile to the bundle identifier
   being installed.
5. Delivery is one of three channels — tunnel stages, an
   `itms-services` OTA manifest, or file export — selected per request
   but executed by the same pipeline.
6. **Library** records the outcome: status, signer, profile expiry, and
   the update check against the catalog.

## Persistence

Everything the user owns lives as plain files under Application Support
`KagiStore/`:

| File               | Owner          | Contents                          |
| ------------------ | -------------- | --------------------------------- |
| `configuration.json` | `SettingsStore` | preferences                    |
| `sources.json`     | `SourceStore`  | feed records, sort order, errors  |
| `library.json`     | `LibraryStore` | installed/imported apps           |
| `Profiles/*.mobileprovision` | `SigningStore` | imported profiles       |
| `Imports/`, `Downloads/`, `Exports/` | pipeline stages | packages          |

Secrets never touch those files: `.p12` blobs are sealed in the keychain
through `CredentialVault`, and pairing records live in `PairingVault`
with device-only accessibility.

## Concurrency

- `DownloadManager`, `InstallQueue`, and `InstallPipeline` are actors;
  progress hops to the main actor before it reaches SwiftUI.
- Stores are `@MainActor` observable objects; the package never imports
  SwiftUI.
- The package is `Sendable`-clean so `swift test` and strict
  concurrency settings both stay quiet.

## Deep links

`kagistore://` URLs are parsed by `DeepLinkRouter` into either a
navigation `AppRoute` or a state-changing `Action`. Actions are applied
through `AppNavigation.apply`, which routes to the owning store and then
lands the shell on a sensible screen. See the scheme table in
[DEVELOPMENT.md](DEVELOPMENT.md).

## Website

All web assets live in `docs/website/` — GitHub Pages serves that
directory directly. `scripts/check_website.py` validates links and the
release feed; `scripts/check_repo.py` enforces that nothing web-related
grows anywhere else.
