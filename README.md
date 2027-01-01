<div align="center">
  <img src="docs/website/assets/banner.png" alt="KagiStore" width="100%" />

  <h2>KagiStore</h2>
  <p><strong>Your Apps. Your Sources. Your Signing.</strong></p>
  <p>A native iOS storefront and advanced sideloading workspace.</p>
  <p>
    <a href="https://iyanmahbub.github.io/KagiStore/">Website</a> ·
    <a href="https://github.com/iyanmahbub/KagiStore/releases">Releases</a> ·
    <a href="https://github.com/iyanmahbub/KagiStore">Source</a>
  </p>
  <p>iOS 17+ · Swift 6 · GPL-3.0</p>
</div>

---

## Overview

KagiStore brings app discovery, package management, signing credentials and installation handoff together in one iPhone and iPad app.

The five main tabs are **Today, Games, Apps, Library and Search**. Settings and advanced tools are available through the Profile Hub.

## Features

### Storefront & Sources
- Browse apps, games, categories, collections and charts.
- Add, manage, refresh, import and export app sources.
- Search and filter catalogues by source, developer, category and compatibility.

### IPA & Package Management
- Import IPA files through Files, share sheet and supported app routes.
- Inspect package metadata, Mach-O binaries, dependencies, entitlements and provisioning profiles.
- Validate, extract, edit supported metadata, clone and export packages.

### Signing Studio
- Use **Quick Sign** or the full **Signing Studio** with a shared signing pipeline.
- Review signing identities, provisioning profiles, bundle assignments and entitlements.
- Run supported Native, Standard, Core and automatic signing routes.
- Verify signed output and review signing history and diagnostics.
- Save per-app signing preferences with fingerprint-based identity selection.

### Certificates & Apple Account
- Import and export P12 identities, provisioning profiles and supported certificate ZIP bundles.
- Check certificate validity, expiry, fingerprints, team matching and profile compatibility.
- Manage Apple Account sessions, two-factor challenges and developer-team selection.
- Configure user-managed Anisette endpoints and inspect endpoint readiness and health.

### App Library
- Organize imported apps with search, sorting, lifecycle filters and app details.
- Validate, compare, replace, share, export and remove packages.
- Review source-backed update candidates and available rollback snapshots.

### Installation & Device Tools
- Review installation readiness, device capabilities and operation status.
- Export verified signed IPAs and prepare supported OTA installation handoffs.
- Import and manage pairing records and inspect connection diagnostics.

### Backup, Automation & Diagnostics
- Create and restore encrypted backups and `.kagivault` archives.
- Validate backup contents and recover or retry interrupted restore operations.
- Use supported Shortcuts, App Intents and widgets for app and download workflows.
- Review app-wide logs, activity history, download status and package diagnostics.
- Access GPX route utilities and supported JIT/guest-container management surfaces.

### Native iOS Experience
- Five-tab navigation and a Profile Hub for settings and account tools.
- Shared design tokens, adaptive layouts and system file/share integrations.
- English and Bengali localisations, Share Extension and widgets.

## Limitations

Some advanced capabilities are not yet operational or device-verified:

- Apple Developer Portal certificate issuance and provisioning-profile creation.
- Direct paired-device installation, live installed-app listing and remote profile renewal.
- Real-device JIT activation and guest-app execution.
- End-to-end Xcode build and real-device acceptance are not claimed by this README.

KagiStore reports unsupported operations as unavailable rather than presenting them as successful. Signing code, tests and UI surfaces do not by themselves prove a complete device workflow.

## Installation

There is no verified signed IPA release artifact available yet. Installation currently requires an external signing and delivery route.

- **Development build:** Mac, compatible Xcode and an Apple Account.
- **TestFlight:** Apple Developer Program membership and an approved TestFlight build.
- **Ad Hoc:** Paid membership, registered device UDID, certificate and provisioning profile.
- **Build from source:** macOS, compatible Xcode, XcodeGen and Python 3.

See the [first-install guide](docs/installation/first-install.md), [release workflow](docs/installation/release-workflow.md) and [distribution eligibility guide](docs/installation/distribution-eligibility.md).

## Build from Source

~~~bash
git clone https://github.com/iyanmahbub/KagiStore.git
cd KagiStore
make generate
make build
make test
make check
make archive
~~~

The Xcode project is generated from **project.yml**. The deployment target is iOS 17.0.

## Project Structure

- **KagiStore/** — SwiftUI app, navigation and feature screens.
- **KagiStoreKit/** — domain models and core services.
- **Extensions/** — Share and Widget extensions.
- **KagiStoreTests/** and **KagiStoreUITests/** — app and UI tests.
- **KagiStoreKit/Tests/** — domain-package tests.
- **docs/** — project, installation and website documentation.

## Security

Credentials and signing identities use Keychain-backed storage. Package imports and archive extraction are validated, and backup archives use an encrypted format.

Report security issues according to **SECURITY.md**.

## License

KagiStore is licensed under the **GNU General Public License v3.0**. See **LICENSE** and **NOTICE** for licence and third-party attribution details.

KagiStore is not affiliated with Apple Inc.
