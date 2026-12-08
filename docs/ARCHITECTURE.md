# Architecture

KagiStore is an iOS 17+ Swift 6 application. XcodeGen generates the Xcode project from `project.yml`; build settings live in `config/`. All reusable logic lives in **one local Swift package, `KagiStoreCore`**, split into layered targets, and the app, widget, and share targets depend on those products.

```
KagiStore/
├── KagiStoreCore/            # SwiftPM package (swift-tools-version 6.0)
│   ├── Dependencies/        # Local OpenSSL XCFramework and SHA-verified ElleKit
│   ├── Sources/
│   │   ├── Domain/           # KagiFoundation: errors, shared protocols, signing vocabulary
│   │   ├── CZstd/            # C shim over zstd decompression
│   │   ├── Archives/         # ZIP/IPA reading + writing
│   │   ├── Storage/          # SwiftData, Keychain vault, configuration, logging, security tooling
│   │   ├── MachO/            # Mach-O parsing, Debian/IPA tweak extraction, virtual sandbox
│   │   ├── Signing/          # Apple ID + certificate signing, slimming, cloning, batch runs
│   │   └── Network/          # feeds, transfers, OTA/AFC installation, JIT, self-update
│   └── Tests/                # StorageTests, MachOTests, SigningTests, NetworkTests
├── KagiStore/                # app target
│   ├── App/                  # entry point, container, four-tab router, Spotlight, shortcuts
│   ├── Core/                 # automation, intents, debug menu
│   ├── DesignSystem/         # shared controls, adaptive theme and icon presets
│   └── Features/             # 12 domain modules
├── KagiStoreWidgets/         # widget + Live Activity extension
├── KagiStoreShare/           # share extension
└── KagiStoreTests/           # app-level unit and UI tests
```

## Package layers

Dependencies flow in one direction only:

| Target | Depends on |
| --- | --- |
| `KagiFoundation` | — |
| `CZstd` | — |
| `KagiStoreArchives` (product `Archives`) | `KagiFoundation` |
| `Storage` | `KagiFoundation` |
| `KagiStoreMachO` | `KagiStoreArchives`, `CZstd`, `KagiFoundation`, `Storage` |
| `Signing` | `KagiStoreArchives`, `KagiStoreMachO`, `KagiFoundation`, `Storage`, `CZsignEngine`, local `OpenSSL` |
| `KagiStoreNetwork` | `KagiStoreArchives`, `KagiStoreMachO`, `Signing`, `KagiFoundation`, `Storage` |

The `Archives` and `KagiStoreMachO` library products export package-qualified Swift module names to avoid colliding with SDK modules during dependency scanning. `KagiStoreArchives` exists so both `KagiStoreMachO` and `Signing` can build archives without a cycle: signing embeds tweaks into archives, while archive extraction also needs to reason about Mach-O payloads. Everything above `Storage` is UI-free and testable with `swift test --package-path KagiStoreCore`.

`CZsignEngine` wraps the local C/C++ signer; its MIT notice is preserved beside the sources. The OpenSSL XCFramework and SHA-256-pinned ElleKit artifact live under `KagiStoreCore/Dependencies/`, so the core package has no external SwiftPM URL dependency.

## Feature domains

`KagiStore/Features/` holds exactly twelve domains, each with the subfolders it needs:

| Domain | Contents |
| --- | --- |
| `Home` | dashboard, onboarding, health banner |
| `Discover` | storefront, featured carousel, app detail |
| `Games` | pairing records, JIT sessions, app-container handoff |
| `Search` | cross-corpus search over catalog, library, tweak vault; Spotlight handoff |
| `Sources` | repository management, combined news, refresh pipeline |
| `Library` | signing, batch clone creation, isolated virtual-container profiles, expiry badges |
| `Downloads` | transfer queue with speed/ETA and Live Activity mirroring |
| `Updates` | version comparison, skip/hold policy, batch updates |
| `Studio` | tweak vault, IPA modifier, binary inspector, local GPX route preview |
| `Files` | LAN transfer, local HTTPS manifest/certificate tooling, storage maintenance |
| `Certificates` | accounts, profile-authorized entitlements, extensions, connectivity, health |
| `Settings` | six adaptive accent/icon presets, about, automation, backup, diagnostics, security, signing |

