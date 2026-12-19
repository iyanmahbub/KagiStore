# Developing KagiStore

## Requirements

- macOS with Xcode 15 or newer (iOS 17 SDK)
- [xcodegen](https://github.com/yonaskolb/XcodeGen) — `brew install xcodegen`
- Python 3.10+ for repository scripts
- Node 18+ for website JavaScript checks (optional locally, required in CI)

Swift Package Manager builds and tests the core without Xcode:

```sh
swift test --package-path KagiStoreKit
```

## Getting started

```sh
git clone https://github.com/iyanmahbub/KagiStore.git
cd KagiStore
make generate    # KagiStore.xcodeproj from project.yml
make build       # simulator build
make check       # hygiene + website + script tests
make test        # KagiStoreKit unit tests
```

Install the repository hooks once per checkout:

```sh
make hooks
```

`pre-commit` runs the hygiene and website checks; `pre-push` runs the
script test suite.

## Repository layout

```
KagiStoreKit/            the package: everything testable
  Sources/               subsystem folders: Accounts, Apps, Automation,
                         Backup, Certificates, Containers, Devices,
                         Downloads, Files, IPA, Installation, JIT,
                         Jobs, OnDevice, Provisioning, Shared,
                         Signing, Sources, SystemServices, Tweaks,
                         Updates
  Tests/                 unit suites per area (KagiStoreKitTests target)
KagiStore/               iOS app target (SwiftUI)
KagiStoreTests/          unit tests against the app target
KagiStoreUITests/        UI flow tests
Extensions/              Share and Widgets extension targets; App
                         Intents sources compile into the app target
config/                  xcconfig per build flavor (Dev/Beta/Release)
docs/                    ARCHITECTURE.md SIGNING.md DEVELOPMENT.md
docs/website/            the only website; GitHub Pages serves this
scripts/                 validation, feed generation, IPA build
.github/
  workflows/             CI, Pages, release, unsigned IPA
    ci.yml               hygiene, kit tests, simulator build
    pages.yml            deploys docs/website to GitHub Pages
    release.yml          IPA build and publish on version tags
    unsigned-ipa.yml     unsigned testing IPA on every push
project.yml              xcodegen manifest for app, extensions, tests
```

## Build flavors

`project.yml` defines three configurations whose xcconfig files set the
bundle identifier suffix, URL scheme, and feed URL:

| Configuration | Bundle identifier   | Scheme      |
| ------------- | ------------------- | ----------- |
| Dev           | `app.kagistore.ios.dev` | `kagistore` |
| Beta          | `app.kagistore.ios.beta`| `kagistore` |
| Release       | `app.kagistore.ios`     | `kagistore` |

Select the flavor in Xcode after `make generate`.

## Deep links

`kagistore://` URLs handled by `DeepLinkRouter`:

| URL | Effect |
| --- | ------ |
| `kagistore://install?url=<https IPA>` | queue a remote install |
| `kagistore://source?url=<https feed>` | add a source |
| `kagistore://app?id=<bundle id>` | open app detail |
| `kagistore://refresh` | refresh all sources |
| `kagistore://library` `…/downloads` `…/certificates` `…/pairing` `…/jit` `…/location` `…/settings` `…/loopback` | navigate to the tab |

## Repository rules

Two checks run in CI and the pre-commit hook and encode the project's
layout contract:

- `scripts/check_repo.py` — no root-level website directory and no stale
  references to one, no identifiers belonging to sibling projects, no
  legacy bundle identifiers, required files present.
- `scripts/check_website.py` — every local link in `docs/website/`
  resolves, `source.json` is valid and points at release assets, no
  localhost links, JavaScript parses.
- `scripts/generate_feed.py --check` — the committed release feed
  matches what the generator produces (timestamps ignored).

Run everything with `make check`.

## Releasing

1. Bump the version in `project.yml`, `config/*.xcconfig`, and
   `CHANGELOG.md`.
2. Tag: `git tag v1.2.0 && git push --tags`.
3. The release workflow builds the IPA with `scripts/build_ipa.sh`,
   refreshes `docs/website/source.json` with the real size and SHA-256,
   creates the GitHub release, and uploads the IPA, OTA manifest, and
   feed.
4. The Pages workflow republishes the site whenever `docs/website/`
   changes.

## Testing strategy

- **KagiStoreKit tests** run on any host with Swift: archive fixtures
  are crafted in code (ZIP round trips, DER sequences, Mach-O headers,
  provisioning profiles), so no binary fixtures live in the repository.
- **Script tests** (`scripts/tests/`) cover the repository checks
  themselves against temporary fixture trees, plus the real tree.
- **No network** is required by any test.
