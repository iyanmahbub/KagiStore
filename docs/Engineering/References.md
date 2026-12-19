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
