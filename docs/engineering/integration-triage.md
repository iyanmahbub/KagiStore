# Integration triage: worktree, security, and source comparison

Inspection date: 2026-12-18. Active branch: `arena/2e081702-kagistore`. Starting HEAD: `f186e4bc06fc32da7433822b95e249e2fb2e1ad9`. Authorized first-party `master`: `55390942ddb1e8cea244cd48d715f2ffcc4d9fb8`.

This document distinguishes source-tree inspection and repository checks from runtime verification. No Swift or Apple-platform build/test has run in this Linux environment. The current task added an injectable SRP exchange and two-factor request framing, but neither is wired into a native Apple Account authorizer; portal/account-management integration remains blocked by missing Apple credential/session contracts.

## Worktree/provenance

The supplied worktree was already heavily dirty at the start of this continuation: 1,771 porcelain paths (25 modified, 1,348 deleted, 398 untracked). The dominant pattern is a migration away from the old multi-product `KagiStoreCore` package toward a flat `KagiStoreKit` package. No reset, clean, branch switch, or destructive restoration was performed. Prior modifications to these dirty files cannot be separated from the user's earlier work without a clean pre-integration snapshot.

The `master` ref was resolved directly and source paths inspected with `git show`, `git ls-tree`, and `git cat-file`. All specifically inventoried archive/certificate and AppleID paths were present in that authorized source. No missing-ref or missing-path blocker applies.

## Security posture and unresolved verification

- Relay account authorization remains default-deny (`allowsCredentialTransmission: false`), and the production `SigningStore.signIn` path no longer constructs `RelayAccountAuthorizer` at all. The sign-in sheet and store gate reject submission without a complete native authorizer. No password or verification code is sent. Do not submit real Apple credentials.
- Archive extraction retains file-backed ZIP reading, resource budgets, path traversal/symlink guards, duplicate/local-header checks, and CRC validation. Existing in-memory byte APIs remain for bounded consumers. Streaming correctness and large-file memory behavior still need macOS acceptance.
- Private RSA keys imported via PBES2 fallback are stored as permanent device-only Keychain keys and checked against the certificate; process-only private-key use fails closed. Keychain behavior is unverified without Apple tooling.
- CMS/profile acceptance uses content-digest validation, system trust, pinned Apple root/WWDR identities, and verified-CMS gating. OCSP is fail-closed with signature/freshness/certificate binding checks. These policy edits and tests are uncompiled; actual Apple trust evaluation remains unverified.
- The PKCS#12 export uses OpenSSL internally to parse/decrypt/re-encrypt an identity in process memory; it does not write private-key bytes to disk or return them separately. The existing Swift PBES2 reader remains the import/read verification path. The 29 MiB XCFramework is a substantial vendored dependency; C ABIs are narrowed to PKCS#12 re-protection and opaque SRP arithmetic rather than exposing OpenSSL to Kit Swift.
- No NexStore remote P12/password upload or credential workflow is implemented.

## Prior source reconciliation and implementation highlights

| Master/source capability | Current target | Disposition/evidence |
|---|---|---|
| `KagiStore/App/AppContainer+FileImports.swift` | `KagiStore/App/Environment/AppEnvironment+FileImports.swift` | Relocated route logic; open-in archives use staged chunked import and the shared routing path. Not all historical UI parity is verified. |
| `KagiStoreCore/Sources/Storage/Utilities/ChunkedFileImportSession.swift` | `KagiStoreKit/Sources/Files/Import/ChunkedFileImportSession.swift` | Existing Kit equivalent retained; master tests ported to `KagiStoreKit/Tests/Files/ChunkedFileImportSessionTests.swift`, module import adapted. |
| `KagiStoreCore/Sources/Archives/ZipArchiveService.swift` and reader/writer extensions | `KagiStoreKit/Sources/IPA/Archive/{FileBackedZipArchiveReader,ZipArchiveReader,ZipArchiveWriter,ArchiveExtractionLimits,ArchivePathGuard}.swift` | Deduplicated against existing archive layers; file-backed route added for large files; no second service added. |
| Historical `KagiStoreCore/Sources/CCompression/CCompression.c` and header at base `f186e4bc06fc32da7433822b95e249e2fb2e1ad9` | `KagiStoreKit/Sources/CCompression/CCompression.c` and `include/CCompression.h` | Copied unchanged; SHA-256s recorded in prior work as `1469f6b7386118fc927356ba300c51b4b5a15bd844f43458f7864a840bade240` and `5521fb64f3d8681d2425a2ed890f57f369ec86a793b6f34865bd739f92367cae`. |
| `KagiStoreCore/Sources/Native/Certificate/ASN1DERCoding.swift`, `Storage/Security/KeychainVault.swift` | `KagiStoreKit/Sources/Shared/Utilities/DER.swift`, `SystemServices/Keychain/{CredentialVault,KeychainPrivateKeyStore}.swift` | Deduplicated with Kit DER and vault implementations; no parallel ASN.1 or vault added. |
| Certificate archive import/password discovery | `KagiStoreKit/Sources/Certificates/Import/*`, `KagiStore/Features/Certificates/*` | Existing file-backed extraction retained; `CertificateArchiveImportTests.swift` covers sidecar selection, archive pairing, metadata exclusion and size-limit rejection. |
| Apple WWDR/root and OCSP validation | `KagiStoreKit/Sources/Provisioning/Profiles/CMS/*`, `Certificates/Revocation/OCSPRevocation.swift` | Hardening and tests added; not run on macOS. |
| Download/install coordination | `KagiStore/App/State/DownloadStore.swift`, `KagiStoreKit/Sources/Downloads/Queue/DownloadManager.swift` | Shared install queue, cancellation/cleanup, Codable models and output URL wired; app/Kit tests remain unrun. |
| `.github/workflows/ci.yml` | Same | Configured macOS package/app/simulator checks; not executed by GitHub Actions. |

