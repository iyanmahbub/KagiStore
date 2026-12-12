# Contributing

KagiStore is an iOS 17+ SwiftUI application written in Swift 6 with complete strict concurrency checking. This guide documents the project architecture, development commands, platform constraints, and contribution practices.

## Development Commands

Use the Makefile as the canonical command interface:

- `make setup` prepares repository dependencies.
- `make generate` regenerates the Xcode project from `project.yml`.
- `make core-test` resolves the checked-in local SwiftPM dependencies and runs `KagiStoreCore` tests with two parallel workers.
- `make test` dynamically selects an available iPhone simulator and runs the `KagiStore` scheme with bounded test retries.
- `make lint` runs SwiftLint in strict mode.

The `KagiStore` scheme builds the app, `KagiStoreShare`, and `KagiStoreWidgets`; its test targets are `KagiStoreUnitTests` and `KagiStoreUITests`. Inspect `project.yml` and existing workflows before selecting targets, destinations, or Xcode versions. CI uses `macos-26` with Xcode 26. Install optional local fast checks with `scripts/install-git-hooks.sh`; hooks are repository-local convenience checks and can be bypassed, so CI remains authoritative.

## Platform & Concurrency

- iOS 17.0+ and Swift 6.0, with `SWIFT_STRICT_CONCURRENCY = complete`. The floor lives in `project.yml` and `config/Base.xcconfig`; every package declares `platforms: [.iOS(.v17)]` with `swift-tools-version: 6.0`.
- Import every Swift module used directly in each source file; do not rely on transitive imports. Preserve actor isolation and `Sendable` correctness, use structured concurrency, and do not suppress Swift 6 concurrency diagnostics.
- No force unwraps (`!`), force casts (`as!`), `try!`, or implicitly unwrapped optionals. Model absence explicitly with optionals, `Result`, or thrown errors. `.swiftlint.yml` enables these opt-in rules. CI runs `swiftlint --fix` and reports remaining lint diagnostics as advisory; core tests and Xcode build/test jobs are the blocking gates. `make lint` remains strict for local pre-merge verification.
- Parse `.mobileprovision` files with `PropertyListSerialization` over `Data` (`Archives`). `CMSDecoder` is crash-prone and does not belong in the codebase.

## Modular Architecture & Layout

The local Swift package `KagiStoreCore` sits alongside the app, widget, share, and test targets. Its target dependencies follow a layered structure:

- `KagiFoundation` — pure Foundation. Domain errors, shared protocols such as `AppService`, and signing vocabulary (`RevocationStatus`, `ProvisioningDistributionKind`). No UIKit, SwiftUI, or OSLog.
- `CZstd` — the C shim over zstd decompression.
- `Archives` — ZIP/IPA reading and writing, shared by `KagiStoreMachO` and `Signing` without introducing a dependency cycle.
- `Storage` — SwiftData models, Keychain vault, configuration, logging, backup/DNS/cleanup security services.
- `KagiStoreMachO` — Mach-O parsing, Debian/IPA tweak extraction, FairPlay inspection, virtual sandbox.
- `Signing` — Apple ID and certificate signing, slimming, cloning, batch coordination.
- `KagiStoreNetwork` — feeds, transfers, OTA/AFC installation, JIT, self-update.
- `KagiStore/` (app), `KagiStoreWidgets/` (widget + Live Activity extension), `KagiStoreShare/` (share extension), `KagiStoreTests/` (unit and UI tests).

Feature code lives in `KagiStore/Features/`, exactly twelve domains: `Home`, `Discover`, `Games`, `Search`, `Sources`, `Library`, `Downloads`, `Updates`, `Studio`, `Files`, `Certificates`, `Settings`. Each domain owns its `Components/`, `Sheets/`, and `Views/` subfolders (plus domain-specific ones), and no domain carries a README — `docs/ARCHITECTURE.md` is the map.

`project.yml` is the source of truth for XcodeGen targets and source groups. Update it when adding, moving, or removing files, then regenerate the project; do not hand-edit generated project files. Avoid unnecessary single-child directories. Generated `.xcodeproj`, `.xcworkspace`, archives, IPAs, `.p12` files, and `RELEASE_NOTES.md` are not tracked.

## Dynamic Configuration

