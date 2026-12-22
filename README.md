<div align="center">
  <img src="website/assets/banner.png" alt="KagiStore" width="100%" />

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

Browse apps from trusted repositories, import your own IPA packages, manage signing credentials, and install supported applications directly from your iPhone or iPad. Whether you prefer installing without a computer or building the application yourself, KagiStore gives you a unified environment for managing your sideloading workflow.

---

## Demo

<!-- Demo placeholder: replace with a verified GitHub-uploaded asset URL, or use the local asset path once website/assets/demo.mp4 or demo.gif exists.
<video src="website/assets/demo.mp4" controls width="100%"></video>
-->

---

## Installation

> **No computer required.** Install KagiStore directly on your iPhone or iPad through the official website, or download the IPA and use a compatible installer.

<p align="center">
  <a href="https://iyanmahbub.github.io/KagiStore/install.html">
    <img src="https://img.shields.io/badge/INSTALL%20NOW-Official%20Website-4A5CF2?style=for-the-badge&logo=safari&logoColor=white" alt="Install from website" />
  </a>
  <a href="https://github.com/iyanmahbub/KagiStore/releases/latest/download/KagiStore.ipa">
    <img src="https://img.shields.io/badge/DOWNLOAD-Signed%20IPA-238636?style=for-the-badge&logo=apple&logoColor=white" alt="Download signed IPA" />
  </a>
</p>

| Method | Steps |
| :--- | :--- |
| **Option 1 — OTA Installation** | Open the official installation page in Safari → Tap **Install via OTA** → Confirm the iOS installation prompt → Wait for KagiStore to install. |
| **Option 2 — Direct IPA Installation** | Download the latest KagiStore IPA → Open or share it with a compatible on-device installer → Complete the installation using the installer’s supported workflow. |
| **Option 3 — Computer-Assisted Installation** | Use a compatible computer-based sideloading tool to install the released IPA. |

<sub>*If iOS requests developer trust, go to **Settings → General → VPN & Device Management** and trust the relevant profile.*</sub>

---

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>Discover &amp; App Catalog</h3>
      <ul>
        <li><b>Unified App Catalog</b> — Browse applications from multiple trusted source feeds in one place.</li>
        <li><b>Multi-Source Support</b> — Add and manage JSON-based repositories.</li>
        <li><b>Smart Deduplication</b> — Identify duplicate apps using bundle identifiers.</li>
        <li><b>Version Awareness</b> — Keep track of available versions.</li>
        <li><b>Source Attribution</b> — Identify the publishers and repositories providing each app.</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>App &amp; Package Management</h3>
      <ul>
        <li><b>IPA Import</b> — Import existing IPA packages into KagiStore.</li>
        <li><b>Share Sheet Integration</b> — Share supported packages, profiles, certificates, and links from other apps.</li>
        <li><b>Package Staging</b> — Receive and process imported files through a dedicated staging workflow.</li>
        <li><b>Package Inspection</b> — Examine supported package metadata and binary information.</li>
        <li><b>Library Management</b> — Organize app packages and their related information.</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3 id="signing--certificates">Signing &amp; Certificates</h3>
      <ul>
        <li><b>P12 Certificate Import</b> — Import your own signing certificates.</li>
        <li><b>Provisioning Profile Management</b> — Import and use provisioning profiles.</li>
        <li><b>On-Device Signing</b> — Sign supported packages directly on your device.</li>
        <li><b>Apple Account Authentication</b> — Authenticate using a user-configured relay.</li>
        <li><b>Entitlement Processing</b> — Handle application entitlements during signing.</li>
        <li><b>CMS Signing Structures</b> — Process CMS-based signing data.</li>
        <li><b>Secure Credential Storage</b> — Store signing secrets using Apple’s Keychain.</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>Installation &amp; Delivery</h3>
      <ul>
        <li><b>On-Device Installation</b> — Install supported packages through the device workflow.</li>
        <li><b>Tunnel-Based Delivery</b> — Use structured installation stages through supported device connections.</li>
        <li><b>OTA Installation</b> — Publish and install using iOS <code>itms-services</code> manifests.</li>
        <li><b>IPA Export</b> — Export prepared packages for alternative installation workflows.</li>
        <li><b>Unified Pipeline</b> — Coordinate package validation, signing, packaging, and delivery.</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Signing Maintenance</h3>
      <ul>
        <li><b>Profile Expiry Awareness</b> — Track provisioning-profile expiration.</li>
        <li><b>Profile Refresh Workflow</b> — Support documented profile renewal operations.</li>
        <li><b>Signing Readiness</b> — Surface relevant readiness information and next steps.</li>
      </ul>
      <h3>Native iOS Integration</h3>
      <ul>
        <li><b>Share Extension</b> — Receive supported files and links from other apps.</li>
        <li><b>Home Screen Widgets</b> — Access supported app information through widgets.</li>
        <li><b>Shortcuts &amp; App Intents</b> — Integrate supported actions with Apple’s automation ecosystem.</li>
        <li><b>URL Scheme</b> — Open supported app routes using <code>kagistore://</code>.</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>Device &amp; Developer Tools</h3>
      <ul>
        <li><b>Device Pairing Records</b> — Manage stored pairing information.</li>
        <li><b>JIT Utilities</b> — Access JIT-related scripts and tooling.</li>
        <li><b>GPX Location Playback</b> — Use GPX-based location simulation.</li>
        <li><b>Binary Inspection</b> — Inspect supported architectures and linked libraries.</li>
        <li><b>FairPlay Detection</b> — Identify FairPlay encryption information.</li>
        <li><b>Profile Coverage Inspection</b> — Examine profile coverage against application teams.</li>
      </ul>
    </td>
  </tr>
</table>

### Feature-Wise Reference Sources

These repositories are architectural and capability references for the areas below. They are not source feeds, and their inclusion does not claim that KagiStore contains copied code.

- **On-Device Signing, Certs & Entitlements:** [RyukSign](https://github.com/faroukbmiled/RyukSign), [Ksign](https://github.com/Nyasami/Ksign), [KorSign](https://github.com/korboybeats/KorSign), [DefianceSign](https://github.com/Ventspew/DefianceSign)
- **Storefront UI, IPA Import & Library Flows:** [feather](https://github.com/claration/feather), [NexStore](https://github.com/NexSideloading/NexStore)
- **Device Pairing, Provisioning & Delivery:** Odysseus (search reference), [SignOs](https://github.com/ihateios/SignOs)
- **Inspection & Developer Tooling:** [Quill](https://github.com/NuzProjects/Quill)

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

See the [security policy](SECURITY.md) and [project website](website/index.html) for more information.

---

## Useful Links

- [Official website](https://iyanmahbub.github.io/KagiStore/)
- [Installation page](https://iyanmahbub.github.io/KagiStore/install.html)
- [Latest release](https://github.com/iyanmahbub/KagiStore/releases/latest)
- [Source code](https://github.com/iyanmahbub/KagiStore)
- [Security policy](SECURITY.md)

## License

KagiStore is licensed under the **GNU General Public License v3.0**. See [LICENSE](LICENSE) for the license terms and warranty disclaimer.

KagiStore is not affiliated with Apple Inc.
