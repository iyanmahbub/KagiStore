# Risk and regression plan

Companion to `implementation-roadmap.md`. Every risk has a concrete
control that exists in the repository today or lands with the
milestone that needs it.

## 1. Risk register

| # | Risk | Likelihood | Impact | Control | Owner decision? |
| --- | --- | --- | --- | --- | --- |
| R1 | License breach: copying from AGPL (AltStore, SideStore, LiveContainer, MultiStore), unlicensed (ForgeSign-iOS, SideKick), or source-available (AltLoad, SideInstaller, iLoaderX) repositories | medium if rushed | legal | ADR-4/5: concept-only status enforced by review; evidence matrix carries the license class per repo; any file-level copy from those trees is a review-blocking event | **yes — AGPL question (ADR-4)** |
| R2 | Attribution/sanitization regression: forbidden tokens leaking into the product tree while audit docs legitimately name repositories | medium | policy | path-scoped `is_audit_doc` exemption (docs/engineering only); `.research/` fully skipped; `check_repo` still scans everything else; new tests pin both behaviors | no |
| R3 | Functional regression of working flows (import, certificates, Apple ID/2FA/Anisette, signing, install, pairing, downloads) during IA/theme work | medium | high | 65-script battery on every change; CI `swift test` (28 kit + 24 app + 11 UI test files); route-table tests extended before any tab retires; flows listed in baseline audit §3 are change-gated | no |
| R4 | Persistence migration breaks user settings (appearance/theme keys) | medium | medium | new keys default to current behavior; existing `StoreConfiguration.Appearance` mapped, never dropped; round-trip unit test in M1; migration noted in CHANGELOG | no |
| R5 | CI-only compilation (no local toolchain) | certain | medium | every Swift change presented with that caveat; CI `swift test` is the compile gate; small, reviewable commits; brace/structure checks pre-commit | no |
| R6 | Device-dependent behavior claimed complete without hardware (pairing, tunnel, OTA, anisette health, keychain) | medium | high | roadmap forbids "done" claims for these; items go to `docs/Guides/RealDeviceValidation.md`; reference test titles (SideInstaller/iLoaderX) become the device checklist | no |
| R7 | Duplicate architecture (Zsign, NimbleKit/AltSourceKit, ARDecompression, CoreData stacks, Rust cores, parallel theme system) | medium | high | gap analysis §2 duplication table; import allowlist blocks third-party modules; old `Theme` is deleted in M1, not kept alongside | no |
| R8 | Dependency creep (OpenSSL, ZIPFoundation, Pods, Rust static libs) | low | high | import allowlist + `check_repo` violations; blocked sources recorded as blocked | no |
| R9 | Naming/layout policy violations during new folders (Games, ProfileHub) | low | medium | `check_repo` layout rules (allowlists, single-child, nesting, required files) run per commit; new feature folders added to `ALLOWED_FEATURE_DIRS` in the same commit | no |
| R10 | Core hybrid accidentally dismantled while "aligning" signing | low | high | ADR-1 + pinned tests (`NativeSigningTests`, `VerificationSigningTests`, `CoreSigningTests`); `docs/Architecture/CoreHybridException.md` exit condition requires explicit approval | approval required to change |
| R11 | Secret handling weakened by ports (certificates, tokens, Anisette records) | low | critical | vault-only storage rules stand; `check_repo` secret-logging scan; LogRedactor on all logs; port review checklist includes "no new plaintext secret path" | no |
| R12 | Push/publish without authorization | low | process | mission rule: local Conventional Commits only; pushes wait for explicit authorization | **yes — every push** |
| R13 | Portal-credential scope creep (Odysseus/SideSign reference) | medium | critical | relay remains the shipped path; portal code is reference-only per ADR/gap analysis; decided at M7 (2026-12-18): relay only | decided — relay only; any portal mode needs a new owner decision |

## 2. Regression protection matrix

