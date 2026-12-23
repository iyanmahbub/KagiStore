# Integration Stage 1 — Build configuration and shared contracts

Date: 2026-12-18 (UTC)

## Scope and recoverability

This is a scoped file-level integration, not a merge of the two histories. Comparison inputs:

- Local implementation: `4089f435da8a875c2c3e9d4e686a1d80581a0c33`
- Remote tip: `a04e31865e3ca3e0d09996213d1a503bf9597873`
- Merge base: `f186e4bc06fc32da7433822b95e249e2fb2e1ad9`
- Starting and ending branch HEAD for this stage: `7cf79c3ff0abbc35cbdf0aa23a6bde5de38e0514`
- Branch: `arena/2e081702-kagistore`

Before editing, the worktree was clean and the branch/HEAD matched the task. Existing safety refs were verified at `refs/backup/arena-sync/local-4089f43` and `refs/backup/arena-sync/remote-a04e318`. An additional ref was created: `refs/backup/arena-stage1/pre-integration-7cf79c3` → `7cf79c3ff0abbc35cbdf0aa23a6bde5de38e0514`. No branch was switched; neither history was rewritten or discarded.

The selected source files in this checkout already contained the local implementation. Review found the remote versions primarily omitted local shared-contract fields, durable-extraction/signing-history services, and dependency wiring. The integration therefore retained the local implementation for those files and added compatibility handling/tests for the remote persisted shapes. No speculative replacement or duplicate service was added.

## Files integrated and decisions

| File | Integration result | Behavior retained / reason |
|---|---|---|
| `KagiStoreKit/Package.swift` | Retained local package configuration; no source change required. | Preserves iOS 17.0 and macOS 14.0 platforms, KagiStoreKit library, OpenSSL-backed `CPKCS12Fallback`/`CSRP`, the durable extraction crash harness, and both `compression` and `z` linker settings. `CCompression.c` directly includes `<zlib.h>` and calls `deflateInit2`, `deflate`, `deflateEnd`, and `crc32`; removing `z` would discard a direct C dependency. The harness source exists in the local tree and exercises real process interruption/recovery rather than a placeholder. |
| `KagiStoreKit/Sources/Shared/Models/AppSource.swift` | Retained local fields and added a legacy migration rule for records from the remote schema. | Preserves remote-common feed URL/name, enabled/order and refresh fields, plus local `hasCustomDisplayName`. When the old record lacks that flag, a name differing from the feed URL host is treated as custom so an old explicit rename is not immediately overwritten on refresh. A name equal to the host remains feed-managed. The old schema cannot distinguish a publisher-provided non-host name from a user rename; the migration deliberately favors preserving the user-visible persisted name. |
| `KagiStoreKit/Sources/Shared/Models/LibraryEntry.swift` | Retained local model; no source change required. | Keeps remote-common origin/package/status/update fields and local installed-version distinction, favorites/pinning, stable source provenance, and safe provenance URL sanitization. The existing decoder defaults missing remote-only fields; an installed legacy entry derives `installedVersionString` from its saved version. This avoids conflating a newer retained IPA with the version authoritatively installed on-device. |
| `KagiStoreKit/Sources/Shared/Models/StoreApp.swift` | Retained local model; no source change required. | Keeps remote-common app/version/category/feed data plus screenshots and the local `Hashable` category conformance. Missing screenshot keys decode as an empty list, so remote-schema feeds remain compatible. Local parsing filters screenshots to unique HTTP(S) URLs without embedded user/password. |
| `KagiStoreKit/Sources/SystemServices/Storage/StoreConfiguration.swift` | Retained local persisted configuration; no source change required. | Keeps remote-common settings and local signing fallback/preset fields. The decoder tolerates missing keys and unknown backend strings; absent remote-only fields receive local defaults (fallback allowed, no active preset, empty preset list). Automatic signing remains opt-in. The remote decoder’s typed enum decode is less tolerant of an unknown signing backend, so it was not substituted. |
| `KagiStore/App/Environment/AppEnvironment.swift` | Retained the local `@MainActor` composition root; no source change required. | Keeps one configured instance of each source/download/inspection/library/signing/settings/pairing/queue/history/extraction service, wires signing history and policy, and retains durable extraction recovery. The environment’s pipeline wiring continues to pass settings-derived signing policy and explicit tunnel preflight rather than treating a pairing record as an install transport. No parallel environment/service was introduced. |