## Remaining master ports: exact source → target mapping

Master SHA for every row below: `55390942ddb1e8cea244cd48d715f2ffcc4d9fb8`.

| Master source | Target | Edit/new | Current result / deduplication |
|---|---|---|---|
| `KagiStoreCore/Sources/Native/Swift/AppleID/GrandSlamTokenEnvelope.swift` | `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamTokenEnvelope.swift` | New, ported | Token envelope utility; Kit models used instead of restoring the old `Signing` module. |
| `.../AppleIDAuthenticationError.swift` | `KagiStoreKit/Sources/Accounts/AppleID/AppleIDAuthenticationError.swift` | New, adapted | Error taxonomy; covered by helper tests. |
| `.../GrandSlamResponseSummary.swift` | `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamResponseSummary.swift` | New, adapted | Response summary; complements the new pure protocol helpers. |
| `.../AppleIDGrandSlamStatusHandling.swift`, `.../AppleIDGrandSlamSRPExchange.swift` behaviors | `KagiStoreKit/Sources/Accounts/AppleID/{AppleGrandSlamProtocol,AppleIDGrandSlamSRPExchange,GrandSlamSRPCrypto}.swift` | New, adapted | Status extraction/redaction, 2FA/post-verification classification, split-phase CSRP arithmetic, two-request SRP proofs, session-header carry-forward and M2 validation. Injectable transport; not wired to the account authorizer. `AppleIDGrandSlamSRPExchangeTests.swift` covers mocked request frames, cookie/session propagation, 2FA result and endpoint rejection; uncompiled. |
| Master `GrandSlamTokenEnvelopeTests.swift` | `KagiStoreKit/Tests/Accounts/GrandSlamTokenEnvelopeTests.swift` | New, ported/adapted | Module import changed to `KagiStoreKit`; uncompiled. |
| GrandSlam status/SRP protocol scenarios | `KagiStoreKit/Tests/Accounts/AppleIDGrandSlamProtocolTests.swift` | New, adapted | Tests helper behaviors and frame fields only; no SRP cryptography/network/2FA end-to-end. |
| `KagiStoreCore/Sources/Native/Certificate/PasswordProtectedPKCS12Archive.swift` | `KagiStoreKit/Sources/Certificates/Identity/PasswordProtectedPKCS12Archive.swift` | New, ported | Re-encryption entrypoint with empty/NUL guards and allocation cleanup. |
| Master `CPKCS12Fallback.c`, `include/CPKCS12Fallback.h` | `KagiStoreKit/Sources/CPKCS12Fallback/CPKCS12Fallback.c`, `include/CPKCS12Fallback.h` | New, then reduced | Unused C parsing API removed; only re-protection ABI remains. |
| `KagiStoreCore/Dependencies/OpenSSL` | `KagiStoreKit/Dependencies/OpenSSL` | New, vendored | First-party OpenSSL 3.3.3001 XCFramework, Apache-2.0 license and provenance included. Still ~29 MiB. |
| Master modern PBES2 fixture | `KagiStoreKit/Tests/Certificates/Fixtures/modern-pbes2.p12` | New | Input to export test. |
| Master export test behavior | `KagiStoreKit/Tests/Certificates/PasswordProtectedPKCS12ArchiveTests.swift` | New, adapted | Confirms identity/key material through Swift reader, wrong old password and empty new password rejection; uncompiled. |
| Existing export flow in migrated app | `KagiStore/Features/Certificates/CertificatesView.swift` | Edited | Prompts for a new export password, re-encrypts stored identity, and presents `.fileExporter` after password sheet dismissal. Not compiled or manually exercised. |
| `AnisetteGenerator*.swift`, `AnisetteServerModels.swift`, `AnisetteSnapshotCache.swift` | `KagiStoreKit/Sources/OnDevice/Anisette/` | Partial, adapted | Generator, catalog, socket transport, cache, and header primitives are present; app manifest endpoint configuration and live provisioning acceptance remain absent.
| `AppleIDGrandSlamAuthentication.swift`, `AppleIDGrandSlamSession.swift`, `AppleIDSigningService*.swift`, `GrandSlamAppTokenExchange.swift` | Native seam `KagiStoreKit/Sources/Accounts/AppleID/NativeAppleAccountAuthorizer.swift`; app call site `KagiStore/App/State/SigningStore.swift` | Contract only; runtime blocked | Typed Apple credential/session separation and protocol contract exist, but no production conformer, encrypted-session extraction, complete 2FA runtime, or account-store bridge exists. `SigningStore.signIn` fails closed and never invokes the relay.
| `AppleIDTwoFactorChallenge.swift`, `AppleIDAccountManagement.swift`, `AppleRegisteredDeviceSelector.swift` | `KagiStoreKit/Sources/Accounts/AppleID/AppleIDTwoFactorChallenge.swift`; `KagiStoreKit/Sources/OnDevice/DeviceRegistration/AppleRegisteredDeviceSelector.swift` | Partial | Two-factor trusted-device/SMS trigger and verification requests are framed and tested in `AppleIDTwoFactorChallengeTests.swift`, but no transport/state owner is connected. Account refresh/revoke remains unported; selector is adapted separately. |
| `AppleIDDeveloperPortalClient.swift`, `AppleIDDeveloperCertificatesClient.swift`, `AppleIDKeypairProvisioning.swift`, `AppleIDPrivateKeyValidation.swift`, `AppleIDDeveloperCertificateRecovery.swift`, `AppleIDAppIDInventory.swift`, `AppleIDAppIDUsageLedger.swift`, `AppleIDTeamBatchCoordinator.swift`, `SigningIdentityAutoSelector.swift` | Existing `KagiStoreKit/Sources/Accounts/DeveloperPortal/{CertificateIssuer,ProfileProvisioner}.swift` only | Not ported | Existing generic issuer/provisioner are not equivalents for authenticated portal/keypair/inventory operations. No wholesale old package graph restored. |

