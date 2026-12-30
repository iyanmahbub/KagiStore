# Phase 7 — Advanced Signing Tools: implementation evidence

Date: 2026-12-31  
Branch: `arena/a12cfe26-kagistore`

## Existing implementation retained

The phase audit found substantial functionality already present. This phase extends these implementations rather than creating parallel systems:

- `PerAppTweakVault`: durable content-addressed storage, per-bundle assignment/enablement, digest revalidation, and guarded framework trees.
- `PackageInjector`: preflight, thin Mach-O architecture checks, framework/dylib placement, optional extension executable linking, staging-copy publication, and rollback.
- `PackageEditor` / `IPAPackageWorkspace`: staged Info.plist and package editing, seal invalidation, archive repacking, and safe path handling.
- `BatchCloner`: bounded clone planning, bundle-ID derivation, collision avoidance, and original-package preservation.
- `EntitlementsPolicy`: provisioning-profile grant-subset enforcement and identity-derived entitlement values.
- `BundleDependencyGraph` / `IPAInspector`: nested app/extension/framework structure and static signing-readiness findings.
- `LocalFileTransferServer`: a pure HTTP/WebDAV route and authorization policy. This is not itself a running network server or a complete Web Manager. An open policy is now strictly read-only: only the drop page is unauthenticated; file GET/PUT/DELETE and WebDAV operations require credentials.

## New implementation — Debian package metadata and dependency analysis

Added `KagiStoreKit/Sources/Tweaks/Packages/DebPackageMetadata.swift`:

- Reads the `control.tar*` member of a bounded .deb archive through the existing ar/tar/decompression readers; it does not execute maintainer scripts.
- Parses package identity, version, architecture, Depends, Pre-Depends, Conflicts and Provides fields, including folded control-file lines and alternative dependency groups.
- Implements Debian version ordering (epoch, upstream version, revision and tilde ordering) for dependency version constraints.
- Resolves the user-selected package set, emits dependency-first installation order, and reports missing dependencies, selected-package conflicts, duplicate package identities and dependency cycles.
- Unselected dependencies are not fetched from an implicit repository. Missing dependencies remain explicit findings; conflicts, duplicate package identities and cycles are blockers.
- Unsupported dependency syntax is rejected instead of being silently treated as satisfied.

Integrated the resolver into `PackageInjector.review`:

- Each selected .deb must have readable control metadata before its payload is accepted.
- The resolver analyzes all selected .deb packages as a set and exposes dependency-first order in the injection review.
- Unresolved external dependencies are surfaced as review warnings; selected-package conflicts, duplicate package identities and cycles block injection.
- Existing Mach-O, architecture, path, and staged rollback checks remain authoritative.

Added `KagiStoreKit/Tests/Tweaks/DebPackageMetadataTests.swift` for control parsing, malformed metadata, Debian version ordering, dependency order, missing/version-mismatched dependencies, virtual Provides, conflicts and cycles.

## Source/reference policy

The capability review considered public feature descriptions for RyukSign and Ksign, including tweak management, dependency inspection, browser-based file transfer, and extension injection. No third-party source code or UI was copied into KagiStore. New code is independently authored against KagiStore's existing models and archive readers.

## Remaining Phase 7 work

This document is an implementation record, not a phase-completion claim. The following still require implementation or end-to-end integration:

- A running authenticated HTTP/WebDAV listener and user-facing Web Manager lifecycle. The current `LocalFileTransferServer` only supplies route/auth policy. Its unauthenticated mode is explicitly read-only; network binding and filesystem operations still need an authenticated runtime.
- User-visible dependency review for .deb packages, including actionable resolution of missing external dependencies.
- Complete handling of `.bundle` payloads and separately provisioned `.appex` injection; the current injector supports dylib/framework linking and optional injection into existing extension executables, not arbitrary extension-bundle insertion.
- Verify every post-injection nested code object and regenerate/verify CodeResources through the existing Phase 3 signing pipeline; no parallel signer is introduced.
- Complete app-clone/editor UI workflow audit and regression hardening where the existing views do not yet expose all supported editor operations.
- Xcode build, XCTest, Python suite, CI, and physical-device validation.

## Validation boundary

- GitHub accepted the source and test file updates on the Phase 7 branch.
- Static source inspection confirms the parser, Debian version comparator, resolver, tests, and PackageInjector integration are present.
- Swift compilation, XCTest, Python tests, GitHub Actions and device validation have not been run in this remote GitHub-only implementation session. The tests are authored, not reported as passing.
