# Architecture

KagiStore is an iOS 17+ Swift 6 application. XcodeGen generates the Xcode project from `project.yml`; build settings live in `config/`. Reusable logic lives in the local `KagiStoreCore` Swift package. The app, widget, and share targets consume only the package products they need.

```
KagiStore/
├── KagiStoreCore/             # SwiftPM package (Swift 6 strict concurrency)
│   ├── Dependencies/           # Local build inputs
│   ├── Legal/                  # Preserved component license materials
│   ├── Sources/
│   │   ├── KagiFoundation/     # Errors, shared protocols, signing vocabulary
│   │   ├── CZstd/              # C shim over zstd decompression
│   │   ├── Archives/           # ZIP/IPA reading and writing
│   │   ├── Storage/            # SwiftData, Keychain vault, configuration, logging
│   │   ├── MachO/              # Mach-O parsing, tweak extraction, virtual sandbox
│   │   ├── Standard/           # Compatibility signing backend
│   │   ├── Native/             # Apple ID provisioning and Apple-platform primitives
│   │   └── Core/               # In-house signing boundary
│   └── Tests/                  # Package unit and integration tests
├── KagiStore/                  # App target
│   ├── App/                    # Entry point, container, five-tab router, shortcuts
│   ├── Core/                   # Automation, intents, debug menu
│   ├── DesignSystem/           # Shared controls, adaptive themes, icon presets
│   └── Features/               # Product screens grouped by domain
├── KagiStoreWidgets/           # Widget and Live Activity extension
├── KagiStoreShare/             # Share extension
└── KagiStoreTests/             # App-level unit and UI tests
```

## Package layers

Dependencies flow in one direction only:

| Target | Depends on |
| --- | --- |
| `KagiFoundation` | — |
| `CZstd` | — |
| `CCompression` | — |
| `KagiStoreArchives` (product `Archives`) | `KagiFoundation`, `CCompression` |
| `Storage` | `KagiFoundation` |
| `KagiStoreMachO` | `KagiStoreArchives`, `CZstd`, `KagiFoundation`, `Storage` |
| `CNativeSigner` | Apple CommonCrypto, Security, Mach, and dyld system APIs |
| `Signing` | `KagiStoreArchives`, `KagiStoreMachO`, `KagiFoundation`, `Storage`, Standard and Native signing components |
| `KagiStoreNetwork` | `KagiStoreArchives`, `KagiStoreMachO`, `Signing`, `KagiFoundation`, `Storage` |
| `CoreSigner` | `KagiFoundation`, `Signing` |

`KagiStoreArchives` lets both `KagiStoreMachO` and `Signing` build archives without a dependency cycle: signing embeds tweak payloads, while archive extraction also needs to inspect Mach-O files. Everything above `Storage` is UI-free and testable with `swift test --package-path KagiStoreCore`.

## Signing engines

Settings exposes Auto, Core, Native, and Standard. `Native` supports Free Apple ID authentication, device registration, and development-profile provisioning. Its Anisette v3 generator requests machine headers and provisioning state from a configured Anisette service, and its Apple authentication flow uses GrandSlam SRP-6a. The resulting application signature is produced by the shared Zsign-backed certificate signer. `Standard` uses that Zsign backend with an imported `.p12` identity and `.mobileprovision` profile.

A Free Apple ID sign-in uses one Anisette v3 snapshot per login session. The snapshot holds `X-Apple-I-MD`, `X-Apple-I-MD-M`, `X-Apple-I-MD-RINFO`, `X-Apple-I-MD-LU`, `X-Mme-Device-Id`, and the server's own `X-Mme-Client-Info` and `User-Agent`. Every GrandSlam, app-token, and developer-portal request replays it unchanged, so Apple sees one consistent device. `AnisetteSnapshotCache` keeps a snapshot for 25 seconds per server URL so back-to-back operations never fetch twice, lets only one caller per server generate at a time, and drops it when Apple or the server rejects the machine headers. One generation is two requests to the server, its client info and then its machine headers, and the diagnostics log names each of them. GrandSlam failures keep Apple's exact `ec` code and `em` message; a rejected Xcode developer token also logs the response's field names (never their values) and ends the surfaced error with `(Apple code <ec>: <em or reason>)`. The encrypted token envelope is opened with the session's `sk`; its three header bytes are authenticated, not interpreted. Only machine-header and endpoint failures (for example `-80045`, `-80046`, `-45061`, or an unclassified server rejection) move on to the next Anisette server; wrong passwords, wrong codes, locked accounts, and rate limits are shown immediately. After two-factor verification the session is re-established once on the same snapshot and falls back to the verified challenge session, so the user is never asked for a second code. Exporting a certificate as `.p12` requires Face ID, Touch ID, or the device passcode.