| Protected behavior | Guard that exists today | Runs |
| --- | --- | --- |
| Repository layout, boundaries, tokens, imports, secrets, stale names, collisions | `scripts/check_repo.py` (+65 tests incl. audit-exemption and `.research` skip coverage) | every commit, CI |
| Website/feed integrity | `check_website.py`, `generate_feed.py --check` | every commit, CI |
| Signing selection & hybrid behavior | `KagiStoreTests/SigningTests/{Core,Native,Standard,Injection,Verification}SigningTests`, `RegressionTests/SigningModePersistenceTests` | CI `swift test` |
| Jobs/queue/behavior | `KagiStoreTests/JobTests.swift` + `JobState` pinned in `REQUIRED_LAYOUT` | CI |
| Parser/fat/code-seal/PKCS#12/cancellation/icon-edit safety (M3) | `KagiStoreTests/SigningTests/{MachOParserSafetyTests,MachOFatSliceTests,CodeResourcesSealTests,PKCS12ImportTests,JobCancellationTests,IconEditBoundsTests}` | CI |
| Provisioning profile selection (M3) | `KagiStoreTests/SigningTests/ProvisioningTests/ProfileSelectionTests` | CI |
| Post-sign package verification (M3) | `KagiStoreTests/SigningTests/NativeVerificationTests` | CI |
| Install guidance, release rules, import staging, log redaction (M3) | `KagiStoreTests/InstallationTests/*` + `KagiStoreTests/LogRedactionTests` | CI |
| IPA import/inspection | `KagiStoreTests/IPATests.swift` | CI |
| Deep links (tab restructure safety) | `KagiStoreTests/DeepLinkRouterTests.swift` (extended in M2) | CI |
| App/UI smoke | `KagiStoreUITests/{Smoke,Store}Tests.swift` | CI |
| Extensions | required files pinned (Share processing, widgets, intents) | `check_repo` + CI |
| Unsigned build pipeline | `.github/workflows/unsigned-ipa.yml` artifact + SHA-256 summary | every push (authorized) |
| Sanitization of product docs/code | forbidden-token scan (10 tokens) outside `docs/engineering/` | `check_repo` |

## 3. Per-milestone verification checklist

Copy into each milestone's final commit message; all boxes must be
checked before the milestone is reported done:

- [ ] `python3 scripts/check_repo.py` → OK
- [ ] `python3 scripts/check_website.py` → OK
- [ ] `python3 scripts/generate_feed.py --check` → OK
- [ ] `python3 -m unittest discover -s scripts/tests` → 65+ OK
- [ ] CI `swift test` green (or explicitly noted as pending CI)
- [ ] touched files pass forbidden-token / import / secret-log scans
- [ ] new strings present in `en.lproj` + `bn.lproj`
- [ ] route/deep-link tests updated if tabs or entry points changed
- [ ] persistence defaults proven equal to previous behavior (M1/M4)
- [ ] device-dependent items appended to RealDeviceValidation, not
      claimed complete
- [ ] Conventional Commit message contains the actual results above
- [ ] no push performed without authorization

## 4. Blocked & device-dependent capability register

Explicit per acceptance criteria — these are documented, not silently
omitted:

| Capability | Status | Where tracked |
| --- | --- | --- |
| AGPL-derived code ports | blocked — ADR-4 owner decision | gap analysis §5 |
| Unlicensed/custom-licensed ports (ForgeSign, SideKick, AltLoad, SideInstaller, iLoaderX) | blocked — ADR-5 | evidence matrix §1 |
| Direct Apple-portal account mode | decided 2026-12-18 — relay only; portal mode out of scope | roadmap M7 |
| Rust pairing/tunnel parity | blocked — ADR-6 | gap analysis §5 |
| Pairing, tunnel, OTA install, anisette health, keychain flows | device-dependent | `docs/Guides/RealDeviceValidation.md` |
| Loopback listener socket scenarios (fragmented request headers, stopping a transfer mid-stream, `InstallServer.start(identity:)` against a live `SecIdentity`) | device-dependent (M4) — unit coverage is the extracted `route`/state/health logic | `docs/Guides/RealDeviceValidation.md` + risk §8 |
| HSA2, SwiftData, Spotlight automation, bulk import, anisette presets | out of scope (prior deliberate cuts) | baseline audit §5 |
| Swift toolchain verification | CI-only in this environment | baseline audit §5 |
| Multi-target package split | declined — ADR-3 | gap analysis §5 |

