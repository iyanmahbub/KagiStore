# Source-implementation evidence matrix

Every reference repository named by the mission was cloned
independently into the ignored research workspace
(`.research/repos/`, depth-30 history), inspected at source level
(structure, tests, dependencies, licensing, commit history, shared
lineage), and assigned an inspection status. SHAs below are the exact
commits that were read.

Method per repository: top-level and Swift-directory census, test-file
inventory, largest/most relevant sources read directly, dependency
manifests parsed (`Package.swift`, `Podfile`, `Cargo.toml`), license
text read, cross-repository filename intersection computed for
lineage. README text was used only as a supplement, never as the sole
evidence.

## 1. License classes and portability rules

KagiStore is **GPL-3.0**. Porting decisions follow one rule: code may
enter KagiStore only when the license permits a GPL-3.0 derivative and
any notice obligations can be honored; otherwise the repository is
concept-reference only (algorithms and behaviors re-derived, no
copying).

| Class | Repositories | Rule applied |
| --- | --- | --- |
| GPL-3.0 (same license) | RyukSign, Ksign, feather, KorSign, Odysseus, SignOs, Quill, NexStore, DefianceSign, SayoSign, VexSign | code and tests portable; preserve copyright headers |
| Apache-2.0 | wax-signer | portable; `NOTICE` obligations carried (its NOTICE states it contains no third-party code) |
| MIT | BariStore, Feather-Installer, Purple-Installer, SwiftIPA, Apparition | portable with copyright notice; SwiftIPA's SPM dependencies remain blocked |
| AGPL-3.0 | AltStore, SideStore, LiveContainer, MultiStore | **blocked pending owner decision** — concept reference only until the licensing question is resolved |
| Source-available / custom, explicitly not open source | AltLoad ("This is not an open source license"), SideInstaller, iLoaderX | **blocked** — inspection only |
| No license file | ForgeSign-iOS, SideKick, DLiPA | **blocked** (all-rights-reserved default) — inspection only |

## 2. Shared lineage (computed from filename intersections)

| Group | Members | Evidence | Consequence |
| --- | --- | --- | --- |
| Feather family | feather (ancestor), Ksign, KorSign, Odysseus, SignOs, NexStore, DefianceSign, Quill, RyukSign | identical vendored `Zsign/`, `NimbleKit/`, `AltSourceKit/`, `IDeviceKitten/`, `ARDecompression/`, `CertificateReader/`, `SigningHandler.swift`, `ServerInstaller+TLS.swift` (10+ repos share each) | one codebase, nine names; porting any member wholesale would duplicate the others — select behavior, not packages |
| SideInstaller ↔ iLoaderX | both | byte-identical `rust-core/Cargo.toml` (crate `sideinstaller_ffi`, same pinned `idevice` revision) and identical `src/` module list | treat as one source; one license decision covers both |
| AltStore family | AltStore → SideStore → MultiStore | retained `AltStore/` tree, `AltStoreCore`, `SideBackup`, migration policy folders | AGPL block covers all three |
| Owner lineage | VexSign ↔ KagiStore | 24 shared Swift basenames (`AppEnvironment`, `AppLifecycleCoordinator`, `PlistDiff`, `InstallQueue`, `ProvisioningProfile`, `DER`, …), 0 byte-identical — parallel evolution from a common private base | highest-trust port source (same owner, same GPL-3.0) |
| Independent | wax-signer, SayoSign, Apparition, SwiftIPA, ForgeSign-iOS, SideKick, BariStore, web tools | no shared unique filenames | evaluate on their own merits |

## 3. Master inspection table (27/27)

Status vocabulary: **selected** = adopted into the roadmap with
evidence rows below; **integrated** = already present in KagiStore
from earlier work; **concept** = behaviors/designs re-derived without
copying; **blocked** = license or dependency wall; **none** = no
usable implementation in the repository.