### Deduplication decisions

- Reused Kit's `AccountSession`, existing Anisette provider/pool, certificate issuer/profile provisioner, DER/PBES2 reader, archive reader and Keychain interfaces rather than restoring old modules/packages.
- The new `AppleGrandSlamProtocol` is deliberately pure framing/status logic and does not claim to replace network/authentication services.
- CPKCS12Fallback's parser functions were removed because the existing Swift fallback handles import/read verification; only re-encryption remains in C.
- OpenSSL is required for that narrow cryptographic export implementation; no SRP symbol is linked or used in this incomplete port. SRP must be implemented/selected before claiming native Apple auth.

## 26-domain source-to-target completion table

Audit snapshot 2026-12-18. The classification is about source presence/contract fit, not runtime acceptance. Swift/Xcode builds and tests remain **unverified** until the macOS GitHub Actions run passes. Every row uses one of the requested classifications; exact blockers are explicit.

| # | Source capability → KagiStore target | Classification | Evidence / remaining acceptance |
|---:|---|---|---|
| 1 | Feather-family archive streaming → `KagiStoreKit/Sources/IPA/Archive/FileBackedZipArchiveReader.swift`, `KagiStoreKit/Sources/Files/Import/ChunkedFileImportSession.swift` | IMPLEMENTED | File-backed archive/member reads and staged chunk import are present; large-file/memory behavior awaits macOS tests. |
| 2 | ZIP traversal/budget/CRC protections → `KagiStoreKit/Sources/IPA/Archive/{ArchiveExtractionLimits,ArchivePathGuard,ZipArchiveReader,ZipArchiveWriter}.swift` | IMPLEMENTED | Path, duplicate, symlink, size-budget, and CRC protections are present; Swift tests unexecuted. |
| 3 | Open-in/import staging → `KagiStore/App/Environment/AppEnvironment+FileImports.swift`, `KagiStoreKit/Sources/Files/Import/` | IMPLEMENTED | Staged route and import session exist; app/UI behavior remains unverified. |
| 4 | Certificate archive sidecar/password flow → `KagiStoreKit/Sources/Certificates/Import/`, `KagiStore/Features/Certificates/` | IMPLEMENTED | Pairing, metadata exclusion, and size-limit tests exist; Apple-platform test run pending. |
| 5 | PBES2 PKCS#12 reader → `KagiStoreKit/Sources/Certificates/Identity/` | IMPLEMENTED | Import/read support and fixtures are present; Swift test execution pending. |
| 6 | Protected PKCS#12 export → `KagiStoreKit/Sources/Certificates/Identity/PasswordProtectedPKCS12Archive.swift`, `KagiStore/Features/Certificates/CertificatesView.swift` | IMPLEMENTED | Re-protection and password UI are present; end-to-end Xcode test pending. |
| 7 | Private-key custody → `KagiStoreKit/Sources/SystemServices/Keychain/KeychainPrivateKeyStore.swift` | IMPLEMENTED | Device-only Keychain storage and certificate matching are implemented; macOS/iOS validation pending. |
| 8 | CMS/profile verification → `KagiStoreKit/Sources/Provisioning/Profiles/CMS/` | IMPLEMENTED | Digest/trust checks and verified-CMS gating are present; Apple trust evaluation unverified. |
| 9 | Apple WWDR/root pinning → `KagiStoreKit/Sources/Provisioning/Profiles/CMS/` | IMPLEMENTED | Pinned identities and tests are present; Apple-platform tests pending. |
| 10 | OCSP freshness/signature/binding → `KagiStoreKit/Sources/Certificates/Revocation/OCSPRevocation.swift` | IMPLEMENTED | Fail-closed policy and fixture tests are present; runtime acceptance pending. |
| 11 | Device-profile UDID eligibility → `KagiStoreKit/Sources/Provisioning/Matching/` | IMPLEMENTED | Exact UDID/all-device rules are present; real-device acceptance pending. |
| 12 | Signing engines and Mach-O preparation → `KagiStoreKit/Sources/Signing/{Engines,Preparation,Verification}/`, `KagiStore/Features/Signing/` | IMPLEMENTED | Native/standard/core engine paths exist; compile and signing regression tests remain unverified. |
| 13 | Download speed/history/retry/cancel/Live Activity → `KagiStoreKit/Sources/Downloads/`, `KagiStore/Features/Downloads/` | BLOCKED — WITH EXACT REASON | Kit currently has admission/queue/transfer placeholders and app has download/install coordination, but no `KagiStore/Features/Downloads/` surface or integrated speed/history/Live Activity implementation. |
| 14 | Install pipeline and queue → `KagiStoreKit/Sources/Installation/`, `KagiStoreKit/Sources/Jobs/`, `KagiStore/App/State/DownloadStore.swift` | IMPLEMENTED | Shared queue, cancellation/cleanup, output URL, and eligibility connection exist; device installation remains unverified. |
| 15 | Pairing and device registration → `KagiStoreKit/Sources/Devices/`, `KagiStoreKit/Sources/OnDevice/DeviceRegistration/`, `KagiStore/Features/Devices/` | BLOCKED — WITH EXACT REASON | Existing pairing/device primitives remain, but Apple-account-backed registration and its portal/session contract are not wired. |
| 16 | Anisette endpoint selection/pool → `KagiStoreKit/Sources/OnDevice/Anisette/` | IMPLEMENTED | User-configured endpoint and server-pool logic exist; no live provisioning transport acceptance. |
| 17 | Anisette v3 generation/provisioning → `KagiStoreKit/Sources/OnDevice/Anisette/` | BLOCKED — WITH EXACT REASON | Generator/catalog/socket/header/cache sources exist, but app composition has no configured manifest URL or complete native authorizer lifecycle; no live provisioning run. |
| 18 | Native Apple Account sign-in → `KagiStoreKit/Sources/Accounts/AppleID/{NativeAppleAccountAuthorizer,AppleIDGrandSlamSRPExchange,AppleIDTwoFactorChallenge}.swift` | BLOCKED — WITH EXACT REASON | Contract/seam and framing exist, but there is no production conformer, decrypted session-payload implementation, executing/resumable 2FA owner, or account-store bridge. Sign-in remains disabled. |
| 19 | GrandSlam status/error handling → `KagiStoreKit/Sources/Accounts/AppleID/AppleGrandSlamProtocol.swift` | CLEAN-ROOM IMPLEMENTED | Pure status/redaction/continuation helpers and tests exist; runtime response lifecycle is not yet owned by a production authorizer. |
| 20 | SRP exchange and proofs → `KagiStoreKit/Sources/CSRP/`, `KagiStoreKit/Sources/Accounts/AppleID/{GrandSlamSRPCrypto,AppleIDGrandSlamSRPExchange}.swift` | IMPLEMENTED | Split-phase C arithmetic, proof framing, header carry-forward, and M2 validation are present; Swift tests and authorizer integration remain unverified/incomplete. |
| 21 | 2FA challenge execution/state → `KagiStoreKit/Sources/Accounts/AppleID/AppleIDTwoFactorChallenge.swift`, `NativeAppleAccountAuthorizer.swift` | BLOCKED — WITH EXACT REASON | Request framing exists; transport execution, response-driven URL/session updates, code retry policy, and challenge persistence are absent. |
| 22 | Apple account refresh/revoke/session management → `KagiStoreKit/Sources/Accounts/` | BLOCKED — WITH EXACT REASON | No Apple `adsid`/IDMS/Xcode credential vault contract or native account lifecycle service exists; relay `AccountSession.sessionToken` is not interchangeable. |
| 23 | Developer portal/certificate clients → `KagiStoreKit/Sources/Accounts/DeveloperPortal/` | BLOCKED — WITH EXACT REASON | `CertificateIssuer`/`ProfileProvisioner` are generic adapters, not authenticated Apple portal clients; Apple session/`adsid`/developer-token request contracts are absent. |
| 24 | Apple keypair/CSR/recovery → `KagiStoreKit/Sources/Certificates/`, `KagiStoreKit/Sources/Accounts/` | BLOCKED — WITH EXACT REASON | Local CSR/key storage exists, but Apple-authenticated issuance, recovery, and account credential dependencies are not implemented. |
| 25 | Registered-device selection → `KagiStoreKit/Sources/OnDevice/DeviceRegistration/AppleRegisteredDeviceSelector.swift` | IMPLEMENTED | Selection/ambiguity behavior exists and is tested; UI and authenticated portal registration remain separate blocked work. |
| 26 | macOS CI workflow → `.github/workflows/ci.yml`, `project.yml` | IMPLEMENTED | Workflow runs full `swift test --package-path KagiStoreKit`, `xcodebuild build`, and the `KagiStore` scheme containing `KagiStoreKitTests`, `KagiStoreTests`, `KagiStoreUITests`; failure logs/artifacts configured. GitHub Actions has not run. |

