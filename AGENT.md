# KagiStore Agent and Contributor Guide

## Project architecture

- KagiStore is an iOS 17+ SwiftUI application. `project.yml` is the source of truth for XcodeGen targets and source groups; regenerate the Xcode project with `make generate` after changing it.
- Preserve the existing boundaries between the app, `KagiStoreCore`, and extensions. Put new files in the source group and target that own their responsibility; do not move code between targets merely to silence a build error.
- Reuse established services, models, and dependency-injection patterns. Keep changes focused and consistent with existing naming and formatting.

## Swift imports and concurrency

- Every Swift source file must declare explicit imports for every module it uses. Do not rely on transitive imports, bridging headers, or another file's imports.
- The project uses Swift 6 language mode and strict concurrency. Keep shared state isolated (`@MainActor`, actors, or another explicit synchronization boundary), use `Sendable` correctly, and prefer structured concurrency. Do not suppress concurrency diagnostics or weaken project settings to make code compile.
- Run SwiftLint and the relevant unit tests/build after Swift changes. Do not add broad lint exclusions or warnings-as-errors workarounds for unrelated source.

## Build and test commands

Use the Makefile as the canonical command interface: `make setup` prepares dependencies, `make generate` regenerates the Xcode project from `project.yml`, `make core-test` runs the Swift package tests, and `make test` runs the `KagiStore` scheme on the iPhone 16 simulator. The scheme and targets are declared in `project.yml`; the `KagiStore` scheme builds the app, `KagiStoreShare`, and `KagiStoreWidgets`, while `make core-test` builds/tests `KagiStoreCore`. Its app scheme test targets are `KagiStoreUnitTests` and `KagiStoreUITests`. Inspect the project and existing workflows before selecting destinations or invoking targets rather than guessing names. CI uses `macos-26` with Xcode 26.

## GrandSlam authentication and Keychain safety

- Preserve the current GrandSlam authentication and session flow, including the existing token-envelope parsing and the direct use of session keys where the protocol requires them. Do not substitute a different protocol or alter cryptographic semantics without a focused test and clear justification.
- Never log passwords, authentication headers, tokens, anisette data, session keys, or decrypted secret material. Avoid copying such data into diagnostics, test fixtures, or CI output.
- Keychain credentials are user-owned durable state. Do not delete, reset, or overwrite valid credentials because of transient network failures, timeouts, server errors, or decryption/decoding errors. Only change credential state on an explicit user action or a definitive protocol result that establishes invalidation; preserve the original error context without exposing secrets.
- Anisette generation is a stateful, ordered exchange. Preserve request order, session/cookie continuity, endpoint selection, and header semantics; do not parallelize dependent requests or invent cryptographic inputs. Use the endpoint catalog in `AnisetteServerModels.swift` and paths in `AnisetteGenerator+Headers.swift` as the source of truth.
- Prefer narrow error handling and make retry behavior safe and idempotent. Do not treat an unavailable Anisette endpoint as proof that a stored account or credential is invalid.

## Changes and validation

- Inspect the existing implementation and tests before changing behavior. Add or update focused tests for behavior changes, especially authentication, persistence, and error handling.
- Verify new Swift files are included in the correct `project.yml` source group and target. Follow the existing source organization; do not add generated Xcode project files unless the repository explicitly tracks them.
- Before finishing, inspect the complete diff (`git diff --check`, `git status --short`, and `git diff`) and confirm that unrelated user changes are untouched. Do not stage or revert unrelated work.
- When available, run `swiftlint lint --strict`, `make core-test`, and the appropriate Xcode build/simulator checks. If Apple tooling is unavailable locally, state that limitation and rely on CI without claiming a native build was verified.
