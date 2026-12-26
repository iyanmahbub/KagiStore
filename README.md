<div align="center">
  <img src="docs/website/assets/banner.png" alt="KagiStore" width="100%" />

  <h3>Your Apps. Your Sources. Your Signing.</h3>
  <p>
    A powerful on-device iOS storefront and sideloading toolkit.<br />
    Discover, manage, sign, and install apps — all from one place.
  </p>

  <p>
    <a href="https://iyanmahbub.github.io/KagiStore/">
      <img src="https://img.shields.io/badge/Website-Visit%20KagiStore-4A5CF2?style=for-the-badge&logo=safari&logoColor=white" alt="Website" />
    </a>
    <a href="https://github.com/iyanmahbub/KagiStore/releases/latest">
      <img src="https://img.shields.io/badge/Download-Latest%20Release-238636?style=for-the-badge&logo=apple&logoColor=white" alt="Download" />
    </a>
    <a href="https://github.com/iyanmahbub/KagiStore">
      <img src="https://img.shields.io/badge/Source-GitHub-24292F?style=for-the-badge&logo=github&logoColor=white" alt="GitHub" />
    </a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/Platform-iOS%2017%2B-000000?style=flat-square&logo=apple" alt="iOS 17+" />
    <img src="https://img.shields.io/badge/Language-Swift%206-F05138?style=flat-square&logo=swift" alt="Swift 6" />
    <img src="https://img.shields.io/badge/License-GPL--3.0-blue?style=flat-square" alt="GPL-3.0" />
  </p>

  <p>
    <a href="#demo">Demo</a> •
    <a href="#features">Features</a> •
    <a href="#installation">Installation</a> •
    <a href="#signing--certificates">Signing</a> •
    <a href="#build-from-source">Build</a> •
    <a href="#roadmap">Roadmap</a> •
    <a href="#security--privacy">Security</a>
  </p>
</div>

---

## What is KagiStore?

**KagiStore** is an on-device iOS storefront designed to bring app discovery, source management, package handling, code signing, and installation into one cohesive experience.

Browse apps from trusted repositories, import your own IPA packages, manage signing credentials, and drive the install pipeline from your iPhone or iPad: export a signed package, hand it to iOS over an OTA manifest, or install directly when a device transport is authenticated. What iOS will accept is decided by your certificate and provisioning profile, so KagiStore keeps those decisions visible instead of hiding them.

---

## Demo

<!-- Demo placeholder: replace with a verified GitHub-uploaded asset URL, or use the local asset path once docs/website/assets/demo.mp4 or demo.gif exists.
<video src="docs/website/assets/demo.mp4" controls width="100%"></video>
-->

---

## Installation

There is no app store listing and no prebuilt package published yet, so the
repository does not offer a download link. Which route works for you depends on
your Apple account:

| Route | You need | Result |
| :--- | :--- | :--- |
| **Development build** | A Mac, Xcode, and any Apple ID | Runs on your device. Seven-day profile on a free account, one year on a paid one. |
| **TestFlight** | Apple Developer Program membership, a Mac | Apple serves the build to invited testers. 90 days per build. |
| **Ad Hoc** | Membership, the device UDID registered in your team | A package signed for that device, delivered over HTTPS or a cable. |
| **Build from source** | A Mac, Xcode, an Apple ID added to Xcode | `make generate` then `make build`; archive with `make archive`. |

iOS installs only packages whose signature chains to a trusted certificate and
whose provisioning profile covers the app and, for Ad Hoc or development, the
device. No route here bypasses that, and KagiStore does not claim to.

- Step-by-step routes and recovery: [docs/installation/first-install.md](docs/installation/first-install.md)
- Release workflow, signing secrets and how a release becomes *verified*: [docs/installation/release-workflow.md](docs/installation/release-workflow.md)
- Availability in Bangladesh and why EU alternative distribution does not apply: [docs/installation/distribution-eligibility.md](docs/installation/distribution-eligibility.md)

<p align="center">
  <a href="https://iyanmahbub.github.io/KagiStore/install.html">
    <img src="https://img.shields.io/badge/READ%20THE-Installation%20Guide-4A5CF2?style=for-the-badge&logo=safari&logoColor=white" alt="Read the installation guide" />
  </a>
  <a href="https://github.com/iyanmahbub/KagiStore/releases">
    <img src="https://img.shields.io/badge/CHECK-Releases-59606d?style=for-the-badge&logo=github&logoColor=white" alt="Check releases" />
  </a>
</p>

<sub>*If iOS asks you to trust a developer, open **Settings → General → VPN & Device Management** and trust the profile you signed with.*</sub>

---

## Features

### Discover & App Catalog

- **Unified App Catalog** — Browse applications from multiple trusted source feeds in one place.
- **Multi-Source Support** — Add and manage JSON-based repositories.
- **Smart Deduplication** — Identify duplicate apps using bundle identifiers.
- **Version Awareness** — Keep track of available versions.
- **Source Attribution** — Identify the publishers and repositories providing each app.

