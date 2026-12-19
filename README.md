<p align="center">
  <img src="docs/assets/app-icon.png" alt="KagiStore" width="96" height="96" />
</p>

<h1 align="center">KagiStore</h1>

<p align="center">
  An on-device iOS storefront: discover apps from sources you trust, sign them
  with your own certificate or Apple ID, and install them without a computer.
</p>

<p align="center">
  <a href="../../releases/latest">Releases</a> ·
  <a href="docs/website/index.html">Website</a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="SECURITY.md">Security</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue?style=flat-square" alt="iOS 17.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat-square" alt="Swift 6" />
  <img src="https://img.shields.io/badge/license-GPL--3.0-green?style=flat-square" alt="GPL-3.0" />
</p>

---

KagiStore is a native iOS app and a Swift package that together replace the
usual "plug into a computer" sideloading workflow. It reads app feeds, keeps a
local library, signs packages with a certificate you control, and hands signed
packages to the device for installation — all on the phone.

## Features

| Area | What KagiStore does |
| --- | --- |
| **Store** | Browse one or many source feeds at once, search across them, read release notes, open an app's detail page, and start a download or install. |
| **Sources** | Add feeds by URL, QR handoff, or bulk import (text/JSON lists), reorder and disable them without deleting, export your list, and merge everything into one deduplicated catalog. |
| **Library** | Import IPA/TIPA archives from Files, inspect their metadata before anything is signed, track installed apps, their signing identity, and their expiry date. |
| **Downloads** | A resumable download queue with progress, pause/resume/cancel, integrity verification, and a home-screen widget that keeps the queue visible off-screen. |
| **Certificates** | Import a `.p12` plus its provisioning profile, or sign in with your Apple ID through a configured account relay. Review team, App ID, entitlements, and expiry at a glance. |
| **Signing** | A pure-Swift pipeline that rewrites entitlements, embeds profiles, builds code directories, and produces CMS-signed packages ready for installation. |
| **Install** | One pipeline with explicit stages — validate, download, inspect, sign, package, deliver — over three channels: device tunnel, OTA manifest handoff, and file export. |
| **Tools** | Pairing record import/export, loopback VPN configuration, JIT script runner, and GPX location routes. |
| **Refresh** | Renew provisioning profiles in place before they expire, with scheduling that respects free-account limits. |
| **Website** | Install guides, loopback configuration, an IPA handoff page, and the app's source feed — all static, all in `docs/website/`. |

## Installation

The website in [`docs/website/`](docs/website/) is the distribution surface:

- **Direct install** — the release workflow publishes a signed IPA and an OTA
  manifest; the install page hands the link to the system installer.
- **Source feed** — add `source.json` from the website to KagiStore's
  sources to receive KagiStore's own update feed.
- **Build from source** — see [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

```sh
git clone https://github.com/iyanmahbub/KagiStore.git
cd KagiStore
make generate && make build
```

## Repository layout

```
KagiStoreKit/        Swift package — core of the product
  Sources/           subsystem folders: Accounts, Apps, Automation,
                     Backup, Certificates, Containers, Devices,
                     Downloads, Files, IPA, Installation, JIT, Jobs,
                     OnDevice, Provisioning, Shared, Signing, Sources,
                     SystemServices, Tweaks, Updates
  Tests/             unit suites per area (KagiStoreKitTests target)
KagiStore/           iOS app target (SwiftUI, resources, intents)
KagiStoreTests/      unit tests against the app target
KagiStoreUITests/    UI flow tests
Extensions/          Share and Widgets extension targets; App Intents
                     sources compile into the app target
config/              xcconfig per build flavor (Dev/Beta/Release)
docs/
  ARCHITECTURE.md    how the pieces fit together
  website/           the only website; GitHub Pages serves this directory
scripts/             build, release, and validation scripts
.github/
  workflows/         CI, Pages, release, and unsigned-IPA pipelines
    ci.yml           hygiene checks, kit tests, simulator build
    pages.yml        deploys docs/website to GitHub Pages
    release.yml      builds and publishes the IPA on version tags
    unsigned-ipa.yml builds an unsigned testing IPA on every push
project.yml          xcodegen manifest for app, extensions, and tests
```

## How signing works

KagiStore never sees your Apple ID password unless you point it at your own
account relay. The certificate path is fully local: import a `.p12`, pair it
with a provisioning profile, and the signing signer in `KagiStoreKit` does the
rest — entitlement rewriting, profile embedding, code directory generation,
and CMS signature assembly. See [docs/SIGNING.md](docs/SIGNING.md).

## How installation works

The install pipeline is one state machine with three delivery channels:

1. **Device tunnel** — through a loopback VPN to this iPhone's own developer
   services (the route that needs no computer on iOS 27+).
2. **OTA manifest** — an `itms-services` handoff served from the website or a
   local server, which the system installer picks up.
3. **Export** — a signed package written to Files for manual installation.

Details in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Development

```sh
make check   # hygiene, website validation, script tests
make test    # KagiStoreKit unit tests
make build   # simulator build of the app
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full workflow.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). Not affiliated with
Apple Inc.
