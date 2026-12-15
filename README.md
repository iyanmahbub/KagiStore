<p align="center">
  <img src="docs/assets/app-icon.png" alt="KagiStore" width="96" height="96" />
</p>

<h1 align="center">KagiStore</h1>

<p align="center">A private iOS storefront for discovering, organizing, and managing apps from trusted repositories.</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue?style=flat-square" alt="iOS 17.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat-square" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/Strict%20Concurrency-enabled-green?style=flat-square" alt="Strict Concurrency" />
</p>

**Quick links:** [Stable release](../../releases/latest) · [Preview builds](../../releases) · [Architecture](docs/ARCHITECTURE.md) · [Build](#building) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE)

## Download

[![Download Stable Release](https://img.shields.io/badge/Download-Stable%20Release-blue?style=flat-square)](../../releases/latest) — Install the latest production release.

[![Nightly & Beta](https://img.shields.io/badge/Nightly-%26%20Beta-purple?style=flat-square)](../../releases) — Preview current development and beta builds.

## Features

- **Signing engines:** Settings exposes Auto, Core, Native, and Standard. Native supports Free Apple ID authentication and provisioning through Anisette v3 machine headers and Apple's GrandSlam SRP-6a flow; the resulting IPA is signed by the Zsign-backed certificate signer. Standard signs with imported `.p12` and `.mobileprovision` identities through that backend. Core is active as an app-level IPA orchestration boundary and routes certificate signing through the Standard pipeline internally; it is not a separate native code-signature implementation. Auto prefers Core when a certificate identity is available, then Native and Standard according to identity availability and fallback settings.
- **Live certificate health & UDID checks:** Verify signed OCSP responses from certificate-declared responders (with Apple WWDR fallbacks) and report Valid, Revoked, Unknown, or Check Failed; inspect profile capabilities and entitlements, confirm device provisioning inclusion, and self-heal apps signed with expiring or revoked identities. UDID Profile Service enrollment uses a unique HTTPS callback on a `backloop.dev` host. The app guides users through installing the KagiStore local root CA trust profile and enabling Full Trust in Settings → General → About → Certificate Trust Settings before installing the UDID profile. The GitHub Pages helper at `docs/website/udid.html` supports explicit/query-string app handoff, but static GitHub Pages cannot receive Apple's device-attributes POST; automatic detection uses the local Profile Service.
- **App Cloner & IPA Slimmer:** Install side-by-side clones with custom bundle suffixes, apply PPQ bundle protection, customize icons/appearance/Files access/Liquid Glass compatibility, and strip embedded `Watch/` apps and unused `.lproj` localizations.
- **Tweak Manager & IPA Tweak Extractor:** Import and inject `.deb`, `.dylib`, `.framework`, `.bundle`, and `.appex` payloads with Mach-O load-command inspection, `@rpath` rewriting, runtime selection, and embedded tweak extraction. `CNativeHookRuntime` supports imported-symbol rebinding in the current process and images loaded later by dyld; selected tweaks can receive an app-local ElleKit-compatible loader. This is not system-wide hooking, and no external hooking framework is vendored.
- **Multi-Source Feed Parser:** Discover apps and release news from compatible repository feeds and release manifests.
- **Offline Repository Cache:** Keep source catalogs, app listings, and combined news available when offline.
- **Background Download Manager with Live Activities:** Queue, pause, resume, and cancel app or tweak downloads with lock-screen and Dynamic Island status.
- **Local Keychain Vault:** Store signing certificates, credentials, and server tokens in protected device storage with Face ID-gated `.p12` export.
- **SwiftData Persistence:** Locally persist repository, library, tweak, signing, and cached storefront data.
- **Profile-Authorized Entitlements & Extension Signing:** Merge only entitlements granted by a provisioning profile, select concrete authorized App Groups, and sign embedded app extensions with their assigned profiles (or a matching wildcard profile).
- **Fast In-Place Profile Renewal:** Download profiles for existing Free Apple ID App IDs and install them through a trusted pairing's `misagent` service without uploading or reinstalling the IPA; device, team, signing certificate, entitlement coverage, and longer expiry are checked first.
- **Provisioning Profile Inspector:** Inspect profile metadata using property-list parsing without a CMS decoder.
- **Archive & Property List Utilities:** Inspect archive entries and encode or decode structured property lists. ZIP/ZIP64 IPA extraction streams large entries, preserves ordinary read-only/executable modes while stripping set-ID bits, and exposes filesystem failures in signing diagnostics.
- **Adaptive Themes & Liquid Glass Navigation:** Choose Store Blue, Sky Mint, Berry Sunset, Obsidian Frost, Zeus, or Midnight; match supported alternate Home Screen icons to the accent; use five primary tabs—Discover, Library, Home, Certificates, and Search—with iOS 26 Liquid Glass controls.
- **Multi-Profile App Containers:** Keep guest app indexes and files in separate workspaces, assign profile-specific Keychain namespaces and choose JIT or JIT-less launch handoffs for compatible hosts.
- **Batch Cloning & GPX Route Preview:** Create 1–20 collision-safe unsigned IPA clones in a staged batch, then inspect and play back local GPX tracks on a map without changing device location.

## Free Apple ID quota and certificate handoff

The Certificates screen refreshes active App IDs for each saved Developer Portal team. It maps identifiers to known Library app bundles and nested extension identifiers, labels unmatched identifiers as unused, sorts by earliest expiry, and shows the exact expiration date plus days until the slot is expected to free. Weekly availability is displayed against the ten-ID creation limit.

Certificate handoff writes a password-protected `handoff_certificate.p12` using PBES2/AES-256 and SHA-256 integrity protection. Import supports local `.p12` files and the configured `<appScheme>://certificate?data=…&password=…` route. The URL contains both certificate data and its password; share it only through a trusted channel. Handoff never revokes a shared development certificate.

An Apple HTTP 503 service-busy response pauses further requests to that endpoint for ten minutes and shows a live retry countdown. Large remote device-tunnel uploads use four independent AFC connections with disjoint file ranges; smaller uploads and classic Lockdown sessions retain the sequential transfer path.

## Installation, Transfer & Automation

### Dual installation paths

KagiStore exposes two handoff paths for signed IPAs:

- **Installation handoff:** on iOS 18 and later, locally hosted HTTPS installation requires Apple's local-install entitlements and a trusted TLS identity covering the advertised DNS host. This project target does not include those entitlements, so the current app uses an HTTPS-hosted manifest fallback whose IPA URL is reachable by the installing device. On iOS 17, the local listener remains available with a valid, trusted TLS identity.
- **Pairing and device services:** Pairing workflows are selected from the target OS version: imported pairing files are supported from iOS 17.4 through 26.3, iOS 26.4+ requires a Remote Pairing record, and iOS 27+ selects the on-device pairing workflow. Remote Pairing records (`.rppairing`) use pair verification, encrypted control frames, TLS-PSK/CDTunnel setup, Remote Service Discovery, and independent AFC, `installation_proxy`, and `misagent` service channels through the `10.7.1.1` loopback route. Supported pairing sessions allow chunked `/PublicStaging/` IPA uploads and direct installation; profile renewal uses `com.apple.misagent` without uploading or reinstalling an IPA. Protocol tests do not guarantee success on every device, iOS release, or tunnel provider.
- **Local Loopback Tunnel:** A native Noise_IK responder binds only to `127.0.0.1:51820`, authenticates tunnel packets, and reflects IPv4 packets addressed to `10.7.1.1` back to the local device. Its matching keypair is kept in secure storage. Toolbox and Settings generate `<AppBrand>-Loopback.conf` and `<AppBrand>-Loopback.yaml` from the central display name. Keep the app in the foreground while using the tunnel; iOS may suspend it after its finite background execution window. A UDP port conflict is reported instead of silently claiming the responder started.

Toolbox also contains app-container handoffs, JIT link generation, pairing sharing, and cache cleanup. Background refresh is scheduled through BGTaskScheduler and publishes certificate health to the app group for the widget. Library signing supports account selection, profile-authorized App Groups, and extension-specific profiles. Fast renewal reads the signed IPA's embedded profiles, requests replacements only for existing App IDs, validates signing identity continuity, then installs them through `misagent` over a trusted Lockdown or Remote Pairing session; it does not upload or reinstall the IPA. This path requires a compatible pairing record and an available local tunnel. The local loopback responder and dynamic profile exporters are available from Toolbox and Settings.

### Wi-Fi transfer and WebDAV

The Toolbox transfer server accepts `.ipa`, `.deb`, `.dylib`, `.p12`, and `.mobileprovision` uploads and implements RFC 4918 `OPTIONS`, `PROPFIND`, `GET`, `PUT`, `DELETE`, `MKCOL`, and `MOVE`. With no password configured, any device on the local network can use the upload portal and access files in the transfer directory. When Basic Authentication is enabled, it protects the portal and all transfer routes, but credentials and file contents still travel over unencrypted HTTP. Use the server only on a trusted local network; do not expose it to the internet.

### Local TLS identity setup

The dependency setup script never downloads public wildcard certificates or private keys. To stage a local certificate identity in ignored `Vendor/`, supply a matching certificate and private key:

```sh
KAGISTORE_TLS_CERT_FILE=/path/to/server.crt \
KAGISTORE_TLS_KEY_FILE=/path/to/server.key \
KAGISTORE_TLS_P12_PASSWORD='choose-a-local-password' \
./scripts/setup-deps.sh
```

Optionally set `KAGISTORE_TLS_CHAIN_FILE=/path/to/chain.pem`. Protect the private key and shell history; use a secure environment to supply secrets. The generated `Vendor/LocalTLS/server-identity.p12` is ignored, device-trust requirements still apply, and this repository distributes no certificate material.

### Website bootstrapper and release train

The website and a-Shell mini bootstrap script are in [`docs/website/`](docs/website/). They provide Direct IPA and a-Shell routes, generate a feed download, support `kagistore://install?url=...` handoff, and include a client-side IPA verifier that compares a local SHA-256 calculation with the published manifest. Test, Dev, Beta/Nightly, RC, and Stable use distinct build identities and predictable IPA artifact names. Beta, RC, and Nightly/Dev publish prereleases; only a versioned `vMAJOR.MINOR.PATCH` tag publishes a Stable release. Release notes include the app artwork, package metadata, and SHA-256 digest.

Every published channel attaches `SHA256SUMS.txt`, `RELEASE_NOTES.md`, an OTA manifest, `app-repo.json`, and `checksums.json`. The generated notes and rolling channel/version metadata are mirrored into the website feed and checksum manifest. Stable publication requires a `vMAJOR.MINOR.PATCH` tag pointing to a commit reachable from `main`; merging the release candidate into `main` before tagging is required. `kagistore-ci.yml` runs the direct macOS build/test pipeline and uploads an unsigned Dev IPA, while the release workflows overlay generated channel metadata after publication. If GitHub Pages is disabled, deployment is skipped with a warning rather than failing the release. See [`.github/WORKFLOWS.md`](.github/WORKFLOWS.md) for the CI, cache, and IssueOps contract. The Updates screen can select Stable, Beta/RC, or Nightly/Dev, read notes, and verify the IPA checksum before opening the installation handoff. Set the repository Actions variable `SITE_BASE_URL` if Pages uses a custom domain; public GitHub API rate limits may still affect runtime release lookup.

## Architecture

The iOS client uses SwiftUI and SwiftData. Reusable code is organized in the `KagiStoreCore` package. Signing is divided into three engines: `Standard` for compatibility, `Native` for Apple-platform cryptography and Apple ID provisioning, and `Core` for the in-house signing boundary. The package also contains shared foundation, archive, storage, Mach-O, and network modules and is tested with `swift test --package-path KagiStoreCore`.

The Native C core uses Apple CommonCrypto and Security.framework APIs for SHA-256 and detached CMS operations, inspects Mach-O and ZIP64 structures, and exposes imported-symbol rebinding with prefixed C symbols. Core IPA orchestration currently delegates cryptographic bundle signing to the Standard Zsign-backed pipeline; the C CMS and inspection primitives are not yet a standalone IPA signer. Applicable component licensing is preserved in repository legal materials outside the source tree.

The app target organizes screens into twelve feature domains under `KagiStore/Features/` (`Home`, `Discover`, `Games`, `Search`, `Sources`, `Library`, `Downloads`, `Updates`, `Studio`, `Files`, `Certificates`, `Settings`). A widget extension provides certificate status and download Live Activities, and a share extension hands repository links, IPAs, and pairing records back to the app.

### Verification coverage and known limits

The Settings self-test runner streams sequential results for the twelve-domain route inventory, synthetic ZIP64 `.ipa`/`.tipa` round-trips, Standard/Auto/Core signing-plan selection, Core-to-Standard fallback activation, pre-sign validation, profile/entitlement generation, Keychain/SwiftData/sandbox storage, offline feed parsing, and local WebDAV listener binding. The signing-plan self-tests do not perform cryptographic signing; a separate CoreSigner integration test exercises IPA orchestration with a test signing executor. Remote Pairing checks cover record parsing, target-version transport selection, and control framing; live device sessions are initiated from the Pairing card. A classic Lockdown AFC readiness result reports configuration only and does not claim a live device tunnel. UI-test launches avoid external Anisette requests. The route check verifies registration, not interactive navigation through every screen. CI runs the Swift package tests and configured simulator unit/UI targets, but does not certify real-device behavior.

### Repository layout

```text
KagiStore/
  App/                     App lifecycle, routing, launch, and keyboard commands
  DesignSystem/            Shared controls, themes, and visual tokens
  Features/                Product screens grouped by domain
  Resources/Assets.xcassets App icons and image assets
KagiStoreCore/
  Dependencies/            Verified local build inputs
  Sources/KagiFoundation/  KagiFoundation models and shared protocols
  Sources/Standard/        Compatibility signing backend
  Sources/Native/          Apple ID flows, Native C core, and Swift wrapper
  Sources/Core/            Isolated in-house signing engine
  Legal/                   Preserved component license materials
  Sources/                 Storage, archive, Mach-O, and network modules
  Tests/                   Core package unit and integration tests
KagiStoreShare/           Share extension for repository links and imported files
KagiStoreWidgets/         Certificate-health widget and download activities
.github/workflows/        Build, release, Pages, and scheduled automation
scripts/                  Dependency setup, packaging, rebranding, and release helpers
docs/                      Architecture guide and release website
config/                    Channel-specific Xcode build settings
```

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the dependency table and domain map.

## Requirements

- macOS for local development; CI uses GitHub Actions' `xcode-27` arm64 runner image (macOS 27)
- Xcode 27.1 or newer for CI parity
- iOS 17.0+ deployment target (Liquid Glass enhancements are availability-guarded for iOS 26.0+)

## Building

```bash
make setup        # prepare the repository's local build inputs
make icons        # regenerate brand artwork
make generate     # XcodeGen project from project.yml
make core-test    # resolve local packages and run KagiStoreCore tests
make test         # bounded xcodebuild tests on an installed iPhone simulator
make ipa          # unsigned Dev archive + Payload/KagiStore.app IPA packaging
make rebrand      # rewrite brand xcconfig + artwork
```

## Continuous integration

`.github/workflows/kagistore-ci.yml` runs on every push and pull request. Alongside the Core and
simulator tests, its `xcode-27` IPA job archives the app for generic iOS arm64, verifies the package,
and uploads an **unsigned** IPA as a workflow artifact.

- **Test IPAs are uploaded by default.** Unless a manual run picks another channel, the channel is
  `test` and the artifact is named `KagiStore-Test-Build-<run_number>.ipa`. The other channels
  (`dev`, `nightly`, `beta`, `rc`, `stable`) use the same pattern with their own label, for example
  `KagiStore-Beta-Build-<run_number>.ipa`.
- Each upload is kept for 7 days, and the weekly maintenance workflow removes any workflow artifact
  older than 14 days.
- Manual runs choose the channel and an action: `full-pipeline`, `test-only`, `build-ipa-only`, or
  `deploy-site-only`. The IPA is built for `full-pipeline` and `build-ipa-only`.
- Documentation-only changes skip the IPA build.
- The IPA is unsigned. Sign and install it with your own signing tool before running it on a device.

## Privacy

KagiStore performs repository caching, package downloads, and credential storage locally. It does not include analytics or telemetry. Apple ID signing uses the selected HTTPS Anisette server for machine and provisioning metadata; choose an endpoint you trust or configure one you operate. Signing credentials remain in the device Keychain.

## License

KagiStore is free software under GPL-3.0; redistribution and modification are governed by the [GNU General Public License v3.0](LICENSE). Separately licensed components remain governed by their preserved license terms.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request. All
participants are expected to follow our [Code of Conduct](CODE_OF_CONDUCT.md).
