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

### Accounts
Connect an Apple ID through a configured account relay and manage the local account session.

- Review account state and the device's Anisette information.
- Keep relay configuration explicit; KagiStore does not operate an account relay.

### Activity
See the work KagiStore is doing across downloads, signing, and installation.

- Follow operation status and progress without leaving the active workflow.
- Open the relevant item from its activity entry.

### Automation
Expose supported app actions to iOS Shortcuts and App Intents.

- Use system integrations to start supported workflows.
- Keep automation behavior aligned with the same in-app services.

### Backup
Export and restore supported local app data.

- Create portable backups and choose what to restore.
- Review the backup before applying it to the current installation.

### Certificates
Import a `.p12` and provisioning profile, or use an Apple ID through a configured relay.

- Review team, App ID, entitlements, and expiry.
- Select the identity used by signing and profile renewal.

### Containers
Inspect supported app containers and their contents on device.

- Browse container files and metadata.
- Use the available device services to access app data.

### Devices
Manage device information and device-service connections.

- Review paired-device records and connection state.
- Use the device tunnel for supported on-device installation workflows.

### Files
Browse and manage files available to KagiStore.

- Open, inspect, and organize supported local files.
- Hand IPA and TIPA archives into the import workflow.

### Games
Browse the catalog's games in a dedicated surface.

- Search and filter game listings from configured sources.
- Open details and continue to download or installation.

### Import
Bring app packages and related files into the local workflow.

- Select IPA/TIPA archives through Files or a share handoff.
- Inspect package metadata before signing or installation.

### Installation
Move a package from validation through delivery in one explicit pipeline.

- Validate, download, inspect, sign, package, and deliver.
- Choose a device tunnel, OTA manifest handoff, or export to Files.

### JIT
Use the supported JIT workflows and script runner.

- Configure and launch supported JIT-enabled apps.
- Run scripts with the available on-device tools.

### Library
Keep track of imported apps and their installation state.

- Review package metadata, signing identity, and profile expiry.
- Check for updates from configured sources and manage downloads.

### On-device
Use developer services available locally on the iPhone.

- Inspect supported on-device services and capabilities.
- Keep operations on the device where the platform permits it.

### Profile
Manage the app's profile and account-related destinations.

- Review profile information and signing setup.
- Jump to the relevant account or certificate controls.

### Search
Find apps across the configured catalog.

- Search app names and developers, then refine by category.
- Open a result's details without leaving the browse flow.

### Settings
Tune KagiStore's appearance and supported app behavior.

- Configure themes, user tint, feature toggles, and quick actions.
- Review app information and loopback settings.

### Signing
Sign packages locally with the identity you control.

- Rewrite entitlements, embed provisioning profiles, and build code directories.
- Assemble CMS-signed packages ready for installation.

### Store
Browse one or many source feeds in a merged catalog.

- Add and manage feeds, search across them, and read release notes.
- Open details, start downloads, and continue to installation.

### Tools
Use device utilities for pairing, networking, and location simulation.

- Import and export pairing records and configure loopback VPN.
- Run a JIT script or load a GPX route for simulated location.

### Tweaks
Browse and manage supported tweak packages.

- Inspect package details and compatibility information.
- Use the available installation workflow for supported packages.

### Updates
Keep sources, apps, and provisioning profiles current.

- Refresh catalog data and check for app updates.
- Renew supported provisioning profiles before expiry, respecting account limits.

### Extensions
Use KagiStore's iOS extensions and system integrations.

- Share files into KagiStore and access supported App Intents.
- Keep download activity visible with the home-screen widget.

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
