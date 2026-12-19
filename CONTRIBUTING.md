# Contributing to KagiStore

Thanks for helping improve KagiStore. This document describes how to work on
the project and what a good contribution looks like.

## Ground rules

- Everything shipped from this repository is original work. Do not paste code
  from other sideloading projects, and do not reference them in code, docs, or
  commit messages.
- Never commit signing material: `.p12`, `.mobileprovision`, provisioning
  profiles, private keys, or credentials. The ignore rules catch the common
  extensions, but watch for renamed files.
- Keep user credentials out of logs. The shared logger in `KagiStoreKit`
  redacts email addresses and tokens; extend it rather than printing around it.

## Repository layout

| Path | What lives there |
| --- | --- |
| `KagiStoreKit/` | Swift package: models, networking, sources, archives, signing, sideload, device layer |
| `KagiStoreKit/Sources/` | Subsystem folders: Accounts, Apps, Automation, Backup, Certificates, Containers, Devices, Downloads, Files, IPA, Installation, JIT, Jobs, OnDevice, Provisioning, Shared, Signing, Sources, SystemServices, Tweaks, Updates |
| `KagiStore/` | The iOS app: SwiftUI views, state stores, resources |
| `KagiStoreTests/` · `KagiStoreUITests/` | App unit tests and UI flow tests |
| `Extensions/` | Share and Widgets extension targets; App Intents sources compile into the app |
| `docs/website/` | The only website in the repository (GitHub Pages) |
| `scripts/` | Build, release, and validation scripts |
| `.github/` | GitHub metadata root; the `workflows/` folder lives inside it |
| `.github/workflows/` | The workflow folder — the yml pipelines live in here, never loose under `.github/` |
| `.github/workflows/ci.yml` | Hygiene checks, kit tests, and the simulator build |
| `.github/workflows/pages.yml` | Deploys `docs/website/` to GitHub Pages |
| `.github/workflows/release.yml` | Builds and publishes the IPA on version tags |

## Development

```sh
make generate   # regenerate the Xcode project from project.yml
make check      # repository hygiene, website validation, script tests
make test       # KagiStoreKit unit tests (macOS or Linux with Swift)
make build      # debug build of the app for the simulator
```

Requirements: Xcode 16 or newer with the iOS 17 SDK, `xcodegen`, and
Python 3.10+ for the scripts. `KagiStoreKit` builds standalone with the Swift
toolchain, so most of the test suite runs without Xcode.

## Style

- Swift: 4-space indent, `camelCase` members, `PascalCase` types, doc comments
  on every public symbol. Prefer value types and explicit error enums over
  force unwraps and `try!`.
- Python: 4-space indent, type hints on public functions, `python3 -m pytest`
  style tests under `scripts/tests/`.
- HTML/CSS/JS: 2-space indent, no external CDN dependencies, everything served
  from `docs/website/`.

## Commits and pull requests

Commits use conventional prefixes (`feat:`, `fix:`, `docs:`, `test:`,
`chore:`, `ci:`) with a short imperative subject. Pull requests describe the
user-visible change, how it was tested, and any follow-up work.

Before opening a PR, run `make check` and `make test`. CI runs the same two
commands plus a simulator build.

## Reporting bugs

Use the bug report template and include the app version (Settings → About),
your device and iOS version, and whether you are on the certificate path or
the Apple ID path. Logs attached through Settings → Diagnostics are already
redacted.
