# Changelog

All notable changes to KagiStore are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and releases follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Every installation is revalidated against the target selector immediately
  before it is queued, so an undeliverable channel fails with its reason instead
  of after the download and signing work has run.

- Installation target selection: `InstallTargetSelector` decides whether a
  package can be delivered, to which device, by which channel, from current
  capability facts. Direct device installation is reported as unavailable with
  its reason and can never be selected; OTA handoff and export are reported with
  what they require and what they do not prove. A validated target carries the
  selected device's identifier into the request.
- Device selection in the installation hub: pairing records are listed with
  their trust (paired record versus identifier only), the selected device drives
  every install path that previously read one stored identifier, and an
  identifier without a pairing record is never promoted to a paired device.
- `LegacyDeviceIdentifierMigration`: the single identifier older builds stored is
  carried forward as an identifier-only device entry, idempotently, without
  fabricating a pairing record or deleting the stored value.

### Changed

- The shipped default delivery channel is OTA handoff rather than direct device
  installation, which this build cannot perform. Stored preferences are
  untouched: a configuration that still names the tunnel keeps it and is refused
  with the transport reason when an installation starts.

### Fixed

- Code-bundle discovery no longer rejects a package that ships a `.bundle`
  directory with no Info.plist. Such a directory is a resource bundle: the
  signer seals it with its containing bundle and signs any Mach-O inside it as
  a loose image, so requiring bundle metadata there failed valid packages. Apps,
  extensions, frameworks, XPC services and test bundles still require their
  Info.plist and still fail without one.

- Unified `KagiStoreKit` package covering models, configuration, networking,
  source feeds, archive handling, signing, sideloading, and the device layer.
- SwiftUI application shell with Discover, Library, Certificates, Tools, and
  Settings tabs, deep links, and import flows.
- Live Activities for pairing codes and download progress.
- Static website, install guides, and loopback configuration under
  `website/`, served by GitHub Pages.
- CI, release, and Pages workflows plus repository validation scripts.
- Package manifest viewer: a per-bundle reading of the recorded manifest
  (identifier, version, build, minimum iOS, executable presence, architectures,
  embedded-profile state, entitlement keys, containment) with explicit
  `Not declared` and `Malformed` states, declared configuration (URL schemes,
  background modes, file sharing, localizations, privacy keys), device-family
  names, and export of both the inspection report and the bundle manifest.
- `BundleDependencyGraph`: the package's nested-bundle tree (application, app
  extensions, nested apps, frameworks, dynamic libraries) derived from an
  inspection report, with findings for duplicate bundle identifiers, extensions
  outside the host identifier's prefix, extensions nested inside extensions, and
  packages whose recorded placement is incomplete. Surfaced read-only in the
  package inspector as "Bundle Dependencies".
- `scripts/swift_syntax.py`: a grammar-based gate that parses every Swift source
  and rejects syntax errors and duplicated top-level types in one module without
  requiring Xcode, with a reasoned, self-expiring baseline for grammar gaps.
