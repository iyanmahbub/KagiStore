# Phase 1 repository baseline

**Audit snapshot:** KagiStore `0d8dd989e88c488d0221e380bf46a7787f21b655` on `arena/06dbedbc-kagistore`; reference repositories pinned to the exact default-branch commits listed in [source inventory](phase-1-source-inventory.md). This is a source audit, not a device-certification or legal opinion. No application files were changed for this audit.

## Executive assessment

KagiStore is not a thin catalog client: the source tree contains distinct app, package, widget, and share-extension targets; a multi-engine signing stack; Apple ID/Anisette provisioning; IPA import/customization; signing/integrity checks; source feeds; paired-device installation; and substantial test coverage. The main Phase 1 result is **broad implementation presence with important verification and boundary gaps**, not a conclusion that every feature is production-reliable.

Confirmed implemented from source:

- Source-feed normalization/parsing, JSON5/encrypted feed handling, GitHub release feeds, bundle-ID grouping, refresh coordination, source-specific download policy and update queueing (`KagiStoreCore/Sources/Network/Feeds/SourceFeedParser.swift:29-209`; `KagiStore/Features/Discover/Views/DiscoverView+Actions.swift:46-155`).
- Chunked import and controlled ZIP extraction with pause/resume/cancel (`KagiStore/Features/Library/Components/LibraryImportController.swift:30-79`).
- Standard `.p12` + `.mobileprovision` signing, Free Apple ID GrandSlam/Anisette authentication, profiles/extensions, customization, and post-sign audits. The APIs and stages are present in `CertificateSigningService` and `AppleIDSigningService`; source presence does not establish successful signing against current Apple services or on-device installation.
- AFC-pairing-tunnel install with local HTTPS fallback is explicit, cancellation-aware route logic (`KagiStore/App/Services/InstallationCoordinator.swift:27-145`). The route selection reports handoff path, and is not itself proof the target device finished installing.
- App configuration, widgets, share extension, intents, diagnostics, telemetry controls and CI/test targets are represented in the project graph and sources.

Confirmed limitations / material qualification:

