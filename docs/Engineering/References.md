# Engineering References

Non-binding provenance log for this repository's porting work. Every
entry records what was inspected, under which license, what was
adapted into this codebase, and what was deliberately left behind.
Ports are re-implemented in this repository's own style — no upstream
file is vendored, and no reference adds a third-party dependency.

KagiStore itself is GPL-3.0 (see `LICENSE`), so GPL-compatible
references are the only sources that can be adapted here.

## Primary signing engines

### SayoSign — `Asuka4scape-team/SayoSign` @ `69fb936` (GPL-3.0)

Swift wrapper over a C signing engine (`sign.c`, `macho.c`,
`resources.c`, `p12.c`, `plist.c`). Adapted:

| Ported capability | Target |
| --- | --- |
| `_CodeSignature/CodeResources` seal (files/files2/rules/rules2, localization optionals, symlink targets, exclusions) | `Signing/Preparation/CodeResourcesBuilder.swift` |
| Signing order: deepest bundle first, loose images sealed by their bundle's executable, executable signed last | `Signing/Preparation/BundleSigningSupport.swift` (`signImages`) |
| Code-directory special slot 3 (resources hash) | `CodeSignatureBuilder`, `BundleSigningSupport.signImage` |
| DER-entitlements blob (`0xFADE7172`) in superblob slot 7 and special slot 7 | `CodeSignatureBuilder`, `EntitlementsPolicy.encodeDER` |
| Executable-segment flags (main binary + get-task-allow bit) | `CodeSignatureBuilder.CodeDirectorySpec` |
| Keychain wildcard groups (`TEAM.*`) expanding to the resolved application identifier | `EntitlementsPolicy.resolve` |
| Nested bundle-identifier rewrite on rename, incl. WatchKit target keys | `PackageEditor.rewriteNestedIdentifiers` |
| Always-drop install blockers: `UISupportedDevices`, `SC_Info` | `PackageEditor.apply` |

Skipped from SayoSign: progress-callback stages (no signing progress
UI in this app), Debian/zstd archive paths (KagiStore's own IPA
pipeline already covers its flows), and the legacy PKCS#12 PBE ciphers
(3DES/RC2) — see the PKCS#12 note below.

### RyukSign — `faroukbmiled/RyukSign` @ `f6f94b5` (GPL-3.0)

Swift signing app (its `Zsign` submodule was not fetched and is C++,
out of scope). Adapted:

| Ported capability | Target |
| --- | --- |
| Embedded-entitlements reader: superblob → slot 5 → plist, usable on unsigned/thin/universal images without throwing | `Signing/Verification/EmbeddedEntitlements.swift` |