### App & Package Management

- **IPA Import** — Import existing IPA packages into KagiStore.
- **Share Sheet Integration** — Share supported packages, profiles, certificates, and links from other apps.
- **Package Staging** — Receive and process imported files through a dedicated staging workflow.
- **Package Inspection** — Examine supported package metadata and binary information.
- **Library Management** — Organize app packages and their related information.

<a id="signing--certificates"></a>

### Signing & Certificates

- **P12 Certificate Import** — Import your own signing certificates.
- **Provisioning Profile Management** — Import and use provisioning profiles.
- **On-Device Signing** — Sign supported packages directly on your device.
- **Apple Account Authentication** — Authenticate using a user-configured relay.
- **Entitlement Processing** — Handle application entitlements during signing.
- **CMS Signing Structures** — Process CMS-based signing data.
- **Secure Credential Storage** — Store signing secrets using Apple’s Keychain.

### Installation & Delivery

- **On-Device Installation** — Install supported packages through the device workflow.
- **Tunnel-Based Delivery** — Use structured installation stages through supported device connections.
- **OTA Installation** — Publish and install using iOS `itms-services` manifests.
- **IPA Export** — Export prepared packages for alternative installation workflows.
- **Unified Pipeline** — Coordinate package validation, signing, packaging, and delivery.

### Signing Maintenance

- **Profile Expiry Awareness** — Track provisioning-profile expiration.
- **Profile Refresh Workflow** — Support documented profile renewal operations.
- **Signing Readiness** — Surface relevant readiness information and next steps.

### Native iOS Integration

- **Share Extension** — Receive supported files and links from other apps.
- **Home Screen Widgets** — Access supported app information through widgets.
- **Shortcuts & App Intents** — Integrate supported actions with Apple’s automation ecosystem.
- **URL Scheme** — Open supported app routes using `kagistore://`.

### Device & Developer Tools

- **Device Pairing Records** — Manage stored pairing information.
- **JIT Utilities** — Access JIT-related scripts and tooling.
- **GPX Location Playback** — Use GPX-based location simulation.
- **Binary Inspection** — Inspect supported architectures and linked libraries.
- **FairPlay Detection** — Identify FairPlay encryption information.
- **Profile Coverage Inspection** — Examine profile coverage against application teams.

---

## Roadmap

> *The following are development goals, not claims of currently available functionality.*

- Advanced source discovery and catalog intelligence.
- More comprehensive signing and provisioning diagnostics.
- Improved installation recovery and resilience.
- Advanced batch operations and download management.
- IPA customization and tweak management.
- Expanded device management and automation.
- Additional installation and file-transfer compatibility.

---

## Build from Source

<details>
<summary><b>Project Requirements &amp; Commands</b></summary>

<br />

**Requirements:** iOS 17 or later · macOS with compatible Xcode · Swift 6 · XcodeGen · Python 3

```bash
git clone https://github.com/iyanmahbub/KagiStore.git
cd KagiStore

make generate   # Generate the Xcode project
make build      # Build the project
make test       # Run tests
make check      # Run repository checks
make archive    # Create a release archive
```

Build configurations are Dev, Beta, and Release. App display name, bundle identifiers, application group, URL scheme, repository URLs, and release filename are defined in `config/branding.json`; run `scripts/rebrand.sh` to update shared settings, asset metadata, and eligible Swift headers.

</details>

<details>
<summary><b>Project Structure</b></summary>

<br />

- `KagiStore/` contains SwiftUI screens, app state, and composition.
- `KagiStoreKit/` contains reusable domain logic and platform services.
- `Extensions/` contains Share and Widget extensions; App Intents are part of the app target.
- `KagiStoreTests/`, `KagiStoreUITests/`, and `KagiStoreKit/Tests/` contain test suites.

The app composes services in `AppEnvironment`. The package does not import UI frameworks. Installation, signing, and downloads use their existing queues and service boundaries.

</details>

---

## Security & Privacy

Apple ID authentication requires a relay configured by the user. Signing and certificate secrets are stored in Keychain. Package extraction and file transfers validate paths and integrity before use.

See the [security policy](SECURITY.md) and [project website](docs/website/index.html) for more information.

---

## Useful Links

- [Official website](https://iyanmahbub.github.io/KagiStore/)
- [Installation guide](https://iyanmahbub.github.io/KagiStore/install.html)
- [Release status](https://iyanmahbub.github.io/KagiStore/releases.html)
- [Latest release](https://github.com/iyanmahbub/KagiStore/releases/latest)
- [Source code](https://github.com/iyanmahbub/KagiStore)
- [Security policy](SECURITY.md)

## License

KagiStore is licensed under the **GNU General Public License v3.0**. See [LICENSE](LICENSE) for the license terms and warranty disclaimer.

KagiStore is not affiliated with Apple Inc.
