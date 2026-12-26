# Changelog

All notable changes to KagiStore are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and releases follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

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
