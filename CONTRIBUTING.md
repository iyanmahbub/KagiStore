# Contributing

KagiStore is an iOS 17+ app written in Swift 6 with complete strict concurrency checking. Changes should read like they came from a senior iOS engineer: small, idiomatic, and deliberate. The rules below cover the parts that are easy to get subtly wrong.

## Platform & Concurrency

- iOS 17.0+ and Swift 6.0, with `SWIFT_STRICT_CONCURRENCY = complete`. The floor lives in `project.yml` and `config/Base.xcconfig`; every package declares `platforms: [.iOS(.v17)]` with `swift-tools-version: 6.0`.
- No force unwraps (`!`), force casts (`as!`), `try!`, or implicitly unwrapped optionals. Model absence explicitly with optionals, `Result`, or thrown errors. `.swiftlint.yml` enables these as opt-in rules on top of the default set, with `--strict` promoting every warning to an error in CI so there is nowhere for them to hide.
- Parse `.mobileprovision` files with `PropertyListSerialization` over `Data` (`Archives`). `CMSDecoder` is crash-prone and does not belong in the codebase.

## Modular Architecture & Layout

One local Swift package, `KagiStoreCore`, sits alongside the app, widget, share, and test targets. Its targets stack in one direction:

- `KagiFoundation` — pure Foundation. Domain errors, shared protocols such as `AppService`, and signing vocabulary (`RevocationStatus`, `ProvisioningDistributionKind`). No UIKit, SwiftUI, or OSLog.
- `CZstd` — the C shim over zstd decompression.
- `Archives` — ZIP/IPA reading and writing; exists so `KagiStoreMachO` and `Signing` can both depend on it without a cycle.
- `Storage` — SwiftData models, Keychain vault, configuration, logging, backup/DNS/cleanup security services.
- `KagiStoreMachO` — Mach-O parsing, Debian/IPA tweak extraction, FairPlay inspection, virtual sandbox.
- `Signing` — Apple ID and certificate signing, slimming, cloning, batch coordination.
- `KagiStoreNetwork` — feeds, transfers, OTA/AFC installation, JIT, self-update.
- `KagiStore/` (app), `KagiStoreWidgets/` (widget + Live Activity extension), `KagiStoreShare/` (share extension), `KagiStoreTests/` (unit and UI tests).

Feature code lives in `KagiStore/Features/`, exactly twelve domains: `Home`, `Discover`, `Games`, `Search`, `Sources`, `Library`, `Downloads`, `Updates`, `Studio`, `Files`, `Certificates`, `Settings`. Each domain owns its `Components/`, `Sheets/`, and `Views/` subfolders (plus domain-specific ones), and no domain carries a README — `docs/ARCHITECTURE.md` is the map.

`project.yml` is the source of truth: update it whenever you add, move, or remove a file, and regenerate rather than hand-editing the project. Keep the tree flat enough to read — avoid single-child subdirectories that collapse into one row on GitHub. Generated `.xcodeproj`, `.xcworkspace`, archives, IPAs, `.p12` files, and `RELEASE_NOTES.md` stay out of git.

## Dynamic Configuration

