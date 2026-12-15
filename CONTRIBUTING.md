# Contributing

KagiStore is an iOS 17+ SwiftUI application written in Swift 6 with complete strict-concurrency checking. Changes should respect the Core/UI boundary, keep user-facing behavior safe, and include verification appropriate to their risk.

## Development workflow

GitHub Actions macOS builds and simulator checks use the `xcode-27` arm64 runner image (macOS 27, default Xcode 27.1). The project continues to target iOS 17.0; iOS 26 Liquid Glass APIs must remain behind availability checks with a usable earlier-iOS fallback.

Use the Makefile as the supported local interface:

- `make setup` installs repository development dependencies.
- `make generate` regenerates the Xcode project from `project.yml`.
- `make lint` runs SwiftLint in strict mode.
- `make core-test` resolves and tests the `KagiStoreCore` Swift package.
- `make test` runs the app’s simulator suite when a simulator is available.
- `make ipa` creates an unsigned development IPA.

The `KagiStore` scheme builds the app, Share extension, and Widgets extension. `project.yml` is the source of truth for XcodeGen targets and source groups; regenerate rather than hand-editing generated project files. Keep generated projects, archives, IPAs, credentials, and local build output out of commits.

## Core and UI boundaries

`KagiStoreCore/` owns domain behavior: signing, pairing, archive inspection and streaming, networking, persistence, and typed policies. Keep these services testable without SwiftUI. The app target may compose Core services, adapt platform APIs, own app lifecycle, and route user actions; keep those responsibilities out of feature views.

`KagiStore/Features/` and `KagiStore/DesignSystem/` are presentation layers. Feature views render state, collect input, and forward actions to app/Core services. Do not put signing, network, archive, persistence, or other heavy business logic in a view. Never perform whole-IPA or other large-file I/O with `Data(contentsOf:)` from SwiftUI. Put reusable visual behavior in DesignSystem; its scope is tokens and presentation components, including colors, spacing, elevations, contrast checks, and adaptive layouts such as `ViewThatFits` and `.presentationDetents`.

Every screen should make Loading, Loaded, Empty, and Error states legible. Use `ToastBannerView` for non-blocking feedback and the shared FIFO presentation queue for competing modal requests. Do not invent a second presentation path to work around an existing queue.

Treat navigation and interaction behavior as a contract during redesign. Preserve all existing `AppRoute` cases and their current router equivalents, deep-link URL-scheme handlers, button action closures, `.accessibilityIdentifier` values, keyboard shortcuts, and `.interactiveDismissDisabled` guards used during signing or installation. Update UI tests when changing layout or interaction, and cover VoiceOver labels and contrast where the screen changes.

Route every `UIPasteboard.detectPatterns` call through `ClipboardPatternDetector.detectProbableWebURL`. Its completion must be a nonisolated `@Sendable` callback that converts UIKit's result to a `Sendable` value; never capture a `@MainActor` view, object, or state in a pasteboard completion handler. `scripts/ci-preflight.py` enforces this single safe entry point.

## Signing, archives, and reliability

Before signing, validate the IPA structure and each relevant app bundle: `Payload/*.app/Info.plist`, required `arm64` slices, `MinimumOSVersion`, and the provisioning profile’s device and entitlement intersection. Optimization must remove stale `_CodeSignature` directories and unsupported extensions or simulator-only slices without weakening validation. Streaming ZIP64 extraction must strip setuid and setgid bits while preserving only safe ordinary permissions.

Use bounded streaming `FileHandle` or memory-mapped reads for large archives; close handles with `defer`. Promote staged files atomically with `replaceItemAt` where supported, and never publish a partially written archive. Long signing and export operations must use background execution where iOS permits it and handle expiration cleanly. Startup recovery must detect repeated crashes, offer a Safe Mode path, and leave Keychain certificates and pairing records intact.

Serialize device-tunnel work through one session coordinator. Check reachability before operations, ping and rebind when appropriate, and avoid overlapping requests on a shared transport. HTTP catalog requests should use `ETag` validation; large downloads should use `URLSessionDownloadTask` and persist resume data across launches. Local service discovery should use `NWListener` and Bonjour/mDNS only where the feature requires it, with clear permission and failure handling.

Keep Swift 6 isolation and `Sendable` guarantees intact. Import modules directly and prefer structured concurrency. `KagiStoreCore/` must not introduce force unwraps, force casts, `try!`, or implicitly unwrapped optionals. Model failures with actionable typed errors conforming to `LocalizedError`; do not hide a failed operation behind a default success value. Add deterministic tests for changed behavior, injecting `Clock` or date providers instead of sleeping on wall-clock time. Prefer local fixtures and fake transports over live services.