## Remaining prompt-domain source mapping

This separate mapping tracks the broader feature/UI requirements not represented fully by the 26 core domains. Source-presence claims are static inventory only; no unexecuted Swift behavior is labelled verified.

| Prompt domain/source capability | KagiStore source → target | Classification | Exact disposition |
|---|---|---|---|
| EscapeScan and Mach-O diagnostics | `KagiStoreKit/Sources/Signing/Diagnostics/EscapeScan/{EscapeImage,EscapeRule,EscapeScanner}.swift`, `Signing/Preparation/{MachOImage,MachOFatImage}.swift` → `KagiStore/Features/Signing/SigningModeView.swift`, `Features/Activity/ActivityView.swift` | BLOCKED — WITH EXACT REASON | Scan/model and Mach-O parsing primitives exist; no complete user-facing diagnostics workflow for loading, scan errors, empty results, and report navigation was found. |
| Tweaks analysis, extraction, injection | `KagiStoreKit/Sources/Tweaks/{Packages/DebArchive,Injection/PackageInjector}.swift` → `KagiStore/Features/Tweaks/TweaksView.swift` | BLOCKED — WITH EXACT REASON | Debian archive reading and injection primitive exist; end-to-end tweak analysis/extraction state, package validation/error UI, and signed-app orchestration are not present as one supported flow. |
| Batch signing and batch installation | `KagiStoreKit/Sources/{Jobs,Installation,Signing/Orchestration}/` → `KagiStore/Features/Installation/InstallationView.swift` | BLOCKED — WITH EXACT REASON | Generic job/install queues and single-app signing/pipeline exist; no batch-signing coordinator and multi-item signing/install result lifecycle were found. |
| Downloads (speed/history/retry/cancel/Live Activity) | `KagiStoreKit/Sources/Downloads/{Admission,Queue,Transfer}/`, `KagiStore/App/State/DownloadStore.swift` → no `KagiStore/Features/Downloads/` target | BLOCKED — WITH EXACT REASON | Shared admission/queue and cancellation/install handoff exist, but the requested dedicated download UI, measured speed/history, retry/cancel controls, and Live Activity integration are absent. |
| Auto-sign, background tasks, update checks | `KagiStoreKit/Sources/{Automation/Rules,Updates/ProfileRefresh,SystemServices/BackgroundExecution}/` → `KagiStore/Features/{Automation,Updates}/` | BLOCKED — WITH EXACT REASON | Rules and profile-refresh primitives exist; scheduled auto-sign/background-task registration, durable run ownership, and complete update-check UX are not wired. |
| Signing presets | `KagiStoreKit/Sources/Signing/Presets/SigningPreset.swift` → `KagiStore/Features/Settings/` | BLOCKED — WITH EXACT REASON | Preset value model exists; persistence, preset selection/editing UI, and application to the signing pipeline are not wired. |
| Local HTTP/HTTPS, WebDAV, local SSL, upload workspace | `KagiStoreKit/Sources/OnDevice/{LocalServer,LocalHTTPS}/` → `KagiStore/Features/Settings/LoopbackView.swift`, `Features/Installation/InstallationView.swift` | BLOCKED — WITH EXACT REASON | Local server controller and install CA primitives exist; WebDAV protocol, upload workspace lifecycle, certificate UI/trust management, and end-to-end transfer routing are not implemented as a complete feature. |
| Encrypted backup, restore, transfer | `KagiStoreKit/Sources/Backup/{Encryption/BackupEnvelope,Export/BackupBundle,Migration}/` → `KagiStore/Features/Backup/BackupView.swift` | BLOCKED — WITH EXACT REASON | Encrypted envelope/export model exists; migration directory is empty and restore/transfer verification, rollback, and comprehensive import UI are not implemented. |
| Sources, cache, favorites, catalog, details, versions, news | `KagiStoreKit/Sources/{Sources,Apps,SystemServices/Cache}/` → `KagiStore/Features/Store/{Sources,Apps,AppDetails}/`, `Features/Search/` | BLOCKED — WITH EXACT REASON | Source parsers/catalog/providers and catalog/detail views exist; complete cache policy, favorites/version-history/news data contracts and their states were not established by this inventory. |
| File manager, archive browser, Quick Look, text/plist/hex editors | `KagiStoreKit/Sources/Files/{Import,Diagnostics,Transfer}/`, `IPA/Archive/` → `KagiStore/Features/Files/FilesView.swift` | BLOCKED — WITH EXACT REASON | Import/staging and archive primitives exist; `Files/Diagnostics` and `Files/Transfer` contain only `.gitkeep`, and the requested archive browser/Quick Look/editor surfaces are absent. |
| Logs, diagnostics, error explainer, recovery | `KagiStoreKit/Sources/{SystemServices/Logging,Installation/Diagnostics,Jobs/Recovery}/` → `KagiStore/Features/Activity/ActivityView.swift` | IMPLEMENTED | Logging, installation error explanation, job recovery, and activity UI sources exist; Swift behavior and failure/empty-state coverage remain unverified. |
| Certificate/account sync, pairing, QR, cross-feature wiring | `KagiStoreKit/Sources/{Devices/Pairing,OnDevice,Certificates,Accounts}/` → `KagiStore/Features/{Devices,Certificates,Accounts,Library}/` | BLOCKED — WITH EXACT REASON | Existing local pairing/device/profile services remain; Apple-account-backed sync, authenticated account/portal lifecycle, and complete QR/cross-feature workflows are not established. |
| NexStore remote P12/password/credential upload | NexStore remote certificate endpoints → no KagiStore target | REJECTED — WITH SECURITY/LICENSING REASON | Uploading private keys, archive passwords, or Apple credentials to a remote service violates the local Keychain-only/credential-isolation boundary; no port is permitted. GPL-3 source is not copied into this project. |

