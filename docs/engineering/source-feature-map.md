# Source → KagiStore feature map

What came from where, what licence allows it, where it landed, and what is still
missing. Every upstream commit below was resolved through the GitHub API at the
pinned SHA and its licence read from the repository (not a badge); the code was
read at that SHA.

**Excluded from this map and from the work:** SofuTest, IyanZign, VexSign and
KlyxSign. They are not sources, evidence or design input here.

**Depth is stated per row.** "Read" means the named files were read. "Tree" means
structure and licence only, and no feature is attributed to it.

## 1. Code adopted (licence-compatible, attribution required)

KagiStore is GPL-3.0. MIT and Apache-2.0 code can be adapted with attribution;
GPL-3.0 code can be adapted with attribution to the same licence. AGPL-3.0 code is
read for architecture only and never copied.

| # | Source | Commit | Licence | Path read | Adaptation | Destination | Tests |
|---|---|---|---|---|---|---|---|
| 1 | `illixion/Apparition` | `85cd669d8b8563bcb2ada927f6950f4737df1460` | MIT (API-verified) | `Probe/AppLimit.swift` | Recognise installd's free-profile app-limit refusal: case-insensitive matcher, tolerant NSSet parsing, ten-character team prefix stripping, "limit recognised but no apps named" kept distinct from "not this failure". Diagnosis only — no removal or retry behaviour is copied. | `KagiStoreKit/Sources/Installation/Diagnostics/FreeDeveloperProfileAppLimit.swift`; licence at `KagiStoreKit/Dependencies/LICENSE-Apparition`; recorded in `NOTICE` | `KagiStoreTests/InstallationTests/FreeDeveloperProfileAppLimitTests.swift` |
| 2 | `dylldev/wax-signer` | `f5b745a15500cc48deda487ae6ad53e285d9fe6d` | Apache-2.0 (API-verified) | `ProfileFitness.permits` | Prefix-aware App ID matching: exact App ID, `PREFIX.*`, and scoped `PREFIX.com.example.*` resolved against the profile's App ID prefix rather than its team identifier. | `ProvisioningProfile.covers(bundleIdentifier:)`; licence at `KagiStoreKit/Dependencies/LICENSE-wax-signer`; recorded in `NOTICE` | `KagiStoreKit/Tests/Provisioning/ProfileMatcherTests.swift` |
| 3 | `Asuka4scape-team/SayoSign` | `69fb936b56992dc6d287c0fce56408de76374344` | GPL-3.0 (API-verified) | `core/src/{sign.c,macho.c,cms.c}` | Pre-existing: the native signing core already cites this pin for derived C. This session changed nothing here; the Native engine remains SayoSign-informed and the pin is unchanged. | `KagiStoreKit/Sources/Signing/Engines/Native/`, `KagiCoreC`/`KagiNativeSignC` | Native engine tests under `KagiStoreKit/Tests/Signing/` |

## 2. Read for behaviour, no code reproduced

| # | Source | Commit | Licence | Read | What it changed in KagiStore |
|---|---|---|---|---|---|
| 4 | `faroukbmiled/RyukSign` | `e08e5c1bfa2a667cecb9a21411d88ee684b9ee18` | GPL-3.0 (API-verified) | `RyukSign/Utilities/Handlers/SigningHandler.swift` | Informed the Standard engine's staging and metadata handling. RyukSign merges entitlement grants from the app's existing binary and drops Apple-managed groups; that widening was **rejected** — KagiStore keeps profile-grant-only entitlements and fails closed (`EntitlementsPolicy`). |
| 5 | `altstoreio/AltStore` | `56854e66fef2eac32dad88dcbad1dc131d430e60` | AGPL-3.0 (API-verified) | `AltStoreCore/Model/Account.swift`; provisioning and refresh trees | Architecture only: account/provisioning separation, refresh-before-expiry scheduling. Nothing copied; the AGPL boundary is respected. |
| 6 | `SideStore/SideStore` | `0a83c781678775e7fb3732d9ce47ee7621890b2a` | AGPL-3.0 | Tree | Confirmed how the OTA path is structured around a local server plus `itms-services`, and that a handoff is not an installation result. |
| 7 | `LiveContainer/LiveContainer`, `lungustefan/MultiStore` | `8db91242…`, `209df737…` | AGPL-3.0 | Tree | Container/multi-store architecture only. |
| 8 | `xsxs18-dev/SwiftIPA` | `7b2ccbdd42fd23da1ae20f4316a300fecc505d89` | MIT (API-verified; `LICENSE` read) | `Services/InspectorService.swift`, `Signing/SigningCache.swift`, `Signing/IPAService.swift`, `Shared/FileHashing.swift` | Read this session. Its inspector reports the same metadata KagiStore's `IPAInspectionReport`/`AppCompatibilityPassport` already derive, including minimum-OS and bundle composition, so nothing was adopted there. Its `SigningCache` (fingerprint key, index JSON, 3 GB budget) was **not** adopted: a signed-artifact cache that outlives a certificate or profile change can hand back a package that no longer installs, and validating that needs a device. Recorded as a candidate, not a feature. |
| 9 | `barismd/BariStore`, `Nyasami/Ksign`, `claration/feather`, `korboybeats/KorSign`, `mirazbakis/Odysseus`, `ihateios/SignOs`, `NuzProjects/Quill`, `NexSideloading/NexStore`, `Ventspew/DefianceSign` | see `source-inspection-2026-12.md` | GPL-3.0 | Tree | No unique behaviour found that KagiStore lacks in its own signing, source, archive or install paths. KorSign is a RyukSign fork and Quill a Feather fork: their overlap is lineage, not independent evidence. |