Keep SwiftUI view bodies modular: extract substantial sections into focused `@ViewBuilder` computed subviews, aiming for fewer than 60 source lines per subview. `scripts/ci-preflight.py` warns when any SwiftUI `body` or `@ViewBuilder` computed property exceeds 120 lines; treat those warnings as prompts to split the view before complexity causes type-checker timeouts. Under Swift 6 strict concurrency, isolate views and helper types/properties that read `AppTheme`'s `@MainActor` values with `@MainActor` as needed.

Keep sensitive Apple account, pairing, provisioning, and Keychain data out of logs, diagnostics, fixtures, and generated artifacts. Use `DiagnosticLogger`; exported diagnostics must retain automatic PII and token redaction. Production code should not use `print()` or `dump()` for diagnostics.

## Configuration, branding, and code hygiene

`AppConfiguration` is the central source for display name and URL scheme. Resolve Keychain access groups and exported configuration filenames from that same configuration/build identity; do not scatter product names, schemes, service namespaces, or filenames through feature code. When a required identity value is not exposed yet, add it to `AppConfiguration` and its configuration tests before using it. `make rebrand` must update app identity cleanly, and the residual-string audit must pass.

Do not introduce third-party product names, upstream author headers, or copied narrative comments in shipped implementation. Keep comments short and technical; use concise `// MARK:` sections when they improve navigation. Do not add author, creation-date, file-name, or multi-line license boilerplate to Swift source. Every first-party Swift source file starts with exactly this header:

```swift
// Copyright (c) KagiStore. All rights reserved.
```

For `Package.swift`, SwiftPM’s required `// swift-tools-version:` declaration remains first; put the copyright header on the next line, followed by a blank line. A rebrand updates the product header as part of the same operation.

Use `config/Brand.xcconfig` for product identity and repository build values. GitHub automation must take repository and owner values from `${{ github.repository }}` and `${{ github.repository_owner }}`. Use `make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" BUNDLE_PREFIX=com.newuser` only in a disposable copy; confirm its residual-reference audit before using the result. Keep product artwork reproducible with `make icons`.

Maintain GPL-3.0 compatibility across modules. Keep `LICENSE`, `NOTICE`, `KagiStoreCore/Legal/`, and in-app notices accurate when dependencies or copied material change. Do not remove required attribution or add code whose license terms conflict with the project’s distribution.

## Commits and review

Use a brief, imperative Conventional Commit subject. Accepted prefixes are `feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`, `chore`, `style`, and `revert`; an optional lowercase scope is welcome. Install the local hooks with `make hooks` (equivalent to `git config core.hooksPath .githooks`). The pre-commit hook runs safe Swift preflight autofixes on staged Swift files and re-stages them; it can add missing direct imports for public KagiStoreCore types such as `StoredLibraryApp`. The pre-push hook runs the read-only repository preflight so unresolved imports and other deterministic issues stop before reaching a remote or launching CI. The commit-message hook removes attribution trailers and normalizes commit subjects and missing summaries from changed paths. Keep commits focused; history rewrites require explicit repository-owner approval.

Pull requests should explain user-visible and operational impact, name the behavior that changed, and report verification accurately. Update architecture or user documentation when a boundary or workflow changes. Do not claim simulator, device, server, or live-service behavior was tested unless it was exercised.

UI redesigns must explicitly check routes, deep links, action closures, accessibility identifiers, keyboard shortcuts, modal queuing, and non-dismissible active signing/installation flows. Include before/after evidence for substantial visual changes where practical.

## CI and verification

`preflight-hygiene` is Stage 1 and `core-test` is Stage 2. `build-ipa` and `simulator-test` wait for Core tests to succeed; the manual `build-ipa-only` path may proceed when Core tests are intentionally skipped. Simulator tests run only for a manual dispatch when `skip_tests` is false and either UI files changed or `action_mode` is `test-only`. Do not manually dispatch or wait for GitHub Actions CI runs; normal push-triggered checks complete independently. Do not add `[skip ci]`.

Before requesting review, run the relevant checks:

```sh
make generate
make lint
make core-test       # when package code changes
make test            # when app, extension, or UI behavior changes
python3 scripts/ci-preflight.py
git diff --check
```

`python3 scripts/ci_workflow_audit.py` validates the repository’s seven-workflow contract. If Apple platform tooling is unavailable, state which checks could not run; that must not block a requested commit or push when repository preflight passes.
