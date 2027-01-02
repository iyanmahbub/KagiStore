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

KagiStore brings app discovery, package management, signing credentials and installation tools together in one iPhone and iPad app.

The five main tabs are **Today, Games, Apps, Library and Search**. Settings and advanced tools are available through the Profile Hub.

## Features

### Storefront & Sources
- Browse featured apps, games, categories, collections, charts and app details.
- Discover, add, edit, refresh, import and export app sources.
- Browse source news and recommendations.
- Search and filter catalogues by source, developer, category and compatibility.
- Install supported packages from repositories and GitHub releases.

### IPA & Package Management
- Import IPA files through Files, share sheet, clipboard prompts and supported app routes.
- Inspect package metadata, Mach-O binaries, dependencies, entitlements and provisioning profiles.
- Validate, extract, modify supported package metadata, clone and export packages.
- Review package manifests, dependency graphs and compatibility information.
- Track durable extraction jobs and recover supported interrupted operations.

### Signing Studio
- Use **Quick Sign**, batch signing or the full **Signing Studio**.
- Review signing identities, provisioning profiles, bundle assignments and entitlements.
- Run supported Native, Standard, Core and automatic signing routes.
- Apply supported package modifications and tweak injection workflows.
- Verify signed output and review signing history, live logs and diagnostics.
- Save per-app signing preferences with fingerprint-based identity selection.

### Certificates & Apple Account
- Import and export P12 identities, provisioning profiles and supported certificate ZIP bundles.
- Check certificate validity, expiry, fingerprints, team matching and profile compatibility.
- Manage certificate lifecycle, duplicate identities and saved signing references.
- Manage Apple Account sessions, two-factor challenges and developer-team selection.
- Configure user-managed Anisette endpoints and inspect endpoint readiness and health.
- Configure App Store Connect API credentials and review Developer Portal readiness.

### App Library & Updates
- Organize imported apps with search, sorting, lifecycle filters, notes and app details.
- Validate, compare, replace, share, export and remove packages, including supported batch actions.
- Review source-backed update candidates and choose available releases.
- Keep supported rollback snapshots and inspect app compatibility information.
- Track download queues, progress, retryable failures and download history.

### Installation & Device Tools
- Review first-install setup, installation readiness, route plans and target capabilities.
- Manage paired devices and pairing records, and inspect connection and transport diagnostics.
- Use connection repair guidance and supported device discovery workflows.
- Export verified signed IPAs and prepare supported OTA or external installer handoffs.
- Access on-device installation, local HTTPS and LiveContainer handoff surfaces where supported.

### Files, On-Device & Containers
- Browse the app's managed file workspace and use supported local web/file management tools.
- Inspect on-device services, local connectivity and installation handoff status.
- Manage guest-app/container records and related configuration surfaces.
- Review JIT session readiness and supported handoff tools.

### Tweaks & Package Customization
- Browse and manage supported tweak packages, presets and per-app options.
- Inspect package compatibility and dependency information.
- Use supported injection, persistence and recovery workflows.

### Automation & Widgets
- Use Shortcuts and App Intents for supported source refresh, downloads, signing and install-queue status.
- Access widgets for library, downloads, source refresh and certificate expiry.
- View download progress and supported Live Activity and Control Centre actions.
- Configure supported automation rules and background refresh behaviour.

### Diagnostics & Utilities
- Review app-wide diagnostic logs, activity history, self-tests and suggested remedies.
- Inspect device, signing, package, installation and certificate health.
- Use batch cloning, URL scheme testing, location and GPX route utilities.
- Review system status and troubleshoot supported connection workflows.

### Native iOS Experience
- Five-tab navigation and a Profile Hub for settings, sources and account tools.
- Onboarding and first-install setup flows.
- App Lock with supported device authentication.
- Appearance preferences, adaptive layouts and shared design components.
- English and Bengali localisations, Share Extension, widgets and Spotlight library indexing.
- Certificate-expiry notifications and supported background tasks.

### Backup & Recovery
- Create and restore encrypted backups and `.kagivault` archives.
- Back up supported app data, settings, sources, signing identities, profiles and pairing records.
- Validate backup contents and recover or retry interrupted restore operations.
- Use protected credential storage and supported migration/recovery workflows.

## Limitations

The presence of an interface or implementation component does not mean every workflow is available on every device. Some advanced capabilities are not yet operational or device-verified:

- Apple Developer Portal certificate issuance and provisioning-profile creation may be unavailable depending on account access and service support.
- Direct paired-device installation and live installed-app listing require a compatible, authenticated device transport and have not been fully device-verified.
- Remote provisioning-profile renewal is not supported through the current device transport.
- Real-device JIT activation and guest-app execution are not claimed as fully operational.
- Apple Account authentication may require a correctly configured Anisette service.
- End-to-end Xcode build and real-device acceptance are not claimed by this README.

KagiStore reports unsupported operations as unavailable rather than presenting them as successful. Feature availability depends on iOS version, device capabilities, account permissions and external services.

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
- **Extensions/** — Share, Packet Tunnel, App Intents and Widget extensions.
- **KagiStoreTests/** and **KagiStoreUITests/** — app and UI tests.
- **KagiStoreKit/Tests/** — domain-package tests.
- **docs/** — project, installation and website documentation.

## Security

Credentials and signing identities use Keychain-backed storage. Package imports and archive extraction are validated, backup archives use an encrypted format, and diagnostic logging includes sensitive-data protections.

Report security issues according to **SECURITY.md**.

## License

KagiStore is licensed under the **GNU General Public License v3.0**. See **LICENSE** and **NOTICE** for licence and third-party attribution details.

KagiStore is not affiliated with Apple Inc.