## 3. Examined and declined

| Source | Licence | Why nothing was taken |
|---|---|---|
| `huzaifah1530-bot/SideKick`, `Mesutcydev/ForgeSign-iOS` | none declared | No licence, so no reuse. |
| `FrizzleM/SideInstaller`, `mirazbakis/AltLoad`, `iamgasgass/iLoaderX` | custom, non-commercial | Incompatible with GPL-3.0 distribution. SideInstaller and iLoaderX are one family (near-identical trees), not two sources. |
| `AhmedBafkir/DLiPA`, `yodaluca23/Feather-Installer`, `username252510/Purple-Installer` | none / MIT | No implementation tree at the pinned commit — nothing to inspect. |

## 4. Work added this session (own implementation)

These are clean-room: no upstream code was copied, and the listed sources only
shaped the problem, not the text.

| Feature | Destination | Informed by | Tests |
|---|---|---|---|
| Remote install links are classified as package or OTA manifest before anything is fetched; a manifest's declared identity becomes the identity the pipeline enforces | `KagiStoreKit/Sources/Installation/RemoteInstall/RemoteInstallPlan.swift`, `OnDevice/WirelessInstallation/OTAManifestDocument.swift`, `KagiStore/App/Environment/RemoteInstallCoordinator.swift` | The OTA manifest format itself; OTA structure in `SideStore`/`AltStore` (AGPL, read only); the install pipeline's existing expected-identity checks | `KagiStoreKit/Tests/Installation/RemoteInstallTests.swift` (29 cases, written; not executed — no Swift toolchain here) |
| The OTA handoff refuses before it starts when the device does not trust the local certificate, and names the fix | `KagiStoreKit/Sources/OnDevice/LocalHTTPS/LocalInstallTrust.swift`, `KagiStore/App/Environment/InstallDelivery.swift`, `KagiStore/Features/Settings/SettingsView.swift` | The requirement itself: iOS accepts `itms-services` over HTTPS only, so the locally issued CA must be trusted by profile. No source implements this check | `KagiStoreKit/Tests/OnDevice/LocalInstallTrustTests.swift` (written; not executed) |
| A refused deep link is reported in the downloads list instead of vanishing | `KagiStore/App/State/DownloadStore.swift` (`noteRejectedInstall`) | — | covered by the refusal cases above |
| Signing identity prepared and proven before the build: temporary keychain, key-partition list, identity/team check, CMS profile decode, UUID install, `GITHUB_ENV` handoff, exit cleanup | `scripts/ci_signing_setup.sh` | The failure mode, not any source: no upstream repository in the pool automates this | `scripts/tests/test_ci_signing_setup.py` (18 cases, **executed**) |
| Build failures propagate; the exported package is refused when empty, unsigned or signed by another team; export method, team, profile and keychain are explicit | `scripts/build_ipa.sh` | — | `scripts/tests/test_build_ipa.py` (17 cases, **executed**) |
| Release workflow: signing before build, keychain kept through the build and removed at job end, checksum and metadata written before upload, publishing gated on a tag | `.github/workflows/release.yml` | — | `scripts/tests/test_release_workflow.py` (14 cases, **executed**) |
| OTA manifest verified against the package it names; release metadata cannot claim an unverified artifact | `scripts/ota_manifest.py`, `scripts/check_release_metadata.py`, `docs/website/data/releases.json` | — | `scripts/tests/test_ota_manifest.py`, `scripts/tests/test_release_metadata.py` (**executed**) |

## 5. Engine definitions (unchanged, verified by reading)