- “Core” is an active signing route, but its Swift signature-builder prototype is disconnected. The Library signing sheet invokes `CoreCodeSigner.signIPA` (`KagiStore/Features/Library/Components/SigningSheetView+Signing.swift:212-237`), which passes signing to `kagi_core_sign_app_pkcs12` (`KagiStoreCore/Sources/Core/CoreCodeSigner.swift:226-299`); Standard invokes the Zsign bridge (`KagiStoreCore/Sources/Native/Certificate/CertificateSigningService.swift:35-57`). Separately, `CoreCodeSignatureBuilder` explicitly does not insert its SuperBlob into Mach-O or build CodeResources (`KagiStoreCore/Sources/Core/CoreCodeSignatureBuilder.swift:10-14`), and repository search found the builder/resource-builder used only by tests and their own implementation. The integrity verifier can check expected XML/DER entitlement slots (`CoreSigningIntegrityVerifier.swift:18-43`), but actual slot behavior of the active C signer is unverified. Preserve the active route, map it accurately, and close the output verification gap before describing independent Core parity.
- Pairing, AFC, JIT, Apple authentication, server availability and install success remain **device/service dependent**. Unit tests can validate codecs, routing and fixtures; they cannot establish interoperability with current Apple/device firmware or public community endpoints.
- Fast unsigned-IPA run [`50368026940`](https://github.com/iyanmahbub/KagiStore/actions/runs/50368026940) completed successfully on the audited HEAD. The archive, packaging/verification and IPA upload steps succeeded; this is **build/package evidence only**, not test-suite or device install evidence. The preceding attempt `50367109914` failed compilation at `AppsView.swift:405` and a follow-up fix is present in the audited HEAD.
- No local Swift/Xcode toolchain is available in this workspace, so this audit ran no tests/builds. The tree contains 711 test declarations (regex count across `KagiStoreCore/Tests` and `KagiStoreTests`) including 14 UI-test methods, but declarations are not pass evidence. The last known aggregate was 142 test files; the count method differs from declaration count.

## Repository shape and validation evidence

| Area | Observed baseline | What this proves / does not prove |
|---|---:|---|
| App sources | 303 Swift files (initial path inventory) | Breadth only; not feature completeness. |
| Core/native/network queried scope | 870 Swift/C-family implementation files (initial inventory) | A broad modular implementation; not all files are on user-facing call paths. |
| Test roots | 142 files in initial inventory; 711 `func test` / `@Test` matches in current source scan | Large test surface; no execution in this environment. |
| App graph | iOS 17 minimum; Swift 6 strict concurrency; app + widget + share + unit + UI test targets (`project.yml`) | Project generation and target wiring configured; not a successful build. |
| Package graph | Local `KagiStoreCore` products for archives, Mach-O, signing, networking, storage, etc. (`KagiStoreCore/Package.swift:13-31`) | Package boundaries are explicit; composition and duplicated subsystems merit review. |
| CI | `kagistore-ci.yml` defines hygiene, core tests, simulator tests, unsigned IPA build and docs; separate QA/monitor/release workflows | CI policy exists; this report did not execute it. The PR check rollup queried for the audited HEAD was empty. |
| Latest run | `50368026940`, `Quick unsigned arm64 IPA`, head matches audited SHA, conclusion `success` | Archive, package verification and artifact upload succeeded; not test-suite or device evidence. |

The earlier candidate path count (1,365) and file counts came from a path inventory, not an authoritative LOC or product-feature metric. Generated build products are excluded from this audit.

## 32 engineering domains assessed

Statuses: **Implemented** = relevant logic is in the active source tree; **Partial** = an implementation or UI path exists but important coverage, operational boundary, or integration is missing/uncertain; **Unverified** = source suggests capability but no runtime evidence here; **Not evidenced** = no authoritative implementation established by this inspection. None of these labels means “tested in production.” The source comparisons and precise evidence are expanded in the [feature-gap matrix](phase-1-feature-gap-matrix.md).

| # | Domain | Baseline status | Short finding |
|---:|---|---|---|
| 1 | Source registration and normalization | Implemented | HTTP(S), bare-host and GitHub owner/repo normalization. |
| 2 | Feed parsing/compatibility | Implemented | Object/array, repository, release, JSON5, encrypted feed paths. |
| 3 | Source identity and duplicate app grouping | Implemented | Case-insensitive bundle ID grouping preserves source variants. |
| 4 | Source trust/provenance | Partial | Curated metadata flags “official”; external feed content is still untrusted. |
| 5 | Catalog refresh/cache | Implemented | Coordinated refresh, cached entries, saved feed keys. |
| 6 | Downloads and queue controls | Implemented | Queue/defer controls and source identity exist; end-to-end network outcomes not tested. |
| 7 | Download integrity | Implemented | Integrity-oriented services/tests exist; release behavior was not executed here. |
| 8 | Update discovery/auto-update | Implemented | Source-scoped auto-update and Wi-Fi deferral in app actions. |
| 9 | IPA import and archive inbox | Implemented | Chunked copy and controlled ZIP extraction. |
| 10 | Archive/IPA structural safety | Implemented | Archive auditors and streaming-safety tests exist. |
| 11 | IPA inspection/Mach-O | Implemented | Parsers, inspectors and Mach-O tests exist; device artifact compatibility unverified. |
| 12 | Certificate identity storage/import | Implemented | Storage, certificate handlers and protected signing paths exist. |
| 13 | Standard certificate signing | Implemented | Zsign bridge + certificate/profile pipeline. |
| 14 | Native Apple ID authentication | Implemented / Unverified | GrandSlam SRP and two-factor code are implemented; live Apple compatibility unverified. |
| 15 | Anisette protocol/server choice | Implemented / operationally partial | v3 generator, server pool/cache and health logic; community endpoints are untrusted dependencies. |
| 16 | Provisioning/team/certificate acquisition | Implemented / Unverified | Portal client, device registration and profiles are in source; Apple service success unverified. |
| 17 | App ID quota/expiry inventory | Implemented | Ledger/inventory tests exist; current portal behavior unverified. |
| 18 | Entitlements and app-group handling | Implemented / Partial | Resolver/validation exists; DER generation and a complete independent signature pipeline need integration proof. |
| 19 | Extension/profile matching | Implemented | Per-extension profile selection, stripping and postcondition verification. |
| 20 | Tweak injection and IPA customization | Implemented / risk-controlled | Injection/patching exists; binary compatibility and resulting device behavior are unverified. |
| 21 | Clone/rename/version/icon and slimming | Implemented | Models and signing configuration expose these paths; not a device test. |
| 22 | AFC tunnel install | Implemented / Unverified | A transport contract and production adapter are present; requires real paired-device validation. |
| 23 | Local HTTPS install fallback | Implemented / Unverified | Local server, manifest, app URL opening and lifecycle path are implemented; install result depends on iOS acceptance. |
| 24 | Pairing records and Remote Pairing | Implemented / Unverified | Codecs, state, transport and tests exist; real OS-version matrix not demonstrated. |
| 25 | JIT/debug/service operations | Partial / Unverified | JIT transports/routes exist; entitlement/private API/device result not proven here. |
| 26 | Profile renewal / refresh reminders | Implemented / Unverified | Renewal transport and planners exist; real profile renewal not demonstrated. |
| 27 | Multi-identity / quick switching | Partial | Identity selection/storage exists; do not equate with independently proven conflict-free account switching. |
| 28 | Backup/restore and app data | Partial | Storage/archive support exists; a complete user-visible cross-device restore path was not traced end to end. |
| 29 | Shortcuts, widgets, share, deep links | Implemented / Partial | Targets, URL and intent handlers exist; end-to-end extension flows not run. |
| 30 | Logging, privacy, diagnostics, security | Implemented / Partial | Redaction/protected stores are represented; threat-model and release artifact checks still required. |
| 31 | Build, test and release automation | Configured / Partly verified | Quick unsigned IPA archive/package verification passed for the audited SHA; core/simulator tests were not run in this audit and no device validation was performed. |
| 32 | Accessibility, localization, device/OS compatibility | Partial / Unverified | Some UI tests/tokens and deployment config exist; no device matrix or accessibility audit performed. |

## Highest-priority risks

1. **P0 — Establish reproducible validation evidence.** The quick IPA run is resolved successfully for archive/package only; run core and simulator suites on the configured macOS CI, retain test/build artifacts, and add a device-based acceptance matrix before asserting install/sign reliability.
2. **P1 — Clarify and verify signing-engine boundaries.** Map the app’s selected engine to the concrete signer, distinguish the GPL-derived C core from MIT-derived Zsign and from Core signature-builder prototypes, and test entitlement/signature slot behavior end to end. This is a trust and maintenance concern, not proof of an immediate signing failure.
3. **P1 — Treat community sources/Anisette endpoints as untrusted.** Keep explicit source identity and provenance, separate verified-official curation from arbitrary feeds, review redirects/content and endpoint allowlists, and avoid trust language for catalog entries.
4. **P1 — Validate installation and account transitions on devices.** Exercise AFC and HTTPS fallback, classic and Remote Pairing, Free Apple ID 2FA, certificate/profile renewal, multi-account switching, cancellation, and failure recovery on real supported iOS versions.
5. **P1 — Close license/release compliance.** Keep notices/source offers aligned with shipped GPL-derived code. Do not copy AGPL or unlicensed sources absent explicit clearance. SideInstaller/iLoaderX use custom noncommercial/source-form terms; AltLoad expressly excludes substantially similar apps from its reuse carve-out. Request written permission before any contemplated use.

## Scope and confidence

The reference repos were pinned to GitHub default-branch commit SHAs and selected implementation files were read at those SHAs (see [source inventory](phase-1-source-inventory.md)). This is a path- and source-driven comparison, not a clone-by-clone exhaustive audit of every file, every historical revision, binaries, or transitive dependency licenses. The repositories were not built. API/service behaviors were not called. No iOS device or simulator was available. Legal conclusions are conservative engineering guidance only, not legal advice.