Never hardcode a username, repository name, bundle ID, URL scheme, or server URL. Settings resolve through `config/*.xcconfig` (`Brand`, `Base`, `Dev`, `Staging`, `Release`), `AppConfiguration` when the value is needed at runtime, and GitHub context (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`) in automation. A value that differs between environments belongs in xcconfig, not in Swift.

## Apple Account and Anisette Safety

Treat Apple ID credentials, pairing data, Anisette headers, provisioning data, session keys, and Keychain contents as sensitive. Never include them in logs, diagnostics, or test fixtures. Preserve GrandSlam request ordering and session continuity, including cookies, endpoint selection, header semantics, and protocol-defined cryptographic inputs. Use the endpoint catalog in `AnisetteServerModels.swift` and request paths in `AnisetteGenerator+Headers.swift` as the source of truth. A temporary service failure does not establish that stored credentials are invalid; change credential state only after an explicit user action or a definitive protocol result.

## Dynamic Branding

`config/Brand.xcconfig` is the single source of brand truth: `APP_DISPLAY_NAME`, `BASE_BUNDLE_ID`, `URL_SCHEME`, and the marketing/build versions. Nothing downstream may repeat those values as literals.

Brand artwork is generated from configuration. `scripts/generate-icons.sh` (also `make icons` and every CI build) resolves the display name from `APP_DISPLAY_NAME`, falling back to the repository name, then renders a monogram and palette derived from that string:

- every `AppIcon.appiconset` size under `KagiStore/Resources/Assets.xcassets`, with `Contents.json` regenerated alongside it.
- `docs/website/assets/favicon.png`, `docs/assets/app-icon.png` (1024×1024), `docs/assets/repo-icon.png`, and `docs/assets/banner.png`.

The committed `docs/assets/*.png` files are deterministic renderer outputs. Running `make icons` reproduces them byte for byte.

Rename the brand in `config/Brand.xcconfig`, run `make icons`, and commit the regenerated assets. The output is deterministic — no fonts, image libraries, or network access — so CI reproduces the same bytes as a local run. A master supplied by hand is treated as authoritative: `generate-icons.sh` renders a monogram only when `docs/assets/app-icon.png` is absent, so contributed artwork is never silently replaced.

### Full Rebrand

`make rebrand` rewrites the *identity* of the project, not just its artwork:

```sh
make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" \
             BUNDLE_PREFIX=com.newuser ICON=/path/to/icon.png
```

It renames every `KagiStore*` directory and file, rewrites Swift types and imports (`KagiError`, `KagiAppIntents`, the C substrate header), bundle identifiers, URL schemes, the `.kagibackup` container extension, App Group entitlements, OSLog subsystems, background-task identifiers, the license attribution, `docs/website` metadata, and GitHub URLs. `ICON` is copied to `docs/assets/{app-icon,repo-icon}.png` and the full Light/Dark/Tinted/Clear icon set is regenerated.

The tool ends with an audit that fails the run if any trace of the previous brand survives in a path or file. The three migration scripts are exempt because they necessarily name the old brand in their own replacement table. Re-run the command with the same arguments to confirm it is idempotent — a second pass reports `contents rewritten: 0`.

## Swift Source File Standards

- **1-Line File Header:** every Swift file, tests and `Package.swift` manifests included, begins with `// Copyright (c) KagiStore. All rights reserved.`, then a blank line, then `import`. It is the only file-level comment: no Xcode boilerplate such as `// Created by ...`, no file-name banners, and no multi-line license blocks. A manifest keeps its mandatory `// swift-tools-version` line first, with the header directly beneath it. The `file_header` rule in `.swiftlint.yml` enforces this under `swiftlint lint --strict`.
- The header is a legal notice and the one sanctioned literal of the product name in Swift sources. A rebrand rewrites it, together with the `file_header` entry in `.swiftlint.yml`, in a single commit.
- After the imports, use `// MARK: -` dividers to group sections, and a concise single-line `///` DocC comment on public APIs only (protocols, models, and entry points).
- Put a one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop, naming the invariant that makes it safe.
- Use `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when justified, and document the reason. Do not add comments that merely restate the code.

## Documentation

- Keep README feature descriptions limited to capabilities implemented in the repository.
- Update architecture and setup documentation when a change makes it inaccurate; do not document planned behavior as available.

## Commits and Pull Requests

- Use a concise Conventional Commit subject (`type: summary`) and include a brief technical body describing the change and its impact. Follow the checks in `commit-hygiene.yml`.
- Keep each change focused, add or update tests for behavior changes, and avoid unrelated generated files.
- Use `feat/`, `fix/`, `chore/`, or `refactor/` branch prefixes where applicable.
- Before merging, ensure required checks pass and the pull request is ready. When squash-merging, provide an explicit subject and body so the resulting history remains clear.

## Verification

Before opening a pull request, run the applicable checks:

```sh
make generate
make lint
git diff --check
```

Run `make core-test` for package changes and `make test` for app or UI changes on macOS. If platform tooling is unavailable, report the checks that could not run. Do not claim simulator, server, physical-device, or live service behavior was verified unless it was exercised.

The `maintenance.yml` workflow removes GitHub Actions artifacts older than 14 days and can be run manually when needed.