| # | Repository | SHA | License | What it actually is | Inspection status | Reusable capability → destination | Adaptation risk |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | barismd/BariStore | `88d5df9` | MIT | Python + Shortcuts + static site sideload stack (`baristore/`: `install.py`, `crypto.py`, `pairing/`, `certs/`); no iOS app source | inspected — concept | Shortcuts-driven install workflow; source JSON shapes → `Sources/` parsing | non-Swift; concepts only |
| 2 | FrizzleM/SideInstaller | `c4681c8` | custom (not open source) | iOS app (70 Swift) + `rust-core` FFI over `idevice` (pairing/TLS-PSK tunnel/RSD/XPC/install/AFC/misagent) + 16 test files | inspected — blocked | test *topics* (anisette servers, loopback, pairing targets, signing identity/teams) as a behavior checklist → `Devices/`, `OnDevice/` | license wall; Rust runtime forbidden |
| 3 | mirazbakis/AltLoad | `571c32a` | custom v6, "not an open source license" | iOS 17.4+ app: `Core/{Account, AltServer, Device, Install, JIT, Pairing}`, `altpair` Rust pairing tool, no tests | inspected — blocked | on-device install flow layout; certificate store organization | license wall; Rust `altpair` |
| 4 | iamgasgass/iLoaderX | `9a99010` | custom (same text as SideInstaller) | fork/sibling of SideInstaller (identical rust crate); 19 test files, 78 Swift | inspected — blocked | as SideInstaller (one decision covers both) | license wall |
| 5 | yodaluca23/Feather-Installer | `31a2a8d` | MIT | **web tool only** (JS + Cloudflare worker + argon2-browser) calling a third-party signing API | inspected — none | nothing portable (external service + browser crypto) | n/a |
| 6 | username252510/Purple-Installer | `572ab3a` | MIT | **static web page** signing third-party IPAs via a hosted API | inspected — none | nothing portable | n/a |
| 7 | faroukbmiled/RyukSign | `f6f94b5` | GPL-3.0 | full signer app (328 Swift) with `Backend/{Observable, Server, Storage}`, certificate reader, AR decompression, tweaks, widget | inspected — **integrated** | already ported into KagiStore in earlier milestones (escape scan, wildcard entitlements, vault wiring) | none — regression suite must keep passing |
| 8 | Nyasami/Ksign | `c14dedc` | GPL-3.0 | feather-family signer; `TweakHandler.s`, plist/hex editors, semi-local install method, `IDeviceKit` | inspected — concept | tweak-injection handling ideas → `Signing/Injection/`; file-browser UX → `Features/Files` | feather-family duplication |
| 9 | cliration/feather | `dcd33d8` | GPL-3.0 | family ancestor; Zsign-based signing, tunnel/pairing settings, archive/compression settings | inspected — concept | settings taxonomy (server & SSL, tunnel & pairing, signing options) → `Features/Settings` | Zsign (C++) must not be imported — KagiStore engines are native Swift |
| 10 | korboybeats/KorSign | `f20892f` | GPL-3.0 | feather-family + batch library ops, updater server, Python tools, widget, `LICENSE_LC`/`LICENSE_ELLEKIT` notices | inspected — concept | batch sign/queue UX → `Jobs/` + `Features/Signing` | duplicated feather core |
| 11 | mirazbakis/Odysseus | `6ec6d60` | GPL-3.0 | feather-family + **`SideSign` package** (`DeveloperPortal/Authentication.swift`, 45KB) + AppleID backend + Discover UI + `HOW_IT_WORKS.md` | inspected — concept | direct-portal authentication reference for a future non-relay account mode → `Accounts/DeveloperPortal` (currently relay-only by design) | portal protocol drift; relay remains the shipped path |
| 12 | ihateios/SignOs | `a424b35` | GPL-3.0 | feather-family + App Intents, Discover/Search, certificate-health settings | inspected — concept | intent surface patterns → `Extensions/AppIntents` | duplication |
| 13 | NuzProjects/Quill | `8c9dc0b` | GPL-3.0 | feather-family restructured as `Quill/{App, Core, Features}` + Share/Widgets + **4 real tests** (`InstallErrorExplainer`, `PayloadRange`, `ReleaseRules`, `TransferFiles`) + UDID-mismatch fix in HEAD | inspected — **selected** | test patterns → `KagiStoreTests/InstallationTests/`; HTTP range-transfer correctness → `Downloads/Transfer` | low — tests are small, GPL-3.0 compatible |
| 14 | NexSideloading/NexStore | `d4c7fc1` | GPL-3.0 | feather-family store variant | inspected — concept | store presentation details → `Features/Store` | duplication |
| 15 | Ventspew/DefianceSign | `f56aae3` | GPL-3.0 | feather-family + app-store views, hex/plist editors, services, website assets | inspected — concept | as Ksign/NexStore | duplication |
| 16 | Asuka4scape-team/SayoSign | `69fb936` | GPL-3.0 | independent signer (28 Swift app + C hook engine `SayoHook.c` + Rust `sayoidev` + desktop/CLI) | inspected — **integrated** | iOS app layer ported exhaustively in earlier milestones (Apple ID, hooking, installer, pairing) | C/Rust sides intentionally not ported |
| 17 | dylldev/wax-signer | `f5b745a` | Apache-2.0 (+NOTICE) | **modular SPM signer: `CredentialKit`, `IPAKit`, `SigningKit`, `InstallKit`, `SourcesKit`, iOS 17/macOS 15, zero external deps, 91 test files** | inspected — **selected** | tested behaviors (parser safety, code resources, fat Mach-O, profile selection, signing cancellation, PKCS#12 modern, bounded icons, audit regressions) → new `KagiStoreTests` + cross-check of `Signing/Verification` | port tests first, implementations only where a KagiStore gap is proven; preserve NOTICE |
| 18 | Mesutcydev/ForgeSign-iOS | `a2d3913` | **none** | zsign + OpenSSL framework wrapper (third-party binary deps) with loopback install server, remote HTTPS manifest, alt-server provisioning, remote anisette, 73KB device characterization tests | inspected — blocked | *concepts*: bounded transfer, loopback OTA manifest, provisioning audit trail → `Installation/`, `Downloads/` (re-derived) | no license → no copying; OpenSSL framework forbidden |
| 19 | xsxs18-dev/SwiftIPA | `7b2ccbd` | MIT | zsign-based signer; **SPM deps: OpenSSL + ZIPFoundation**; `InstallServer.swift` (13KB), `MachO.swift`, `DebExtractor` | inspected — selected (file-level) | pure-Swift OTA `InstallServer` patterns → `OnDevice/LocalServer` after per-file license/deps check | package-level deps blocked; only dependency-free files eligible |
| 20 | altstoreio/AltStore | `56854e6` | AGPL-3.0 | canonical store + AltServer/AltDaemon/AltJIT; **28-file `Operations/` model**; CocoaPods deps; `AltTests` (59KB) | inspected — blocked (license) | *concepts*: operation graph, refresh groups, error log → `Jobs/` + Action Engine design | AGPL wall; Pods wall |
| 21 | SideStore/SideStore | `452e5f9` | AGPL-3.0 | AltStore fork with on-device refresh, **CoreData migration policies v11→v17**, certificate store, wireless pairing settings | inspected — blocked (license) | *concepts*: migration policy discipline → `SystemServices/Database/Migrations` (already the pattern), certificate store UX | AGPL wall |
| 22 | LiveContainer/LiveContainer | `8db9124` | AGPL-3.0 | guest-container execution: multitask dock, JIT-less diagnosis, tweak loader, share extension | inspected — blocked (license) | *concepts*: JIT-less diagnostics UX → `Features/JIT`, container management → `Features/Containers` | AGPL wall |
| 23 | AhmedBafkir/DLiPA | `8bc61ee` | none | **no source published** — README + screenshots only (App-Store-download concept) | inspected — none | nothing to inspect beyond the concept | n/a |
| 24 | huzaifah1530-bot/SideKick | `0a969a3` | **none** | polished Swift app: `Services/` (59 files), GitHub source-history/tracking tests (27), imported-certificate catalog, LiveContainer import, vendor regression tests | inspected — blocked (license) | *concepts*: source update history & baseline tests → `Sources/` refresh provenance; certificate catalog UX | no license → no copying |
| 25 | lungustefan/MultiStore | `209df73` | AGPL-3.0 | SideStore fork with multi-store settings, discovery, wireless pairing | inspected — blocked (license) | *concepts*: multi-source discovery → `Features/Sources` | AGPL wall |
| 26 | illixion/Apparition | `85cd669` | MIT | Rust core + desktop/service + iOS/tvOS/visionOS `Probe` UI; nearby signing, JIT launcher, privacy/national-CA tests | inspected — selected (concepts/tests) | privacy-test and source-test patterns → `KagiStoreTests`; 7-day refresh UX → `Library/` status model | Rust core not portable; Swift UI is platform-specific |
| 27 | iyanmahbub/VexSign | `5190283` | GPL-3.0 | **owner flagship**: full DesignSystem theme stack, `Packages/NativeSigning` (34 test files), SideSign, DeviceBridge, Docs/* engineering handbooks, lint/format/hooks | inspected — **selected (primary)** | complete theme system → `KagiStore/DesignSystem/`; NativeSigning test behaviors → Native engine verification; shared-contract language → architecture docs | same-owner, same license — lowest risk; adapt package imports (`NimbleViews`, `AltSourceKit`) to local equivalents |

Totals: 27 inspected · 3 selected (VexSign primary, wax-signer,
Quill/SwiftIPA file-level) · 2 integrated (RyukSign, SayoSign) ·
8 concept-only · 7 blocked (4 AGPL + 3 custom/no-license) · 2 with no
implementation (DLiPA, web tools ×2 counted in concept/none above).

## 4. Selected capability evidence rows

Each row is a decision-grade link from an inspected implementation to
a KagiStore destination. "Commit" is the inspected SHA from §3.

| Capability | Evidence (repository @ commit, paths, tests) | KagiStore destination | Adaptation plan | Risk |
| --- | --- | --- | --- | --- |
| **Complete theme system: palettes** | VexSign @ `5190283` — `VexSign/DesignSystem/Styles/Colors/Theme.swift` (background/card/separator/tint/radius/spacing/shadow/gradient tokens per theme), `ThemePalettes.swift` (console, log levels, overlay, flare, accents, log-phase, banner palettes; colour literals policy referenced) | `KagiStore/DesignSystem/Styles/` | port tokens verbatim; replace `NBRadius`/`NBSpacing` (NimbleViews) with local constants; rename `VexSign*` identifiers to neutral `KagiStore` names; keep GPL-3.0 header | low |
| **Theme system: appearance behavior + persistence** | VexSign @ `5190283` — `Styles/AppStyle.swift` (`VexSignVisualTheme` 7 cases, `VexSignFontFamily`, `VexSignStylePreferences` keys, color-scheme mapping, default accent hexes), `Features/Settings/Models/AppearanceStore.swift` (publish + `nonisolated snapshot()`, font-scale clamp 0.85–1.25, animation flag, UserDefaults keys) | `KagiStore/App/State/SettingsStore` + `DesignSystem` | new persisted keys under a KagiStore prefix with backward-compatible defaults; migrate existing `StoreConfiguration.Appearance` (system/light/dark) into the theme picker; snapshot pattern copied for off-main reads | medium — persistence migration must default safely |
| **Theme system: typography + accents** | VexSign @ `5190283` — `Typography/ThemeTypography.swift` (screenTitle/rowTitle/metadata/identifier; semantic-style mapping rationale), `Styles/Colors/Color+userTint.swift` (user tint hex + darkened sibling + semantic surface aliases) | `KagiStore/DesignSystem/Typography/`, `Styles/` | drop `AltSourceKit` import (tint helpers re-implemented locally with CryptoKit-free UIColor math); wire into `Localizable` for picker titles | low |
| **Theme system: settings UI + motion** | VexSign @ `5190283` — `Features/Settings/Views/Customization/Appearance/{AppearanceView, AppearanceTintColorView}.swift`, `DesignSystem/Modifiers/{AppMotion, WebThemeMotion}.swift`, `AppStyle.swift` button press treatment (Reduce Motion aware, no `@AppStorage` inside `ButtonStyle`) | `Features/Settings/` appearance section | re-skin existing appearance section; honor `accessibilityReduceMotion`; tint picker replaces the current 3-way appearance picker | medium — iOS 17 API surface must be checked in CI |
| **Signing test battery (behavior oracle)** | wax-signer @ `f5b745a` — `Tests/SigningKitTests/`: `ParserSafetyTests`, `SignatureVerifierTests`, `CodeResourcesTests`, `FatMachOTests`, `MachOMalformedTests`, `ProfileSelectionTests`, `SigningCancellationTests`, `BoundedIconTests`, `KeychainIdentityTests`, `LibraryInjectorTests`, `EligibilityFindingsTests`, `AuditRegressionTests`, `PerfTests`; `Tests/CredentialKitTests/` (PKCS#12 modern, parsers, credential store + fixture generator) | `KagiStoreTests/SigningTests/`, `KagiStoreKit/Tests/` | port test *scenarios* (Apache-2.0, preserve NOTICE) as KagiStore tests written against KagiStore APIs; any failing test = either a KagiStore bug (fix) or a documented divergence | medium — fixture formats differ; port fixtures with generators |
| **Module-boundary precedent** | wax-signer @ `f5b745a` — `Package.swift`: five leaf libraries, tests per module, platforms iOS 17/macOS 15, **no external dependencies** | validates KagiStore single-target rule (see architecture gap analysis) | no code change; cite as evidence that iOS 17 + zero deps + strong tests are achievable | none |
| **Install error taxonomy tests** | Quill @ `8c9dc0b` — `Tests/QuillCoreTests/{InstallErrorExplainerTests, PayloadRangeTests, ReleaseRulesTests, TransferFilesTests}.swift` | `KagiStoreTests/InstallationTests/` (new), `Downloads/Transfer` | mirror scenarios against existing `InstallFailureExplainer` and range-transfer code; GPL-3.0 compatible | low |
| **OTA install server patterns** | SwiftIPA @ `7b2ccbd` — `SwiftIPA/Services/InstallServer.swift` (13KB), shares name with KagiStore's own server (independent implementation) | `KagiStoreKit/Sources/OnDevice/LocalServer/` | per-file MIT review; only adopt behaviors (manifest URL handling, session teardown) where KagiStore's server lacks them; never add OpenSSL/ZIPFoundation | low if file-level |
| **Operation-model reference** | AltStore @ `56854e6` — `AltStore/Operations/` (28 operations, contexts, errors, refresh groups) | Action Engine design (gap analysis §3) | concepts only (AGPL): contextual operations, refresh grouping, typed error log — re-expressed over KagiStore's `Jobs/` queue | license wall |
| **Migration-policy discipline** | SideStore @ `452e5f9` — `AltStore/Core/Model/Migrations/Policies/v11-to-v17*/` | `SystemServices/Database/Migrations/` | concepts only (AGPL): named policy types per version step — KagiStore already uses `SchemaMigration`; align naming/testing style | license wall |
| **Bounded transfer + loopback OTA + provisioning audit** | ForgeSign-iOS @ `a2d3913` — `Tests/{BoundedTransferTests, LoopbackInstallServerTests, FileCopyOperationTests, MobileCharacterizationTests}.swift`, `App/Services/ProvisioningAudit.swift` | `Downloads/Transfer`, `OnDevice/LocalServer`, `Provisioning/` | concepts only (no license): re-derive bounded copy operations and an audit trail of provisioning decisions; tests rewritten from scratch | license wall |
| **Source history / baseline tracking** | SideKick @ `0a969a3` — `Tests/SideKickCoreTests/{GitHubHistoryClientTests, GitHubHistoryStoreTests, GitHubBaselineTests, GitHubTrackingTests, DailyRefreshReminderPlanTests}` | `Sources/` refresh + `Features/Sources` | concepts only (no license): per-source version baseline and update history surfaced in UI | license wall |
| **Pairing/tunnel/install edge cases** | SideInstaller @ `c4681c8` / iLoaderX @ `9a99010` — `rust-core/src/{account, apple_session, certs, entitlements, ipa, …}.rs`, tests: `AnisetteServersTests`, `LoopbackTests`, `PairingTargetsTests`, `SigningTeamsTests` | `Devices/`, `OnDevice/` test plans | concepts only (custom license): use their test *titles* as a device-test checklist in `docs/Guides/RealDeviceValidation.md`; Swift tunnel stays | license wall + Rust |
| **Privacy & national-CA test patterns** | Apparition @ `85cd669` — `ApparitionTests/{ReportPrivacyTests, NationalCATests, GitHubSourceTests}` | `KagiStoreTests/` | MIT: borrow test structure (assert no telemetry, certificate pinning behavior) written against KagiStore code | low |
| **Shortcuts install workflow** | BariStore @ `88d5df9` — `docs/shortcut.md`, `baristore/{install, pairing, certs}.py` | `Extensions/AppIntents/` | MIT: workflow concept only (no Python) | low |
| **Native engine deep behaviors** | VexSign @ `5190283` — `Packages/NativeSigning/Tests/`: `NativeAppleProfileCMSTests`, `NativeChainedFixupsTests`, `NativeDesignatedRequirementTests`, `NativeDyldBytecodeTests`, `NativeExportTrieTests`, `NativeMachOLoaderPolicyTests`, `NativeMachOMutationTests`, `NativeSignedOutputTests`, `NativeProvisioningPlanTests`, `NativeV3AnisetteTests`, `SideSignTwoFactorBrokerTests`, … (34 files) | `KagiStoreTests/SigningTests/` + `Signing/Engines/Native/Verification/` | same-owner GPL-3.0: adopt scenario coverage KagiStore lacks (chained fixups, export trie, designated requirement) as tests first; implementations only where a gap is proven | medium — feature parity must be verified in CI |
| **Shared-contract language** | VexSign @ `5190283` — `Docs/Integration/system-integration-2026-11.md` (identity availability = expiry **and** revocation; capability refusal over default pass; one lease/run per operation; generation-token cancellation; single download-admission identity rule) | `docs/engineering/architecture-gap-analysis.md` §3, then code | adopt as KagiStore contract wording; implement missing pieces as roadmap items | none for docs; medium for code |

## 5. Explicit non-entries (recorded, not skipped)

| Repository | Reason nothing enters the product |
| --- | --- |
| Feather-Installer, Purple-Installer | browser/worker tools calling hosted signing APIs — no on-device code, no Swift |
| DLiPA | repository contains no source at all |
| AltLoad, SideInstaller, iLoaderX | licenses explicitly exclude open-source reuse |
| ForgeSign-iOS, SideKick | no license grant; zsign/OpenSSL binaries additionally forbidden |
| AltStore, SideStore, LiveContainer, MultiStore | AGPL-3.0 — blocked pending owner decision (see risk plan) |
| Any Zsign / ARDecompression / NimbleKit / AltSourceKit package | third-party or duplicated subsystems — KagiStore ships its own engines, archive handling, and DesignSystem; importing them would create duplicate architecture |

## 6. Already integrated (regression-protected)

| Repository | Integration evidence | Protection |
| --- | --- | --- |
| RyukSign | earlier milestones: escape scan, wildcard entitlement expansion, vault wiring (commits through `ed27452` era); keychain-isolation hack explicitly reverted and banned | `KagiStoreTests` signing suites + `check_repo` token bans |
| SayoSign | exhaustive iOS app port earlier (`8a76e7c` era): Apple ID flow, hooking, installer, pairing | signing/regression suites; C hook engine intentionally not ported |