The current `AppEnvironment` is a concrete composition root, not a fully injectable test factory. This stage verified its existing single-instance wiring and actor isolation at source level; it did not expand injection APIs because that would require cross-stage service and test changes.

## API and persisted-data compatibility

- `SourceRecord` keeps the local `hasCustomDisplayName` API. Remote-schema records without the marker are migrated using the host/name heuristic documented above. Records that already contain the marker keep its explicit value.
- `LibraryEntry` keeps local-only API fields while decoding their absence from remote-schema records. The installed-version fallback is retained; missing favorites/pinning/provenance default to false/false/nil.
- `StoreApp` keeps the screenshots API while allowing remote records without screenshot fields to decode as no screenshots.
- `StoreConfiguration` keeps signing fallback and preset API/persistence. Remote-schema files lacking those fields retain sensible defaults, while unknown backend values fall back without dropping unrelated settings.
- No persisted key was renamed, and no destructive migration or rewrite was introduced. Existing `Codable` defaults remain the migration boundary.
- The source-name inference is necessarily lossy/ambiguous for old remote records whose publisher-provided name differs from the host: the old schema did not record whether the name was user-selected. The chosen rule preserves the stored visible name rather than silently replacing it after upgrade.

## Tests added or updated

- Added `KagiStoreKit/Tests/SystemServices/SharedContractCompatibilityTests.swift`:
  - remote-shaped `SourceRecord` without `hasCustomDisplayName` preserves a renamed label and round-trips the migration marker;
  - remote-shaped `LibraryEntry` defaults local organization/provenance fields and preserves installed-version semantics;
  - remote-shaped `StoreApp` without screenshots decodes with an empty screenshot list.
- Updated `KagiStoreTests/SourceTests/SourcePersistenceTests.swift` so the legacy feed-managed-name test uses the canonical host name, and does not incorrectly treat an arbitrary old remote display name as definitely feed-managed.
- Added `testRemoteConfigurationSchemaKeepsSharedValuesAndDefaultsLocalSigningFields` to `KagiStoreKit/Tests/SystemServices/ConfigurationTests.swift`.
- Existing tests retained include configuration round-trip/unknown-backend behavior, source custom-name persistence, library installed-version migration, source provenance privacy, screenshot parsing, durable extraction crash recovery and startup queue behavior. Their presence is not a claim that they ran in this environment.
- The master feature inventory was not changed: this stage established compatibility behavior for already inventoried features, not new product capability evidence.

## Validation

- `git diff --check`: passed on the final tracked diff.
- `python3 scripts/check_repo.py`: **failed** with pre-existing repository policy/layout/content findings, including three layout issues (retired root content directory, single child folders under `KagiStoreKit/Tools` and `docs`), a commit-message policy finding for the current history, retired-token matches in existing engineering documents/inventory, an existing `Glibc` import finding, and an unknown `AppManagement` feature module. No unrelated policy/layout changes were made.
- `python3 -m unittest scripts.tests.test_check_repo`: **failed** the real-repository pass test because the checker returned the three layout findings above; the other 52 tests passed (53 tests ran, one failed).
- `swift` is not installed in this environment; `xcodebuild` is also unavailable. Therefore no Swift package build, XCTest, app build, simulator test or Swift 6 concurrency diagnostic is claimed as passed.
- `KagiStoreKit/Package.swift` explicitly declares `.iOS(.v17)`. No deployment target was lowered. The Xcode app target’s generated/effective setting could not be verified with Xcode tooling here.

## Remaining dependencies and blockers

- macOS CI must run `swift test --package-path KagiStoreKit`, app build and relevant app/UI tests. Pay particular attention to Swift 6 actor-isolation diagnostics for `AppEnvironment` and `Task.detached` extraction callbacks.
- Validate that the OpenSSL package, C target headers, system `compression` and `z` libraries, executable harness and all declared target paths resolve on iOS 17/macOS 14.
- Review the source-name migration policy with an explicit product decision if preserving remote feed-provided names versus detecting remote user renames is important; the old persisted format cannot distinguish these cases.
- Confirm the app target’s effective minimum deployment target is 17.0 in macOS-generated project settings.
- Integration groups beyond build/shared contracts, including feature UI, archive implementation changes, signing engines, real device pairing/installation, and repository policy cleanup, remain untouched and require separate approval.

## Recoverable end state

No commit or push was made. Both endpoint commits remain reachable through their verified safety refs; the starting HEAD also remains at `refs/backup/arena-stage1/pre-integration-7cf79c3`. Final branch HEAD and worktree status are reported in the turn response after final validation.
