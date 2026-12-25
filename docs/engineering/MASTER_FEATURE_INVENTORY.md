# KagiStore Master Feature Inventory

> **Audit status: IN PROGRESS — NOT EXHAUSTIVE.** This evidence-bounded tracker is not a completion claim. Eight feature records are mapped; the unique-capability denominator remains unknown, so no coverage percentage is reported. Phase 1 is not complete.

**Review starting point:** `arena/2e081702-kagistore` at `b067c235fe13b4c53b518241e9e977cfe5c7c09d` (verified local and remote before this continuation).

**Authoritative ongoing notes:** [`SOURCE_AUDIT_PROGRESS.md`](../../SOURCE_AUDIT_PROGRESS.md)

**Machine-readable tracker:** [`master-feature-inventory.json`](master-feature-inventory.json)

**Pinned source links and source-to-destination map:** [`source-provenance-index.md`](source-provenance-index.md)

### 2026-12-25 master-task continuation

The active branch is `arena/12fe8292-kagistore`; its verified starting remote tip was `205a646f6b56bdde1d1f195d4f5bcf5cc8783437`. The default PR base is `dev`; the long-lived PR is [#29](https://github.com/iyanmahbub/KagiStore/pull/29). The historical 14-repository tracker below is preserved, not replaced. The expanded [26-repository source-to-feature matrix](source-provenance-index.md#2026-12-25--26-repository-source-to-feature-matrix) records current exact commits, licenses, actual source paths, existing KagiStore destinations, decisions, dependencies, security boundaries, validation and status. DLiPA is explicitly README/images-only; no source implementation is inferred. No upstream code, asset, dependency, test or credential was copied in this continuation. The current feature implementation remains partial; native Swift/Xcode/XCTest, simulator and device validation are unavailable here.

The Library continuation adds Unsigned, Retained, Failed and Expiring/expired filters; smart attention now includes recorded failures and expired/soon profiles, while updates honor skip/mute and version evidence. Quick Actions now route import to the existing staged workflow, show signing/operation state, and link to truthful on-device delivery and activity. The five-tab shell, Profile Hub, centralized `DesignSystem`, Core/Standard/Native signing selection and serial queue are unchanged. English/Bengali strings and actor/UI regression tests were added; native execution remains unavailable.

## Purpose and evidence rules

This inventory compares the mandatory 14 pinned source repositories with actual KagiStore source and records only feature families supported by the preserved audit notes and inspected source paths. Snapshot identity was independently checked against the GitHub commit and non-truncated recursive tree at each pin; recomputed Git blob IDs matched every file in the local 14-repository snapshots (4,473 files total). That verifies the inspected snapshot material, **not** every implementation, test, dependency, license, workflow result, or user workflow.

Older 30/27-repository gap analyses, roadmaps, source matrices and integration triage/review reports were removed after comparison with the current source tree because they duplicated or contradicted this selected-14 working set. Their Git history remains available; the active license/pin register is `source-provenance-index.md`, security gates are in `risk-and-regression-plan.md`, and dated implementation evidence remains in `SOURCE_AUDIT_PROGRESS.md`. `kagistore-baseline-audit.md` is retained only as a time-stamped starting snapshot, not current implementation evidence.

Evidence labels mean:

- **Source/path reviewed:** implementation statements are limited to the named code paths in `SOURCE_AUDIT_PROGRESS.md` or the cited historical source inventory. A file's existence is not proof of behavior.
- **Test source found:** a test path exists; it is not evidence that its cases cover the feature or that they passed.
- **CI configured:** a workflow file exists; it is not evidence of a successful run.
- **KagiStore mapped:** a first-party destination was identified. A model, view, service, or test alone is not considered a fully integrated workflow.
- **Runtime verified:** none of the upstream or KagiStore feature tests, Apple-platform builds, simulator tests, or hardware workflows were run in this audit pass.

The tracker status is one of the requested status values. Each feature has exactly one action classification from the required classification enum. Open work and classification rationale are stored per feature in the JSON.

## Mandatory repositories and source pins

All 14 commit SHAs below were verified against the GitHub commit/tree API. Every file in each selected local source snapshot matched its upstream path/blob at the pinned commit. This does not assert that every file was read for behavior.

| Repository | Full commit SHA | Root license evidence | Current source-audit boundary |
|---|---|---|---|
| BariStore | `5de78072471e1a74880dcc5e35899d7a52a30930` | MIT; `LICENSE` | Host pairing/install implementation sampled; Python test paths identified. |
| SideInstaller | `a72338653c768b1c5bef9a6a299cf70790650b31` | Custom source-available, non-commercial terms; `LICENSE.md` | Source list, downloader, pairing/install and selected Rust extraction paths sampled; test paths identified. Reuse not cleared for a similar commercial/distributed app. |
| AltLoad | `ddfc343df55f2010f1a65aa26510121bcf3a8af3` | AltLoad License v6.0; source-available/non-commercial and substantially-similar-app restrictions; `LICENSE.md` | Store/install, account, device and tools paths sampled; nested Rust component terms require review. |
| iLoaderX | `bc8f246e54ce141fddf98d4c41994b650f8dec75` | SideInstaller-family custom restrictive terms; `LICENSE.md` | Source, pairing, device/profile and selected Rust paths sampled; not independent of SideInstaller. |
| RyukSign | `f6f94b5b80af0bb6c1d8effcd0144235e2185296` | GPL-3.0; `LICENSE` | Signing, sources, archive, plist and app-management paths sampled; test coverage not fully mapped. |
| Ksign | `c14dedc0c9dadb669021cce83435b14f781b8412` | GPL-3.0; `LICENSE` | Signing, source/storefront, file/plist and archive paths sampled; nested licenses not fully audited. |
| Feather | `dcd33d8483120d6c59cf20add4993e9920c39226` | GPL-3.0; `LICENSE` | Source/download/library, signing and archive paths sampled; family-derived evidence is deduplicated. |
| KorSign | `f20892f43177476ef769b2ac76fc038f87d963ec` | GPL-3.0; `LICENSE` | Import/archive/download/install/backup test sources and implementation paths sampled; tests not run. |
| Odysseus | `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | GPL-3.0; `LICENSE` | SideSign, pairing and Feather-family paths sampled; nested SideSign/IDeviceKitten licenses need component review. |
| SignOs | `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | GPL-3.0; `LICENSE` | Feather-family source/signing/update paths sampled; unique additions not exhaustively mapped. |
| Quill | `8c377862f7c1f10dd5657dc31aa3d28f92fc16b0` | GPL-3.0; `LICENSE` | Source, certificates, transfer, inspection and core test paths sampled; fork-specific deltas remain open. |
| NexStore | `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | GPL-3.0; `LICENSE` | Sources, signing, archive, certificates and settings paths sampled; tests/unique deltas remain open. |
| DefianceSign | `f56aae30baab1cf32e8d78e29446af5212aa9668` | GPL-3.0; `LICENSE` | Feather-family signing/archive/storefront paths sampled; unique services and UI additions remain open. |
| SayoSign | `69fb936b56992dc6d287c0fce56408de76374344` | GPL-3.0; `LICENSE` | Installer, native core, sources and test paths sampled; current KagiStore notices already cite this pin for existing derived C code. |

### Nested dependency and distribution constraints

Root licenses are not blanket licenses for nested or vendored components. The snapshot inventory identified additional AltSourceKit and NimbleKit licenses across multiple signing-app repos; Odysseus also has SideSign and IDeviceKitten; KorSign has ZIPFoundation; SideInstaller/iLoaderX contain vendored Rust crates and ElleKit; AltLoad lists distinct Rust dependencies in its third-party notices. Exact transitive, binary, generated-source, and submodule closure has **not** been completed for the 14 repositories.

KagiStore's historical notices record existing SayoSign GPL-derived `KagiCoreC`/`KagiNativeSignC`, MIT Zsign, OpenSSL, and ElleKit provenance. Those pre-existing components are not new reuse recommendations. Do not copy restricted or unlicensed source. Use clean-room behavior re-derivation when appropriate and obtain written permission where the custom license requires it.

## Lineage and deduplication

- GitHub metadata confirms **KorSign → RyukSign** and **Quill → Feather**. Those fork pairs are not independent design evidence; inspect each fork's unique delta.
- Snapshot hashing found **217 byte-identical Swift/Rust/Python files** between SideInstaller and iLoaderX. Their shared files count once; iLoaderX-only views and modified shared paths still require separate delta review.
- Byte-identical source clusters also include Ksign/DefianceSign, Feather/SignOs, Feather/Odysseus, Feather/Quill, and RyukSign/KorSign. File-hash overlap establishes shared content, not complete ancestry or authorship. Broader family edges remain provisional until full path/history comparison.
- The exact matching counts and paths previously sampled are retained in `SOURCE_AUDIT_PROGRESS.md`; no claim is made that the current graph captures every inherited feature.

## Current feature coverage register

The eight IDs below are **the currently tracked subset**, not the complete feature population. The source and KagiStore notes support scoped implementation maps, but full upstream behavior/test reading and full KagiStore workflow verification remain outstanding. Feature details, exact source paths, test/CI evidence, dependencies, classifications and next work are in the JSON file.

| ID | Capability | Product area | KagiStore mapping | Status | Action | Priority |
|---|---|---|---|---|---|---|
| `SRC-001` | Source repository management and resilient refresh | Sources / Storefront | `SourceStore`, `SourceClient`, Sources UI, parser | PARTIALLY_IMPLEMENTED | KEEP | P1 |
| `CAT-001` | Exact publication/version/link identity and provenance | Storefront / Library / Search | `SourceCatalog`, App Details, `LibraryEntry` provenance, `DownloadStore` | PARTIALLY_IMPLEMENTED | KEEP | P1 |
| `APP-001` | App state, queue actions and explicit Library replacement | Storefront / Library / Downloads | App-management resolver, action menu, Library, DownloadStore | PARTIALLY_IMPLEMENTED | KEEP | P1 |
| `IPA-001` | IPA inspection, package comparison, extension/dependency graph and staged metadata editing | Tools / Library / Signing Studio | IPA Inspector, `PackageComparisonService`, `PackageGraph`, `PackageEditor`, signing engines | PARTIALLY_IMPLEMENTED | KEEP | P2 |
| `ARC-001` | Bounded archive extraction and durable recovery | Import / Library / IPA | File-backed reader, durable extraction store, Inspector/Library recovery UI | PARTIALLY_IMPLEMENTED | IMPROVE | P1 |
| `SIGN-001` | Certificate signing, active engine routing and output verification | Signing Studio / Certificates | Native and Standard engines, signer selector, signing history | PARTIALLY_IMPLEMENTED | IMPROVE | P0 |
| `PAIR-001` | Device discovery, pairing and installation transport | Device Center / Tools / Installation | Device links, pairing and install pipeline | PARTIALLY_IMPLEMENTED | IMPROVE | P0 |
| `TOOLS-001` | JIT, location, diagnostics, files, backup and automation tools | Profile Hub → Tools | Existing tools routes and feature modules | PARTIALLY_IMPLEMENTED | IMPROVE | P2 |

**Coverage counts:** 8 unique tracked IDs, all currently `PARTIALLY_IMPLEMENTED`; action classifications: 4 `KEEP`, 4 `IMPROVE`. By product area: 2 Storefront/Sources, 2 App Management/Library, 1 IPA/Tools, 1 Archive/Import, 1 Signing, 1 Pairing/Installation. By roadmap workstream: 1 Signing and Provisioning, 1 Pairing and Installation, 3 Storefront and App Management, and 3 Advanced Tools; none currently mapped to Full Integration or Comprehensive Testing and Stabilization. These are counts for the scoped tracker only. A zero or unlisted repository/area is not evidence of no feature; denominator and percentage remain unset.

## KagiStore integration boundaries to preserve

The available source review records exactly five root tabs: **Today, Games, Apps, Library, Search**, with Sources at top-left and Profile at top-right. Profile Hub contains **Settings, Accounts, Certificates, Signing Studio, Device Center, Tools**. iOS 17.0 remains the minimum; newer APIs require availability gates.

Keep the existing IPA/TIPA import, certificate and Apple Account flows, signing/provisioning, sources/storefront, Library/downloads, package inspection/editing, installation/export, and CMS/ZIP/archive behavior. A queued download, OTA handoff, export, model, screen, test, or partial service is not proof of a successful end-to-end device workflow. Do not introduce duplicate signing, download, pairing, or archive engines while filling evidence gaps.

## Workstream roadmap

This ordering is for the full implementation program, not six new top-level phases. Complete all source-backed implementation integrations before comprehensive final testing.

1. **Signing and Provisioning** — trace current signer adapters, accounts/2FA, certificates, profiles, entitlements, extension signing, and expiry; reconcile notices.
2. **Pairing and Installation** — prove discovery, pairing, transport selection, upload/OTA, cancellation, cleanup, and install completion on supported devices.
3. **Storefront and App Management** — finish feeds, exact publication provenance, updates/replacements, Library ownership and refresh workflows.
4. **Advanced Tools** — inspect archives, IPA, package edits, files, backup, diagnostics, JIT, location and automation separately.
5. **Full Integration** — connect every relevant feature to existing navigation/state/services/persistence, preserving the required five-tab/Profile Hub structure and iOS 17 minimum.
6. **Comprehensive Testing and Stabilization** — after source-backed integrations, run KagiStore suites, CI, simulator/device matrix, accessibility and release/license review.

## Open/incomplete register and completion gate

- Implementation- and test-level inspection of all 14 repositories is not complete; many source/test paths are only identified or sampled.
- All unique capabilities and fork-specific deltas have not been enumerated, so the denominator is unknown.
- No upstream tests or CI workflows were executed; no KagiStore XCTest, Swift build, simulator/device test, current CI run, or live Apple-account flow is claimed here.
- Real pairing, current-iOS installation, live provisioning, OTA completion, JIT/location, and process-death archive recovery are unverified. The two-process archive crash harness is present but was not executed because the Apple/Swift toolchain is unavailable in the audit environment.
- Full nested/transitive license, dependency, binary, attribution, and redistribution review is outstanding.
- Inventory completion requires every relevant unique capability to have a stable record with verified source repo/SHA/path/tests, lineage/license constraints, actual KagiStore call path, tests/CI state, exactly one evidence-backed action classification, dependencies and roadmap priority. Until then: **do not report 100%, do not report a percentage, and do not mark Phase 1 complete.**

## Restoration provenance

The six pre-existing engineering reports in this directory were restored byte-for-byte from commit `02c6e6fcce9342d2f992fe738f3156b0e14755cb`, where they had been added as the newer engineering set. Remote commit `66c28b3b4aff38bdcb77e93ed49f59d187f907a9` later deleted those six files with the message “Remove obsolete internal reports”; the separate older Phase-1 report set was already replaced at `02c6e6f`. The restored reports are retained at the user's request as historical source material, not silently treated as current proof. This Master Feature Inventory is a new, explicitly incomplete synthesis limited to evidence reviewed in the current workspace/history.
