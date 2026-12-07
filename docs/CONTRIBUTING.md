# Contributing

KagiStore is an iOS 17+ app written in Swift 6 with complete strict concurrency checking. Changes should read like they came from a senior iOS engineer: small, idiomatic, and deliberate. The rules below cover the parts that are easy to get subtly wrong.

## Platform & Concurrency

- iOS 17.0+ and Swift 6.0, with `SWIFT_STRICT_CONCURRENCY = complete`. The floor lives in `project.yml` and `config/Base.xcconfig`; every package declares `platforms: [.iOS(.v17)]` with `swift-tools-version: 6.0`.
- No force unwraps (`!`), force casts (`as!`), `try!`, or implicitly unwrapped optionals. Model absence explicitly with optionals, `Result`, or thrown errors. `.swiftlint.yml` runs only these rules, plus `file_header`, in `strict` mode so there is nowhere for them to hide.
- Parse `.mobileprovision` files with `PropertyListSerialization` over `Data` (`ArchiveUtilities` in `CoreInfrastructure`). `CMSDecoder` is crash-prone and does not belong in the codebase.

## Modular Architecture & Layout

Six local Swift packages sit alongside the app, widget, and test targets:

- `CoreDomain` — pure Foundation. Domain errors and shared protocols such as `AppService`. No UIKit, SwiftUI, or OSLog.
- `CoreInfrastructure` — logging, archives, and serialization helpers.
- `SigningEngine`, `TweakEngine`, `InstallerEngine`, `TransferServer` — capability boundaries that depend only on `CoreDomain` and `CoreInfrastructure`.
- `KagiStore/` (app), `KagiStoreWidgets/` (widget extension), `KagiStoreTests/` (unit and UI tests).

`project.yml` is the source of truth: update it whenever you add, move, or remove a file, and regenerate rather than hand-editing the project. Keep the tree flat enough to read — avoid single-child subdirectories that collapse into one row on GitHub. Generated `.xcodeproj`, `.xcworkspace`, archives, IPAs, `.p12` files, and `RELEASE_NOTES.md` stay out of git.

## Dynamic Configuration

Never hardcode a username, repository name, bundle ID, URL scheme, or server URL. Settings resolve through `config/*.xcconfig` (`Brand`, `Base`, `Dev`, `Staging`, `Release`), `AppConfiguration` when the value is needed at runtime, and GitHub context (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`) in automation. A value that differs between environments belongs in xcconfig, not in Swift.

## Dynamic Branding

`config/Brand.xcconfig` is the single source of brand truth: `APP_DISPLAY_NAME`, `BASE_BUNDLE_ID`, `URL_SCHEME`, and the marketing/build versions. Nothing downstream may repeat those values as literals.

Brand artwork is generated, never hand-drawn or committed as a static logo. `scripts/generate-icons.sh` (also `make icons`, and every CI build) resolves the display name from `APP_DISPLAY_NAME`, falling back to the repository name, then renders a monogram and palette derived from that string:

- `KagiStore/Resources/MasterIcon.png` at 1024×1024 and every `AppIcon.appiconset` size, with `Contents.json` regenerated alongside it.
- `docs/website/assets/favicon.png` and `docs/website/assets/release-banner.png`.

Rename the brand in `config/Brand.xcconfig`, run `make icons`, and commit the regenerated assets. The output is deterministic — no fonts, image libraries, or network access — so CI reproduces the same bytes as a local run.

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

On macOS, run `make test` when Swift sources change. On other hosts, run `git diff --check`. Keep detailed verification checklists and CI run links out of commit messages and squash-merge `--body` text. `commit-hygiene.yml` amends any pushed commit that still carries a `Co-authored-by:` trailer or `(#N)` suffix, and `clean-merge.yml` applies the same sanitization to PR titles before squashing — so a clean history is enforced by tooling as well as review.

`Repository Maintenance` (`repo-maintenance.yml`, manual dispatch on `develop`) re-authors history into a small set of commits using the identity of the root commit, and removes its own workflow file and run log so the rewrite leaves no trace. Do not recreate that workflow's effect by hand.
