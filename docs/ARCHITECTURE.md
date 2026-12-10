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
| `CoreSigner` | `KagiFoundation` |

`KagiStoreArchives` lets both `KagiStoreMachO` and `Signing` build archives without a dependency cycle: signing embeds tweak payloads, while archive extraction also needs to inspect Mach-O files. Everything above `Storage` is UI-free and testable with `swift test --package-path KagiStoreCore`.

## Signing engines

The app presents three signing engines. `Standard` preserves the imported-certificate compatibility path and existing tweak injection. `Native` owns Free Apple ID authentication, device registration, development-profile provisioning, and Apple-platform cryptographic primitives. Its C core uses CommonCrypto and Security for SHA-256 and detached CMS operations, inspects Mach-O and ZIP/ZIP64 data, and offers imported-symbol rebinding for the current process. `Core` is the in-house signing boundary under `Sources/Core`; its complete IPA backend is not active yet.

Automatic selection uses Core when an active implementation is available, then Native for a usable Free Apple ID identity, then Standard for a usable imported certificate. A fallback attempt is kept out of the user-facing error when a later engine succeeds. The existing Standard workflow remains intact while Core is inactive.

Separately licensed component materials are retained under `KagiStoreCore/Legal/`, outside the Swift source tree. They remain part of the repository for license compliance.

## Feature domains

`KagiStore/Features/` holds twelve domains, each with the subfolders it needs:

| Domain | Contents |
| --- | --- |
| `Home` | Dashboard, onboarding, health banner |
| `Discover` | Storefront, featured carousel, app detail |
| `Games` | Pairing records, JIT sessions, app-container handoff |
| `Search` | Cross-corpus search over catalog, library, tweak vault; Spotlight handoff |
| `Sources` | Repository management, combined news, refresh pipeline |
| `Library` | Signing, batch clone creation, isolated virtual-container profiles, expiry badges |
| `Downloads` | Transfer queue with speed/ETA and Live Activity mirroring |
| `Updates` | Version comparison, skip/hold policy, batch updates |
| `Studio` | Tweak vault, IPA modifier, binary inspector, local GPX route preview |
| `Files` | LAN transfer, local HTTPS manifest/certificate tooling, storage maintenance |
| `Certificates` | Accounts, profile-authorized entitlements, extensions, connectivity, health |
| `Settings` | Adaptive accent/icon presets, about, automation, backup, diagnostics, security, signing |

Feature folders contain no README files; this guide and `CONTRIBUTING.md` are the reference. The root shell exposes five primary tabs: `Discover`, `Library`, `Home`, `Certificates`, and `Search`. Settings and Downloads are app-wide presentations, while other domains remain reachable from their owning screens and Settings. Spotlight stores only app names, bundle identifiers, versions, and origin labels, then routes an activity into Library-scoped Search.

`AppTheme.Preset` owns the persisted accent-to-icon mapping. Theme colors drive the shell tint, and Xcode's alternate-app-icon asset sets pair the non-default presets with KagiStore artwork. The default Store Blue preset keeps the bundled primary icon; selecting a different preset updates the alternate icon only when the sync preference is enabled. Existing `accentColor` settings are migrated to the closest named preset.

## Profile and file workflows

`VirtualContainerProfileStore` persists profile metadata under Application Support. The default profile resolves to the legacy `Documents/VirtualSandbox` directory to preserve existing guests; additional profiles use UUID-named roots below `VirtualSandbox/Profiles/`. Each profile also has a distinct Keychain service namespace, so its cleanup cannot delete the app's primary credentials. The UI routes guest imports, removals, and launch requests through the selected profile's `AppContainerRuntime`.

`AppCloner` validates a 1–20 batch plan, stages every IPA under a temporary output directory, and moves results into place only after all clones succeed. Existing output files are never overwritten; generated archives are unsigned and must be signed before install. `GPXRouteSimulator` parses local GPX coordinates and interpolates by route distance for an in-app MapKit preview; it does not inject Core Location updates or spoof the device location.

## Concurrency

All package targets compile with Swift 6 language mode and strict concurrency checking. UI state is `@MainActor @Observable`; long-lived services (vault, backup, signing batches, JIT) are actors, and value types crossing isolation boundaries are `Sendable`.

## Automation and release integrity

Repository automation uses `commit-hygiene.yml` to normalize pushed commit messages and `clean-merge.yml` to validate and squash-merge approved pull requests. The build workflow runs Test by default for pull requests, supports manual Test/Dev/Beta/RC/Stable dispatch, and selects Dev on `develop` and Beta on `staging`. Documentation-only changes are ignored by build and prerelease triggers. Build jobs cache SwiftPM, DerivedData, `.build`, and local build inputs, serialize release work by ref, and cap XcodeGen, SwiftLint, and feed-repair attempts.

The five build identities are Test (`.test`), Dev (`.dev`), Beta/Nightly (`.beta` or `.dev`), RC (`.rc`), and Stable (the production bundle identifier). `stable-release.yml` accepts versioned `vMAJOR.MINOR.PATCH` tags or manual dispatch against a tag. `nightly-beta.yml` publishes Beta, RC, Nightly, or Dev prereleases from matching tags, scheduled runs, branch pushes, or manual channel selection. Test and non-release Dev artifacts are retained as workflow artifacts; Stable is the only release marked latest.

`scripts/generate-changelog.sh` creates artwork-led release notes with changes, package metadata, and the IPA SHA-256. `scripts/update-repo.sh` streams the IPA through SHA-256, emits `SHA256SUMS.txt` and an OTA plist, mirrors the notes under the website release directory, and refreshes `app-repo.json` and the rolling `checksums.json` channel history. History merges the checked-in seed with up to 30 recent release manifests, de-duplicates by tag and IPA name, and retains the newest 30 entries. Releases attach the IPA, checksums, release notes, OTA plist, feed, and checksum manifest. When Pages is enabled, release jobs overlay the generated feed, notes, and manifests onto the current website; release publication succeeds independently when Pages is disabled.

The Updates screen selects Stable, Beta/RC, or Nightly/Dev. It shows the selected release notes and SHA-256 before download, streams the IPA to a temporary file, checks its advertised size and SHA-256, and only then opens the HTTPS OTA manifest. `docs/website/verify-ipa.html` and `assets/verify-ipa.js` independently hash user-selected IPAs locally in the browser and compare them with published records; package bytes are not uploaded by the verifier.