Never hardcode a username, repository name, bundle ID, URL scheme, or server URL. Settings resolve through `config/*.xcconfig` (`Brand`, `Base`, `Dev`, `Staging`, `Release`), `AppConfiguration` when the value is needed at runtime, and GitHub context (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`) in automation. A value that differs between environments belongs in xcconfig, not in Swift.

## Dynamic Branding

`config/Brand.xcconfig` is the single source of brand truth: `APP_DISPLAY_NAME`, `BASE_BUNDLE_ID`, `URL_SCHEME`, and the marketing/build versions. Nothing downstream may repeat those values as literals.

Brand artwork is generated, never hand-drawn or committed as a static logo. `scripts/generate-icons.sh` (also `make icons`, and every CI build) resolves the display name from `APP_DISPLAY_NAME`, falling back to the repository name, then renders a monogram and palette derived from that string:

- every `AppIcon.appiconset` size under `KagiStore/Resources/Assets.xcassets`, with `Contents.json` regenerated alongside it.
- `docs/website/assets/favicon.png`, `docs/assets/app-icon.png` (1024×1024), `docs/assets/repo-icon.png`, and `docs/assets/banner.png`.

The committed `docs/assets/*.png` files are the deterministic output of that renderer, so a
clean `make icons` reproduces them byte for byte.

Rename the brand in `config/Brand.xcconfig`, run `make icons`, and commit the regenerated assets. The output is deterministic — no fonts, image libraries, or network access — so CI reproduces the same bytes as a local run. A master supplied by hand is treated as authoritative: `generate-icons.sh` renders a monogram only when `docs/assets/app-icon.png` is absent, so contributed artwork is never silently replaced.

### Full Zero-Trace Rebrand

`make rebrand` rewrites the *identity* of the project, not just its artwork:

```sh
make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" \
             BUNDLE_PREFIX=com.newuser ICON=/path/to/icon.png
```

It renames every `KagiStore*` directory and file, rewrites Swift types and imports (`KagiError`, `KagiAppIntents`, the C substrate header), bundle identifiers, URL schemes, the `.kagibackup` container extension, App Group entitlements, OSLog subsystems, background-task identifiers, the license attribution, `docs/website` metadata, and GitHub URLs. `ICON` is copied to `docs/assets/{app-icon,repo-icon}.png` and the full Light/Dark/Tinted/Clear icon set is regenerated.

The tool ends with an audit that fails the run if any trace of the previous brand survives in a path or file. The three migration scripts are exempt because they necessarily name the old brand in their own replacement table. Re-run the command with the same arguments to confirm it is idempotent — a second pass reports `contents rewritten: 0`.

## Minimal Technical Comments

- **1-Line File Header:** every Swift file, tests and `Package.swift` manifests included, begins with `// Copyright (c) KagiStore. All rights reserved.`, then a blank line, then `import`. It is the only file-level comment: no Xcode boilerplate such as `// Created by ...`, no file-name banners, and no multi-line license blocks. A manifest keeps its mandatory `// swift-tools-version` line first, with the header directly beneath it. The `file_header` rule in `.swiftlint.yml` enforces this under `swiftlint lint --strict`.
- The header is a legal notice and the one sanctioned literal of the product name in Swift sources. A rebrand rewrites it, together with the `file_header` entry in `.swiftlint.yml`, in a single commit.
- After the imports, use `// MARK: -` dividers to group sections, and a concise single-line `///` DocC comment on public APIs only (protocols, models, and entry points).
- Put a one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop, naming the invariant that makes it safe.
- Reach for `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when the alternative is worse, and say why. No comments that restate the code.

## Progressive README Feature Tracking

- Every feature pull request must update the `## Features` section in `README.md` to reflect **only currently implemented capabilities** in the repository.
- Add or update feature bullets incrementally; do not list planned or hypothetical features.
- The feature list must match the exact bullets specified in the task requirements for the current state of the repository.

These rules are permanent. They apply to every commit, every pull request, and every automated history rewrite in this repository.

- Branch from `develop` with `feat/*`, `fix/*`, `chore/*`, or `refactor/*`, and keep one branch to one change.
- **Single-Author Senior Commit Standard:** Every commit must consist solely of a concise single-author Conventional Commit subject line (`type: summary`, imperative voice, under ~72 characters) followed by a blank line and a 2–3 line declarative technical paragraph (maximum 250 characters total). Explain the architectural decision and its impact in plain prose — never a changelog or bullet list.
- **Zero AI/Bot Footprints:** Commit messages and squash-merge commit bodies must never contain:
  - markdown section headers such as `## Summary`, `## Architecture`, or `## Verification`,
  - defensive or environment disclaimers (such as "placeholders", "does not authenticate", "test step failed", or "See build run..."),
  - a trailing PR number such as `(#42)`,
  - a `Co-authored-by:` trailer,
  - a `[skip ci]` tag,
  - hardcoded personal names, handles, or email addresses.
- Tools and local hooks can append a `Co-authored-by:` trailer unprompted. Always run `git commit --amend` before pushing if one appears, and amend away any other prohibited headers, disclaimers, tags, or suffixes. Check with `git log -1 --format=%B`. If a hook re-adds the trailer on `--amend --no-edit`, amend with `--no-verify` and an explicit message instead.
- **Attribution trailers are a hard failure.** `Co-authored-by:`, `Co-developed-by:`, `Assisted-by:`, `Generated-by:`, and any other AI-assistant attribution trailer are rejected outright — this is not a style preference and will not be amended in for you. `commit-hygiene.yml` inspects every commit in the push or pull request and fails the run when one is present, so a message that slipped through locally is blocked before it can merge.
- **Every feature and fix commit needs a body and tests.** The subject line alone is never sufficient. State the change and its implementation impact in one or two plain technical sentences, and land the behaviour with matching coverage in `KagiStoreCore/Tests/` (or `KagiStoreTests/` for app-level surfaces). A commit that changes runtime behaviour without a corresponding test is incomplete; `commit-hygiene.yml` fails an empty body, and review is expected to catch missing tests.
- **Clean Merge Rule:** When work is complete, mark the PR ready with `gh pr ready <number>` and merge it immediately, unless explicitly asked to leave it open. Always pass both `--subject` and `--body` explicitly when squash-merging so GitHub never copies the PR description into the commit body or appends a `(#N)` suffix, keeping every squashed commit on `develop` formatted like a natural human-authored senior commit:
  ```sh
  gh pr merge <number> --squash --delete-branch --subject "<clean title>" --body "<2-3 line crisp technical paragraph>"
  ```
- The merge `--subject` and `--body` are the squashed commit message. Never let the tool invent them, never include `(#N)`, and keep the combined message within the 250-character limit.

## Verification

Before opening a PR:

```sh
xcodegen generate --spec project.yml
swiftlint lint --strict
git diff --check
```

On macOS, run `make test` when Swift sources change. On other hosts, run `git diff --check`. Keep detailed verification checklists and CI run links out of commit messages and squash-merge `--body` text. `commit-hygiene.yml` fails the run when a pushed or proposed commit still carries a `Co-authored-by:` or other AI attribution trailer, or when a commit body is empty, and it amends away a `(#N)` suffix; `clean-merge.yml` applies the same sanitization to PR titles before squashing — so a clean history is enforced by tooling as well as review.

`Repository Maintenance` (`repo-maintenance.yml`, manual dispatch on `develop`) re-authors history into a small set of commits using the identity of the root commit, and removes its own workflow file and run log so the rewrite leaves no trace. Do not recreate that workflow's effect by hand.
