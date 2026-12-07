# Contributing

KagiStore is an iOS 17+ app written in Swift 6 with complete strict concurrency checking. Changes should read like they came from a senior iOS engineer: small, idiomatic, and deliberate. The rules below cover the parts that are easy to get subtly wrong.

## Platform & Concurrency

- iOS 17.0+ and Swift 6.0, with `SWIFT_STRICT_CONCURRENCY = complete`. The floor lives in `project.yml` and `config/Base.xcconfig`; every package declares `platforms: [.iOS(.v17)]` with `swift-tools-version: 6.0`.
- No force unwraps (`!`), force casts (`as!`), `try!`, or implicitly unwrapped optionals. Model absence explicitly with optionals, `Result`, or thrown errors. `.swiftlint.yml` runs only these rules in `strict` mode so there is nowhere for them to hide.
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

## Minimal Technical Comments

- Start Swift files directly with `import`; skip `// Created by ...` headers.
- Use `// MARK: -` to group sections, and a single-line `///` DocC comment on public protocols, models, and entry points only.
- Put a one-line `// Thread-safe:` or `// SAFETY:` above `@unchecked Sendable`, `nonisolated(unsafe)`, or C/pointer interop, naming the invariant that makes it safe.
- Reach for `// TODO: [Module] ...` or `// swiftlint:disable:next <rule>` only when the alternative is worse, and say why. No comments that restate the code.

## Git & PR Discipline

- Branch from `develop` with `feat/*`, `fix/*`, `chore/*`, or `refactor/*`, and keep one branch to one change.
- Write single-author Conventional Commits. No `Co-authored-by:` trailers, no `[skip ci]` tags, no trailing `(#N)` PR numbers. Subject in the imperative, motivation and compatibility impact in the body.
- Structure the pull request with `## Summary`, `## Architecture`, and `## Verification`.
- Merge with a clean squash subject:
  ```sh
  gh pr merge --squash --delete-branch --subject "<clean title>"
  ```

## Verification

Before opening a PR:

```sh
xcodegen generate --spec project.yml
swiftlint lint --strict
git diff --check
```

On macOS, run `make test` when Swift sources change. On other hosts, run `git diff --check` and note the untested gap in the PR. `commit-hygiene.yml` amends any pushed commit that still carries a `Co-authored-by:` trailer or `(#N)` suffix, and `clean-merge.yml` applies the same sanitization to PR titles before squashing — so a clean history is enforced by tooling as well as review.