## 5. Rollback strategy

1. Every milestone = small Conventional Commits; a regression is
   reverted by reverting the specific commit, never by force-push.
2. M1 (theme) and M2 (tabs) each ship behind no feature flags but
   with immediately revertible commits: persistence keys are additive,
   so a revert restores defaults without data loss.
3. M3 tests that expose pre-existing bugs are kept even when the fix
   is reverted — a red test documents the divergence.
4. Branch history stays linear-ish and reviewable; merge commits are
   used only for integrating authorized remote changes (precedent:
   `b662611`).

## 6. Authorization gates (stop-and-ask)

- Any `git push` or GitHub publication (mission rule).
- AGPL licensing decision (R1/ADR-4).
- Any direct-portal credential flow (R13).
- Changes to the Core hybrid exception (ADR-1) or the token-exemption
  scope (ADR-2).
- Anything destructive to history or the repository layout beyond the
  documented allowlist updates.

## 7. M3 test-evidence divergences

Reference scenarios from the four M3 evidence repositories that have no
KagiStore surface, plus what covers the intent instead. Recorded per
the roadmap rule: a scenario either lands as a test against KagiStore
APIs, becomes a small reviewed fix, or is documented here.

| Reference scenario | Why it does not map | What covers the intent instead |
| --- | --- | --- |
| Quill `PayloadRangeTests` (Content-Range arithmetic) | KagiStore resumes downloads with an open-ended `Range: bytes=existing-` and appends; it never parses response range headers | `DownloadQueueTests` (progress math); resume header construction in `DownloadManager` |
| Quill `ReleaseRulesTests::NavigatorRules` (settings cannot disappear) | The five-tab IA is a fixed `RootTab` order — tabs are neither persisted nor reorderable, so the invariant is structural | `DeepLinkRouterTests` (route ↔ tab mapping, retired routes) |
| Quill `TransferFilesTests` (directory merge + rollback) | No directory-merge backup transfer exists; imports stage through `SecurityScopedFileCopier` / `ChunkedFileImportSession`, share staging sanitizes names | new `InstallationTests/ImportCopySafetyTests` (link refusal, target untouched, size guard, name neutralization, no partial copies) |
| VexSign NativeSigning deep validators (chained fixups, export trie, dyld bytecode, loader policy, designated-requirement blob) | KagiStore re-signs and verifies its own output; it does not implement a loader or an independent deep validator of third-party chains | new `SigningTests/NativeVerificationTests` (envelope refusal incl. the new `unreadableImage` case, slot bounds, structural checks); the reference validator suites stay out of scope |
| Apparition `ReportPrivacyTests` (end-to-end problem-report scan) | KagiStore has no problem-report feature; there is no report assembly to scan | new `LogRedactionTests` (secret-shaped values scrubbed, keys kept, idempotent) — `LogRedactor` remains the only log surface |
| Apparition `NationalCATests` (custom national-CA refusal list) | KagiStore ships no custom trust list; TLS to GitHub/Apple uses system trust defaults | nothing to test — no custom trust code exists |
| Apparition `GitHubSourceTests` draft filtering | KagiStore's release model has no `draft` field; the GitHub API returns drafts only to tokens with push access, so filtering is delegated to the API | new `InstallationTests/ReleaseRulesTests` (track filters, package-asset selection, pass-over of package-less releases, API asset URLs) |
| wax `BoundedIconTests` budgets (byte cap, downsampling, dimension caps) | Deliberate scope: KagiStore's editor validates PNG decodability only — the test-proven gap (garbage icons corrupting the bundle) is fixed; budgets are a UX concern, not a safety one | new `SigningTests/IconEditBoundsTests` (refused payload leaves the bundle byte-identical) |
| wax `SigningCancellationTests` claim/barrier pipeline | KagiStore's `JobCancellationToken` is a plain cooperative token; signing writes into a staging workspace with atomic file writes instead of a publication barrier | new `SigningTests/JobCancellationTests` (barrier throws, idempotent cancel, neighbour independence) |