Feature folders contain no README files; the table above and `CONTRIBUTING.md` are the reference. The root shell exposes four primary tabs (`Discover`, `Library`, `Home`, `Certificates`); cross-corpus Search, Settings, and Downloads are app-wide presentations, while other domains remain reachable from their owning screens and Settings. Spotlight stores only app names, bundle identifiers, versions, and origin labels, then routes an activity into Library-scoped Search.

`AppTheme.Preset` owns the persisted accent-to-icon mapping. Theme colors drive the shell tint, and Xcode's alternate-app-icon asset sets pair the non-default presets with KagiStore artwork. The default Store Blue preset keeps the bundled primary icon; selecting a different preset updates the alternate icon only when the sync preference is enabled. Existing `accentColor` settings are migrated to the closest named preset.

## Profile and file workflows

`VirtualContainerProfileStore` persists profile metadata under Application Support. The default profile resolves to the legacy `Documents/VirtualSandbox` directory to preserve existing guests; additional profiles use UUID-named roots below `VirtualSandbox/Profiles/`. Each profile also has a distinct Keychain service namespace, so its cleanup cannot delete the app's primary credentials. The UI routes guest imports, removals, and launch requests through the selected profile's `AppContainerRuntime`.

`AppCloner` validates a 1–20 batch plan, stages every IPA under a temporary output directory, and moves results into place only after all clones succeed. Existing output files are never overwritten; generated archives are unsigned and must be signed before install. `GPXRouteSimulator` parses local GPX coordinates and interpolates by route distance for an in-app MapKit preview; it does not inject Core Location updates or spoof the device location.

## Concurrency

All targets compile with `swiftLanguageModes: [.v6]` and the `StrictConcurrency`/`ExistentialAny` upcoming features. UI state is `@MainActor @Observable`; long-lived services (vault, backup, signing batches, JIT) are actors, and value types crossing isolation boundaries are `Sendable`.

## Automation and release integrity

Repository automation uses `commit-hygiene.yml` to normalize pushed commit messages and `clean-merge.yml` to validate and squash-merge approved pull requests. The build workflow runs Test by default for pull requests, supports manual Test/Dev/Beta/RC/Stable dispatch, and selects Dev on `develop` and Beta on `staging`. Documentation-only changes are ignored by build and prerelease triggers. Build jobs cache SwiftPM, DerivedData, `.build`, and `Vendor/`, serialize release work by ref, and cap XcodeGen, SwiftLint, and feed-repair attempts.

The five build identities are Test (`.test`), Dev (`.dev`), Beta/Nightly (`.beta` or `.dev`), RC (`.rc`), and Stable (the production bundle identifier). `stable-release.yml` accepts versioned `vMAJOR.MINOR.PATCH` tags or manual dispatch against a tag. `nightly-beta.yml` publishes Beta, RC, Nightly, or Dev prereleases from matching tags, scheduled runs, branch pushes, or manual channel selection. Test and non-release Dev artifacts are retained as workflow artifacts; Stable is the only release marked latest.

`scripts/generate-changelog.sh` creates emoji-free, artwork-led release notes with changes, package metadata, and the IPA SHA-256. `scripts/update-repo.sh` streams the IPA through SHA-256, emits `SHA256SUMS.txt` and an OTA plist, mirrors the notes under the website release directory, and refreshes `app-repo.json` and the rolling `checksums.json` channel history. History merges the checked-in seed with up to 30 recent release manifests, de-duplicates by tag and IPA name, and retains the newest 30 entries. Releases attach the IPA, checksums, release notes, OTA plist, feed, and checksum manifest. When Pages is enabled, release jobs overlay the generated feed, notes, and manifests onto the current website; release publication succeeds independently when Pages is disabled.

The Updates screen selects Stable, Beta/RC, or Nightly/Dev. It shows the selected release notes and SHA-256 before download, streams the IPA to a temporary file, checks its advertised size and SHA-256, and only then opens the HTTPS OTA manifest. `docs/website/verify-ipa.html` and `assets/verify-ipa.js` independently hash user-selected IPAs locally in the browser and compare them with published records; package bytes are not uploaded by the verifier.