`CoreCodeSigner` is active as an IPA orchestration boundary. It accepts the signing request and delegates the full validation, customization, extension, bundle-signing, and repacking pipeline to `CertificateSigningService` as its internal Standard fallback. It is not an independent cryptographic signer; the C CMS and inspection primitives remain separate lower-level capabilities. Auto includes Core when an imported certificate identity is available, followed by Native and Standard according to available identities and fallback settings. Core-to-Standard routing is covered by package integration tests and a Settings activation self-test; actual certificate cryptography remains the responsibility of the Zsign-backed Standard implementation.

The Native C core uses Apple CommonCrypto and Security APIs for SHA-256 and detached CMS operations, inspects Mach-O and ZIP/ZIP64 data, and provides `CNativeHookRuntime` imported-symbol rebinding for the current process and images loaded later by dyld. No external hooking framework is vendored. Separately, selected tweak injection can add an app-local ElleKit-compatible loader; this is not system-wide hooking.

Separately licensed component materials are retained under `KagiStoreCore/Legal/`, outside the Swift source tree. They remain part of the repository for license compliance.

## Certificate revocation checks

`OCSPRevocationChecker` prefers the responder URL embedded in a certificate and uses issuer-specific Apple Worldwide Developer Relations responders as a fallback. It verifies the signed BasicOCSPResponse and matches the response CertID to the leaf serial and issuer before returning `valid`, `revoked`, or `unknown`; malformed, unavailable, or unverified responses remain `checkFailed` rather than being treated as valid.

## Device pairing and AFC

Classic Lockdown pairing (`.plist` / `.mobiledevicepairing`) over the local `10.7.0.1` tunnel is supported. `StartService` responses are checked for `EnableServiceSSL`; service connections requiring SSL present the pairing record's host identity and validate against its root certificate. AFC is a binary protocol, not a Lockdown plist stream: `AFCPacketCodec` writes the `CFA6LPAA` magic and the four UInt64 little-endian header fields (`entire_length`, `this_length`, `packet_num`, and `operation`) in the 40-byte header. File staging uses bounded chunks, and installation/profile renewal use `installation_proxy` and TLS-aware `com.apple.misagent` services respectively.

iOS 17.4+ Remote Pairing (`RPPairing` / `CDTunnel`) remains **Not Yet Supported (Planned)**. Its pairing records can be inspected/shared, but no Remote Pairing service or tunnel provider is implemented; they are not accepted as classic Lockdown credentials. Protocol tests do not certify connectivity on every device or VPN configuration.

## Feature domains

`KagiStore/Features/` holds twelve domains, each with the subfolders it needs:

| Domain | Contents |
| --- | --- |
| `Home` | Dashboard, onboarding, health banner |
| `Discover` | Storefront, featured carousel, app detail |
| `Games` | Pairing records, JIT sessions, app-container handoff |
| `Search` | Cross-corpus search over catalog, library, tweak vault; Spotlight handoff |
| `Sources` | Repository management, combined news, refresh pipeline |
| `Library` | Signing, batch clone creation, pausable imports, Auto Sign rules, isolated virtual-container profiles, expiry badges |
| `Downloads` | Transfer queue with speed/ETA, Live Activity mirroring, and the floating progress capsule |
| `Updates` | Version comparison, skip/hold policy, batch updates |
| `Studio` | Tweak vault, IPA modifier, binary inspector, local GPX route preview |
| `Files` | LAN transfer, local HTTPS manifest/certificate tooling, storage maintenance |
| `Certificates` | Accounts, profile-authorized entitlements, extensions, connectivity, health, device-owner-gated `.p12` export |
| `Settings` | Adaptive accent/icon presets, about, automation, backup, diagnostics, security, signing |

Feature folders contain no README files; this guide and `CONTRIBUTING.md` are the reference. The root shell exposes five primary tabs: `Discover`, `Library`, `Home`, `Certificates`, and `Search`. Settings and Downloads are app-wide presentations, while other domains remain reachable from their owning screens and Settings. Spotlight stores only app names, bundle identifiers, versions, and origin labels, then routes an activity into Library-scoped Search.

`AppTheme.Preset` owns the persisted accent-to-icon mapping. Theme colors drive the shell tint, and Xcode's alternate-app-icon asset sets pair the non-default presets with KagiStore artwork. The default Store Blue preset keeps the bundled primary icon; selecting a different preset updates the alternate icon only when the sync preference is enabled. Existing `accentColor` settings are migrated to the closest named preset.

## Profile and file workflows

`VirtualContainerProfileStore` persists profile metadata under Application Support. The default profile resolves to the legacy `Documents/VirtualSandbox` directory to preserve existing guests; additional profiles use UUID-named roots below `VirtualSandbox/Profiles/`. Each profile also has a distinct Keychain service namespace, so its cleanup cannot delete the app's primary credentials. The UI routes guest imports, removals, and launch requests through the selected profile's `AppContainerRuntime`.

