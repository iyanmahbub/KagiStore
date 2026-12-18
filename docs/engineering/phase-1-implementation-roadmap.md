# Phase 1 implementation roadmap

This is a proposed order for post-audit engineering, not authorization to change implementation during this documentation-only phase. No application code, dependencies, entitlements or workflows were modified for this audit. Continue to preserve IPA import, certificate handling and Apple ID authentication; the first execution work should be validation and mapping, not replacement.

## P0 — Close evidence and build confidence

### P0.1 Resolve the latest unsigned IPA build

- **Current evidence:** GitHub Actions run `50368026940` (`Quick unsigned arm64 IPA`) completed successfully on the audited HEAD `0d8dd989e88c488d0221e380bf46a7787f21b655`. Archive, package verification and IPA upload steps passed.
- **Do next:** Preserve the run URL and inspect the IPA artifact/report if needed; this workflow does not run the unit/UI suites and does not prove installation on a device.
- **Acceptance:** Met for unsigned archive/package only. Record the exact SHA, workflow, job and artifact; keep the caveat that it is not test-suite or device proof.

### P0.2 Run package and simulator validation

- Execute the `KagiStoreCore` test suite and complete `KagiStore CI`/`E2E QA & Anisette Monitor` workflow on supported macOS/Xcode runners.
- Capture actual counts, failures, skipped tests, simulator family/OS, build SHA and result artifacts. Triage flaky external-service tests separately from deterministic unit failures.
- **Acceptance:** `swift test --package-path KagiStoreCore --parallel` and configured Xcode unit/UI tests have recorded pass/fail evidence. Do not infer this from 711 test declarations or a successful archive.

### P0.3 Establish device acceptance gate

Test a matrix of supported iOS versions and real hardware for: import a large IPA, certificate signing, Apple ID + two-factor provisioning, extension profile signing, install, launch, update and uninstall. Include cancellation, expired profile, invalid password, network loss, low storage and recovery. Use test accounts and user-authorized devices.

- **Acceptance:** Per-device/OS result, steps, logs with secrets redacted, IPA SHA-256, signing method/profile class, and whether install actually completed. Simulator coverage alone does not substitute for AFC/Apple services.

## P1 — Resolve high-consequence behavior and security boundaries

### P1.1 Map each visible signing action to the concrete engine

Trace Library Sign/Install, Discover sign action, clone/customize, Apple ID sign, batch signing and fallback settings through app composition, engine choice, adapter, native bridge, signature postconditions and output persistence. In particular, distinguish:

- `CertificateSigningService` → `NativeZsignExecutor` → `CZsignEngineSigner`;
- `CoreCodeSigner` → `kagi_core_sign_app_pkcs12` C boundary (the current Core route);
- the separate `CoreCodeSignatureBuilder` / `CoreCodeResourcesBuilder` / `MachOCodeSignatureRewriter` / `DEREntitlementEncoder` prototypes. Static call-site search found the two builders referenced by tests/own implementation, not the production app path; the Core builder itself documents that it does not update Mach-O or CodeResources;
- `AppleIDSigningService` provisioning and the signer that consumes resulting credentials.

**Acceptance:** A maintained engine-path diagram, tests for preference/fallback and signed fixtures through each live engine showing expected XML/DER entitlement slots and integrity verifier results. Keep the Swift builder explicitly marked as a prototype or wire it in only through a separately reviewed change. Until then, describe “Core” precisely rather than as full independent cryptographic replacement.

### P1.2 Protect source provenance and installation targets

- Preserve feed/source IDs through grouped listings, downloads, updates and install prompts.
- Verify selected download URL host/redirect policy, integrity digest source and archive structure before install.
- Review “official/verified” presentation and separate curated operator assertion from arbitrary community input. Never imply an unverified community feed is safe.
- Test mismatched bundle identifier, replacement policy, conflicting source variants, pause/cancel and Wi-Fi deferral.

**Acceptance:** A table-driven test suite captures listing → chosen source/version → resolved URL → digest → validated IPA → intended bundle ID; UI clearly identifies source and replacement consequences.

### P1.3 Pairing and install route hardware proof

Exercise classic Lockdown and Remote Pairing as supported by target OS, tunnel upload/install, AFC fallback, local HTTPS fallback, repeated sessions, partial upload cleanup and cancellation. Capture install completion rather than a route-selection success.

**Acceptance:** Real-device test matrix, clear “handoff started” vs “installed” states, no stale listeners or remote staging files, and deterministic route-policy unit tests.

### P1.4 Apple ID / provisioning resilience

Use authorized test accounts to verify Anisette snapshot reuse, server retry/cooldown behavior, GrandSlam errors, 2FA once-only behavior, team/device selection, app-ID quota, profile expiry, portal errors and retry safety. Test with public endpoint disabled/offline to establish honest UI states.

**Acceptance:** Successful and failed account flows have test evidence, no credentials/tokens in logs, failed provisioning does not leave partially saved identity/profile state, and all external server inputs remain explicitly untrusted.

### P1.5 License and release artifact audit

- Compare current GPL-derived C files against SayoSign’s exact pin; compare Standard/Zsign files with the documented MIT origin.
- Inventory OpenSSL, ElleKit, package submodules, binary frameworks and transitive notices.
- Inspect a produced IPA and release bundle for notice completeness and corresponding source process; document local modifications and shipped components.
- For any future proposal, re-check the exact pinned license text and vendored components. SideInstaller/iLoaderX and AltLoad have custom restrictive terms summarized in the compatibility note; no-license sources remain off-limits without permission.

**Acceptance:** Reviewed component inventory with commit, path, license, modification description, target and notice/source-offer location; release artifact checked by reproducible script or recorded manual checklist.

## P2 — Improve completion and resilience after evidence exists

1. **Backup/restore contract:** trace UI export/import, schema migration, transactional rollback, excluded secrets and cross-device round trip; first add characterization tests, then fill only confirmed missing behavior.
2. **Multi-identity switching:** test switching signing identity against team, profile, App ID and app-owner state; specify rollback and keep quick identity switching usable.
3. **Accessibility/localization:** run VoiceOver, Dynamic Type, contrast and localization checks on key catalog/signing/install flows; expand UI-test matrix.
4. **Operational observability:** add release-safe metrics only where gaps remain; redact secrets, record feature/route IDs, and avoid exposing Anisette endpoint data as trust certification.
5. **Supported OS/device policy:** make explicit feature-by-OS requirements for Remote Pairing, AFC and HTTPS fallback, with tested fallback for unsupported devices.

## Work sequence and decision gates

| Sequence | Gate | Exit before proceeding |
|---|---|---|
| 0 | Audit artifacts reviewed | Keep docs-only scope; verify branch/worktree. |
| 1 | Pending run and CI outcomes recorded | Current build state known; core/simulator results available. |
| 2 | Engine and route call graph complete | No ambiguous public names or UI action routes. |
| 3 | Real-device sign/install/account matrix | Confirm actual success and recovery, not only test doubles. |
| 4 | License and release review | No new dependency/code reuse until clearance and notices. |
| 5 | Prioritized implementation proposal | Only evidence-backed gaps; preserve working paths; separate approval before code changes. |

## Exact next task

**Run the `KagiStore CI` core-package and simulator test jobs for HEAD `0d8dd989e88c488d0221e380bf46a7787f21b655`, and record pass/fail, test counts, simulator OS/device family and artifacts.** The quick unsigned IPA job `50368026940` has now passed archive/package verification, but it did not execute those test suites or prove device installation. Do not make application changes while gathering this validation evidence.
