<p align="center">
  <img src="docs/website/assets/favicon.png" alt="KagiStore" width="80" height="80" />
</p>

<h1 align="center">KagiStore</h1>

<p align="center">A private iOS storefront for discovering, organizing, and managing apps from trusted repositories.</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue?style=flat-square" alt="iOS 17.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat-square" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/Strict%20Concurrency-enabled-green?style=flat-square" alt="Strict Concurrency" />
</p>

## Download

[![Download Stable Release](https://img.shields.io/badge/Download-Stable%20Release-blue?style=flat-square)](../../releases/latest) — Install the latest production release.

[![Nightly & Beta](https://img.shields.io/badge/Nightly-%26%20Beta-purple?style=flat-square)](../../releases) — Preview current development and beta builds.

## Features

- **Dual Signing Engine (Certificate + Free Apple ID):** Sign `.ipa` packages on-device using `.p12` + `.mobileprovision` identities via C/C++ `Zsign`, or sign in with a Free Apple ID using Anisette v3 headers, local RSA/EC keypair generation, device UDID registration, and 7-day development profiles.
- **Live Apple OCSP Revocation & UDID Checking:** Query Apple's OCSP responders (`http://ocsp.apple.com/...`) with cryptographic signature verification, inspect certificate capabilities and entitlements, verify device UDID provisioning inclusion, and Self-Heal expiring or revoked apps.
- **App Cloner & IPA Slimmer:** Install side-by-side clones with custom bundle suffixes, apply PPQ bundle protection, customize icons/appearance/Files access/Liquid Glass compatibility, and strip embedded `Watch/` apps and unused `.lproj` localizations.
- **Tweak Manager & IPA Tweak Extractor:** Import and inject `.deb` (`ar` + `tar`/`gz`/`xz`/`zstd`), `.dylib`, `.framework`, `.bundle`, and `.appex` plugins with Mach-O `LC_LOAD_DYLIB` inspection, `@rpath` rewriting, `ElleKit` Substrate loader injection, and embedded tweak extraction from modded IPAs.
- **Multi-Source Feed Parser:** Discover apps and release news from AltStore, ESign, and GitHub Releases repositories.
- **Offline Repository Cache:** Keep source catalogs, app listings, and combined news available when offline.
- **Background Download Manager with Live Activities:** Queue, pause, resume, and cancel app or tweak downloads with lock-screen and Dynamic Island status.
- **Local Keychain Vault:** Store signing certificates, credentials, and server tokens in protected device storage with Face ID-gated `.p12` export.
- **SwiftData Persistence:** Locally persist repository, library, tweak, signing, and cached storefront data.
- **Provisioning Profile Inspector:** Inspect profile metadata using property-list parsing without a CMS decoder.
- **Archive & Property List Utilities:** Inspect archive entries and encode or decode structured property lists.
- **Adaptive Tab Navigation:** Configure the app's SwiftUI sections and appearance.

## Architecture

The iOS client is built with SwiftUI and SwiftData. Core domain models and feed parsing are separated into local Swift packages, while signing, installation, tweak, and transfer capabilities remain modular. Widgets provide certificate status and download Live Activities.

## Requirements

- macOS 15+
- Xcode 16.4+
- iOS 17.0+

## Building

```bash
make setup
make icons
make generate
make test
make ipa
make rebrand
```

## Privacy

KagiStore performs repository caching, package downloads, and credential storage locally. It does not include analytics or telemetry.

## License

Copyright (c) KagiStore. All rights reserved.