`AppCloner` validates a 1–20 batch plan, stages every IPA under a temporary output directory, and moves results into place only after all clones succeed. Existing output files are never overwritten; generated archives are unsigned and must be signed before install. `GPXRouteSimulator` parses local GPX coordinates and interpolates by route distance for an in-app MapKit preview; it does not inject Core Location updates or spoof the device location.

## Import and signing automation

`ChunkedFileImportSession` (Storage) copies a picked file into app storage in 1 MiB chunks through file coordination, so a Library import can pause, resume, and cancel. A resumed copy restarts from zero when the source changed, and a cancelled copy removes its partial file. Folders and tweak bundles are not regular files, so the app copies those whole with `SecurityScopedFileCopier`.

`SigningAutomationRules` reads four toggles from `UserDefaults`, all off by default: Auto Sign, Install After Signing, Delete After Signing, and Delete After Installing. `SigningAutomationPlanner` turns them into ordered actions for three stages: imported, signed, and installed. Auto Sign is skipped for FairPlay-encrypted archives and when no usable certificate or Free Apple ID exists. `AppContainer+SigningAutomation` runs the actions with the same saved defaults the Signing sheet starts from, and one `MainActorSerialGate` keeps jobs from overlapping, so imports sign one at a time. `ImportedArchiveLedger` records every archive the rules have seen. A file that outlives its deleted Library entry is therefore never signed twice, and switching Auto Sign on never signs older imports.

Deletion is limited by `ArchiveCleanupPolicy`. Only files strictly inside the imported-archives, signed-archives, and finished-downloads directories can be removed; the last one comes from `DownloadManager.finishedDownloadsDirectory`. Sibling-prefix lookalikes, `..` escapes, and symbolic links that leave an owned directory are rejected, so a file picked from Files is never deleted. Delete After Signing removes the unsigned archive and folds the signed result into that Library entry with `StoredLibraryApp.adoptSignedResult(of:)`. Delete After Installing removes the signed archive and clears the entry's `archiveURL`. With both rules on, no archive is left to renew from, so background renewal cannot re-sign the app and Settings warns about it. Otherwise `LibraryRenewalSource` picks the archive that renewal re-signs: the pristine source when it still exists, or else the previous signed archive, which already contains its tweaks and clone suffix.

New archives enter the rules when they are added to the Library. File imports run immediately. Finished downloads and Share-sheet files are picked up when the Library screen is shown. The floating progress capsule follows an install through its Downloading, Signing, and Installing steps.

## Concurrency

All package targets compile with Swift 6 language mode and strict concurrency checking. UI state is `@MainActor @Observable`; long-lived services (vault, backup, signing batches, JIT) are actors, and value types crossing isolation boundaries are `Sendable`.

## Automation and release integrity

Repository automation uses the consolidated `kagistore-ci.yml` workflow for a direct `macos-15` setup, lint, package/simulator test, and unsigned Dev IPA pipeline, and `pr-automation.yml` for approved PR and Dependabot merges. Pushes and pull requests on any branch run the same build. Manual dispatch remains enabled. The CI job caches SwiftPM, `KagiStoreCore/.build`, and DerivedData; release workflows retain their independent guarded build and publication paths.

The five build identities are Test (`.test`), Dev (`.dev`), Beta/Nightly (`.beta` or `.dev`), RC (`.rc`), and Stable (the production bundle identifier). `stable-release.yml` accepts versioned `vMAJOR.MINOR.PATCH` tags only when the tagged commit is reachable from `main`; merging the release candidate into `main` before tagging is therefore required. The stable workflow packages and tests the IPA, publishes feed/checksum/OTA assets, and overlays those generated records on the website from `main`. `nightly-beta.yml` publishes Beta, RC, Nightly, or Dev prereleases from matching tags or guarded full-pipeline manual runs; all branch pushes are acknowledged without publication. Test and non-release Dev artifacts are retained as workflow artifacts; Stable is the only release marked latest.

`scripts/generate-changelog.sh` creates artwork-led release notes with changes, package metadata, and the IPA SHA-256. `scripts/update-repo.sh` streams the IPA through SHA-256, emits `SHA256SUMS.txt` and an OTA plist, mirrors the notes under the website release directory, and refreshes `app-repo.json` and the rolling `checksums.json` channel history. History merges the checked-in seed with up to 30 recent release manifests, de-duplicates by tag and IPA name, and retains the newest 30 entries. Releases attach the IPA, checksums, release notes, OTA plist, feed, and checksum manifest. When Pages is enabled, release jobs overlay the generated feed, notes, and manifests onto the current website; release publication succeeds independently when Pages is disabled.

The Updates screen selects Stable, Beta/RC, or Nightly/Dev. It shows the selected release notes and SHA-256 before download, streams the IPA to a temporary file, checks its advertised size and SHA-256, and only then opens the HTTPS OTA manifest. `docs/website/verify-ipa.html` and `assets/verify-ipa.js` independently hash user-selected IPAs locally in the browser and compare them with published records; package bytes are not uploaded by the verifier.
