# Contributing

KagiStore is an iOS 17+ SwiftUI application written in Swift 6 with complete strict-concurrency checking. Changes should preserve the project’s modular boundaries, make configuration explicit, and include evidence appropriate to the risk of the change.

## Development workflow

Use the Makefile as the supported local interface:

- `make setup` installs repository development dependencies.
- `make generate` regenerates the Xcode project from `project.yml`.
- `make lint` runs SwiftLint in strict mode.
- `make core-test` resolves and tests the `KagiStoreCore` Swift package.
- `make test` runs the app’s simulator test suite on an available iPhone simulator.
- `make ipa` creates an unsigned development IPA.

The `KagiStore` scheme builds the app, Share extension, and Widgets extension. `project.yml` is the source of truth for XcodeGen targets and source groups; regenerate rather than hand-editing generated project files. Keep generated projects, archives, IPAs, credentials, and local build output out of commits.

## Engineering standards

Preserve the package’s dependency direction: `KagiFoundation` contains platform-independent contracts; `Archives`, `Storage`, `KagiStoreMachO`, `Signing`, and `KagiStoreNetwork` own their respective domains; app and extension targets compose those modules. Put feature behavior under its domain in `KagiStore/Features/` and update `docs/ARCHITECTURE.md` when a material boundary changes.

Use Swift 6 concurrency correctly. Import modules directly, preserve actor isolation and `Sendable` guarantees, and prefer structured concurrency. Represent failure and absence with typed errors, `Result`, or optionals. Do not use force unwraps, force casts, `try!`, or implicitly unwrapped optionals. Avoid suppressing diagnostics; when a suppression is necessary, scope it to the smallest line and explain why.

Keep sensitive Apple account, pairing, provisioning, and Keychain data out of logs, diagnostics, fixtures, and generated artifacts. Preserve protocol-defined request ordering, cryptographic inputs, and session continuity. Add focused tests for behavior changes, especially security-sensitive parsing, signing, network, and persistence behavior.

## Configuration and branding

Treat `config/Brand.xcconfig` as the authority for product identity: display name, bundle identifier prefix, URL scheme, repository URLs, and version. Consume those values through build settings or the generated Info.plist; do not duplicate owner, repository, bundle, or scheme literals in application code. GitHub automation must take repository and owner values from `${{ github.repository }}` and `${{ github.repository_owner }}`.

Use `make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" BUNDLE_PREFIX=com.newuser` to change the product identity. Rebranding updates paths, symbols, build configuration, entitlements, and website metadata and then audits for residual references. Exercise it only in a disposable copy of the repository; confirm the audit reports no old-identity traces before using the result. Keep product artwork reproducible with `make icons`.

## Swift files and legal notices

Every first-party Swift source file starts with exactly this one-line header:

```swift
// Copyright (c) KagiStore. All rights reserved.
```

For `Package.swift`, SwiftPM’s required `// swift-tools-version:` declaration remains the first line; put the copyright header on the next line, followed by a blank line. Do not add author, creation-date, or file-name boilerplate, or multi-line license blocks. A rebrand updates the product header as part of the same operation.

Keep third-party attribution and license texts in `LICENSE`, `NOTICE`/third-party notices, and the in-app legal notices. Do not add third-party credit or license boilerplate to source-file headers or ordinary code comments. Preserve upstream source and legal material where required by its license.

## Commit and review requirements

Use one imperative Conventional Commit subject per commit. Accepted prefixes are `feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`, `chore`, `style`, and `revert`; an optional scope is permitted, for example `fix(network): reject malformed feed URLs`. Keep the complete subject under 65 characters. Do not add a commit body, trailers, `Co-authored-by` lines, AI attribution, bot footers, or issue-number suffixes. Do not rewrite or squash existing project history as part of routine contribution work.

Keep pull requests focused, explain user-visible or operational impact in the PR description, and report verification accurately. Do not claim simulator, device, server, or live-service behavior was tested unless it was exercised. Update relevant user and operator documentation with behavior changes.

## Verification

Before requesting review, run the applicable project checks:

```sh
make generate
make lint
make core-test       # when package code changes
make test            # when app, extension, or UI behavior changes
python3 scripts/ci-preflight.py
git diff --check
```

`python3 scripts/ci_workflow_audit.py` validates the repository’s seven-workflow contract. If Apple platform tooling is unavailable, state which checks could not run and rely on CI for those platform-specific gates.