## Reference-repository comparison (pinned local clones)

The nine `/tmp/kagistore-full-integration/` checkouts were used for source inventory only; no code from those forks was copied in this continuation. They are GPL-3 projects unless otherwise stated. Pairwise SHA-256/path comparisons are fingerprints, not semantic equivalence.

| Repository @ pinned SHA | Observed capability | KagiStore target/disposition |
|---|---|---|
| RyukSign `f6f94b5b80af0bb6c1d8effcd0144235e2185296` | Archive engine, certificate reader/import, signing | Existing `IPA/Archive`, `Certificates`, `Signing`; no duplicate pipeline. |
| Ksign `c14dedc0c9dadb669021cce83435b14f781b8412` | Feather-family archive/certificate/signing | Same existing Kit layers; compare behavior only. |
| Feather `dcd33d8483120d6c59cf20add4993e9920c39226` | Family base archive handler and certificate reader | Existing canonical Kit implementations. |
| KorSign `f20892f43177476ef769b2ac76fc038f87d963ec` | Archive extraction/preflight tests and batch UI | Existing archive/import layers; no duplicate controls. |
| Odysseus `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | Feather family, SideSign portal and OCSP | Existing portal/validation targets; no source copied. |
| SignOs `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | Feather-family signing, app intents and certificate health | Existing Kit/extension feature boundaries. |
| Quill `8c9dc0bd1b30f0a2df5468d02c852861cb412de5` | GrandSlam source plus transfer/install tests | Native account gap documented; no code copied. |
| NexStore `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | Feather-family store and remote cert flows | Existing certificate layers only; remote P12/password upload excluded. |
| DefianceSign `f56aae30baab1cf32e8d78e29446af5212aa9668` | Feather-family signing, service/website | Existing app/service layers; no source copied. |

The Feather-family repos share inherited code and were not treated as nine independent implementations. Pairwise tracked-code fingerprints covered all 36 pairs; selected examples: Feather/Odysseus shared 142 normalized paths (102 exact); Feather/SignOs 150 (112 exact); Ksign/DefianceSign 191 (116 exact); Quill paired with each family member on 47–51 paths, none byte-identical. This supports deduplication, not semantic parity.

## Validation and CI

Latest requested local checks after these edits:

- `git diff --check` — passed (exit 0).
- `python3 scripts/check_repo.py` — passed: `check_repo: OK` (exit 0). The vendored XCFramework's opaque nested slice layout is exempted from the generic folder-view layout rule rather than modified with files inside Apple bundles.
- `python3 -m unittest discover -s scripts/tests -v` — passed: 68 tests, `OK` (exit 0).
- `swift`, `xcodebuild`, and `xcodegen` are absent in this environment. **No Swift tests or builds are claimed as passed.**

`.github/workflows/ci.yml` is configured for GitHub Actions macOS 15: `swift test --package-path KagiStoreKit`, xcodegen when `project.yml` exists, simulator `xcodebuild build` and iPhone/iPad tests, with diagnostics. This is configuration readiness only; the workflow has not run. A macOS CI run must validate SwiftPM's local OpenSSL XCFramework linking, C target headers, app export sheet and all Apple framework code before merge.

Recommended macOS acceptance: run `xcodegen generate`; `swift test --package-path KagiStoreKit`; unsigned simulator `xcodebuild build`; simulator `xcodebuild test`; then targeted archive large-file/cancellation, Keychain persistence/deletion, P12 re-protection/import, CMS trust, OCSP good/revoked/unknown/stale/error, and device-profile eligibility tests. Apple Account tests should remain mocked until the native GrandSlam/SRP/Anisette service is actually implemented; do not use real credentials with the disabled relay.

## Follow-up port attempt (2026-12-18)

Additional source work on the same branch added selected compilable service primitives without fabricating missing account/signing dependencies:

| Master source | Current target | Edit/new | Notes |
|---|---|---|---|
| `AnisetteGenerator.swift`, `AnisetteGenerator+Headers.swift`, `AnisetteGenerator+ServerManifest.swift`, `AnisetteGenerator+Utilities.swift` | `KagiStoreKit/Sources/OnDevice/Anisette/` (same basenames) | New, ported/adapted | Removed `KagiFoundation`/`Storage` imports, mapped `KagiError` to `AppleIDServiceError`, disabled implicit repository-feed manifest discovery because the new app configuration has no feed-URL contract, and removed bundled third-party Anisette endpoints. The manifest URL remains injectable; production use requires an explicit user-configured endpoint. |
| `AnisetteServerModels.swift` | `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteServerModels.swift` | New, adapted | Catalog, circuit breaker, health and provisioning WebSocket transport. Reuses existing `AnisetteProvisioningRecord`, `AnisetteServerPool`, and `AppleIDAuthenticationError`; no duplicate server pool/record. |
| `AnisetteSnapshotCache.swift` | `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteSnapshotCache.swift` | New, adapted | Snapshot cache retained; removed extension on the not-yet-ported signing service. |
| Master `AnisetteHeaderBundle` declaration | `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteHeaderBundle.swift` | New | Extracted portable value model from `AppleIDSigningService.swift` to avoid importing the old signing-engine protocol graph. |
| `AppleRegisteredDeviceSelector.swift` | `KagiStoreKit/Sources/OnDevice/DeviceRegistration/AppleRegisteredDeviceSelector.swift` | New, adapted | Uses a private `DeviceUDID` normalization helper because the master `UDIDMatcher` also parses mobile provisioning profiles and has no direct Kit equivalent. Device selection returns nil on ambiguity. |
| Master Anisette protocol behaviors and selector scenarios | `KagiStoreKit/Tests/OnDevice/AnisetteGeneratorTests.swift`, `AppleRegisteredDeviceSelectorTests.swift`, `KagiStoreKit/Tests/Accounts/AppleIDSignInProgressTests.swift` | New/edited | Adds generator ID/cache/catalog tests, supported-device/ambiguity tests and an explicit 2FA progress transition test. Uncompiled. |

### Explicit native-auth blockers (not stubbed)

- Master SRP source originally imported Swift module `OpenSSL` and called BIGNUM APIs directly. The `CSRP` C target exposes a narrower split-phase `A`/SHA-256(S) interface, and `AppleIDGrandSlamSRPExchange` now adapts init/complete framing, password derivation, client proof, allowlisted session-header propagation and server-proof validation to it. Mocked SRP exchange tests were added, but the implementation and tests are not compiled here and the exchange is not integrated into sign-in.
- The master `AppleIDSigningService` declaration requires the legacy signing-service protocol, `CertificateSigningService`, `SignedArchiveArtifact`, and multiple `Signing` module types, none of which exist in the current `KagiStoreKit` package graph under those symbols. Its source also imports `KagiStoreArchives` and uses `ZipArchiveService`; the current replacement is `FileBackedZipArchiveReader` and has a different API. It also depends on `DiagnosticLogger`, the old `Storage` credential APIs, AppID inventory/usage ledger, keypair and recovery types.
- Master `AppleIDGrandSlamAuthentication`, `AppleIDGrandSlamSession`, `AppleIDGrandSlamStatusHandling`, `AppleIDTwoFactorChallenge`, `AppleIDDeveloperPortalClient`, `AppleIDDeveloperCertificatesClient`, and `AppleIDAccountManagement` are extensions on that missing `AppleIDSigningService`. Copying them into the active package without that service would leave unresolved symbols; replacing those with fake stubs would misrepresent native sign-in capability.
- `SigningStore` previously exposed a one-shot `authorize(email:password:verificationCode:)` path, while master 2FA retains challenge/session state across operations. The current app now fails closed and does not instantiate the relay authorizer. A production native coordinator still needs challenge ownership, response-driven session updates, and safe account-store integration before the sheet can be enabled.

This continuation does **not** change the previous completion status: only Anisette generation primitives and registered-device selection were newly ported. The SRP/authentication and portal/signing integration remains an explicit unresolved port, and no native authorization is claimed.

## Integration seam follow-up (2026-12-18, current turn)

| Master symbol / dependency | Current Kit target/API | Mapping result |
|---|---|---|
| OpenSSL BIGNUM calls from `AppleIDGrandSlamSRPExchange` | `KagiStoreKit/Sources/CSRP/{CSRP.c,include/CSRP.h}`; Swift wrapper `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamSRPCrypto.swift`; `CSRP` SwiftPM target | Added a narrow C target linked to the existing local OpenSSL XCFramework. Swift imports only generated module `CSRP`; no OpenSSL modulemap is exposed to the Kit Swift target. The C ABI accepts byte buffers and outputs padded A plus SHA-256(S), keeping BIGNUM handles and raw S inside C. It uses `BN_priv_rand`, secure BNs/contexts, constant-time exponentiation for secret exponents, validates B mod N, and cleanses internal S. `AppleIDGrandSlamSRPExchange` now uses this primitive for its two-request transcript; unit tests exist but remain uncompiled here.
| `CertificateSigningService` | `CertificateIssuer.makeRequest/issue` | Similar purpose, not a drop-in. Current issue call sends CSR to a configured issuer using `AccountSession.sessionToken`; master service expects an Apple-authenticated Developer Portal session plus Apple-specific credentials. Do not pass relay tokens as `adsid`/Xcode tokens. |
| `SignedArchiveArtifact` | `SigningResult` (`outputURL`, bundle ID, image count, profile UUID, warnings) | Closest current result model, but not equivalent: master service also carries provisioning and Anisette state. Conversion requires a real native service orchestration type; no fake adapter added. |
| `ZipArchiveService.readEntries(from: Data)` | `FileBackedZipArchiveReader(contentsOf:)` | Reusable archive layer, but path-based streaming API and bounded member extraction differ from the master materialized-Data API. Master service must be rewritten to call the file-backed reader; no duplicate ZIP service added. |
| `DiagnosticLogger.shared.record(...)` | `StoreLog.shared` and `SigningReport` | `StoreLog` provides redacted category/level messages; it does not preserve all master trace fields/stages. A future adapter can map only non-secret summary/state fields. No diagnostic facade stub added. |
| Old `Storage` credential operations | `CredentialVault` (`KeychainVault`, `InMemoryCredentialVault`) and `AnisetteRecordVault` | Secret byte/string storage maps to Keychain-backed vault APIs. Master account credential shape contains `adsid`, IDMS/Xcode tokens and P12/password fields; current `AccountSession` has an opaque relay token. These are not interchangeable, and remote P12/password transfer remains out of scope. |
| `AppleIDDeveloperPortalClient` / `AppleIDDeveloperCertificatesClient` | `ProfileProvisioner` / `CertificateIssuer` | Current services call a configured issuer/portal abstraction; they are not Apple's direct QH65B2 protocol and cannot accept current `AccountSession` as Apple Developer credentials. No bogus credential translation was introduced. |

The app sign-in UI now evaluates `NativeAppleAccountReadiness` and disables credential/verification submission while the native service is unavailable. Relay remains default-deny. This is a fail-closed gate, not a native sign-in implementation.

OpenSSL source inspection confirmed the XCFramework supplies `OpenSSL.framework/Modules/module.modulemap`, an `OpenSSL` framework module with `bn.h`; the new `CSRP` target depends on local product `OpenSSL` and exposes only `CSRP.h` to KagiStoreKit. No direct Swift `import OpenSSL` dependency was added. BIGNUM wrapper behavior remains uncompiled here because Apple XCFramework slices are not usable by this Linux environment.

## Native sign-in contract and pre-CI triage (2026-12-18)

- Added `NativeAppleAccountAuthorizing` as the explicit native authorizer seam. Its `beginSignIn`/`submitVerificationCode` contract is designed to own the SRP exchange and challenge requests, and it can report readiness only with all required milestones: SRP, authenticated session-material extraction, executable 2FA, developer-token exchange, secure Apple-credential storage, and account-store integration. `NativeAppleTwoFactorChallenge` holds the Apple `adsid`/IDMS material in a challenge-scoped object and delegates request framing to `AppleIDTwoFactorChallenge`; it does not send requests.
- Added distinct `AppleIDAccountIdentifier`, `AppleIDGrandSlamCredentials`, and `AppleDeveloperPortalCredentials` types. There is no conversion from `AccountSession.sessionToken` to `adsid`, IDMS token, or developer token. `AccountSession.sessionToken` is explicitly documented as a provider/relay session token only.
- There is **no production conformer** to `NativeAppleAccountAuthorizing` yet. The app passes no native authorizer to readiness, and `SigningStore.signIn` now fails closed instead of constructing `RelayAccountAuthorizer`. The sign-in sheet stays disabled even if an Anisette endpoint is configured. This is intentional: session payload decryption, challenge execution/state, Apple credential persistence, developer-token exchange, and the AccountSession/store bridge are not implemented. No fake auth or portal call was introduced.
- `AppleIDDeveloperPortalClient`, `AppleIDDeveloperCertificatesClient`, and `AppleIDAccountManagement` remain gated. Current `CredentialVault`/`AccountSession` do not model authenticated Apple `adsid`/Xcode credentials, and the generic `CertificateIssuer`/`ProfileProvisioner` contracts are not direct Apple portal clients.

### Exact macOS Swift test targets and suites

- Swift Package target: `KagiStoreKitTests` in `KagiStoreKit/Package.swift`. GitHub Actions runs the whole target using `swift test --package-path KagiStoreKit`.
- Native-auth XCTest suites inside that target: `GrandSlamSRPCryptoTests`, `AppleIDGrandSlamSRPExchangeTests`, `AppleIDTwoFactorChallengeTests`, `AppleIDGrandSlamProtocolTests`, `NativeAppleAccountReadinessTests`, and `NativeAppleAccountAuthorizerTests`.
- Xcode project targets in `project.yml`: `KagiStoreKitTests`, `KagiStoreTests`, and `KagiStoreUITests`; the `KagiStore` scheme includes all three. CI's simulator `xcodebuild test -scheme KagiStore` is the app/UI coverage route.
- Local final triage for this continuation: `git diff --check`, `python3 scripts/check_repo.py`, and `python3 -m unittest discover -s scripts/tests -v` are required. Swift tests remain pending macOS CI; this Linux environment has no Swift/Xcode toolchain.

## Pre-CI handoff (2026-12-18)

Workflow verification: `.github/workflows/ci.yml` runs the full Swift package suite with `swift test --package-path KagiStoreKit` (test target `KagiStoreKitTests`), then simulator `xcodebuild build` and `xcodebuild test -scheme KagiStore`. The `KagiStore` scheme includes `KagiStoreKitTests`, `KagiStoreTests`, and `KagiStoreUITests`. Failure logs and result bundles are uploaded by `kit-tests` / simulator diagnostic artifact steps; `/tmp/app-build.log` is included for app-build failures.

Post-CI work remains, regardless of a green build:

1. Implement and test a production `NativeAppleAccountAuthorizing` conformer that owns SRP, decrypted Apple session material, 2FA execution/state, cancellation, and the account-store bridge. Keep sign-in disabled until that complete path is available.
2. Add Keychain-backed Apple credential/session storage with distinct types and keys for `adsid`, IDMS token, Xcode developer token, and relay/provider `AccountSession.sessionToken`; never translate or reuse relay tokens as Apple credentials.
3. Implement real authenticated `AppleIDDeveloperPortalClient`, `AppleIDDeveloperCertificatesClient`, and `AppleIDAccountManagement` operations against their verified Apple contracts. Keep current generic issuer/profile services gated; do not add placeholder portal calls.
4. On macOS CI, resolve all package/app/test failures from the uploaded logs and result bundles, then rerun the full three Xcode test targets and package suite. Do not use real Apple credentials until the native flow has security review and explicit end-to-end acceptance.
