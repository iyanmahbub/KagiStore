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
| Embedded-entitlements reader: superblob → slot 5 → plist, usable on unsigned/thin images without throwing | `Signing/Backends/Native/Verification/EmbeddedEntitlements.swift` |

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
