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

## Dynamic Configuration

- Never hardcode usernames, repository names, bundle IDs, URL schemes, or server URLs.
- Resolve settings through `config/*.xcconfig`, `AppConfiguration`, and dynamic GitHub/runtime variables (`github.repository`, `github.repository_owner`, `GITHUB_REPOSITORY`).

## Minimal Technical Comments

- Omit `// Created by ...` headers; start Swift files directly with `import`.
- `// MARK: -` for sections; a single-line `///` DocC comment on public APIs only.
- A one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop.
- `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when necessary, with a brief reason.

## Git & PR Discipline

- Branch from `develop` using `feat/*`, `fix/*`, `chore/*`, or `refactor/*`.
- Single-author Conventional Commits: no `Co-authored-by:` trailers, `[skip ci]` tags, or trailing `(#N)` numbers.
- Structure PRs with `## Summary`, `## Architecture`, and `## Verification`; merge via `gh pr merge --squash --delete-branch --subject "<clean title>"`.

## Verification

Run `xcodegen generate --spec project.yml`, `swiftlint lint --strict`, and `git diff --check` before committing; run `make test` on macOS when Swift sources change.

`commit-hygiene.yml` strips `Co-authored-by:` trailers and `(#N)` suffixes from pushed commits, and `dependabot-automerge.yml` / `clean-merge.yml` pass `--subject` explicitly without PR numbers.