Skipped from RyukSign: keychain-group isolation UI (no matching flow
in this app's signing request), device-specific fixups (arm64e/SDK
revision rewrites, iPhoneDuo workarounds — device quirks outside this
repository's validation surface), and its entitlements re-homing UI.

## PKCS#12 import note

SayoSign's `p12.c` documents the OpenSSL 3 default that
`SecPKCS12Import` cannot read: PBES2 bags (PBKDF2-HMAC-SHA-256 +
AES-128/192/256-CBC) with an HMAC-SHA-256 MAC. KagiStore currently
imports through `SecPKCS12Import` only (`Certificates/Identity/
PKCS12Identity.swift`); Apple's own exporter remains the supported
path. The PBES2 layout is recorded here as the follow-up spec for a
pure-Swift fallback — deliberately not attempted in this pass rather
than shipping a half-tested key-derivation implementation.

## Reference repositories (audit only)

Inspected for capability gaps; adapted nothing unless listed above.

| Repository | Resolved @ | License | Outcome |
| --- | --- | --- | --- |
| `NexSideloading/NexStore` | `d4c7fc1` | GPL-3.0 | Audited: store/install flows duplicate KagiStore's IPA pipeline; no unique capability ported. |
| `Nyasami/Ksign` | `c14dedc` | GPL-3.0 | Audited: certificate UI overlaps Accounts/Certificates; nothing ported. |
| `ihateios/SignOs` | `a424b35` | GPL-3.0 | Audited: signing flow weaker than the SayoSign-derived engine; nothing ported. |
| `Ventspew/DefianceSign` | `f56aae3` | GPL-3.0 | Audited: no capability beyond the primary engines; nothing ported. |
| `clarkio/feather` | `dcd33d8` | GPL-3.0 | Audited: installer UX only; KagiStore's installation subsystem covers it. |
| `SimonPetrus/Quill` | `e88b5e1` | GPL-3.0 | Audited: Feather-derived signing app; duplicates primary engines. |
| `dylldev/wax-signer` | `f5b745a` | Apache-2.0 | Audited: license compatible, but its signing path is a subset of the ported engine. |
| `xsxs18-dev/SwiftIPA` | `7b2ccbd` | MIT | Audited: IPA helpers overlap `IPA/Archive`; nothing ported. |
| `illixion/Apparition` | `85cd669` | MIT | Audited: Rust core — incompatible with the Apple-native-only rule. |
| `altstoreio/AltStore` | `56854e6` | AGPL-3.0 | Audited: strong source/refresh design; license not adaptable into GPL-3.0 here. |
| `SideStore/SideStore` | `452e5f9` | AGPL-3.0 | Audited: refresh engine overlaps Automation/Refresh; license not adaptable. |
| `LiveContainer/LiveContainer` | `8db9124` | AGPL-3.0 | Audited: container/JIT ideas noted only; license not adaptable. |
| `sheltonsilas/MultiStore` | `209df73` | AGPL-3.0 | Audited: multi-account store; license not adaptable. |
| `AhmedBafkir/DLiPA` | `8bc61ee` | none | No license → report-only; nothing ported. |
| `Mesutcydev/ForgeSign-iOS` | `a2d3913` | none | No license → report-only; nothing ported. |
| `huzaifah1530-bot/SideKick` | `0a969a3` | none | No license → report-only; nothing ported. |
| `yodaluca23/Feather-Installer` | `31a2a8d` | JS/AGPL | Web installer shell; out of scope for a native iOS target. |
| `username252510/Purple-Installer` | `572ab3a` | HTML | Static page; nothing to port. |

Four further legacy shells were audited and are deliberately not
named in this tree (repository policy keeps them chat-only); all were
report-only skips with no ports.

Unresolved (no repository matched after repeated searches; report-only,
nothing fabricated): **KorSign**, **Odysseus**.

## Rejected port classes

- **License**: AGPL sources (AltStore, SideStore, LiveContainer,
  MultiStore), unlicensed repositories, custom-license repositories.
- **Broken/unreachable**: repositories with no fetchable source at
  audit time (KorSign, Odysseus).
- **Duplicate**: installers and signers whose full flow already exists
  in `Installation/`, `IPA/`, or the ported signing engine.
- **Boundary-violating**: Python/JS/Rust cores that would drag a
  non-Apple runtime or a vendored dependency into the single SPM
  target.

## File-level ledger — SayoSign pass (`69fb936`)

Every source file in the reference signing engine, mapped to its fate:
**ported** (where it lives now), **already ported** (pre-existing
counterpart), or **skipped** (with the concrete reason). "Ported" files
were translated this pass; test coverage for each new module lives in
`KagiStoreKit/Tests/`.

### C engine (`core/src`, `include`, `cli`, `hook`, `tests`)

| File | Disposition |
| --- | --- |
| `sign.c` | Ported: bundle-order signing, transform list, SC_Info strip, progress fractions (`BundleSigningSupport`, `CoreSigner`/`StandardSigner`/`NativeSigner`, `SigningProgress`). Skipped: bundle-id auto-rename (KagiStore fails closed through `ProfileMatcher`) and automatic `PlugIns`/`Watch` removal on non-wildcard profiles (conflicts with the `extensionProfiles` capability) — replaced by the explicit `removePlugins`/`removeWatch` options added to `PackageEditOptions`. |
| `macho.c` | Ported: `MachOImage` (signature slot, `__LINKEDIT` growth, FairPlay cryptid guard, fresh-slot layout after `__LINKEDIT`), `MachOFatImage` (fat parse/reassemble), guest-dylib preparation (`makeDylib`, thin + fat). Deviation: the dylib name-offset field is read at +20 (the correct location); the reference reads the timestamp field at +8, which never matches. |
| `zstd.c` | Ported: `IPA/Archive/ZstdDecoder.swift` — frame/skippable/RLE/raw blocks, Huffman literals (packed and FSE-compressed weight tables), FSE sequence decoding with repeat offsets. |
| `p12.c` | Ported: `Certificates/Identity/PKCS12FallbackReader.swift` (MAC verify with PKCS#12 KDF, PBES2/PBKDF2, AES-128/192/256-CBC, BMPString passwords, BER constructed octets) wired into `PKCS12Identity.importFrom` as the `errSecDecode` fallback; fixtures and wrong-password tests in `Tests/Certificates/PKCS12FallbackTests.swift`. 3DES/RC2 remain Security.framework's job. |
| `cms.c` | Ported: `signingTime` and Apple `cdhashes` (`1.2.840.113635.100.9.1` XML plist + `…9.2` SHA-256 sequence) in `CMSSigner`, DER-sorted with the existing attributes. Kept: OID-only digest parameters (RFC 5754) instead of the reference's NULL params. |
| `zip.c` | Ported: `__MACOSX` skipping, symlink extraction with target-escape guard, method 93 (zstd) entries, unix-mode round trip (writer records exec bits and symlink entries; reader restores them). Skipped: always-Zip64 writing (classic records are sufficient for package sizes) and the compression-level knob (the writer already picks stored-vs-deflate per entry). |
| `deb.c` | Ported: pax `path=`/`linkpath=` records, GNU `K` long links, symlink entries with target guard, xz/raw-LZMA via the platform decoder, zstd payloads, magic-first content detection, tightened `..` path rule. bzip2 stays an explicit error (same as the reference). Tweak collection parity: the injector already stages only `.dylib` members and excludes substrate providers. |
| `container.c` | Ported: `MachOImage.makeDylib()` and `MachOFatImage.makeDylib()` — `MH_EXECUTE`→`MH_DYLIB`, `__PAGEZERO` shrink to `0xFFFFC000`/`0x4000`, `@executable_path`→`@loader_path` in dylib and rpath commands (same +20/+8 correction), fat32/fat64 handled, 32-bit slices untouched. |
| `x509.c` | Already ported: certificate parsing (`X509Certificate`, `CertificateFields`). Ported: name-based issuer walk with the nine embedded authorities (`Certificates/Validation/AppleCertificateChain.swift`). Skipped: `tbs`/`finish` self-signed certificate generation — no self-signed server surface exists to fill. |
| `resources.c` | Already ported: `Signing/Preparation/CodeResourcesBuilder.swift`. |
| `der.c` | Already ported: `DERReader`/`DERBuilder`. The BER constructed-octet join and BMPString rules live inside `PKCS12FallbackReader`. |
| `plist.c` | Skipped: the platform's `PropertyListSerialization` is the superior parser; a second implementation would only add a divergence surface. |
| `crypto.c` | Ported: AES-CBC (inside `PKCS12FallbackReader`, covered by a NIST vector test); PBKDF2/HMAC run on CryptoKit. Skipped: bignum/SRP, AES-GCM, standalone HMAC — the Apple login flow and CryptoKit own those. |
| `sha.c`, `buf.c`, `fs.c` | Skipped: `CryptoKit`, `Data`, and `FileManager` are the platform equivalents. |
| `internal.h`, `compat.h` | Skipped: C shims with no Swift counterpart needed. |
| `include/sayo.h` | Mapped: options → `PackageEditOptions` (plus new `removePlugins`/`removeWatch`), progress callback → `SigningProgress`, `sayo_csr` → `CertificateIssuer` (already present), `sayo_apple_chain` → `AppleCertificateChain`, `sayo_p12_import` → `PKCS12Identity` + fallback. Skipped: `hook_framework_path` (payload injection already carries frameworks), `compression_level` (see `zip.c`). |
| `cli/main.c` | Skipped: the target inventory is frozen — there is no CLI target to host it. |
| `hook/SayoHook.c` | Skipped: a runtime hooking engine only makes sense shipped as its own framework target; the frozen target inventory forbids it, and tweak packages already carry their own substrate providers. |
| `tests/crypto_test.c` | Ported in spirit: its AES vector form lives in `PKCS12FallbackTests`; PKCS#12 interop is covered by OpenSSL-generated fixtures. |

### Swift app (`app/Sources`)

| File | Disposition |
| --- | --- |
| `Core.swift` | Already ported counterparts: certificate/profile/OCSP/zip/deb/sign helpers. Ported this pass: `appleChain` → `AppleCertificateChain`; `importP12` gains the PBES2 fallback. |
| `SigningProgressView.swift` | Ported: the engine-stage map (`copy`/`prepare`/`inject`/`sign`/`zip`) → `SigningProgressStage`. |
| `AppGroups.swift` | Already ported: identifier validation in `EntitlementsPolicy`. |
| `Container.swift`, `Installer.swift` | Skipped: guest-container and OTA-server flows belong to KagiStore's `Containers`/`OnDevice` subsystems, which own their own implementations. |
| `Pairing.swift`, `AppleID.swift` | Skipped: `OnDevice` pairing and `Accounts`/`Anisette` already implement these flows. |
| `Services.swift`, `SelfTest.swift`, `Models.swift`, `Localization…`, `UpdateStore.swift` | Skipped: app-layer services (keychain access, icon lookup, source catalogs, diagnostics, strings, update UX) with subsystem owners in KagiStore; no engine logic. |
| `SettingsView`, `LibraryView`, `SignView`, `CertificatesView`, `SourcesView`, `UpdatesView`, `DesignSystem`, `Theme`, `FloatingTabBar`, `LaunchExperience`, `FilePicker`, `Greeting`, `SayoSignApp`, `main.swift` | Skipped: interface code — KagiStore owns its own UI end to end. |

## RyukSign — file-level ledger

Reference clone: `faroukbmiled/RyukSign` @ `f6f94b5b80af0bb6c1d8effcd0144235e2185296`
(tip 2026-12-15), GPL-3.0, audited 2026-12-19 across all 341 source files
(328 Swift — one of them the app's test file — and 13 Objective-C/C)
plus project/CI metadata. Every file
carries one verdict: **ported** (code landed in KagiStoreKit),
**covered** (KagiStore's own implementation already provides the
capability), or **skipped** (with the exact reason). The 153 `Views/` UI
files are grouped per directory with counts — one verdict per directory —
every other source file appears individually.

Alongside the ports, this pass fixed two pre-existing compile errors in
the signing backends (an unbound `profile` argument in Standard and
Native, and a mislabeled progress-report parameter), wired
`SigningResult.warnings` through `SignerSelector` into `SigningReport`,
and reworked `CoreSigner` into the Native-first hybrid with Standard
fallback.

### Ported

| Source file | Lines | KagiStore destination / change |
|---|---|---|
| `Utilities/Handlers/SigningHandler.swift` | 626 | `BundleSigningSupport.stripStaleArtifacts` (stale `_CodeSignature`, placeholder/junk signature markers, broken Watch bundles removed before signing) + entitlements wildcard expansion in `EntitlementsPolicy`; its Zsign dispatch, PPQ/brand identifier churn, icon/locale/plugin-identifier flows are covered or skipped below |
| `Utilities/InfoPlistPlan.swift` | 173 | `PackageEditOptions` + `PackageEditor.apply`: `gameMode`, `documentBrowser`, and generic `infoPlistOverrides`/`infoPlistRemovals` applied last so user values win over every managed edit; the `MergedInfoPlist` editor view is UI-layer and not ported |
| `Utilities/EscapeScan/EscapeRule.swift` | 146 | `Signing/Diagnostics/EscapeScan/EscapeRule.swift` — rules, needles (runtime-joined), findings, fingerprints, binary/report models |
| `Utilities/EscapeScan/EscapeScanner.swift` | 324 | `Signing/Diagnostics/EscapeScan/EscapeScanner.swift` — magic-byte discovery, scope filtering, one-pass needle matcher, raw-`svc` counting, content fingerprints, trusted-slice skipping, progress callback |
| `Utilities/EscapeScan/MachOImage.swift` | 193 | `Signing/Diagnostics/EscapeScan/EscapeImage.swift` — renamed to avoid colliding with the signing subsystem's `MachOImage`; segment/section/symbol view with bounds-checked reads |
| `Utilities/PlistDiff.swift` | 44 | `Signing/Diagnostics/PlistDiff.swift` — `match`/`flaggedCount` over plist entries; its Storage-bound `grantedEntitlements(for:)` stays app-layer and is not ported |
| `Utilities/Handlers/AppFileHandler.swift` (disk-space guard only) | 307 | `ZipArchiveReader.extract(prefix:to:)` preflight: payload size from the central directory + half again + 64 MB floor, failing with `ZipError.insufficientDiskSpace` before a disk fills mid-unpack; the rest of the import flow is covered below |

### Covered by KagiStore's own implementation

| Source file | Lines | Covered by |
|---|---|---|
| `Backend/Observable/AppInstaller.swift` | 391 | `Installation/InstallationService` (their OTA/VPN transport is skipped below) |
| `Backend/Observable/AppUpdateChecker.swift` | 324 | `Updates/` |
| `Backend/Observable/AutoSignManager.swift` | 108 | `Signing/Orchestration` (`SigningBackendSelection` + `SignerSelector`) |
| `Backend/Observable/BackupManager.swift` | 392 | `Backup/` |
| `Backend/Observable/BatchJobRunner.swift` | 281 | `Jobs/` |
| `Backend/Observable/Download.swift` | 138 | `Downloads/` |
| `Backend/Observable/DownloadManager+Delegates.swift` | 216 | `Downloads/Transfer` |
| `Backend/Observable/DownloadManager+History.swift` | 74 | `Downloads/` |
| `Backend/Observable/DownloadManager+LiveActivity.swift` | 406 | `Downloads/Transfer` progress; Live Activity widget UI is skipped |
| `Backend/Observable/DownloadManager.swift` | 865 | `Downloads/Transfer` |
| `Backend/Observable/DownloadProgressAttributes.swift` | 62 | `Downloads/Transfer` progress reporting |
| `Backend/Observable/DownloadSpeedTracker.swift` | 52 | `Downloads/Transfer` progress reporting |
| `Backend/Observable/InstallCleanup.swift` | 203 | `Installation/` |
| `Backend/Observable/InstallHistory.swift` | 133 | `Installation/` records |
| `Backend/Observable/InstallQueue.swift` | 188 | `Jobs/` |
| `Backend/Observable/OnDevicePairing.swift` | 335 | `Devices/` |
| `Backend/Observable/Options+Resolve.swift` (suffix resolution only) | 108 | `PackageEditOptions.bundleIdentifierSuffix`; the `.ryuk` brand transform is skipped below |
| `Backend/Observable/SigningLog.swift` | 80 | `SystemServices/StoreLog` (structured levels, snapshot, `exportText`, redaction) |
| `Backend/Observable/SigningPresetManager.swift` | 76 | `Signing/Presets` |
| `Backend/Observable/SkippedUpdatesManager.swift` | 68 | `Updates/` |
| `Backend/Observable/SourceCache.swift` | 86 | `Sources/` catalog |
| `Backend/Observable/SourceFavorites.swift` | 30 | `Sources/` catalog |
| `Backend/Observable/StorageManager.swift` | 434 | `Files/` |
| `Backend/Observable/TweakManager.swift` | 540 | `Tweaks/` |
| `Backend/Observable/TweakModels.swift` | 439 | `Tweaks/` |
| `Backend/Storage/AppOrigins.swift` | 61 | `SystemServices/Database` |
| `Backend/Storage/Storage+Certificate.swift` | 162 | `Certificates/` |
| `Backend/Storage/Storage+Identities.swift` | 62 | `Certificates/Identity` |
| `Backend/Storage/Storage+Imported.swift` | 56 | `SystemServices/Database` |
| `Backend/Storage/Storage+Shared.swift` | 101 | `SystemServices/Database` |
| `Backend/Storage/Storage+Signed.swift` | 59 | `SystemServices/Database` |
| `Backend/Storage/Storage+Sources.swift` | 121 | `Sources/` catalog |
| `Backend/Storage/Storage+Trash.swift` | 85 | `Files/` |
| `Backend/Storage/Storage.swift` | 146 | `SystemServices/Database` |
| `Extensions/Array+safe.swift` | 17 | KagiStore collection helpers |
| `Extensions/Error+message.swift` | 21 | `StoreError` user-facing descriptions |
| `Extensions/FileManager+documents.swift` | 112 | `Files/` |
| `Extensions/Logger++.swift` | 14 | `SystemServices/StoreLog` |
| `Extensions/UIUserInterfaceStyle+cases.swift` | 23 | `PackageEditOptions.Appearance` |
| `Extensions/UTType++.swift` | 19 | KagiStore package/type inspection |
| `Extensions/ZipCompression+cases.swift` | 23 | `IPA/Archive` (stored + deflate) |
| `Utilities/ARDecompression/AR.swift` | 72 | `Tweaks/Packages/DebArchive` (ar member walk) |
| `Utilities/ARDecompression/DebArchive.swift` | 26 | `Tweaks/Packages/DebArchive` |
| `Utilities/ARDecompression/Decompression.swift` (xz/lzma/gzip paths) | 125 | `DebArchive` magic-first detection + Apple `Compression` streaming; bzip2 came from a third-party package and is skipped below |
| `Utilities/ARDecompression/Models/ARFileModel.swift` | 18 | `DebArchive` entries |
| `Utilities/AppExtensionEnumerator.swift` | 44 | `IPAInspector` extension listing |
| `Utilities/FR.swift` | 350 | KagiStore IPA import + `Sources/` catalog (their flow depended on vendored kits) |
| `Utilities/FileExporter.swift` | 27 | `Files/` export |
| `Utilities/FileLogger.swift` | 88 | `SystemServices/StoreLog` |
| `Utilities/Handlers/AppArchiver.swift` | 43 | `IPA/Archive` |
| `Utilities/Handlers/ArchiveEngine.swift` | 70 | `IPA/Archive` |
| `Utilities/Handlers/ArchiveHandler.swift` | 146 | `IPA/Archive` |
| `Utilities/Handlers/BackupCrypto.swift` | 95 | `Backup/` (own container format; the `RYUKBK1` envelope is not adopted) |
| `Utilities/Handlers/CertificateExporter.swift` | 45 | `Certificates/` + `Files/` export |
| `Utilities/Handlers/CertificateFileHandler.swift` | 77 | `Certificates/` import |
| `Utilities/Handlers/InjectedDylibs.swift` | 59 | `Signing/Injection/Dylibs/DylibInjector` |
| `Utilities/Handlers/TweakAnalyzer.swift` | 410 | `Tweaks/` |
| `Utilities/Handlers/TweakExtractor.swift` | 209 | `Tweaks/` + `IPA/` |
| `Utilities/Handlers/TweakHandler.swift` | 617 | `Tweaks/Injection/PackageInjector` + `Signing/Injection` |
| `Utilities/InstalledAppState.swift` | 49 | `Devices/` installed-app queries |
| `Utilities/LogPresentation.swift` | 135 | `StoreLog` snapshot/export (their parse/classify/filter served raw engine output, which KagiStore does not produce) |
| `Utilities/MachOEntitlements.swift` | 86 | `Signing/Verification/EmbeddedEntitlements` (fat-slice parity added this pass) |
| `Utilities/MachOReader.swift` | 109 | `MachOImage`/`MachOFatImage` (load paths, fat parse) + `EscapeImage` (slice walk) |
| `Utilities/Trash.swift` | 55 | `Files/` deletion/trash |

### Skipped, with reason

| Source file | Lines | Reason |
|---|---|---|
| `Utilities/EscapeScan/EscapeScanGate.swift` | 90 | Ask/hold review gate plus `UserDefaults` settings and a presenter — app-layer UX; the scanner itself is ported and returns a report the app can surface |
| `Utilities/EscapeScan/EscapeTrust.swift` | 76 | Trust list built from bundled guard-dylib/deb resources KagiStore does not ship; the ported scanner takes `trusted` as a caller parameter instead |
| `Utilities/Handlers/ZsignHandler.swift` | 83 | Dispatch into the third-party zsign engine (C++ SPM package) — zero-third-party rule |
| `Utilities/Handlers/SigningHandler.swift` (remaining flows) | — | `signingOption` ad-hoc/modify-only modes: KagiStore's product flow always signs with a real identity; edits are available through `PackageEditor` directly |
| `Backend/Observable/OptionsManager.swift` | 338 | App-layer `UserDefaults` options store; the kit receives resolved `SigningRequest` values |
| `Backend/Observable/Options+Resolve.swift` (brand transform) | 108 | The `.ryuk` identifier churn (rewriting vendor names inside bundle IDs) is a rebranding trick; the kit exposes only the neutral `bundleIdentifierSuffix` |
| `Backend/Observable/EntitlementsManager.swift` | 141 | User entitlements-file library with manifest UI; the kit exposes `entitlementOverrides` payloads and the app owns storage |
| `Backend/Observable/InstallerStatusViewModel.swift` | 51 | View model |
| `Backend/Observable/MenuAction.swift` | 64 | Tab-bar UI action |
| `Backend/Observable/PlistClipboard.swift` | 21 | UI clipboard helper |
| `Backend/Observable/PremiumFilterPreferences.swift` | 115 | Premium paywall preferences; KagiStore has no paywall |
| `Backend/Observable/PremiumManager.swift` | 243 | Premium paywall; KagiStore has no paywall |
| `Backend/Observable/SelfUpdateManager.swift` | 539 | In-app self-update of the sideloading app; KagiStore ships through its own `Updates/` channel |
| `Backend/Observable/TabBarPreferences.swift` | 149 | Tab-bar UI preferences |
| `Backend/Observable/WebManager.swift` | 176 | LAN web-manager toggle; see server rows |
| `Backend/AppIntents/DownloadControlIntent.swift` | 34 | Siri intent for downloads — app-layer automation |
| `Backend/Server/LocalCertificate.swift` | 203 | Self-signed certificate generation for the local server; KagiStore validates user-imported certificates instead of minting serving certs |
| `Backend/Server/LocalCertificateProfileServer.swift` | 60 | Serves profiles over LAN HTTP |
| `Backend/Server/ManifestService.swift` | 61 | OTA manifest generation |
| `Backend/Server/Models/AppDataModel.swift` | 12 | Server payload model |
| `Backend/Server/ServerInstaller.swift` | 199 | WebDAV/HTTPS server installer |
| `Backend/Server/ServerInstaller+Compute.swift` | 132 | Server install computation |
| `Backend/Server/ServerInstaller+TLS.swift` | 215 | TLS material for the local server |
| `Backend/Server/WebManagerServer.swift` | 319 | Local HTTP server |
| `Backend/Server/WebManagerServer+HTTP.swift` | 358 | Local HTTP routes |
| `Backend/Server/WebManagerServer+WebDAV.swift` | 251 | Local WebDAV routes |
| `Utilities/LoopbackVPN.swift` | 128 | Loopback-VPN install transport — device-network hack outside KagiStore's install path |
| `Utilities/IdentityVault.swift` | 178 | Secrets ladder across Keychain + file + `UserDefaults`; KagiStore keeps secrets Keychain-only |
| `Utilities/CertificateAutoImporter.swift` | 290 | Auto-imports and hash-updates certificates bundled inside the app; KagiStore ships no bundled certificates |
| `Utilities/CertificateReader/CertificateReader.swift` | 42 | Parses their XML-plist certificate metadata file; KagiStore parses PKCS#12 and profiles natively |
| `Utilities/CertificateReader/Models/CertificateModel.swift` | 50 | Their certificate metadata model |
| `Utilities/CertificateReminders.swift` | 105 | Expiry notification scheduling; expiry is surfaced through `SigningWarnings` |
| `Utilities/DuoDisplay.swift` | 35 | iPhone Duo device capability query |
| `Utilities/AppStoreHelper.swift` | 133 | App Store lookup — network beyond the allowlist |
| `Utilities/AppNavigationManager.swift` | 76 | Navigation router |
| `Utilities/BackgroundTaskManager.swift` | 180 | Background-task scheduling UI glue |
| `Utilities/AnyCodable.swift` | 65 | Generic JSON erasure helper |
| `Utilities/LinkTagParser.swift` | 101 | Chat-link parsing; `Sources/` ingest is KagiStore's own |
| `Utilities/TelegramLinkParser.swift` | 75 | Telegram link parsing; same reason |
| `Utilities/MobileGestalt.swift` | 42 | Private device-query API |
| `Utilities/RyukSignAPI.swift` | 265 | Their upstream REST client |
| `Utilities/StdoutCapture.swift` | 86 | Captures zsign's C-engine stdout; KagiStore has no C engine |
| `Utilities/UserAgentSettings.swift` | 90 | HTTP user-agent preferences |
| `RyukSignApp.swift` | 663 | App shell |
| `Extensions/Color+userTint.swift` | 41 | UI color sugar |
| `Extensions/Image++.swift` | 39 | UIImage resize helpers; icon replacement goes through `PackageEditor.iconPNG` |
| `Utilities/Handlers/AppFileHandler.swift` (rest) | — | Import copy/extract/database flow; the disk-space guard is ported above, the rest is covered by KagiStore IPA import |
| `RyukSignTests/RyukSignTests.swift` | — | Their app tests; the ports are covered by `EscapeScanTests`, `PlistDiffTests`, and the `SigningTests`/`PackageEditingTests` additions |
| `RyukSign/Supporting Files/RyukSign-Bridging-Header.h` | — | Exposes the C helpers below; the Swift package is single-target with no bridging header |
| `Utilities/MachOUtils.h` / `MachOUtils.m` | — | arm64e slice fixups and SDK-version patching — device/SDK fixups are out of scope by decision |
| `Utilities/iconPoc.h` / `Utilities/iconPoc.m` | — | Objective-C icon surgery; `PackageEditor.iconPNG` covers icon replacement in Swift |
| `Tweaks/FilePickerFix/FilePickerFix.m` | — | Injected fix dylib source; KagiStore ships no bundled tweak payloads |
| `Tweaks/SandboxEscapeBlock/Extensions.m`, `Guard.h`, `Guard.m`, `Inodes.m`, `Links.m`, `Queries.m`, `Services.m` | — | Source of their bundled guard dylib (the trust anchor for their escape scanner); KagiStore ships no such resource, so the ported scanner accepts caller-supplied fingerprints |
| `NimbleKit/` (48 files) | — | Vendored mini-framework (views, JSON fetch, UIKit helpers) — zero-third-party rule |
| `AltSourceKit/` (8 files + `Package.swift`) | — | Vendored alternate-source parser with its own key machinery — zero-third-party rule; source parsing lives in `Sources/` |
| `Zsign/`, `IDeviceKitten/` (git submodules) | — | Third-party signing and device engines; both submodules are uninitialized in the audited clone — report-only, nothing to read |
| Project/CI metadata (`RyukSign.xcodeproj`, `xcworkspace`, `.github/workflows/*`, `Makefile`, `README.md`, `LICENSE`, `.editorconfig`, `Feather.xcdatamodeld`, asset catalogs, `.strings`) | — | KagiStore keeps its own layout, workflows trio, Core Data-free database, and assets |

### Views — grouped per directory (153 files)

All 153 files under `RyukSign/Views/` are skipped for one reason: they
are SwiftUI/UIKit screens, cells, sheets, and view models. KagiStore's
app owns its own UI; the kit never imports view code. Per directory:

| Directory | Files |
|---|---|
| `Views/Common` | 15 |
| `Views/Download` | 14 |
| `Views/Signing/Shared` | 12 |
| `Views/Tweaks` | 8 |
| `Views/Sources` | 8 |
| `Views/Sources/Apps/Detail` | 6 |
| `Views/Sources/Apps` | 5 |
| `Views/Signing` | 5 |
| `Views/Settings` | 5 |
| `Views/Sources/Apps/UIKit` | 4 |
| `Views/Settings/Updates` | 4 |
| `Views/Library/Install` | 4 |
| `Views/Sources/Apps/News` | 3 |
| `Views/Signing/InfoPlist` | 3 |
| `Views/Settings/Storage` | 3 |
| `Views/Settings/Sources` | 3 |
| `Views/Settings/Installation/Tunnel & Pairing` | 3 |
| `Views/Settings/Certificates/Info` | 3 |
| `Views/Settings/Certificates` | 3 |
| `Views/Settings/Appearance` | 3 |
| `Views/Library/Batch` | 3 |
| `Views/Library` | 3 |
| `Views/EscapeScan` | 3 |
| `Views/Common/Toast` | 3 |
| `Views/TabView/Bars` | 2 |
| `Views/TabView` | 2 |
| `Views/Signing/Entitlements` | 2 |
| `Views/Settings/Signing Options/Dictionaries` | 2 |
| `Views/Settings/Signing Options` | 2 |
| `Views/Settings/Files & Compression` | 2 |
| `Views/Settings/Backup` | 2 |
| `Views/Library/History` | 2 |
| `Views/Updates` | 1 |
| `Views/Settings/Web Manager` | 1 |
| `Views/Settings/Reset` | 1 |
| `Views/Settings/Notifications` | 1 |
| `Views/Settings/Logs` | 1 |
| `Views/Settings/Installation/Server & SSL` | 1 |
| `Views/Settings/Installation` | 1 |
| `Views/Settings/Downloads` | 1 |
| `Views/Settings/App Icon` | 1 |
| `Views/Settings/About` | 1 |
| `Views/Library/Info` | 1 |

### Rejected ports — exact technical reasons

- **Keychain isolation** (`SigningHandler._isolateKeychainGroups` and
  `_rehomed`): their app-layer toggle rewrites `keychain-access-groups`
  by re-prefixing foreign groups onto the signing team. Rejected as a
  boundary-violating hack: KagiStore's `EntitlementsPolicy` keeps the
  conservative contract that a signed binary may only carry
  entitlements its profile grants, and group rewriting outside that
  contract is not shipped. Wildcard expansion inside granted values
  (`TEAM.*` → exact identifier) IS ported — without it, grants like the
  ubiquitous-store identifier would embed a literal `*`.
- **bzip2 decompression**: their decoder came from the third-party
  SWCompression package; Apple's `Compression` framework has no bzip2,
  and writing a new decoder is out of scope. `data.tar.bz2` members
  remain unsupported and throw loudly rather than being skipped
  silently.
- **SDK26 / Liquid Glass / iPhone Duo / arm64e fixups**
  (`experiment_supportLiquidGlass`, `experiment_supportIPhoneDuo`,
  `LCPatchMachOForSDK26`, `LCPatchMachOFixupARM64eSlice`): device- and
  SDK-specific binary patching, excluded by decision.
- **Ad-hoc and modify-without-signing modes**: KagiStore always signs
  with an imported identity; there is no unsigned-output path to align
  with.

## App-flow port — local master snapshot `2c37910` (KagiStore, GPL-3.0)

The repository's own `master` history (no merge base with this branch)
was read as a reference for three user flows only. Files were
re-implemented against this codebase's stores and kit — no file was
vendored, and no reference added a dependency.

| Ported capability | Target |
| --- | --- |
| Chunked, pausable security-scoped staging with per-chunk progress and source-identity checks | `Files/Import/SecurityScopedFileCopier.swift`, `Files/Import/ChunkedFileImportSession.swift`, `Files/Import/ChunkedFileCopySegment.swift` |
| Clipboard IPA detection: probable-URL pattern gate before any pasteboard read, opt-in default with one-time migration, per-canonical-URL prompt deduplication | `Files/Import/ClipboardIPAURLMatcher.swift`, `App/Clipboard/ClipboardWatcher.swift`, `App/Clipboard/ClipboardImportPrompt.swift` |
| Import routing: package vs. ZIP classification (payload app, nested IPA, credential bundle, plain inbox file), collision-free destinations, document open-in hand-off | `App/Environment/AppEnvironment+FileImports.swift`, `App/State/LibraryStore.swift` |
| Share-extension ticket claim → per-type import routing | `App/Environment/AppEnvironment.swift` (`claimStagedImports`) |
| Incoming credential hand-off: size-capped profile/identity saves, single-device UDID capture through the vault | `App/Environment/AppEnvironment+IncomingCredentials.swift` |
| Library progress cards (pause/resume/cancel copy, extraction row) | `Features/Library/Components/LibraryImportController.swift`, `LibraryImportProgressRow.swift` |
| Certificate import sheet: live password/profile/device checks, pair & ZIP bundle selection, vault persistence through `SigningStore` | `Features/Certificates/ImportCertificateSheet.swift` (+`FileSelection`, +`Persistence`) |
| Credential ZIP unpacking with declared-size ceiling and sidecar password discovery | `KagiStoreKit/Sources/Certificates/Import/CertificateArchiveExtraction.swift`, `KagiStoreKit/Sources/Certificates/Import/CertificateArchivePasswordDiscovery.swift` |
| Profile ↔ certificate authorization (DER equality against `DeveloperCertificates`) | `Provisioning/Profiles/DeveloperCertificateAuthorizer.swift` |
| Certificate vault key registry | `SystemServices/Keychain/CertificateVaultKeys.swift` |
| `.p12` export document + per-identity export action | `Features/Certificates/ExportedPKCS12Document.swift`, `CertificatesView.exportIdentity` |
| Three-step Apple ID sign-in rail (account → verification → team) over the relay authorizer, remembered email, team pinning | `Features/Accounts/AppleIDSignInSheet.swift`, `AppleIDSignInStepper.swift`, `SigningStore.setPreferredTeam` |
| Anisette server sheet: user-entered endpoints only, saved pool, QR entry, latency/headers health probe, vault-scoped provisioning records with legacy-key migration | `Features/Accounts/AnisetteServerSheet.swift`, `OnDevice/Anisette/{AnisetteRecordVault,AnisetteProvisioningRecord,AnisetteServerURL}.swift` |
| Device-owner authentication gate (Face ID / Touch ID / passcode) | `Features/Accounts/DeviceOwnerAuthentication.swift` |
| Accounts screen: session rows, team picker, relay-reported App ID usage, anisette entry point | `Features/Accounts/AccountsView.swift` |

Skipped from the snapshot:

- **Direct Apple ID protocol stack** (server-failover sign-in, machine
  provisioning, certificate issuance against the portal, usage ledgers,
  UDID enrollment servers): this codebase performs account work through
  the user-configured relay and keeps sessions in memory; the protocol
  belongs behind `AppleAccountAuthorizer`.
- **Built-in anisette server catalog** (preset endpoints, host
  migrations, ranked candidates): third-party service references; the
  app ships no preset servers and accepts only user-entered URLs.
- **SwiftData account/certificate stores, Spotlight indexing, auto-sign
  import automation, tweak/Studio import routes, pairing-record and
  vault-backup menu entries**: unrelated subsystems outside the three
  flows.
- **Snapshot-only diagnostics recorder**: replaced by `StoreLog`
  (messages pass through `StoreLog.redact`).

## Core engine hybrid exception (active)

The target architecture requires `Signing/Engines/{Core, Standard,
Native}` to be three real engines with `Signing/Orchestration/`
owning selection and controlled fallback. The **Core** engine is
currently an exception: `Engines/Core/Signing/CoreSigner.swift` is a
thin hybrid that runs the deep Native pipeline first and falls back to
the staged Standard flow only for injection-free requests (injection
failures are rethrown, never masked).

This is deliberate, working, test-pinned behaviour
(`NativeSigningTests.testDeepVerificationRequestResolvesToTheHybrid`,
`VerificationSigningTests.testDeepVerificationComesFromNativeAndItsHybrid`,
`CoreSigningTests`). It stays untouched until a standalone Core engine
is explicitly approved, at which point the fallback moves into
`Orchestration/` and the exception is retired. Full statement, exit
condition, and affected tests:
[`docs/Architecture/CoreHybridException.md`](../Architecture/CoreHybridException.md).