Closed by M3 as small reviewed fixes (test first, fix kept with the
test): undecodable icon payloads now throw `EditError.invalidIcon`
before anything is written; package verification now refuses
Mach-O-shaped entries whose envelope cannot be read instead of
skipping them (fat containers remain the file-level signer's domain).

## 8. M4 reference-scenario divergences

Reference scenarios from the M4 evidence repositories that have no
KagiStore surface, plus what covers the intent instead. Same rule as
§7: a scenario either lands as a test against KagiStore APIs, becomes
a small reviewed fix, or is documented here.

| Reference scenario | Why it does not map | What covers the intent instead |
| --- | --- | --- |
| ForgeSign `BoundedTransferTests::Relaunch removes abandoned transfers while preserving complete IPAs` | KagiStore keeps hidden `.part` files across launches by design — resume reads them; there is no relaunch sweeper and none was invented | new `DownloadTests/BoundedTransferTests` (size/checksum refusals delete the partial and never move it into place; cancel deletes it) |
| ForgeSign `BoundedTransferTests::Redirects cannot downgrade to HTTP, local URLs, or credential URLs` | KagiStore's kit transfer client implements no custom redirect handler — `URLSession` defaults apply, and feed/redirect policy lives app-side where it already exists | recorded so the scenario is not lost; no kit-level redirect surface exists to test in M4 |
| ForgeSign `LoopbackInstallServerTests` socket scenarios (fragmented health headers, split packets, stopping an active transfer mid-stream) | require a live socket client against a started listener; KagiStore's listener additionally needs a keychain `SecIdentity` to start | new `DeviceTests/LoopbackServingTests` covers the token/routing/teardown decisions; socket-level behavior is device-dependent (§4) |
| VexSign consent machinery (single-use grants with exact-owner and generation binding) | KagiStore has no grant system; inventing one would duplicate architecture the product does not have | the Identity Context consent leg is an explicit input defaulting to granted (a stored identity is consent by import; account-backed callers can pass session validity); the `notConsented` verdict is pinned in `SigningIdentityAvailabilityTests` |
| VexSign `DownloadAdmission.isAccepted` at every public entry (row-object admission in the downloads tab) | KagiStore's download rows are value structs in a dictionary — there are no row objects to compare; the roadmap's object-identity rule targets the identity that signs after the transfer | new `DownloadTests/DownloadAdmissionTests` (`===` on `PKCS12Identity`, typed refusals) + `InstallPipeline` stage-0/stage-3 admission; row lifecycle itself is `DownloadManager`'s tested state machine |


9. **M5 divergences (sources depth & store polish)**

   | Reference expectation | Why it does not map | What covers the intent instead |
   | --- | --- | --- |
   | NexStore screenshot rail | neither `StoreApp` nor the feed schema carries screenshot URLs — the AltSource-style feeds KagiStore parses publish icon/version/link fields only | not built; no fields invented (roadmap required an audit, not fabricated data) |
   | NexStore Permissions section | entitlements/privacy fields are absent from the feed schema | documented here; the feed never receives the data |
   | SourcesKit pre-decode byte budget and nesting scan | `SourceJSONDocumentSafety` now rejects source JSON over 16 MiB or 64 nested containers before tree decoding; `SourceClient` uses a bounded URLSession stream, and tests cover size/depth/escape/malformed cases | independently re-derived from the concept-only source evidence; no reference code copied |
   | SideKick daily-refresh reminder plan | KagiStore has no reminder/notification surface to attach a plan to | nothing ported rather than inventing a notifications feature |
   | SideKick per-source failure streak surfaced in list UI | covered | `SourceRow` streak pill + checked stamp; failure never rewrites `lastRefreshed`/`lastChange` (tested in `SourceRefreshProvenanceTests`) |


10. **M6 design-language notes**

   | Decision | Why | What covers the intent instead |
   | --- | --- | --- |
   | No size-class snapshot tests | this lineage has no snapshot harness, and building one (native `UIGraphicsImageRenderer` plumbing, reference images) is new infrastructure the milestone called "where feasible" only | `ThemeContrastTests` unit suite, a second CI test run on an iPad simulator, and the RealDeviceValidation M6 manual matrix |
   | Sources is a width-capped panel sheet on iPad, not a split column | the split column would fork the sheet flow (add/import/export/deep-link `pendingSourcesOpen`) into two presentation paths; the same `SourcesView` component in a 480-pt panel keeps one flow | documented here; the Library split carries the roadmap's split-navigation requirement |
   | Palette tokens re-valued (`LogLevel`, `Accent`) | the check found the old literals below WCAG on light surfaces; the tokens are unreferenced by views, so the change has zero runtime effect while making the palette's own claim true | `ThemeContrastTests` fails if a future edit regresses any ratio |
   | No `#available` guards written | nothing references an API newer than iOS 17 — guards would be dead branches; the requirement reads as "never regress the iOS 17 target", which is satisfied by construction | documented in `SurfaceMaterials.bar` and the roadmap M6 entry |


11. **M7 Rust-parity audit (SideInstaller @ `c4681c8`, inspection-only)**

    The reference's `rust-core` (crate `sideinstaller_ffi` over a
    pinned `idevice` build) was read for feature parity only; no
    code was copied (custom license → ADR-5 inspection-only, Rust
    FFI → ADR-6 never import).

    | Reference capability | KagiStore position |
    | --- | --- |
    | Pairing (RPPairing host, pair-verify, classic pair) and the TLS-PSK / RSD tunnel | Swift flows exist: `Devices/` (`DeviceLink`, `TunnelDeviceLink`, `PairingRecord`) and `OnDevice/` (`SelfPairingCoordinator`, `PairingFileValidator`, `LoopbackTunnel`); device-dependent, listed in RealDeviceValidation |
    | `installation_proxy`, `installcoordination_proxy`, AFC `/PublicStaging`, `misagent` profile push, `heartbeat`, `mobile_image_mounter` | KagiStore installs over its own loopback server, OTA manifests, and the share path (`InstallServer`, `OTAManifest`, `OnDeviceInstaller`); AFC staging, misagent, heartbeat, and DDI mounting are not part of this architecture — nothing to reach parity with |
    | WireGuard loopback server answering SideStore's `em_proxy` | KagiStore does not interoperate with SideStore's tunnel; `LoopbackTunnel` is the shipped path — N/A by design |
    | Developer-portal session reuse (`apple_session`: GrandSlam SRP, 2FA, `apptokens`) | relay remains the shipped path; direct portal mode is the parked product decision (roadmap M7) |
    | `.deb` packaging and the vendored `apple-codesign-quick` crate | KagiStore signs IPAs with its own engine stack and ships no Debian packages — N/A |
    | Test topic: route-file import | shipped as new `GPXRouteTests` — KagiStore's own GPX semantics (track points and waypoints both count, all-times→offsets, mixed→even one-second spacing, playback clamps and interpolates) |
    | Test topic: anisette server handling | shipped as new `AnisetteValidationTests` — payload shape rules and custom-URL-only endpoint rules (HTTPS anywhere, plain HTTP for LAN hosts only, no credentials/query/fragment) |
    | Test topics: mobile-data-only actions, network-interface classification | those are the reference's own surfaces (`internet needs`, `NetworkStatus`); KagiStore has neither — nothing to test and no device item opened |
    | Test topics: loopback, pairing targets, signing identity/teams, sources, logs, JIT, code signature, release rules, certificate handoff, library | already covered: `LoopbackServingTests`, `DeviceDiscoveryTests` + `DevicesFlowUITests`, `SigningIdentityAvailabilityTests` + `ProfileSelectionTests`, `Source*Tests`, `LogRedactionTests`, `JITSessionTests`, `CodeResourcesSealTests` + `NativeVerificationTests`, `ReleaseRulesTests`, `CertificateHandoffManifestTests`, `LibraryTests` |
    | Test topic: App Shortcuts | no App Shortcuts surface exists in this lineage — N/A |
