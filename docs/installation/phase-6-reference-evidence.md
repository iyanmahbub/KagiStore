# Phase 6 — Library and App Lifecycle Evidence

**Status:** source-level implementation complete; runtime validation remains outstanding.
**Branch:** `arena/a12cfe26-kagistore`

## Scope and implementation map

| Capability | Implementation evidence | Status |
| --- | --- | --- |
| Persistent Library index and legacy decoding | `KagiStore/App/State/LibraryStore.swift`; `KagiStoreKit/Sources/Shared/Models/LibraryEntry.swift` | Implemented |
| Package import, inspection, adoption and lineage | `LibraryStore.swift`; `LibraryImportController.swift`; `LibraryEntry.PackageLineage` | Implemented |
| Retained package validation and change detection | `LibraryStore.validateRetainedPackage`; `LibraryManagementStore` | Implemented |
| Installed app inventory and reconciliation | `LibraryStore.reconcile`; device presence snapshot and reconciliation tests | Implemented |
| Update discovery, preferred source, skip/mute and version comparison | `LibraryStore.swift`; source catalog integration and Library detail UI | Implemented |
| Library organization and batch operations | `LibraryView.swift`; favorite/pin, filters, batch validation/replacement/removal | Implemented |
| Operation journal and storage inventory | `LibraryManagementStore.swift`; `LibraryManagementView.swift` | Implemented |
| Safe archive retention, orphan review and cleanup | `LibraryManagementStore` verified path/digest inventory and explicit cleanup actions | Implemented |
| Download queue persistence and recovery | `DownloadStore.swift`; `PersistentDownloadQueue.swift`; `DownloadManager.swift` | Implemented |
| App launch/foreground restoration | `AppEnvironment.bootstrap`; `RootTabView`; `AppLifecycleCoordinator.swift` | Implemented |
| Background refresh and expiry reminders | `BackgroundRefresh.swift`; `ExpiryNotificationScheduler.swift` | Implemented |
| App lock and background privacy | `AppLockGate.swift` | Implemented |
| Widgets, Live Activities and Spotlight | `Extensions/Widgets/Library`; `Extensions/Widgets/Downloads`; `Extensions/AppIntents/Downloads`; `LibrarySpotlightIndexer.swift` | Implemented |

## Additional hardening in this pass

The Library index was previously read directly into memory and published immediately after JSON decoding. This pass adds a bounded, fail-closed restore boundary:

- The persisted index must be a regular non-symbolic-link file.
- File metadata and the actual loaded byte count are both capped at 16 MiB.
- Restored entry count is capped at 10,000.
- Duplicate bundle identifiers reject the entire index instead of creating ambiguous rows.
- Entries are published only after all structural checks pass; a rejected index remains untouched and the current in-memory Library is retained.
- Saves enforce the same entry and byte bounds and refuse to replace an existing non-regular/symbolic-link index.

Regression tests were added for duplicate bundle identifiers, oversized index rejection, symbolic-link rejection, preservation of the current in-memory state and preservation of original files.

## Lifecycle and data-integrity boundaries

- A package download completing does not itself prove that the app is installed. Device-reported installation state remains reconciled separately.
- Removing an entry from the Library does not silently delete its package archive. Destructive archive cleanup requires verified unreferenced-file inventory and an explicit cleanup action.
- Package lineage and validation evidence are bound to SHA-256 bytes; changed/repacked bytes invalidate prior validation evidence.
- Update candidates do not authorize installation by themselves. The existing package inspection, signing and installation gates remain authoritative.
- Device presence is only as fresh as the last accepted device listing; unknown/stale state is not promoted to installed.
- Expiry reminders and background refresh are subject to iOS scheduling and notification permissions.

## Validation record

Source inspection and static repository checks confirm the lifecycle components, tests and new Library index bounds are present. Added XCTest cases cover duplicate identifiers, oversized files and symbolic links.

**Not executed in this session:** Swift/Xcode build, XCTest, Python test suite, GitHub Actions, app launch on iOS, background-task delivery, notification delivery, Spotlight/Widget runtime, and physical-device install/update/uninstall/reconciliation. The new tests are authored but are not claimed to pass.

## External validation required

1. Run the complete Xcode build and XCTest suite on an Xcode-capable runner.
2. Run Python preflight/script tests and CI workflow.
3. Exercise import, update, replace, reinstall, uninstall, interrupted download recovery and Library reconciliation on supported iOS devices.
4. Verify background refresh, notification authorization and delivery, widget/Live Activity/Spotlight indexing.
5. Test migration from real prior Library index versions and recovery from malformed/oversized files using production-like backups.

Phase 6 is complete at source level only. These external validation gates remain open.
