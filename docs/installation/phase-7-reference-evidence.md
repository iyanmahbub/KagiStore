# Phase 7 — Advanced Signing Tools: implementation evidence

Date: 2026-12-31  
Branch: `arena/a12cfe26-kagistore`

## Existing implementation retained

The phase audit found substantial functionality already present. This phase extends these implementations rather than creating parallel systems:

- `PerAppTweakVault`: durable content-addressed storage, per-bundle assignment/enablement, digest revalidation, and guarded framework trees.
- `PackageInjector`: preflight, thin Mach-O architecture checks, framework/dylib placement, validated resource-only `.bundle` placement, optional linking into existing extension executables, staging-copy publication, and rollback.
- `PackageEditor` / `IPAPackageWorkspace`: staged Info.plist and package editing, seal invalidation, archive repacking, and safe path handling.
- `BatchCloner`: bounded clone planning, bundle-ID derivation, collision avoidance, and original-package preservation.
- `EntitlementsPolicy`: provisioning-profile grant-subset enforcement and identity-derived entitlement values.
- `BundleDependencyGraph` / `IPAInspector`: nested app/extension/framework structure and static signing-readiness findings.
- `LocalFileTransferServer` and `LocalFileTransferRuntime`: bounded HTTP/WebDAV routing, explicit TCP listener lifecycle, Basic/Bearer policy enforcement, traversal and symlink rejection, atomic upload publication, bounded downloads/listings, WebDAV OPTIONS/PROPFIND/MKCOL/PUT/GET/DELETE, connection caps and request-size limits. An open policy is strictly read-only: only the drop page is unauthenticated.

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
- The Per-app Tweak Vault now displays dependency order, missing-dependency warnings, conflicts, cycles and unreadable-package findings for enabled, integrity-verified .deb payloads. Metadata parsing runs off the UI thread.
- Unresolved external dependencies are surfaced as review warnings; selected-package conflicts, duplicate package identities and cycles block injection.
- Existing Mach-O, architecture, path, and staged rollback checks remain authoritative.

Added `KagiStoreKit/Tests/Tweaks/DebPackageMetadataTests.swift` for control parsing, malformed metadata, Debian version ordering, dependency order, missing/version-mismatched dependencies, virtual Provides, conflicts and cycles.

## New implementation — local Web Manager

Added `KagiStoreKit/Sources/Files/Transfer/LocalFileTransferRuntime.swift` and `KagiStore/Features/Files/WebManagerView.swift`, integrated from the Files workspace:

- Explicit start/stop lifecycle; the listener is stopped when the Web Manager sheet is dismissed.
- User-selected port and in-memory Basic credential. Passwords are not persisted by the Web Manager.
- Bounded HTTP/1.x request parser; rejects malformed/duplicate headers, missing Host, chunked bodies, missing upload Content-Length and oversized requests.
- Authenticated WebDAV OPTIONS, PROPFIND (Depth 0/1), MKCOL, PUT, GET and DELETE.
- Workspace-contained paths only; rejects traversal, control characters and symbolic links. Uploads are written to a temporary sibling and moved into place only after the complete body is received. Existing files are not overwritten.
- Maximum eight concurrent connections, 32 KiB headers, 128 MiB upload/download, and 512 children per directory listing.
- Browser drop page requests credentials and uploads through authenticated PUT. The UI explains how to find the iPhone's Wi-Fi IP address.
- The UI explicitly warns that this is HTTP without transport encryption and restricts the intended use to trusted private networks. It is not presented as safe for public Wi-Fi.
- Updated `NSLocalNetworkUsageDescription` to include the optional user-started Web Manager.

Added runtime tests for safe workspace roots, symlink-root rejection and invalid port rejection. These tests are authored, not executed.

## New implementation — resource-only .bundle payloads

`PackageInjector` now accepts validated resource-only `.bundle` payloads:

- Requires a safe, bounded bundle tree and `CFBundlePackageType = BNDL`.
- Checks an optional bundle executable is a valid supported Mach-O bundle/dylib and matches the target architecture.
- Copies the bundle into the selected app destination without adding an executable load command.
- Keeps resource-only bundles out of the optional extension dylib-linking loop.
- Existing staged-copy publication and rollback remain in force.

Arbitrary external `.appex` insertion remains deliberately unsupported: adding a separately provisioned extension requires a matching extension bundle identifier, entitlements and an explicitly selected/verified provisioning profile. Existing extension executables can still receive selected dylib load commands through the existing option and normal signing pipeline.

## Source/reference policy

The capability review considered public feature descriptions for RyukSign and Ksign, including tweak management, dependency inspection, browser-based file transfer, and extension injection. No third-party source code or UI was copied into KagiStore. New code is independently authored against KagiStore's existing models and archive readers.

## Remaining Phase 7 work

This document is an implementation record, not a phase-completion claim. The following still require implementation or end-to-end integration:

- The Web Manager currently uses plain HTTP, not TLS. This is documented in the UI and should only be used on a trusted private network; encrypted transport remains a future hardening requirement.
- Missing external dependencies are shown with a clear action: import the required .deb into the same app's selected tweak set. KagiStore intentionally does not fetch or execute untrusted maintainer scripts.
- Arbitrary separately provisioned `.appex` insertion remains unsupported by design until the extension-specific profile/entitlement assignment workflow can be guaranteed end-to-end.
- Live-device validation of injected resource bundles, extension load paths and the complete post-injection signing flow; the existing Phase 3 signer already re-signs every nested Mach-O and runs StructuralVerifier plus SignatureVerifier/CodeResources verification before output commit.
- Xcode build, XCTest, Python suite, CI, and physical-device validation.

## Validation boundary

- GitHub accepted the source and test file updates on the Phase 7 branch.
- Static source inspection confirms the Debian parser/resolver and PackageInjector integration, local HTTP/WebDAV runtime and Files UI, resource-bundle handling, and regression-test source are present.
- Swift compilation, XCTest, Python tests, GitHub Actions and device validation have not been run in this remote GitHub-only implementation session. The tests are authored, not reported as passing.
