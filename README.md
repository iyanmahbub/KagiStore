<div align="center">
  <img src="docs/website/assets/banner.png" alt="KagiStore" width="100%" />

  <h2>KagiStore</h2>
  <p><strong>Your Apps. Your Sources. Your Signing.</strong></p>
  <p>A native iOS storefront and sideloading workspace for app discovery, package inspection, signing and installation handoff.</p>
  <p>
    <a href="https://iyanmahbub.github.io/KagiStore/">Website</a> ·
    <a href="https://github.com/iyanmahbub/KagiStore/releases">Releases</a> ·
    <a href="https://github.com/iyanmahbub/KagiStore">Source</a>
  </p>
  <p>iOS 17+ · Swift 6 · GPL-3.0</p>
</div>

---

## Overview

KagiStore brings app sources, package handling, signing credentials, signing workflows,
and installation delivery into one iPhone and iPad application. The app separates
package signing from installation: a signed IPA export or an OTA handoff is not
reported as a successful device installation.

The application has five primary destinations: **Today, Games, Apps, Library, and
Search**. Settings, certificates, account management, device tools and other
utilities are reached through the Profile Hub and contextual actions.

## Current capabilities

The following describes functionality represented in the current source tree. It is
not a claim that every workflow has passed an Xcode build or real-device acceptance
test. Known operational limits are listed separately below.

### Storefront and sources

- Browse app catalogues from configured JSON-based sources.
- Add, edit, refresh, import and export source definitions.
- View app details, source information, versions and package metadata.
- Browse editorial sections, categories, collections and charts.
- Search across apps, games, sources, library items, certificates and activity.
- Narrow catalog results by source, category, developer, release track and iOS
  compatibility; use recent searches, suggestions, sorting and paginated results.
- Review source news and cached catalogue data.

### Package workspace

- Import IPA packages through Files, the share sheet and supported app routes.
- Stage imported files before processing and retain the original package.
- Extract archives with path, size and resource limits.
- Inspect app metadata, bundle structure, Mach-O architectures, linked libraries,
  embedded profiles, entitlements and bundle dependencies.
- Review compatibility information and package conflicts.
- Edit supported package metadata, clone packages and thin universal binaries.
- Export prepared or signed packages as files.

### Signing and credentials

- Import PKCS#12 signing identities and provisioning profiles individually or from
  supported certificate ZIP bundles; export portable certificate identities.
- Generate local signing keys and certificate signing requests.
- Review identity/profile lifecycle, expiry, validity, team and certificate matching;
  resolve stale per-app certificate references and protect shared profiles on removal.
- Validate certificate material, profile coverage, expiry and signing entitlements.
- Use the Auto, Core, Native and Standard signing routes exposed by the signing
  architecture.
- Apply supported bundle metadata and entitlement changes before signing.
- Build and verify code-signing resources and inspect signing output.
- Run batch signing jobs and review signing history and diagnostics.
- Use the dedicated Quick Sign flow as a streamlined entry into the shared signing
  pipeline, alongside the full Signing Studio review workflow.
- Review signing preparation, certificate/profile eligibility, bundle and extension
  assignments, entitlement changes, verification results and actionable diagnostics.
- Store tweak payloads by target bundle identifier and resolve them for the
  corresponding signing operation.
- Select signing identities by stable certificate fingerprint and manage saved
  per-app signing preferences without silently switching a pinned identity.

### Apple Account and developer services

- Manage Apple Account sign-in state, two-factor challenges, saved account sessions
  and developer-team selection.
- Configure user-managed Anisette endpoints, inspect readiness and review endpoint
  health/failover state. Remote catalog endpoints require a separately pinned trust key;
  no unverified public endpoint is enabled by default.
- Manage App Store Connect API key configuration.
- Prepare certificate signing requests using locally generated keys.

**Not available:** authenticated Apple Developer Portal certificate issuance and
provisioning-profile creation are fail-closed until the required portal contract is
implemented. Existing certificates and profiles can be imported and validated.

### Installation and device connectivity

- Review installation readiness, route requirements and capability diagnostics.
- Queue package operations and inspect progress, failure reasons and recovery state.
- Export signed IPA files with integrity verification.
- Prepare an OTA installation manifest and serve a package through the local HTTPS
  installation handoff when the local trust requirements are satisfied.
- Import and manage pairing records, audit pairing-key material and maintain a
  credential-backed device registry.
- Inspect device and transport capability diagnostics; unsupported operations remain
  unavailable rather than being reported as successful.

