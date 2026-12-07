# KagiStore — Copilot Instructions

Follow these standards for every change. They mirror `docs/CONTRIBUTING.md`; that file and this file are the only instruction sources. Do not create AI-named root files such as `AGENTS.md` or `CLAUDE.md`.

## Platform & Concurrency

- Target iOS 17.0+ and Swift 6.0 with `SWIFT_STRICT_CONCURRENCY = complete` (see `project.yml`, `config/Base.xcconfig`, `Packages/*/Package.swift`).
- Never use force-unwraps (`!`), force-casts (`as!`), force-try (`try!`), or implicitly unwrapped optionals. `.swiftlint.yml` enforces this in strict mode.
- Never use `CMSDecoder` for `.mobileprovision` parsing. Use `PropertyListSerialization` over `Data` instead.

## Architecture & Layout

- Keep isolated local Swift Packages: `CoreDomain` (pure Foundation only), `CoreInfrastructure`, `SigningEngine`, `TweakEngine`, `InstallerEngine`, `TransferServer`, alongside `KagiStore/`, `KagiStoreWidgets/`, and `KagiStoreTests/`.
- Avoid single-child subdirectories that collapse in GitHub's file tree.
- Never commit `.xcodeproj`, `.xcworkspace`, `.p12`, or `RELEASE_NOTES.md`.

## Pre-Commit Verification

- Update `project.yml` whenever adding, moving, or removing files.
- Before committing, run `xcodegen generate`, `swiftlint lint --strict`, and `git diff --check`. On macOS also run `make test` when Swift changes.

## Dynamic Configuration

- Never hardcode personal usernames, repository names, bundle IDs, URL schemes, or server URLs.
- Resolve settings through `config/*.xcconfig`, `AppConfiguration`, and dynamic GitHub/runtime variables (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`).

## Minimal Code Comments

- Omit Xcode boilerplate headers (`// Created by...`); start Swift files directly with `import`.
- Use `// MARK: -` for structural grouping and concise single-line `///` DocC comments on public protocols, models, and entry points only.
- Add a single-line `// Thread-safe:` or `// SAFETY:` comment above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop.
- Use strictly scoped `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` with a brief technical reason only when necessary.

## Git & Pull Request Workflow

- Branch from `develop` using `feat/*`, `fix/*`, `chore/*`, or `refactor/*`.
- Write single-author Conventional Commits with zero `Co-authored-by:` trailers, `[skip ci]` tags, trailing `(#N)` PR numbers, or hardcoded personal names.
- Open a single PR targeting `develop` structured with `## Summary`, `## Architecture`, and `## Verification` in crisp engineering prose. Merge immediately via `gh pr merge --squash --delete-branch --subject "<clean title>"`, always passing `--subject` explicitly without `(#N)`, and conclude with a concise file-by-file summary of changes.

## Zero-PR-Number Enforcement

- `.github/workflows/commit-hygiene.yml` and `.github/workflows/dependabot-automerge.yml` strip any trailing ` (#[0-9]+)` suffix from commit subjects and remove all `Co-authored-by:` trailers so no PR number ever appears in `git log`.
