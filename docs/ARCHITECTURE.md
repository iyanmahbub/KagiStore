# Architecture

KagiStore is an iOS 17+ Swift 6 application. XcodeGen generates the Xcode project from `project.yml`; build settings live in `config/`. All reusable logic lives in **one local Swift package, `KagiStoreCore`**, split into layered targets, and the app, widget, and share targets depend on those products.

```
KagiStore/
├── KagiStoreCore/            # SwiftPM package (swift-tools-version 6.0)
│   ├── Sources/
│   │   ├── Domain/           # KagiStoreDomain: errors, shared protocols, signing vocabulary
│   │   ├── CZstd/            # C shim over zstd decompression
│   │   ├── Archives/         # ZIP/IPA reading + writing
│   │   ├── Storage/          # SwiftData, Keychain vault, configuration, logging, security tooling
│   │   ├── MachO/            # Mach-O parsing, Debian/IPA tweak extraction, virtual sandbox
│   │   ├── Signing/          # Apple ID + certificate signing, slimming, cloning, batch runs
│   │   └── Network/          # feeds, transfers, OTA/AFC installation, JIT, self-update
│   └── Tests/                # StorageTests, MachOTests, SigningTests, NetworkTests
├── KagiStore/                # app target
│   ├── App/                  # entry point, container, tab router, shortcuts, clipboard
│   ├── Core/                 # automation, intents, debug menu
│   ├── DesignSystem/         # shared controls
│   └── Features/             # 12 domain modules
├── KagiStoreWidgets/         # widget + Live Activity extension
├── KagiStoreShare/           # share extension
└── KagiStoreTests/           # app-level unit and UI tests
```

## Package layers

Dependencies flow in one direction only:

| Target | Depends on |
| --- | --- |
| `KagiStoreDomain` | — |
| `CZstd` | — |
| `Archives` | `KagiStoreDomain` |
| `Storage` | `KagiStoreDomain` |
| `MachO` | `Archives`, `CZstd`, `KagiStoreDomain`, `Storage` |
| `Signing` | `Archives`, `MachO`, `KagiStoreDomain`, `Storage`, `Zsign` |
| `Network` | `Archives`, `MachO`, `Signing`, `KagiStoreDomain`, `Storage` |

`Archives` exists so both `MachO` and `Signing` can build archives without a cycle: signing embeds tweaks into archives, while archive extraction also needs to reason about Mach-O payloads. Everything above `Storage` is UI-free and testable with `swift test --package-path KagiStoreCore`.

## Feature domains

`KagiStore/Features/` holds exactly twelve domains, each with the subfolders it needs:

| Domain | Contents |
| --- | --- |
| `Home` | dashboard, onboarding, health banner |
| `Discover` | storefront, featured carousel, app detail |
| `Games` | pairing records, JIT sessions, app-container handoff |
| `Search` | cross-corpus search over catalog, library, tweak vault |
| `Sources` | repository management, combined news, refresh pipeline |
| `Library` | installed apps, signing sheet, expiry badges |
| `Downloads` | transfer queue with speed/ETA and Live Activity mirroring |
| `Updates` | version comparison, skip/hold policy, batch updates |
| `Studio` | tweak vault, IPA modifier, binary inspector |
| `Files` | Wi-Fi transfer, local HTTPS installer, storage maintenance |
| `Certificates` | accounts, cards, connectivity, health |
| `Settings` | about, appearance, automation, backup, connectivity, diagnostics, security, signing |

Feature folders contain no README files; the table above and `CONTRIBUTING.md` are the reference.

## Concurrency

All targets compile with `swiftLanguageModes: [.v6]` and the `StrictConcurrency`/`ExistentialAny` upcoming features. UI state is `@MainActor @Observable`; long-lived services (vault, backup, signing batches, JIT) are actors, and value types crossing isolation boundaries are `Sendable`.

## Automation

Repository automation uses `commit-hygiene.yml` to normalize pushed commit messages and `clean-merge.yml` to sanitize and squash-merge approved pull requests. Both derive repository identity from GitHub context. Builds run on every push and pull request.