**Not available:** direct installation to a second device, live installed-app listing,
and remote profile renewal are not operational. The current tunnel device adapter
does not provide an authenticated transport. Pairing and tunnel protocol components
in the source tree are not, by themselves, a working device connection.

### Runtime, data and automation

- Provide JIT-related tools and session/handoff interfaces.
- Manage guest-container metadata and supported app-container workflows.
- Create and restore passphrase-encrypted backups and `.kagivault` archives containing
  supported sources, settings, signing identities, profiles, pairing records and
  appearance preferences.
- Validate archive contents and signing material before restore; retain failed restore
  payloads for an in-app retry, and recover staged certificate handoffs after relaunch.
- Run source refresh and other supported background tasks.
- Expose supported refresh, download, signing and installation-queue status actions
  through Shortcuts and App Intents.
- Show supported library, download and certificate-expiry information through widgets.
- Pause, resume and cancel supported downloads and staged file imports; inspect their
  progress and failure history.
- Use activity history, app-wide diagnostics/logs, GPX route utilities and package-
  inspection tools.

JIT activation and guest-app execution on a real device are not claimed as verified.

### Library and app lifecycle

- Organize imported packages with lifecycle filters, sorting, search, per-app notes
  and app detail views.
- Validate packages in batches, compare replacement candidates, replace packages
  with confirmation, share/export selected packages and remove entries in batches.
- Review source-backed update candidates, choose a release explicitly, pin a preferred
  publisher for equivalent releases and inspect available rollback snapshots.
- Access supported JIT and guest-container management surfaces; real-device JIT
  activation and guest execution are not claimed as operational.

### Native application foundation

- Five-tab navigation with a Profile Hub for settings and account utilities.
- Shared appearance, typography, colour, spacing, surface and motion tokens.
- Adaptive layouts, reusable controls and system file/share integrations.
- English and Bengali localisations.
- Share extension, widgets and App Intents.

## Current limitations

- No verified signed IPA release artifact is currently published by this repository.
- No end-to-end Xcode build and real-device acceptance result is claimed by this
  README.
- Apple Developer Portal issuance and profile provisioning are not operational.
- Direct paired-device installation and remote device services are not operational.
- JIT activation and LiveContainer-style guest execution are not verified.
- Signing code and tests in the repository must not be confused with a successful
  signing/install run on a supported device.

These limits are reflected in the app's capability and installation-readiness models;
they should change only when the corresponding implementation and validation evidence
change.

## Installation

There is no verified signed IPA available for download yet. A first installation
therefore requires a supported external signing and delivery route.

| Route | Requirements | Result |
| --- | --- | --- |
| Development build | Mac, compatible Xcode and an Apple Account | Build and run on a connected device using the account's available development profile. |
| TestFlight | Apple Developer Program membership and an approved TestFlight build | Install through Apple's TestFlight service after invitation. |
| Ad Hoc | Paid membership, registered device UDID, valid certificate and provisioning profile | Install a package signed for the registered device. |
| Build from source | Mac, compatible Xcode, XcodeGen and Python 3 | Generate the project, build and run the available tests. |

See the [first-install guide](docs/installation/first-install.md), the
[release workflow](docs/installation/release-workflow.md), and the
[distribution eligibility guide](docs/installation/distribution-eligibility.md).

## Build from source

Requirements: macOS, compatible Xcode, Swift 6, XcodeGen and Python 3.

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
Build configurations are Dev, Beta and Release. Shared app identity and release settings
are defined in **config/branding.json**.

## Project layout

- **KagiStore/** — SwiftUI application, navigation, feature screens and composition root.
- **KagiStoreKit/** — domain models, signing, package, source, device and system services.
- **Extensions/** — Share and Widget extensions, with App Intents compiled into the app.
- **KagiStoreTests/** and **KagiStoreUITests/** — application and UI test suites.
- **KagiStoreKit/Tests/** — domain-package test suites.
- **docs/website/** — public website and installation resources.

## Security

Credentials and signing identities use Keychain-backed storage. Package import and
archive extraction apply validation and resource limits. Signed package exports are
integrity-checked before publication. Backup files use an encrypted envelope; signing
and installation operations validate their inputs before proceeding.

Report security issues through the repository's security policy in **SECURITY.md**.

## License

KagiStore is licensed under the GNU General Public License v3.0. See **LICENSE**.
Required third-party copyright and licence notices are retained in **NOTICE** and the
corresponding licence files under **KagiStoreKit/Dependencies**.

KagiStore is not affiliated with Apple Inc.