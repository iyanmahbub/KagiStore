# KagiStore — Copilot Instructions

Apply these standards to every change. `docs/CONTRIBUTING.md` carries the same rules in more detail.

## Platform & Strict Concurrency

- iOS 17.0+, Swift 6.0, `SWIFT_STRICT_CONCURRENCY = complete`.
- No force unwraps (`!`), force casts (`as!`), `try!`, or implicitly unwrapped optionals; `.swiftlint.yml` enforces this in strict mode.
- Never use `CMSDecoder` for `.mobileprovision` parsing — use `PropertyListSerialization` over `Data`.

## Modular Architecture & Layout

- Six local Swift packages: `CoreDomain` (pure Foundation only), `CoreInfrastructure`, `SigningEngine`, `TweakEngine`, `InstallerEngine`, `TransferServer` — plus `KagiStore/`, `KagiStoreWidgets/`, and `KagiStoreTests/`.
- Update `project.yml` for any file add, move, or removal; never edit the generated project.
- Avoid single-child subdirectories that collapse on GitHub. Keep generated `.xcodeproj`, `.xcworkspace`, `.p12`, and `RELEASE_NOTES.md` out of git.

## Dynamic Configuration & Branding

- Never hardcode usernames, repository names, bundle IDs, URL schemes, server URLs, or static brand logos.
- Resolve settings through `config/*.xcconfig`, `AppConfiguration`, and dynamic GitHub/runtime variables (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`).
- `config/Brand.xcconfig` owns `APP_DISPLAY_NAME`, `BASE_BUNDLE_ID`, and `URL_SCHEME`. Artwork is never edited by hand: `scripts/generate-icons.sh` / `make icons` derives the monogram, palette, app icons, favicon, and release banner from that display name, falling back to the repository name.

## Minimal Technical Comments

- **1-Line File Header:** every Swift file begins with `// Copyright (c) KagiStore. All rights reserved.`, a blank line, then `import`. A `Package.swift` manifest keeps `// swift-tools-version` on line 1 with the header directly beneath it. No `// Created by ...` boilerplate or multi-line license blocks; the `file_header` rule in `.swiftlint.yml` enforces it.
- `// MARK: -` dividers for sections; a concise single-line `///` DocC comment on public APIs only.
- A one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop.
- `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when necessary, with a brief reason.

## Progressive README Feature Tracking

- Every feature pull request must update the `## Features` section in `README.md` to reflect **only currently implemented capabilities** in the repository.
- Add or update feature bullets incrementally; do not list planned or hypothetical features.
- The feature list must match the exact bullets specified in the task requirements for the current state of the repository.

## Git & PR Discipline

- Branch from `develop` using `feat/*`, `fix/*`, `chore/*`, or `refactor/*`.
- **Single-Author Senior Commit Standard:** Every commit must consist solely of a concise single-author Conventional Commit subject line (`type: summary`, imperative voice) followed by a blank line and a single 2–3 line declarative technical paragraph (maximum 250 characters total) stating the architectural decision and its impact.
- **Zero AI/Bot Footprints:** Never include `## Summary`, `## Architecture`, or `## Verification` markdown headers inside commit bodies. Never write defensive or environment disclaimers (for example: "placeholders", "does not authenticate", "test step failed", or "See build run..."). Never include `Co-authored-by:` trailers, `[skip ci]` tags, trailing `(#N)` PR numbers, or hardcoded personal names in commits.
- Always run `git commit --amend` before pushing if any tool appends a `Co-authored-by:` trailer, and amend away any other prohibited headers, disclaimers, tags, or suffixes. If a hook re-adds the trailer, amend with `--no-verify` and an explicit message.
- **Clean Merge Rule:** When work is complete, mark the PR ready with `gh pr ready <number>` and merge it immediately, unless explicitly asked to leave it open. Always squash-merge with both `--subject` and `--body` passed explicitly so the squashed commit on `develop` reads like a natural human-authored senior commit and never inherits PR markdown or a `(#N)` suffix:
  ```sh
  gh pr merge <number> --squash --delete-branch --subject "<clean title>" --body "<2-3 line crisp technical paragraph>"
  ```

## Verification

Run `xcodegen generate --spec project.yml`, `swiftlint lint --strict`, and `git diff --check` before committing; run `make test` on macOS when Swift sources change. Keep verification checklists and CI run links out of commit messages and squash-merge `--body` text.

`commit-hygiene.yml` strips `Co-authored-by:` trailers and `(#N)` suffixes from pushed commits, and `dependabot-automerge.yml` / `clean-merge.yml` pass `--subject` explicitly without PR numbers. `repo-maintenance.yml` (`Repository Maintenance`) is the only sanctioned history rewrite: it re-authors `develop` under the root commit's identity, drops its own workflow file, and deletes its run log.
