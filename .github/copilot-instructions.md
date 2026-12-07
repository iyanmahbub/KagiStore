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

- Omit `// Created by ...` headers; start Swift files directly with `import`.
- `// MARK: -` for sections; a single-line `///` DocC comment on public APIs only.
- A one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop.
- `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when necessary, with a brief reason.

## Git & PR Discipline

- Branch from `develop` using `feat/*`, `fix/*`, `chore/*`, or `refactor/*`.
- **Commit message style:** Every commit must consist solely of a concise single-author Conventional Commit subject line (`type: summary`, imperative voice) followed by a blank line and a single 2–3 line declarative technical paragraph (maximum 250 characters total) stating the architectural decision and its impact.
- **Strict prohibitions:** Never include `## Summary`, `## Architecture`, or `## Verification` markdown headers inside commit bodies. Never write defensive or environment disclaimers (for example: "placeholders", "does not authenticate", "test step failed", or "See build run..."). Never include `Co-authored-by:` trailers, `[skip ci]` tags, trailing `(#N)` PR numbers, or hardcoded personal names in commits.
- Before pushing, amend commits as needed to remove any prohibited headers, disclaimers, trailers, tags, or suffixes.
- When work is complete, mark the PR ready with `gh pr ready <number>` and merge it unless explicitly asked to leave it open.
- **PR merging rule:** Always squash-merge with both `--subject` and `--body` passed explicitly so the squashed commit on `develop` reads like a natural human-authored senior commit and never inherits PR markdown or a `(#N)` suffix:
  ```sh
  gh pr merge <number> --squash --delete-branch --subject "<clean title>" --body "<2-3 line crisp technical paragraph>"
  ```

## Verification

Run `xcodegen generate --spec project.yml`, `swiftlint lint --strict`, and `git diff --check` before committing; run `make test` on macOS when Swift sources change. Keep verification checklists and CI run links out of commit messages and squash-merge `--body` text.

`commit-hygiene.yml` strips `Co-authored-by:` trailers and `(#N)` suffixes from pushed commits, and `dependabot-automerge.yml` / `clean-merge.yml` pass `--subject` explicitly without PR numbers. `repo-maintenance.yml` (`Repository Maintenance`) is the only sanctioned history rewrite: it re-authors `develop` under the root commit's identity, drops its own workflow file, and deletes its run log.
