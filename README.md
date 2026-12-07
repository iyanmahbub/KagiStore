# KagiStore

<p align="center">
  <img src="docs/website/assets/favicon.png" alt="KagiStore" width="76" height="76" />
</p>

<h1 align="center">KagiStore</h1>

<p align="center">
  Hardware-backed vault, offline persistence, and adaptive navigation for iOS
</p>

<p align="center">
  <a href="https://shields.io/badge/iOS-17.0%2B-blue?style=for-the-badge"><img src="https://shields.io/badge/iOS-17.0%2B-blue?style=for-the-badge" alt="iOS 17.0+" /></a>
  <a href="https://shields.io/badge/Swift-6.0-orange?style=for-the-badge"><img src="https://shields.io/badge/Swift-6.0-orange?style=for-the-badge" alt="Swift 6.0" /></a>
  <a href="https://shields.io/badge/Concurrency-Strict-green?style=for-the-badge"><img src="https://shields.io/badge/Concurrency-Strict-green?style=for-the-badge" alt="Strict Concurrency" /></a>
</p>

<p align="center">
  <a href="../../releases/latest"><img src="https://shields.io/badge/Stable-Release-blue?style=for-the-badge" alt="Download Stable Release" /></a>
  <a href="../../releases"><img src="https://shields.io/badge/Nightly%20%26%20Beta-purple?style=for-the-badge" alt="Nightly & Beta" /></a>
</p>

## Features

- **Local Keychain Vault:** Hardware-backed storage for signing certificates, credentials, and server tokens.
- **Offline SwiftData Persistence:** Local database caching for repositories, app packages, tweaks, and signing presets.
- **Provisioning Profile Inspector:** Direct XML property-list extraction from `.mobileprovision` CMS envelopes without legacy decoder dependencies.
- **Archive & Property List Utilities:** Built-in inspection for `.ipa`, `.deb`, and `.framework` bundles alongside structured diagnostic logging.
- **Adaptive Tab Navigation:** Configurable multi-tab SwiftUI shell with dynamic accent theming and live status widgets.

## Architecture

The KagiStore architecture is built on SwiftData for local persistence, SwiftUI for adaptive navigation, and a modular package structure separating core logic, widgets, and tests.

## Building

```bash
make setup
make icons
make generate
make test
make ipa
```

## Privacy

Zero analytics or telemetry. All data processing happens locally on the device.

## License

Copyright (c) KagiStore. All rights reserved.