| Engine | Definition | Where it is enforced | Evidence |
|---|---|---|---|
| Core | Native-first hybrid: runs Native when Native's declared capabilities cover the request, falls back to Standard only on a pre-execution capability rejection and only when policy allows; an engine error after execution starts is terminal | `Signing/Engines/Core/Signing/CoreSigner.swift` | Read: capability union, `capabilityRejection`, "Standard fallback is disabled by signing policy" path |
| Standard | RyukSign-informed | `Signing/Engines/Standard/Signing/StandardSigner.swift` | Read; profile-grant-only entitlements, no widening |
| Native | SayoSign-informed | `Signing/Engines/Native/` | Read; unchanged pin, derived C unchanged |

No engine switches silently: `SignerSelector` only chooses before execution, and
runtime fallback stays disabled.

## 6. Remaining gaps and blockers

| Gap | Why it is still open | What would close it |
|---|---|---|
| Direct on-device install (the `tunnel` channel) | Needs an authenticated device transport (lockdown/AFC over USB or Wi-Fi) that this build does not ship. It is reported unavailable with its reason rather than faked. | A reviewed transport implementation and a device to prove it on. |
| No executed Swift evidence | No Swift toolchain, Xcode, simulator or device in this environment. Every Swift change is syntax-verified only (535 files, 0 parse errors) and stated as such. | `make test` on macOS with Xcode 26. |
| No signed artifact | No Apple ID, certificate or provisioning profile; the release workflow refuses to publish without one. | Owner runs the release workflow with the documented secrets and a registered device. |
| `verified` release status | Requires installing the published artifact on a device and confirming signature, profile and digest. | That install, then a metadata edit reviewed by `check_release_metadata.py`. |
| Entitlement widening | Deliberately not implemented: profile grants only, fail closed. | Nothing — this is the policy. |
| Signed-artifact cache (SwiftIPA candidate) | Correct invalidation needs device evidence. | Device testing that a cached package still installs after profile/certificate changes. |

## 7. The four-repository inspection (this mission)

Downloaded as tarballs from `codeload` at the pinned commits, extracted, and read;
licences read from the files themselves, not badges.

| Repository | Commit inspected | Licence | What is actually there | Decision |
|---|---|---|---|---|
| `barismd/BariStore` | `2fd0900a4e363a0556179a7af061876d6e8e6f2f` | MIT (`LICENSE`, verified) | Python, not Swift: an on-device HTTP app (`baristore/app.py`), an a-Shell bootstrap (`baristore/ashell.py`), GrandSlam (`apple/gsa.py`), anisette v3 (`apple/anisette.py`), developer portal (`apple/portal.py`), pairing (`pairing/identity.py`, `mdns.py`, `tlv8.py`, `siphash.py`, `opack.py`), device services (`device/`), signing (`sign/`), plus a docs site (`docs/`) | Reusable in principle (MIT). Its anisette module was read for the *contract*: feed schema 1, `checked_at` window, HTTPS-only servers, per-(server, client-info) identity, failover semantics. The contract was reimplemented in KagiStore's own data + validator, not copied. The pairing stack (opack/tlv8/siphash/mDNS) is the most valuable remaining piece and needs a device to validate, so it is not ported yet. |
| `FrizzleM/SideInstaller` | `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` | Custom "SideInstaller License" (restrictive) | 110 Swift files: account queue, pairing controller, Lockdown transport, LiveContainer install, JIT helpers, keep-alive | Read for architecture only. The licence does not permit reuse, so no code, algorithm or file was adapted. |
| `mirazbakis/AltLoad` | `1282eb48d5342766f497f9b61b69d51ae79f2507` | Custom "AltLoad License v6.0" (restrictive) | 119 Swift files plus a Rust core: GrandSlam/SRP-6a, anisette v3, portal, AFC/misagent/installation proxy, RSD/tunnel, WireGuard loopback | Read for architecture only; no reuse permitted. Confirms the transport surface KagiStore's `tunnel` channel would need (lockdown service, RSD handshake, AFC/misagent/installation_proxy) — none of which exists in this build, which is why the channel still reports unavailable. |
| `iamgasgass/iLoaderX` | `51e0aa8337bc26f3119b8a021b49a824a249a6f4` | Same custom SideInstaller-family licence | 122 Swift files, near-identical to SideInstaller plus "Direct Connection" and multi-device import | Read for the difference only. Inherited functionality is not independent evidence and nothing was reused. |

Consequences recorded honestly:

* **Nothing from the three custom-licensed repositories is in KagiStore.** They
  are architecture and failure-mode references only.
* **The one implementation carried over in substance is a contract, not code:**
  anisette endpoint validation and the "one identity per (server, client info)"
  rule, reimplemented in `docs/website/data/anisette.json` and
  `scripts/check_site_data.py`.
* **KagiStore still ships no anisette endpoint, no pairing stack, no device
  transport, no LiveContainer integration and no JIT.** Those are stated as
  unavailable in `installation-methods.json` and in the app, with the missing
  dependency named, rather than imitated.
