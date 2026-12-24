# KagiStore physical-device testing readiness

**Audit snapshot:** branch `arena/2e081702-kagistore`, local and fetched `origin/arena/2e081702-kagistore` at `b97db25d7e8ba7d3b3320d9bb7c00f8a7fa8b789` (`Document paired install source port findings`). This is an implementation inventory and controlled test plan, not a certification that the workflows succeed on a device.

**Readiness summary:** source and regression-test inventory completed at a static-review level. This environment has no `swift`, `swiftc`, `xcodebuild`, `xcodegen`, `swift-format`, or `swiftlint`; no iPhone is attached. Therefore no current-source iOS compilation, XCTest, UI test, signing, or physical-device execution is verified here. All manual cases below start **BLOCKED / NOT RUN**. Existing test source is evidence of intended coverage, not a passing result. Do not replace that blocked status with a guess.

## Feature-by-feature readiness matrix

| Area / individual workflow | Static implementation evidence | Current test readiness |
|---|---|---|
| App shell, tabs, deep links, profile orbit | RootTabView, lifecycle coordinator, router and screens listed in section 1 | BLOCKED — no generated-project build or device launch |
| Store catalogs, source CRUD/discovery/refresh, search | Store/Sources screens, source client/catalog/repository and search query code listed in section 2 | BLOCKED — no end-to-end network or device run |
| File import, Share extension, Library, edit, archive recovery | Section 3 screens, app state and bounded import/archive services | BLOCKED — no iOS extension/build/runtime run |
| IPA/TIPA inspect, integrity, compare, preflight, modify, inject, thin | Section 11 screens and `KagiStoreKit/Sources/IPA/**`; new thinner is pending compile/test | BLOCKED — archive/integrity regression and output behavior unexecuted here |
| Apple ID, 2FA, native sessions, App Store Connect key | Section 4 account screens, auth services and Keychain vault | PARTIAL by documented implementation; Apple endpoint and real-account behavior BLOCKED |
| Certificate import/export/validation, provisioning, OCSP, profile lifecycle | Section 5 screens and certificate/provisioning services | BLOCKED — no test identity, profile, Apple API or device run |
| Core signing and verification | Section 6 signer, shared contracts, bundle preparation, seal/CMS and verifier | BLOCKED — no Swift tests or independent/device signature validation |
| Standard engine, nested extension signing | Section 7 Standard signer and shared signing pipeline | BLOCKED — no signed fixture/device verification |
| Native engine, native account authorization | Section 8 Native signer and Apple account/Anisette services | PARTIAL by documented service boundary; real account issuance/sign/verify BLOCKED |
| Pairing, transport, installation, update/reconciliation | Section 9 device, tunnel, OTA and install services | BLOCKED — authenticated transport and actual device acknowledgement unverified |
| Download queue, integrity, resume, clipboard, background | Section 10 screens, persistent queue and download manager | BLOCKED — no runtime/network/background execution |
| Activity, diagnostics, signing history, cancellation/recovery | Section 12 views, redaction and checkpoint/recovery services | BLOCKED — no physical log/privacy/restart verification |
| App Intents, automation, widgets, JIT, location, containers, tweaks, updates | Section 13 extension targets and advanced screens/services | PARTIAL where feature is service/device-dependent; all device/UI paths BLOCKED |
| Settings, reset, configuration migration and storage | Section 14 settings/store/configuration code | BLOCKED — no app lifecycle or upgrade persistence run |

## Result recording and safety

For each case, copy the template below into the run record and fill it in after the attempt. Retain a run ID and the app build SHA/version. Do not record Apple passwords, 2FA codes, cookies, session tokens, private-key material, full provisioning profiles, or unredacted account/device identifiers. Capture only redacted screenshots, safe diagnostic event IDs, sanitized console messages, and non-sensitive result metadata. Use a dedicated test Apple Account/team and disposable test packages where possible. Never install an IPA until signature verification and the installation policy both pass. Cancelled or failed operations must be reported as such; do not convert a partial result into success. Preserve existing user data; reset only the specific test fixture after explicit confirmation.

```text
Case ID:
Device / iOS build:
KagiStore version / build / source SHA:
Preconditions met:
Actions performed:
Expected result:
Actual result:
Status: BLOCKED | PARTIAL | FAIL | PASS
Evidence (redacted):
Activity / diagnostics / sanitized log reference:
Regression test(s) / result:
Tester / date:
```

A `PASS` means the stated outcome was observed end-to-end on the listed device. `PARTIAL` means only the explicitly named sub-step worked. `FAIL` means an unexpected behavior occurred. `BLOCKED` means a prerequisite, unsupported platform capability, build, or service prevented the attempt; record the blocker rather than inferring a result.

## Baseline build and device prerequisites

1. Fetch the current branch and record `git rev-parse HEAD` and `git rev-parse origin/arena/2e081702-kagistore`. Generate the Xcode project with the repository-pinned workflow/toolchain, then build the `KagiStore` scheme for a physical iOS 17-or-newer device using the `Dev` configuration. Record Xcode/Swift/XcodeGen versions and signing identity fingerprints (not keys).
2. Run all three test targets in the scheme: `KagiStoreKitTests`, `KagiStoreTests`, and `KagiStoreUITests`; separately run package tests with `swift test --package-path KagiStoreKit`. Run `scripts/format-check.sh`, `scripts/lint.sh`, repository hygiene, and the configured CI checks. Capture complete output and failing test names. A successful build is necessary but does not prove account, installation, or Apple service workflows.
3. Install only the locally built, correctly provisioned test app. Record device model, iOS version/build, locale, network, free storage, and whether Developer Mode is on. Do not publish UDIDs or personal account data.
4. Use test-only Apple credentials and a dedicated team with a revocable development certificate/profile. Confirm provisioning and device-registration rights in advance. Use valid IPA fixtures covering ordinary app, extension, nested framework, malformed ZIP, fat Mach-O, stale signature, and an already-thin package. Never use production user credentials as fixtures.
5. Grant permissions only when prompted by the corresponding case. Record the prompt and selected choice. Network features need reachable, TLS-valid test endpoints; source catalogs must be trusted and known. Background refresh can be throttled by iOS and is not guaranteed.

**iOS floor:** `project.yml` sets iOS 17.0, `KagiStoreKit/Package.swift` declares iOS 17, and the project enables Swift 6 strict concurrency. This is configuration evidence only; compatibility of the complete generated app and all conditional APIs remains unverified until an iOS 17 build and runtime pass. Repeat critical smoke tests on the oldest supported OS and the current supported OS. Do not assume newer API availability without checking guarded call sites in Xcode.

**Validation executed for this readiness pass:** `python3 -m unittest discover -s scripts/tests -v` passed 104 tests; `scripts/rebrand.sh --check`, `python3 scripts/check_website.py`, `python3 scripts/generate_feed.py --check`, plist parsing/permission-key assertions, staged-content checks for the changed files, and whitespace checks passed. Rebranding was regenerated after its check initially found drift; the subsequent check passes. `python3 scripts/check_repo.py` finds zero layout and content violations but fails its current-HEAD commit-message rule because the already-existing `b97db25` message contains the repository's auto-added `Co-authored-by` trailer. No prior commit was rewritten. Swift package tests fail immediately because `swift` is not installed; Xcode build/UI tests, Swift format/lint, and device tests are unavailable for the same environment/tooling constraint. The commit/header range checks inspected zero new commits, so they do not represent validation of a commit or protected header diff.

## 1. App launch and navigation

**Inventory / locations:** five-tab shell—Today, Games, Apps, Library, Search—in `KagiStore/App/Navigation/RootTabView.swift`; app creation/configuration in `KagiStore/App/Environment/AppEnvironment.swift`, `KagiStore/App/Lifecycle/AppLifecycleCoordinator.swift`, and `KagiStore/App/Configuration/AppBuildConfiguration.swift`; deep links in `KagiStore/App/Routing/DeepLinkRouter.swift`; profile hub is `KagiStore/Features/ProfileHub/ProfileHubView.swift`. Retired Certificates, Tools, and Settings tabs are reached via Profile Hub. RootTabView lazily hosts inactive tab roots. The optional `-kagistore-diagnostic-minimal-today` launch argument intentionally isolates Today content and is a diagnostic mode, not normal product behavior.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| NAV-01 cold launch | Cleanly install the Dev build; launch, background, terminate, relaunch. | Each launch reaches Today without a blank tab, crash, or lost root environment. Startup failure stays visible in device crash reports; no synthetic success. | `KagiStoreUITests/SmokeTests.swift`; `KagiStoreTests/AppTests/AppLifecycleTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAV-02 tab retention | On Today, visit Games, Apps, Library, Search; switch repeatedly and return to each. | Correct titles and selected state; no accidental reset of retained state, blank placeholders, or duplicate root stacks. | `KagiStoreUITests/SmokeTests.swift`, `KagiStoreUITests/StoreTests.swift`, `KagiStoreUITests/LibraryTests.swift`, `KagiStoreUITests/SearchFlowUITests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAV-03 profile orbit | Open Profile Hub and each available Accounts, Certificates, Tools, Devices, and Settings destination, then dismiss/back. | Intended destination opens, sheet/navigation dismisses without losing selected root tab. | `KagiStoreUITests/SmokeTests.swift`, `KagiStoreUITests/CertificatesTests.swift`, `KagiStoreUITests/SettingsTests.swift`, `KagiStoreUITests/DevicesFlowUITests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAV-04 deep links | Open supported `kagistore://` routes from Notes/test harness, including sources and each tool route; try malformed/unknown URLs. | Valid route selects correct tab/destination once; malformed routes are rejected or safely ignored, never crash or create a misleading state. | `KagiStoreTests/DeepLinkRouterTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAV-05 interrupted lifecycle | Start a cancellable import/refresh, background app, foreground, and repeat with force-quit. | Progress/recovery is truthful; no duplicate mutation or false completion. | `KagiStoreTests/AppTests/AppLifecycleTests.swift`, `KagiStoreTests/JobTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Run status:** all cases BLOCKED pending a signed device build and iPhone.

## 2. Storefront and Sources

**Inventory / locations:** Today, Games, Apps, app details, categories, charts, collections, package options, GitHub install, source list/editor/news/discovery: `KagiStore/Features/Store/Today/TodayView.swift`, `KagiStore/Features/Store/Today/StoreComponents.swift`, `KagiStore/Features/Games/GamesCatalogView.swift`, `KagiStore/Features/Store/Apps/AppsCatalogView.swift`, `KagiStore/Features/Store/AppDetails/AppDetailsView.swift`, `KagiStore/Features/Store/Categories/CategoriesView.swift`, `KagiStore/Features/Store/Charts/ChartsView.swift`, `KagiStore/Features/Store/Collections/CollectionsView.swift`, `KagiStore/Features/Store/PackageOptionsSheet.swift`, `KagiStore/Features/Store/GitHubInstallSheet.swift`, `KagiStore/Features/Store/Sources/SourcesView.swift`, `KagiStore/Features/Store/Sources/SourceEditorSheet.swift`, `KagiStore/Features/Store/Sources/SourceDiscoveryView.swift`, `KagiStore/Features/Store/Sources/SourceNewsView.swift`. Data, URL validation, encrypted source credentials, refresh, catalogs and updates: `KagiStoreKit/Sources/Sources/**`, `KagiStoreKit/Sources/Updates/**`, `KagiStoreKit/Sources/SystemServices/Networking/**`, `KagiStore/App/State/SourceStore.swift`. Search cross-links are in section 13. Network content is untrusted; use known test manifests and inspect publisher/source identity before install.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| SRC-01 first refresh | Internet and a known-good test source; open Apps/Today and invoke refresh. | Catalog loads with source attribution and timestamps. Offline/TLS/parse failure is surfaced per source, old valid data is not silently represented as newly refreshed. | `KagiStoreKit/Tests/Sources/SourceClientDiscoveryTests.swift`, `KagiStoreKit/Tests/Sources/SourceTests.swift`, `KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SRC-02 source add/edit/remove | Add a known manifest, validate, edit display/configuration, disable, re-enable, remove after confirmation, relaunch. | State persists; invalid/malicious URLs and manifests are rejected with remediation. Removal affects only selected source and dependent entries are described accurately. | `KagiStoreKit/Tests/Sources/SourceDiscoveryTests.swift`, `KagiStoreKit/Tests/Sources/SourceJSONDocumentSafetyTests.swift`, `KagiStoreKit/Tests/Sources/SourceBaselineTests.swift`; `KagiStoreTests/SourceTests/SourcePersistenceTests.swift`, `KagiStoreTests/SourceTests/SourceDiscoveryManagementTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SRC-03 discovery/news | Open source discovery and news, try empty, valid, unavailable, and malformed endpoint results. | Results are labeled as discovery content, not trusted installs; failures do not replace configured sources. | `KagiStoreKit/Tests/Sources/SourceDiscoveryTests.swift`, `KagiStoreKit/Tests/Sources/SourceClientDiscoveryTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SRC-04 source QR scan | Camera available; open QR scan, grant camera when prompted, scan a known source QR and then malformed content; repeat with camera denied. | Camera description is accurate; a parsed source is not automatically trusted/installed; denial or malformed QR produces manual-entry guidance and no hidden network mutation. | `KagiStore/DesignSystem/Components/QRScannerView.swift`; no dedicated UI test identified. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SRC-05 browse and search catalog | Browse Today, categories, charts, collections, Games, Apps; filter/search; open details and package choices. | Correct source-backed items and metadata appear; no results state is distinct from failed refresh; labels/actions remain tied to the correct package. | `KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift`, catalog query has no direct dedicated test file identified; `KagiStoreUITests/StoreTests.swift`, `KagiStoreUITests/SearchFlowUITests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SRC-06 repository/release feed | Use a test GitHub repository/release and a valid source feed; request refresh and package resolution. | Correct release asset/manifest selection; unknown host, redirect abuse, malformed feed, and missing asset fail closed. | `KagiStoreKit/Tests/SystemServices/SSRFSourceNetworkRegressionTests.swift`, `KagiStoreTests/SourceTests/SourceRefreshProvenanceTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Prerequisites:** internet and a known, reachable test feed. Public storefront/feed availability is external; it is not proven by local parser tests. Source-provided URLs and packages must not be treated as authenticated merely because they parse.

## 3. Library and IPA/TIPA management

**Inventory / locations:** Library tabs/list/details/downloads, import/Share extension, management/editing/options, compatibility and durable extraction: `KagiStore/Features/Library/LibraryView.swift`, `KagiStore/Features/Library/LibraryManagementView.swift`, `KagiStore/Features/Library/LibraryListQueryService.swift`, `KagiStore/Features/Library/DownloadsView.swift`, `KagiStore/Features/Library/Components/LibraryImportController.swift`, `KagiStore/Features/Library/Components/LibraryImportProgressRow.swift`, `KagiStore/Features/Library/Components/DurableExtractionSessionsSection.swift`, `KagiStore/Features/Library/CompatibilityPassportSection.swift`, `KagiStore/Features/Library/SigningPreparationSummaryView.swift`, `KagiStore/Features/Library/SigningStudioPackageReviewView.swift`, `KagiStore/Features/Import/ImportView.swift`, `KagiStore/Features/Store/PackageOptionsSheet.swift`, `Extensions/Share/Import/ShareViewController.swift`, `Extensions/Share/Processing/ShareProcessingCoordinator.swift`; core `KagiStoreKit/Sources/Apps/**`, `Files/Import/**`, `Downloads/**`, `IPA/Archive/**`, `IPA/Inspection/**`, `IPA/Modification/**`, `KagiStoreKit/Sources/Tweaks/Injection/PackageInjector.swift`, `KagiStoreKit/Sources/Tweaks/Packages/DebArchive.swift`, plus `KagiStore/App/State/LibraryStore.swift` and `KagiStore/App/State/LibraryManagementStore.swift`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| LIB-01 document import | A valid small fixture in Files; use Import/Files picker and grant selected-file access. Import; restart. | Copy is private/app-owned, details and digest match the selected fixture, Library entry persists. Cancellation/revoked access creates no success entry or partial published file. | `KagiStoreTests/AppTests/LibraryImportControllerTests.swift`, `KagiStoreTests/IPATests.swift`; `KagiStoreKit/Tests/Files/ChunkedFileImportSessionTests.swift`, `KagiStoreKit/Tests/Files/SafeDirectoryImporterTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| LIB-02 Share extension | Share a valid IPA from Files into KagiStore; cancel a second attempt. | The bounded staging flow imports once, explains completion/failure and remains recoverable; no duplicate or incomplete package. | `Extensions/Share/Processing/ShareProcessingCoordinator.swift`; `KagiStoreTests/AppTests/LibraryImportControllerTests.swift`, `KagiStoreKit/Tests/Files/ChunkedFileImportSessionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| LIB-03 metadata, labels, filter, delete | Rename/favorite/filter an imported fixture, inspect details, delete after confirmation, relaunch. | Metadata changes persist; deletion is scoped and confirmation is clear; no unrelated source, cert, or package is silently removed. | `KagiStoreTests/AppTests/LibraryLifecycleTests.swift`, `KagiStoreTests/AppTests/SearchAndLibraryQueryTests.swift`, `KagiStoreUITests/LibraryTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| LIB-04 package edit | Use a disposable app with supported icon slots; change icon and toggles; save to a new output and compare original digest. | Changes are written to a separate package; unsupported icon/resources and invalid layouts produce actionable errors; source remains unchanged. | `KagiStoreKit/Tests/IPA/PackageEditingTests.swift`, `KagiStoreKit/Tests/IPA/PackageOperationsTests.swift`, adjacent package behavior covered by; `KagiStoreTests/SigningTests/IconEditBoundsTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| LIB-05 durable archive extraction | Import a fixture; open extraction/recovery section; start, cancel, relaunch/resume, then clean up only the test extraction. | Each session accurately reports completed/remaining members and CRC/path verification; recovery never implies installation or signing. | `KagiStoreKit/Tests/IPA/DurableArchiveExtractionTests.swift`, `KagiStoreKit/Tests/IPA/ArchiveExtractionControlTests.swift`, `KagiStoreKit/Tests/IPA/ArchiveBudgetTests.swift`; `KagiStoreTests/IPATests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| LIB-06 thinning (pending implementation) | Run only after the source feature builds and its new tests pass; use a disposable multi-architecture IPA, retain one listed architecture, share output, re-inspect it. | Every included Mach-O has exactly the requested slice; changed seals are removed; output differs, original stays unchanged, and signing is required after changes. Missing slices/unsafe archives do not publish output. This is not a signing or install test. | New `KagiStoreKit/Tests/IPA/IPAArchitectureThinnerTests.swift` **not run**; `KagiStoreKit/Tests/Signing/MachOContainerTests.swift`, `KagiStoreKit/Tests/IPA/ArchiveEdgeTests.swift`, `KagiStoreKit/Tests/IPA/FileBackedArchiveTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Device/OS considerations:** Files/Share use document-provider and security-scoped URLs. Allow enough free storage for input, extraction, verification, and output. Current extractor deliberately rejects symbolic-link ZIP entries; packages containing symlinks may be blocked, and that behavior must be reported, not bypassed.

## 4. Apple Accounts and authentication

**Inventory / locations:** account hub, Apple ID sign-in, 2FA flow, device-owner authentication, App Store Connect API key, Anisette server configuration: `KagiStore/Features/Accounts/AccountsView.swift`, `KagiStore/Features/Accounts/AppleIDSignInSheet.swift`, `KagiStore/Features/Accounts/AppleIDSignInStepper.swift`, `KagiStore/Features/Accounts/DeviceOwnerAuthentication.swift`, `KagiStore/Features/Accounts/AppStoreConnectAPIKeyView.swift`, `KagiStore/Features/Accounts/AnisetteServerSheet.swift`; `KagiStoreKit/Sources/Accounts/AppleID/**`, `Accounts/DeveloperPortal/**`, `OnDevice/Anisette/**`; secure storage `KagiStoreKit/Sources/Accounts/Sessions/AccountSession.swift`, `KagiStoreKit/Sources/Accounts/AppleID/AppleIDSessionVault.swift`, `KagiStoreKit/Sources/SystemServices/Keychain/CredentialVault.swift`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| ACC-01 Apple ID sign-in | Dedicated test Apple Account, working network, access to its trusted device/number. Follow sign-in, answer 2FA on device, inspect account state, sign out, relaunch. | Authentication state reflects verified responses only; challenges and expired/rejected credentials have actionable retry/cancel; credentials never appear in logs or UI diagnostics. | `KagiStoreKit/Tests/Accounts/AppleIDGrandSlamProtocolTests.swift`, `KagiStoreKit/Tests/Accounts/AppleIDGrandSlamSRPExchangeTests.swift`, `KagiStoreKit/Tests/Accounts/AppleIDTwoFactorChallengeTests.swift`, `KagiStoreKit/Tests/Accounts/AppleIDSessionVaultTests.swift`, `KagiStoreKit/Tests/Accounts/AppleIDSignInProgressTests.swift`, `KagiStoreKit/Tests/Accounts/GrandSlamSRPCryptoTests.swift`, `KagiStoreKit/Tests/Accounts/NativeAppleAccountAuthorizerTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ACC-02 Native session selection/readiness | Create/recover a test native session, select it explicitly in native signing, revoke/remove only after confirmation. | Selected account is stable; unavailable, expired, and not-authorized states block operations; no relay is claimed to have authenticated an account. | `KagiStoreKit/Tests/Accounts/NativeAppleAccountReadinessTests.swift`, `KagiStoreKit/Tests/Accounts/NativeAppleTwoFactorStateTests.swift`, `KagiStoreKit/Tests/Accounts/RelayCredentialPolicyTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ACC-03 App Store Connect key | Test-only API key/issuer/key ID provisioned for required Developer Portal operations; import, validate, perform read-only inventory, remove, relaunch. | Key stays protected; malformed/unauthorized key gives clear error; read-only lookup does not claim a mutation. Never export or log the private key. | `KagiStoreKit/Tests/Accounts/AppStoreConnectAPITests.swift`; `KagiStoreTests/AccountTests/AccountSessionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ACC-04 biometric/owner gate | Device passcode and Face ID/Touch ID configured; invoke a guarded export/credential action; test cancel and denied biometric. | Only a successful local owner-auth response unlocks the guarded action; failure/cancel leaves secrets unavailable. | `KagiStore/Features/Accounts/DeviceOwnerAuthentication.swift`; no dedicated UI test found—add an execution record and capture the OS result without biometric data. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ACC-05 Anisette QR/manual URL | Camera available and test QR with a valid HTTPS test endpoint; test malformed QR, camera denial, and manual entry. | Only a syntactically allowed endpoint is saved; invalid or denied scans leave the prior URL unchanged; no password/session token is in the QR or logs. | `KagiStore/Features/Accounts/AnisetteServerSheet.swift`, `KagiStore/DesignSystem/Components/QRScannerView.swift`; no dedicated UI scan test identified. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**External readiness:** Apple authentication/protocol availability, Apple-side risk controls, trusted-device reachability, and Developer Portal grants are external. Code/protocol tests do not prove current Apple service acceptance. The UI itself documents that full session refresh and remote revocation remain unavailable pending authenticated contract validation; treat those as **PARTIAL/BLOCKED**, not working account management.

## 5. Certificates and provisioning profiles

**Inventory / locations:** certificate list/import/export/renewal/profile management: `KagiStore/Features/Certificates/CertificatesView.swift`, `KagiStore/Features/Certificates/ImportCertificateSheet.swift`, `KagiStore/Features/Certificates/ImportCertificateSheet+FileSelection.swift`, and `KagiStore/Features/Certificates/ImportCertificateSheet+Persistence.swift`, `KagiStore/Features/Certificates/CertificatesImportToolbarMenu.swift`, `KagiStore/Features/Certificates/ExportedPKCS12Document.swift`; account Developer Portal UI in sections 4/5. Core code: `KagiStoreKit/Sources/Certificates/**`, `Provisioning/**`, `Accounts/DeveloperPortal/Certificates/**`, `KagiStoreKit/Sources/Accounts/DeveloperPortal/CertificateIssuer.swift`, `KagiStoreKit/Sources/Accounts/DeveloperPortal/ProfileProvisioner.swift`, `Updates/ProfileRefresh/**`, keychain/vault and certificate validation.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| CRT-01 import identity | Disposable valid password-protected PKCS#12 and matching test password; import, inspect validity/team/key pairing, relaunch. | Identity appears only after keychain pairing and validation; wrong password, unsupported algorithm, missing key/cert and expired cert fail without corrupting existing identities. | `KagiStoreKit/Tests/Certificates/CertificateArchiveImportTests.swift`, `KagiStoreKit/Tests/Certificates/PKCS12FallbackTests.swift`, `KagiStoreKit/Tests/Certificates/PasswordProtectedPKCS12ArchiveTests.swift`, `KagiStoreTests/CertificateTests/CertificateValidationTests.swift`, `KagiStoreTests/SigningTests/PKCS12ImportTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CRT-02 export/owner auth | Valid test identity, device owner auth set. Export with a unique password; verify archive in an approved local test process; delete test export securely. | Export is protected, user-confirmed and not logged. Authentication cancel and write failure do not claim export succeeded. | `KagiStoreKit/Tests/Certificates/PasswordProtectedPKCS12ArchiveTests.swift`; manual secure-storage check | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CRT-03 profile import/matching | Test profiles for matching and deliberately mismatched app/team/certificate/device; import and inspect details. | Profile authenticity, expiry, App ID prefix, entitlement and certificate membership are explicit; mismatch is rejected/diagnostic and never silently treated as signing authorization. | `KagiStoreKit/Tests/Provisioning/ProfileMatcherTests.swift`, `KagiStoreKit/Tests/Provisioning/ProvisioningProfileImportSafetyTests.swift`, `KagiStoreKit/Tests/Signing/BundleProfileAssignmentTests.swift`, `KagiStoreTests/ProvisioningTests/ExtensionProfileMatchingTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CRT-04 create/renew/revoke | Eligible test Developer team and registered test device. Create a development cert/profile; test renewal and explicit revocation if safely available. | Mutations require confirmed Apple API success and are read back; failures remain visible and no profile/cert is fabricated. Avoid revoking a shared/tester-critical credential. | `KagiStoreKit/Tests/Certificates/CertificateProfileLifecycleTests.swift`, `KagiStoreKit/Tests/Accounts/AppStoreConnectAPITests.swift`, `KagiStoreTests/UpdateTests/ProfileRefreshTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CRT-05 revocation/trust gate | Valid test identity and network; request OCSP diagnostics and signing eligibility. Test offline/unavailable and revoked fixture only where fixture is synthetic. | Only fresh, authenticated “good” evidence satisfies the existing gate; unknown/network error/revoked is not translated to good. | `KagiStoreKit/Tests/Certificates/OCSPRevocationStatusTests.swift`, `KagiStoreKit/Tests/Provisioning/AppleWWDRTrustPolicyTests.swift`, `KagiStoreKit/Tests/Provisioning/CMSObjectIdentifierTests.swift`, `KagiStoreKit/Tests/Provisioning/ProvisioningProfileImportSafetyTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Prerequisites:** valid developer-team access, cert+private key, matching provisioning profile and registered device for device installs. Never capture/export private key bytes, profile contents, passwords, tokens or full device identifiers.

## 6. Core signing engine

**Inventory / locations:** selection/orchestration/contracts/policy/eligibility: `KagiStoreKit/Sources/Signing/Orchestration/**`, `Contracts/**`, `KagiStoreKit/Sources/Signing/Preparation/SigningEligibility.swift`; core engine `KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift`; bundle preparation, Mach-O parsing, code-resource sealing, CMS, signature verification and output verification in `AppModification/**`, `Preparation/**`, `Verification/**`, `Diagnostics/**`. UI entry: `KagiStore/Features/Signing/SigningModeView.swift`, `KagiStore/Features/Library/SigningStudioPackageReviewView.swift`, `KagiStore/Features/Library/SigningPreparationSummaryView.swift`; state: `KagiStore/App/State/SigningStore.swift`, `KagiStore/App/State/AutomaticSigningCoordinator.swift`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| CORE-01 eligibility and preview | Valid test app, identity/profile, no auto-install. Open signing preparation and compare requested entitlements, identifiers, architecture and profile grants. | Preview explains exact blockers/warnings and does not alter package; ineligible identity/profile blocks start. | `KagiStoreKit/Tests/Signing/SigningTests.swift`, `KagiStoreTests/AppTests/SigningPreparationDiagnosticsTests.swift`, `KagiStoreTests/SigningTests/SigningIdentityAvailabilityTests.swift`, `KagiStoreTests/SigningTests/ProvisioningTests/ProfileSelectionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CORE-02 sign and verify | Use separate disposable fixture and authorized test identity/profile; select Core; sign to new output; run KagiStore signature verification and independent Apple `codesign`/device validation as available. | All eligible Mach-O images, resources, entitlements and CMS pass strict verification before success; output exists only after verification. No device install implied. | `KagiStoreTests/SigningTests/CoreSigningTests.swift`, `KagiStoreTests/SigningTests/CodeResourcesSealTests.swift`, `KagiStoreTests/SigningTests/VerificationSigningTests.swift`, `KagiStoreKit/Tests/Signing/CodeDirectoryCMSBindingTests.swift`, `KagiStoreKit/Tests/Signing/CodeResourcesVerifierTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| CORE-03 invalid evidence | Try expired/mismatched profile, not-yet-valid/revoked/OCSP unknown identity, malformed package, unsupported image, and cancellation before publish. | Signing is refused with a specific cause; no output is reported as signed and no security gate is weakened. | `KagiStoreTests/SigningTests/CoreSigningTests.swift`, `KagiStoreKit/Tests/Certificates/OCSPRevocationStatusTests.swift`, `KagiStoreTests/SigningTests/SigningIdentityAvailabilityTests.swift`, `KagiStoreTests/SigningTests/MachOParserSafetyTests.swift`, `KagiStoreKit/Tests/Jobs/JobCancellationTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

## 7. Standard signing engine

**Inventory / locations:** `KagiStoreKit/Sources/Signing/Engines/Standard/Signing/StandardSigner.swift` plus shared signing orchestration, bundle modification, injection, resource sealing and verification described in section 6. Select mode in Settings or Signing Mode. This inventory does not assert that a given cryptographic profile is accepted by Apple or a target device.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| STD-01 explicit Standard sign | Valid test fixture, authorized matching identity/profile, known entitlements; select Standard explicitly; sign to separate output and verify. | Backend selection is reported as Standard, never silently falls back; complete structure passes strict verifier or job fails. | `KagiStoreTests/SigningTests/StandardSigningTests.swift`, `KagiStoreKit/Tests/Signing/SignerSelectorTests.swift`, `KagiStoreTests/RegressionTests/SigningModePersistenceTests.swift`, `KagiStoreTests/SigningTests/VerificationSigningTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| STD-02 extension/nested targets | Fixture includes app extension and nested framework with matching authorized profiles/identities as needed. Sign and inspect each bundle ID, profile assignment, CodeResources and Mach-O signature. | Every nested executable is signed in correct order with matching bundle/profile; any missing or contradictory grant aborts before publishing a “signed” result. | `KagiStoreTests/ProvisioningTests/ExtensionProfileMatchingTests.swift`, `KagiStoreKit/Tests/Signing/BundleProfileAssignmentTests.swift`, `KagiStoreKit/Tests/Signing/BundleSigningSupportTests.swift`, `KagiStoreTests/SigningTests/CodeResourcesSealTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| STD-03 mutation invalidates signature | Start with signed fixture; modify supported app resource/entitlement or inject test dylib through UI; sign, then deliberately corrupt a disposable copy and verify. | Fresh output verifies; corrupted signature is rejected; no stale signature is reported valid. | `KagiStoreKit/Tests/IPA/PackageEditingTests.swift`, `KagiStoreTests/SigningTests/InjectionSigningTests.swift`, `KagiStoreKit/Tests/Signing/CodeDirectoryCMSBindingTests.swift`, `KagiStoreKit/Tests/Signing/CodeResourcesVerifierTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Prerequisites:** same identity/profile requirements as Core, plus all nested bundle authorization/material required by this fixture.

## 8. Native signing engine

**Inventory / locations:** `KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift` and its verification/support subfolders; native account authorization `KagiStoreKit/Sources/Accounts/AppleID/**`, certificate/profile lifecycle and shared sign/verify UI. Native signing is distinct from Standard and Core; a button result alone is not evidence of Apple-issued provisioning or installability.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| NAT-01 native authorization | Valid test Apple session, required Anisette source if requested, trusted device for 2FA. Start native flow; approve 2FA; cancel on a second run. | Flow advances only on server-authenticated response and explicit selected account; no synthetic profile/cert or success state. | `KagiStoreKit/Tests/Accounts/NativeAppleAccountAuthorizerTests.swift`, `KagiStoreKit/Tests/Accounts/NativeAppleAccountReadinessTests.swift`, `KagiStoreKit/Tests/Accounts/NativeAppleTwoFactorStateTests.swift`, `KagiStoreKit/Tests/OnDevice/AnisetteValidationTests.swift`, `KagiStoreKit/Tests/OnDevice/AnisetteGeneratorTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAT-02 native signing | Authorized disposable test bundle; run Native explicitly, export separate package, inspect newly issued certificate/profile, then verify signatures. | Server-returned identity/profile are associated with correct team/device and used in full bundle signing; all verification passes before success. Any service/auth failure blocks. | `KagiStoreTests/SigningTests/NativeSigningTests.swift`, `KagiStoreTests/SigningTests/NativeVerificationTests.swift`, `KagiStoreKit/Tests/Certificates/CertificateProfileLifecycleTests.swift`, `KagiStoreTests/SigningTests/SigningIdentityAvailabilityTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| NAT-03 session/relay limitation | Test only documented supported session behavior; inspect app status after network loss, expiration, or unavailable relay. | UI says unavailable/unknown and does not imply session refresh/revocation or remote auth not implemented/validated. | `KagiStoreKit/Tests/Accounts/RelayCredentialPolicyTests.swift`, `KagiStoreKit/Tests/Accounts/NativeAppleAccountReadinessTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**External blocker:** Apple account, Anisette/authentication services and Developer Portal contracts must be reachable and currently valid. Network protocol tests are not Apple acceptance tests. Record redacted request IDs only.

## 9. Device pairing and installation

**Inventory / locations:** Devices screen `KagiStore/Features/Devices/DevicesView.swift`; pairing `KagiStore/Features/Tools/PairingView.swift`; install `KagiStore/Features/Installation/InstallationView.swift`; installation queue in Library/Activity; `KagiStoreKit/Sources/Devices/{Communication,Pairing,Diagnostics}/**`, `OnDevice/{PairingFiles,SelfPairing,Tunnel,WirelessInstallation,Installation,DeviceRegistration}/**`, `Installation/InstallationService/**`, `KagiStore/App/State/PairingStore.swift`, `KagiStore/App/Environment/InstallDelivery.swift`. Transport and pairing trust are security boundaries.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| DEV-01 discover and pair | Dedicated test iPhone/iPad and host/peer as designed, same trusted network where needed; enable Developer Mode if required; invoke discovery and explicit pairing. Grant Local Network only if prompted. | Only selected device and explicit accepted pairing record become linked; cancellation, wrong device, stale record and network loss do not report paired. | `KagiStoreKit/Tests/Devices/DeviceDiscoveryTests.swift`, `KagiStoreKit/Tests/Devices/DeviceLinkTests.swift`, `KagiStoreKit/Tests/Devices/PairingRecordTests.swift`, `KagiStoreUITests/DevicesFlowUITests.swift`, `KagiStoreTests/AppTests/PairingStoreRecoveryTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DEV-02 pairing file import | Obtain a valid test pairing record through supported Apple workflow; import; test malformed, wrong-device, expired/incomplete record; revoke/delete only disposable test record. | Validation is bound to device identity and record completeness; invalid pair is blocked and no connection is inferred. Never display/export private pairing secrets. | `KagiStoreKit/Tests/Devices/PairingRecordTests.swift`, `KagiStoreKit/Sources/OnDevice/PairingFiles/Validation/PairingFileValidator.swift`, `KagiStoreTests/AppTests/PairingStoreRecoveryTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DEV-03 signed install | First pass STD/NAT/CORE signature verification, team/profile/device eligibility and compatibility; choose one authorized disposable package/device; install using the supported method. | Progress/receipt is based on real transport and device acknowledgement; install, replace/update, failure, cancellation and retry each have distinct outcomes. No unverified package is installed. | `KagiStoreKit/Tests/Installation/InstallTests.swift`, `KagiStoreTests/InstallationTests/InstallQueueCancellationTests.swift`, `KagiStoreTests/InstallationTests/InstalledAppReconciliationTests.swift`, `KagiStoreUITests/InstallationFlowUITests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DEV-04 update/rollback safety | Installed test app and separately verified newer package; update, then test incompatible package and interrupted update. | Target identity is checked before replacement; successful update is confirmed by device state; failed update preserves prior state where supported and says if rollback is unavailable. | `KagiStoreTests/InstallationTests/InstalledAppReconciliationTests.swift`, `KagiStoreTests/InstallationTests/ReleaseRulesTests.swift`, `KagiStoreTests/InstallationTests/ExportCollisionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DEV-05 install transport boundaries | Exercise only transport supported by the current build; capture stage-by-stage sanitized status and stop on pairing/TLS/protocol failure. | No fake transport success. Pairing, TLS trust, protocol validation, and device acknowledgement must all pass before install success. A blocker is recorded with stage and redacted diagnostics. | `KagiStoreTests/DeviceTests/LoopbackServingTests.swift`, `KagiStoreKit/Tests/Devices/LoopbackTunnelTests.swift`, `KagiStoreKit/Tests/OnDevice/HTTPByteRangeTests.swift`, `KagiStoreKit/Tests/Installation/InstallTests.swift`; manual protocol/TLS coverage remains required. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**Readiness:** actual paired transport and real install/update are **BLOCKED until successfully exercised on hardware**. Existing unit tests prove local policy/parsing only. Do not treat a paired record, OTA manifest generation, or local server startup as installation.

## 10. Downloads and background operations

**Inventory / locations:** queue UI `KagiStore/Features/Library/DownloadsView.swift`, store package download options, activity/clipboard `KagiStore/Features/Activity/ActivityView.swift`, `KagiStore/App/State/DownloadStore.swift`, `App/Clipboard/{ClipboardWatcher,ClipboardImportPrompt}.swift`; core `KagiStoreKit/Sources/Downloads/**`, `Jobs/**`, `SystemServices/BackgroundExecution/**`, `KagiStore/App/Environment/AppEnvironment.swift`. Toggles are in Settings. iOS background scheduling is best effort.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| DNL-01 foreground queue | Reachable test package; start, pause/resume if offered, cancel and retry; inspect Library and Activity. | Bytes/progress and checksum state are truthful; completed package passes configured verification; retry/cancel does not duplicate or publish partial data. | `KagiStoreKit/Tests/Downloads/DownloadManagerTests.swift`, `KagiStoreTests/DownloadTests/DownloadAdmissionTests.swift`, `KagiStoreTests/DownloadTests/BoundedTransferTests.swift`, `KagiStoreTests/DownloadTests/DownloadQueueTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DNL-02 integrity/cellular/size | Turn SHA verification on; use known checksum match/mismatch; toggle cellular and size limit; test over-limit and no network. | Mismatch/limit/cellular denial blocks with safe remediation; no unchecked or truncated file appears as ready. | `KagiStoreTests/DownloadTests/DownloadAdmissionTests.swift`, `KagiStoreTests/DownloadTests/BoundedTransferTests.swift`, `DownloadTests` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DNL-03 process death/recovery | Start a large controlled transfer; background/force-quit/relaunch, inspect resumed state and retry/cancel. | Recovery restores only verified checkpoint; interrupted work remains visibly incomplete until revalidated. | `KagiStoreKit/Tests/Downloads/DownloadManagerTests.swift`, `KagiStoreKit/Tests/Jobs/JobCheckpointStoreTests.swift`, `KagiStoreKit/Tests/Jobs/JobRetryAndRecoveryTests.swift`, `KagiStoreTests/DownloadTests/DownloadQueueTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DNL-04 clipboard/Share handoff | Enable clipboard option; copy a direct test IPA URL, foreground; accept once and reject another; test malformed URL. | One-time prompt only, no surprise download; accepted URL is validated/admitted through normal queue and errors are visible. | `KagiStoreKit/Sources/Files/Import/ClipboardIPAURLMatcher.swift` has no dedicated matcher suite identified; `KagiStoreTests/DownloadTests/DownloadAdmissionTests.swift`; `KagiStoreUITests/InstallationFlowUITests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DNL-05 background refresh | Set automatic refresh policy; background device/lock; later foreground and inspect source timestamps and queue. | Report only actual background work; iOS scheduling delay/skip is not presented as failure-free refresh. | `KagiStoreKit/Tests/Sources/SourceRefreshScheduleTests.swift`, `KagiStoreKit/Tests/SystemServices/BackgroundTaskBudgetTests.swift`, `KagiStoreTests/AppTests/AppLifecycleTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

## 11. IPA inspection, integrity and modification

**Inventory / locations:** `KagiStore/Features/Tools/IPAInspectionView.swift`, `KagiStore/Features/Tools/PackageGraphView.swift`, `KagiStoreKit/Sources/IPA/{Inspection,Archive,Preflight,Modification}/**`, `KagiStoreKit/Sources/Signing/Diagnostics/CodeSignatureInspection.swift`, `Provisioning/Profiles/**`, `KagiStoreKit/Sources/Tweaks/Injection/PackageInjector.swift`, `KagiStoreKit/Sources/Tweaks/Packages/DebArchive.swift`, and package-editor operations. Inspector shows metadata, architectures, entitlement/profile/signature diagnostics, nested bundles, dependency and package comparison observations, full archive validation/recovery, and architecture-specific output. These observations are not signing authorization.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| IPA-01 inspect valid/malformed | Open a valid test IPA and TIPA, then malformed ZIP, traversal path, duplicate/case-colliding entry, unsupported compression, oversized file and CRC-corrupt fixture. | Valid metadata and bounded integrity result are distinct; hostile/invalid cases block with an actionable finding; source is read-only. | `KagiStoreKit/Tests/IPA/ArchiveTests.swift`, `KagiStoreKit/Tests/IPA/ArchivePathTests.swift`, `KagiStoreKit/Tests/IPA/ArchiveBudgetTests.swift`, `KagiStoreKit/Tests/IPA/ArchiveEdgeTests.swift`, `KagiStoreKit/Tests/IPA/FileBackedArchiveTests.swift`, `KagiStoreKit/Tests/IPA/PackageOperationsTests.swift`, `KagiStoreTests/IPATests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| IPA-02 signature/profile diagnostics | Inspect fixtures with valid, absent, malformed and untrusted signature/profile; compare reported facts with independently known fixture. | Unknown stays unknown; profile membership does not imply trust; inspection does not authorize signing or installation. | `KagiStoreKit/Tests/Signing/CodeDirectoryCMSBindingTests.swift`, `KagiStoreKit/Tests/Signing/CodeResourcesVerifierTests.swift`, `KagiStoreKit/Tests/Provisioning/ProvisioningProfileImportSafetyTests.swift`, `KagiStoreKit/Tests/Signing/SigningTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| IPA-03 compare/dependency/compatibility | Inspect two known packages, compare; inspect nested bundle dependencies and device/OS metadata. | Comparison says static evidence only; incomplete manifest does not invent relationships/runtime compatibility. | `KagiStoreKit/Tests/IPA/AppCompatibilityPassportTests.swift`, `KagiStoreKit/Tests/IPA/BundleLayoutCompatibilityTests.swift`, `KagiStoreKit/Tests/IPA/PackageOperationsTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| IPA-04 tweak injection | Use a benign test dylib/deb and disposable app; review architecture, conflicts and dependency warnings, inject, sign separately, verify output. Try mismatch and malformed package. | Injection is staged and transactional; mismatch/conflict blocks; if output changes, stale seals do not survive and app must be signed/verified before install. | `KagiStoreKit/Tests/IPA/PackageEditingTests.swift` (PackageInjector and DebArchive cases), `KagiStoreKit/Tests/IPA/ArchiveEdgeTests.swift`, `KagiStoreTests/SigningTests/InjectionSigningTests.swift`, `KagiStoreTests/SigningTests/MachOFatSliceTests.swift`, `KagiStoreTests/TweakTests/TweakCompatibilityTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| IPA-05 architecture thinning | Same as LIB-06; do not run until new implementation compiles/tests. Include a fixture with symlink to confirm current bounded extractor blocks it explicitly. | Only verified separate output is shareable; source remains intact; changed package requires resigning. Any signature-trust or installation claim remains separate. | New `KagiStoreKit/Tests/IPA/IPAArchitectureThinnerTests.swift` **not run**; `KagiStoreKit/Tests/IPA/ArchiveEdgeTests.swift`, `KagiStoreKit/Tests/Signing/MachOContainerTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

## 12. Diagnostics, history and recovery

**Inventory / locations:** Activity screen `KagiStore/Features/Activity/ActivityView.swift`; privacy-safe device diagnostics `KagiStore/Features/Tools/DeviceDiagnosticsView.swift`, diagnostics and install explainer `KagiStore/Features/Tools/ToolsView.swift`, `KagiStoreKit/Sources/Installation/Diagnostics/**`, `Signing/Diagnostics/**`, `Devices/Diagnostics/**`, `Jobs/{Persistence,Recovery,Retry,Cancellation}/**`, `KagiStoreKit/Sources/IPA/Archive/DurableArchiveExtractionStore.swift`; UI state `KagiStore/App/Environment/AppEnvironment.swift` and stores. Logs are redacted by `KagiStoreKit/Sources/SystemServices/Logging/Redaction/LogRedactor.swift`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| DIA-01 activity history | Generate one successful and one failed download/sign/install attempt with fixtures; open Activity and inspect each. | Each activity is tied to real event/stage and has actionable sanitized error; absent external receipt remains unknown. | `KagiStoreKit/Tests/Signing/SigningHistoryTests.swift`, `KagiStoreKit/Tests/Jobs/JobQueueStoreTests.swift`, `KagiStoreKit/Tests/Jobs/JobRetryAndRecoveryTests.swift`, `KagiStoreTests/InstallationTests/InstallExplainerTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DIA-02 signing history | Sign a disposable package, restart, inspect history and report, then delete only test record if supported. | History persists according to settings and omits secrets; event is not mistaken for device installation. | `KagiStoreKit/Tests/Signing/SigningHistoryTests.swift`, `KagiStoreKit/Tests/Signing/SigningTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DIA-03 cancellation/recovery | Cancel a job at each exposed safe stage, force quit between checkpoints, relaunch and use recovery UI. | Cancellation is final or resumable as accurately labeled; no partial package marked complete; retries are idempotent. | `KagiStoreKit/Tests/Jobs/JobCancellationTests.swift`, `KagiStoreKit/Tests/Jobs/JobCheckpointStoreTests.swift`, `KagiStoreKit/Tests/Jobs/JobRetryAndRecoveryTests.swift`, `KagiStoreTests/InstallationTests/InstallQueueCancellationTests.swift`, `KagiStoreKit/Tests/IPA/DurableArchiveExtractionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| DIA-04 diagnostic export | Generate diagnostic snapshot; review it before sharing. Search for secrets/UDIDs/account identifiers; cancel share. | Export is privacy-safe, clearly scoped, optional; cancellation leaves source state unchanged and no credential appears. | `KagiStoreKit/Tests/Devices/DeviceDiagnosticsSnapshotTests.swift`, `KagiStoreTests/LogRedactionTests.swift`, `KagiStoreKit/Tests/SystemServices/LogRedactorTests.swift`, no dedicated diagnostic-export regression test identified | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

## 13. Automation, App Intents and advanced features

**Inventory / locations:** Automation screen `KagiStore/Features/Automation/AutomationView.swift`; App Intents `Extensions/AppIntents/{Downloads/DownloadAppIntent.swift,Installation/InstallQueueStatusIntent.swift,Refresh/RefreshSourcesIntent.swift,Signing/SignIPAIntent.swift}`; widgets `Extensions/Widgets/**`; share extension in section 3; on-device screen `KagiStore/Features/OnDevice/OnDeviceView.swift`; advanced Tools routes `KagiStore/Features/Tools/PairingView.swift`, `KagiStore/Features/Tools/JITView.swift`, `KagiStore/Features/Tools/LocationView.swift`, `KagiStore/Features/Tools/PackageGraphView.swift`, `KagiStore/Features/Files/FilesView.swift`, `KagiStore/Features/Containers/ContainersView.swift`, `KagiStore/Features/Games/GamesCatalogView.swift`, `KagiStore/Features/Tweaks/TweaksView.swift`, `KagiStore/Features/Updates/UpdatesView.swift`, `KagiStore/Features/ProfileHub/ProfileHubView.swift`; core `KagiStoreKit/Sources/{Automation,OnDevice,JIT,Containers,Devices/Location,Tweaks,Updates,Files}/**`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| ADV-01 App Intents | Invoke refresh sources, download app, signing, and install-queue status intents individually from Shortcuts/Siri. Test no data, permission, canceled and invalid input. | Intent output describes actual queue/result; signing intent does not imply install; installation intent does not bypass verification/confirmation. | `KagiStoreTests/AutomationTests/AutomationRuleTests.swift`, `Extensions/AppIntents/Downloads/DownloadAppIntent.swift`, `Extensions/AppIntents/Signing/SignIPAIntent.swift`, `Extensions/AppIntents/Refresh/RefreshSourcesIntent.swift`, `Extensions/AppIntents/Installation/InstallQueueStatusIntent.swift`; no full intent UI execution test identified. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-02 automation rules | Create/edit/disable a safe refresh rule, background/foreground and inspect history. | Rule schema persists; invalid schedule/action rejected; no hidden signing/install execution. | `KagiStoreTests/AutomationTests/AutomationRuleTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-03 widgets/live activity | Add Downloads, Refresh, and Library widgets; queue a test download; lock/unlock and update. | Widget/live activity displays only current shared state; stale/unavailable data is labeled; widget actions cannot bypass app authorization. | No widget/live-activity UI regression test identified. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-04 JIT and guest apps | Use a supported test device/app and known permitted JIT method; enable then stop; test unsupported state. | Only actual device/runtime response reports JIT enabled; unsupported/expired session fails safely. | `KagiStoreKit/Tests/Devices/DeviceRuntimeCapabilitiesTests.swift`, no dedicated JIT screen UI test identified | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-05 local GPX playback preview | Import a valid GPX fixture from Files; play, pause/stop, seek by elapsed playback, and try malformed/out-of-range GPX. No device pairing or location permission should be implied. | The route name, points, elapsed time and interpolation update locally. The UI clearly states it does **not** change this iPhone's GPS or inject coordinates into another app. Invalid GPX is rejected with an error. | `KagiStoreKit/Tests/Devices/GPXRouteTests.swift`; no UI test for the preview identified. | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-06 containers/files/tweaks/update | Create a disposable container, transfer/export test files, inspect tweak settings, check for update, cancel each destructive action. | Storage isolation, no path escape, explicit deletion confirmation, compatibility warnings and no automatic unverified install. | `KagiStoreTests/ContainerTests/ContainerBoundaryTests.swift`, `KagiStoreKit/Tests/Files/WorkspaceFileOperationsTests.swift`, `KagiStoreKit/Tests/Files/SafeDirectoryImporterTests.swift`, `KagiStoreTests/TweakTests/TweakCompatibilityTests.swift`, `KagiStoreTests/AppTests/UpdateAdvertisingTests.swift`, `KagiStoreTests/AppTests/UpdatePublicationTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| ADV-07 encrypted backup/restore | Populate disposable source/settings/test certificate state; create backup with a unique 12+ character passphrase; export to Files; restore with correct passphrase after changing a preference; repeat wrong passphrase, damaged file, cancel confirmation, and legacy plaintext warning. | AES-GCM envelope, passphrase not persisted, authenticated included profiles, explicit restore confirmation and scoped changes; wrong password/damage/cancel never mutates settings or identities. Never use real private keys or record passphrase. | `KagiStoreKit/Tests/Backup/BackupBundleTests.swift`, `KagiStoreTests/BackupTests/BackupEncryptionTests.swift`, `KagiStoreTests/PersistenceTests/StoragePersistenceTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

**External blockers:** Shortcuts/Siri availability, background task scheduling, JIT/device support, Apple local-network rules and OTA installation path are OS/device/service-dependent. Do not claim the feature works beyond observed device responses.

## 14. Settings and persistence

**Inventory / locations:** `KagiStore/Features/Settings/SettingsView.swift`, `KagiStore/Features/Settings/Home/SettingsHomeView.swift`, `KagiStore/Features/Settings/Appearance/AppearanceView.swift`, `KagiStore/Features/Settings/FeatureToggles/FeatureTogglesView.swift`, `KagiStore/Features/Settings/QuickActions/QuickActionsView.swift`, `KagiStore/Features/Settings/GitHub/GitHubSettingsView.swift`, `KagiStore/Features/Settings/About/AboutView.swift`; stores `KagiStore/App/State/{SettingsStore,AppearanceStore,SigningStore,PackageOptionsStore,SourceStore,DownloadStore,LibraryStore}.swift`; configuration/migrations in `KagiStoreKit/Sources/SystemServices/{Storage,Database,Migrations,Keychain}/**`, `KagiStoreKit/Sources/Shared/BrandingConfiguration.swift`.

| Case | Preconditions and actions | Expected success / failure | Regression tests | Run record: actual result / status / redacted evidence & sanitized logs |
|---|---|---|---|---|
| SET-01 settings persistence | Change theme, refresh policy, download/security toggles and signing engine; terminate/relaunch. | Values persist and affect only documented behavior; invalid config is reported and safe default applied. | `KagiStoreTests/PersistenceTests/SettingsPersistenceTests.swift`, `KagiStoreTests/AppearanceTests.swift`, `KagiStoreTests/RegressionTests/SigningModePersistenceTests.swift`, `KagiStoreKit/Tests/SystemServices/ConfigurationTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SET-02 reset scope | Create test source/library/cert entries, alter preferences, invoke reset, confirm. | Only documented preferences reset; source/library/certificate data is retained. Cancel does nothing. | `KagiStoreTests/PersistenceTests/SettingsPersistenceTests.swift`, `KagiStoreTests/PersistenceTests/StoragePersistenceTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SET-03 migrations/upgrade | Install prior supported test build with disposable state; upgrade current build and inspect data. | Migration is repeatable and crash-safe; prior data remains recoverable; errors surfaced without destructive fallback. | `KagiStoreKit/Tests/SystemServices/MigrationPlanTests.swift`, `KagiStoreKit/Tests/SystemServices/MigrationRunnerTests.swift`, `KagiStoreKit/Tests/SystemServices/SharedContractCompatibilityTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |
| SET-04 storage pressure | Fill test container near safe limits; import/download/edit; inspect cleanup warnings and cancellation. | App refuses unsafe writes or offers explicit cleanup; no silent user-data removal; temporary artifacts expire only per disclosed policy. | `KagiStoreKit/Tests/Files/TemporaryArtifactCleanerTests.swift`, `KagiStoreKit/Tests/SystemServices/AtomicFileWriterTests.swift`, `KagiStoreTests/PersistenceTests/StoragePersistenceTests.swift`, `KagiStoreKit/Tests/Files/ChunkedFileImportSessionTests.swift` | Actual: __________; Status: BLOCKED / NOT RUN; Evidence/logs: __________ |

## Complete KagiStoreKit service/source index

All Swift files under `KagiStoreKit/Sources/` are indexed by exact path. This is the implementation surface present in the audited checkout; it does not mean every implementation is remotely available, production-ready, or device-verified. Service files are tied to the relevant feature test plan section by subsystem. C support targets are configured in `KagiStoreKit/Package.swift` and their tests/build also remain unverified here.

| Exact source path | Test plan section(s) |
|---|---:|
| `KagiStoreKit/Sources/Accounts/AppleID/AppleAccountAuthorizer.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleGrandSlamProtocol.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDAuthenticationError.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDGrandSlamSRPExchange.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDServiceError.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDSessionVault.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDSignInProgress.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/AppleIDTwoFactorChallenge.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamNativeAppleAccountAuthorizer.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamResponseSummary.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamSRPCrypto.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/GrandSlamTokenEnvelope.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/NativeAppleAccountAuthorizer.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/AppleID/NativeAppleAccountReadiness.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/DeveloperPortal/AppStoreConnectAPI.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/DeveloperPortal/CertificateIssuer.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/DeveloperPortal/ProfileProvisioner.swift` | 4–5 |
| `KagiStoreKit/Sources/Accounts/Sessions/AccountSession.swift` | 4–5 |
| `KagiStoreKit/Sources/Automation/Rules/AutomationRule.swift` | 13 |
| `KagiStoreKit/Sources/Backup/Encryption/BackupEnvelope.swift` | 13 |
| `KagiStoreKit/Sources/Backup/Export/BackupBundle.swift` | 13 |
| `KagiStoreKit/Sources/Certificates/CertificateProfileLifecycle.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Identity/PKCS12FallbackReader.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Identity/PKCS12Identity.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Identity/PasswordProtectedPKCS12Archive.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Import/CertificateArchiveExtraction.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Import/CertificateArchivePasswordDiscovery.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Revocation/OCSPRevocation.swift` | 5 |
| `KagiStoreKit/Sources/Certificates/Validation/AppleCertificateChain.swift` | 5 |
| `KagiStoreKit/Sources/Containers/GuestApps/GuestAppManifest.swift` | 13 |
| `KagiStoreKit/Sources/Devices/Communication/DeviceDiscovery.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Communication/DeviceLink.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Communication/DeviceRuntimeCapabilities.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Communication/TunnelDeviceLink.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Diagnostics/DeviceDiagnosticsSnapshot.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Location/GPXRoute.swift` | 9, 13 |
| `KagiStoreKit/Sources/Devices/Pairing/PairingRecord.swift` | 9, 13 |
| `KagiStoreKit/Sources/Downloads/Admission/DownloadAdmission.swift` | 10 |
| `KagiStoreKit/Sources/Downloads/Queue/DownloadActivityAttributes.swift` | 10 |
| `KagiStoreKit/Sources/Downloads/Queue/DownloadManager.swift` | 10 |
| `KagiStoreKit/Sources/Downloads/Queue/PersistentDownloadQueue.swift` | 10 |
| `KagiStoreKit/Sources/Files/Diagnostics/HexFileDocument.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/ChunkedFileCopySegment.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/ChunkedFileImportSession.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/ClipboardIPAURLMatcher.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/SafeDirectoryImporter.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/SecurityScopedFileCopier.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Import/ShareStaging.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Transfer/TemporaryArtifactCleaner.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Workspace/WorkspaceFileOperations.swift` | 3, 13 |
| `KagiStoreKit/Sources/Files/Workspace/WorkspacePlistDocument.swift` | 3, 13 |
| `KagiStoreKit/Sources/IPA/Archive/ArchiveExtractionControl.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/ArchiveExtractionLimits.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/ArchivePathGuard.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/CRC32.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/DeflateDecoder.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/DeflateEncoder.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/DurableArchiveExtractionStore.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/FileBackedZipArchiveReader.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/ZipArchiveReader.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/ZipArchiveWriter.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Archive/ZstdDecoder.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/AppCompatibilityPassport.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/IPAInspectionReport.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/IPAInspector.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/IPAPackageIntegrityValidator.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/PackageConflictAnalyzer.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Inspection/PackageOperations.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Modification/IPAArchitectureThinner.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Modification/IPAPackageWorkspace.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Modification/PackageEditor.swift` | 3, 11 |
| `KagiStoreKit/Sources/IPA/Preflight/PreflightCheck.swift` | 3, 11 |
| `KagiStoreKit/Sources/Installation/Diagnostics/InstallFailureExplainer.swift` | 9 |
| `KagiStoreKit/Sources/Installation/InstallationService/InstallPipeline.swift` | 9 |
| `KagiStoreKit/Sources/Installation/InstallationService/InstallQueue.swift` | 9 |
| `KagiStoreKit/Sources/Installation/InstallationService/InstallTypes.swift` | 9 |
| `KagiStoreKit/Sources/JIT/Sessions/JITScriptRunner.swift` | 13 |
| `KagiStoreKit/Sources/Jobs/Cancellation/JobCancellationToken.swift` | 10, 12 |
| `KagiStoreKit/Sources/Jobs/Persistence/JobCheckpointStore.swift` | 10, 12 |
| `KagiStoreKit/Sources/Jobs/Queue/JobQueueStore.swift` | 10, 12 |
| `KagiStoreKit/Sources/Jobs/Queue/JobState.swift` | 10, 12 |
| `KagiStoreKit/Sources/Jobs/Recovery/JobRecoveryCoordinator.swift` | 10, 12 |
| `KagiStoreKit/Sources/Jobs/Retry/RetryPolicy.swift` | 10, 12 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteGenerator+Headers.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteGenerator+ServerManifest.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteGenerator+Utilities.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteGenerator.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteHeaderBundle.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteProvisioningRecord.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteRecordVault.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteServerModels.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteServerPool.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteServerURL.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/AnisetteSnapshotCache.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/ProvisionedAnisetteProvider.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Anisette/Validation/AnisetteValidator.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Bootstrap/BootstrapState.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Bootstrap/Initialization/BootstrapInitializer.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/DeviceRegistration/AppleRegisteredDeviceSelector.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/DeviceRegistration/Registration/DeviceRegistrar.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/GuestContainers/GuestContainerDescriptor.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Installation/AppInstallation/OnDeviceInstaller.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/LocalHTTPS/LocalInstallCA.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/LocalServer/Server/LocalServerController.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/PairingFiles/Validation/PairingFileValidator.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/SelfPairing/Pairing/SelfPairingCoordinator.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Signing/OnDeviceSigning/OnDeviceSigner.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/Tunnel/LoopbackTunnel.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/WirelessInstallation/HTTPByteRange.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/WirelessInstallation/InstallServer.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/OnDevice/WirelessInstallation/OTAManifest.swift` | 4, 9, 13 |
| `KagiStoreKit/Sources/Provisioning/Matching/ProfileMatcher.swift` | 5–8 |
| `KagiStoreKit/Sources/Provisioning/Profiles/CMS/AppleWWDRTrustPolicy.swift` | 5–8 |
| `KagiStoreKit/Sources/Provisioning/Profiles/CMS/ProfileCMSVerifier.swift` | 5–8 |
| `KagiStoreKit/Sources/Provisioning/Profiles/DeveloperCertificateAuthorizer.swift` | 5–8 |
| `KagiStoreKit/Sources/Provisioning/Profiles/ProvisioningProfile.swift` | 5–8 |
| `KagiStoreKit/Sources/Shared/BrandingConfiguration.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Errors/StoreError.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/AppSource.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/AppVersion.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/ExpectedPackageIdentity.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/LibraryEntry.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/SourceChangeSummary.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/StoreApp.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Models/StoreCollection.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Utilities/DER.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Utilities/ExpiryCalculator.swift` | 1, 14 |
| `KagiStoreKit/Sources/Shared/Utilities/VersionNumber.swift` | 1, 14 |
| `KagiStoreKit/Sources/Signing/AppModification/BundleModifier.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/CodeSigner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/EntitlementOverrides.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningCapabilities.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningConfiguration.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningPolicyStore.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningProgress.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningRequest.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Contracts/SigningResult.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/CodeSignatureInspection.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/EscapeScan/EscapeImage.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/EscapeScan/EscapeRule.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/EscapeScan/EscapeScanner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/PlistDiff.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/SigningHistoryRecord.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/SigningHistoryStore.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/SigningReport.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Diagnostics/SigningWarnings.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Engines/Native/Verification/CodeResourcesVerifier.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Engines/Native/Verification/SignatureVerifier.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Engines/Standard/Signing/StandardSigner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Hooking/Compatibility/HookCompatibilityCheck.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Injection/Dylibs/DylibInjector.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Orchestration/SignerSelector.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Orchestration/SigningBackendSelection.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Orchestration/SigningCompatibility.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Orchestration/SigningIdentityAvailability.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Orchestration/SigningRunFailure.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/BundleIdentifierPolicy.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/BundleSigningSupport.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/CMSSigner.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/CodeResourcesBuilder.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/CodeSignatureBuilder.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/EntitlementsPolicy.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/MachOFatImage.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/MachOImage.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Preparation/SigningEligibility.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Presets/SigningPreset.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Verification/EmbeddedEntitlements.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Verification/SigningOutput.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Signing/Verification/StructuralVerifier.swift` | 6–8, 11–12 |
| `KagiStoreKit/Sources/Sources/Parsing/AlternateSourceParser.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Parsing/SourceJSONDocumentSafety.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Parsing/SourceManifestParser.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Providers/GitHubRepository.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Providers/ReleaseFeedResolver.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Refresh/SourceClient.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Refresh/SourceRefreshSchedule.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Repository/SourceCatalogBuilder.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Repository/SourceCatalogSearchService.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Repository/SourceDiscovery.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Repository/SourceListCodec.swift` | 2 |
| `KagiStoreKit/Sources/Sources/Security/EncryptedSourceCodec.swift` | 2 |
| `KagiStoreKit/Sources/SystemServices/BackgroundExecution/BackgroundTaskBudget.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Cache/Memory/BoundedMemoryCache.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Database/Migrations/FileMigrationStorage.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Database/Migrations/MigrationRunner.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Database/Migrations/SchemaMigration.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/FileSystem/AtomicOperations/AtomicFileWriter.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Keychain/CertificateVaultKeys.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Keychain/CredentialVault.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Keychain/KeychainPrivateKeyStore.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Logging/Redaction/LogRedactor.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Logging/StoreLog.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Networking/HTTPClient.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Networking/HTTPRedirectRequestPolicy.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Networking/NovaDNSDynamicClient.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Networking/SSRFProtectedHTTPClient.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Security/SHA256.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/SystemServices/Storage/StoreConfiguration.swift` | cross-cutting / 14 |
| `KagiStoreKit/Sources/Tweaks/Injection/PackageInjector.swift` | 11, 13 |
| `KagiStoreKit/Sources/Tweaks/Packages/DebArchive.swift` | 11, 13 |
| `KagiStoreKit/Sources/Updates/ProfileRefresh/RefreshEngine.swift` | 2, 13 |
| `KagiStoreKit/Sources/Updates/ProfileRefresh/RefreshReadiness.swift` | 2, 13 |
| `KagiStoreKit/Sources/Updates/UpdateDiscovery.swift` | 2, 13 |

## Complete app feature/screen source index

Every Swift screen, feature component, and feature-specific state/query helper under `KagiStore/Features/` is listed below so the workflow inventory can be navigated without relying on a UI label guess. Section numbers point to the ordered manual cases above. The source index is not a claim that each view has a dedicated UI test or that every action is live-tested. Cross-cutting composition, navigation, state stores, and app lifecycle are listed in section 1 and the relevant service directories in each section.

| Exact source path | Test plan section |
|---|---:|
| `KagiStore/Features/Accounts/AccountsView.swift` | 4 |
| `KagiStore/Features/Accounts/AnisetteServerSheet.swift` | 4 |
| `KagiStore/Features/Accounts/AppStoreConnectAPIKeyView.swift` | 4 |
| `KagiStore/Features/Accounts/AppleIDSignInSheet.swift` | 4 |
| `KagiStore/Features/Accounts/AppleIDSignInStepper.swift` | 4 |
| `KagiStore/Features/Accounts/DeviceOwnerAuthentication.swift` | 4 |
| `KagiStore/Features/Activity/ActivityView.swift` | 12 |
| `KagiStore/Features/AppManagement/AppManagementStateResolver.swift` | 13 |
| `KagiStore/Features/AppManagement/StoreAppActionMenu.swift` | 13 |
| `KagiStore/Features/Automation/AutomationView.swift` | 13 |
| `KagiStore/Features/Backup/BackupView.swift` | 13 |
| `KagiStore/Features/Certificates/CertificatesImportToolbarMenu.swift` | 5 |
| `KagiStore/Features/Certificates/CertificatesView.swift` | 5 |
| `KagiStore/Features/Certificates/ExportedPKCS12Document.swift` | 5 |
| `KagiStore/Features/Certificates/ImportCertificateSheet+FileSelection.swift` | 5 |
| `KagiStore/Features/Certificates/ImportCertificateSheet+Persistence.swift` | 5 |
| `KagiStore/Features/Certificates/ImportCertificateSheet.swift` | 5 |
| `KagiStore/Features/Containers/ContainersView.swift` | 13 |
| `KagiStore/Features/Devices/DevicesView.swift` | 9 |
| `KagiStore/Features/Files/FilesView.swift` | 13 |
| `KagiStore/Features/Games/GamesCatalogView.swift` | 2 |
| `KagiStore/Features/Import/ImportView.swift` | 3 |
| `KagiStore/Features/Installation/InstallationView.swift` | 9 |
| `KagiStore/Features/JIT/JITToolsView.swift` | 13 |
| `KagiStore/Features/Library/CompatibilityPassportSection.swift` | 3 |
| `KagiStore/Features/Library/Components/DurableExtractionSessionsSection.swift` | 3 |
| `KagiStore/Features/Library/Components/LibraryImportController.swift` | 3 |
| `KagiStore/Features/Library/Components/LibraryImportProgressRow.swift` | 3 |
| `KagiStore/Features/Library/DownloadsView.swift` | 3, 10 |
| `KagiStore/Features/Library/LibraryListQueryService.swift` | 3 |
| `KagiStore/Features/Library/LibraryManagementView.swift` | 3, 10 |
| `KagiStore/Features/Library/LibraryView.swift` | 3, 10 |
| `KagiStore/Features/Library/SigningPreparationSummaryView.swift` | 3 |
| `KagiStore/Features/Library/SigningStudioPackageReviewView.swift` | 3 |
| `KagiStore/Features/OnDevice/OnDeviceView.swift` | 13 |
| `KagiStore/Features/ProfileHub/ProfileHubView.swift` | 1 |
| `KagiStore/Features/Search/Activity/ActivityRowResolver.swift` | 2 |
| `KagiStore/Features/Search/Filters/SearchFiltersView.swift` | 2 |
| `KagiStore/Features/Search/RecentSearches/RecentSearchesStore.swift` | 2 |
| `KagiStore/Features/Search/Results/SearchResultsView.swift` | 2 |
| `KagiStore/Features/Search/Scopes/All/AllScopeQuery.swift` | 2 |
| `KagiStore/Features/Search/Scopes/Apps/AppsScopeQuery.swift` | 2 |
| `KagiStore/Features/Search/Scopes/Certificates/CertificatesScopeQuery.swift` | 2 |
| `KagiStore/Features/Search/Scopes/Library/LibraryScopeQuery.swift` | 2 |
| `KagiStore/Features/Search/Scopes/Sources/SourcesScopeQuery.swift` | 2 |
| `KagiStore/Features/Search/SearchBar/SearchBarView.swift` | 2 |
| `KagiStore/Features/Search/SearchQueryService.swift` | 2 |
| `KagiStore/Features/Search/SearchView.swift` | 2 |
| `KagiStore/Features/Search/Suggestions/SearchSuggestionsView.swift` | 2 |
| `KagiStore/Features/Settings/About/AboutView.swift` | 14 |
| `KagiStore/Features/Settings/Appearance/AppearanceView.swift` | 14 |
| `KagiStore/Features/Settings/FeatureToggles/FeatureTogglesView.swift` | 14 |
| `KagiStore/Features/Settings/GitHub/GitHubSettingsView.swift` | 14 |
| `KagiStore/Features/Settings/Home/SettingsHomeView.swift` | 14 |
| `KagiStore/Features/Settings/QuickActions/QuickActionsView.swift` | 14 |
| `KagiStore/Features/Settings/SettingsView.swift` | 14 |
| `KagiStore/Features/Signing/BatchSigningReviewView.swift` | 6–8 |
| `KagiStore/Features/Signing/SigningModeView.swift` | 6–8 |
| `KagiStore/Features/Store/AppDetails/AppDetailsView.swift` | 2 |
| `KagiStore/Features/Store/Apps/AppsCatalogView.swift` | 2 |
| `KagiStore/Features/Store/Categories/CategoriesView.swift` | 2 |
| `KagiStore/Features/Store/Charts/ChartsView.swift` | 2 |
| `KagiStore/Features/Store/Collections/CollectionsView.swift` | 2 |
| `KagiStore/Features/Store/Featured/FeaturedView.swift` | 2 |
| `KagiStore/Features/Store/GitHubInstallSheet.swift` | 2 |
| `KagiStore/Features/Store/PackageOptionsSheet.swift` | 2 |
| `KagiStore/Features/Store/Sources/SourceDiscoveryView.swift` | 2 |
| `KagiStore/Features/Store/Sources/SourceEditorSheet.swift` | 2 |
| `KagiStore/Features/Store/Sources/SourceNewsView.swift` | 2 |
| `KagiStore/Features/Store/Sources/SourcesView.swift` | 2 |
| `KagiStore/Features/Store/Today/StoreComponents.swift` | 2 |
| `KagiStore/Features/Store/Today/TodayView.swift` | 2 |
| `KagiStore/Features/Tools/DeviceDiagnosticsView.swift` | 12 |
| `KagiStore/Features/Tools/IPAInspectionView.swift` | 11 |
| `KagiStore/Features/Tools/JITView.swift` | 13 |
| `KagiStore/Features/Tools/LocationView.swift` | 13 |
| `KagiStore/Features/Tools/PackageGraphView.swift` | 11 |
| `KagiStore/Features/Tools/PairingView.swift` | 9 |
| `KagiStore/Features/Tools/ToolsView.swift` | 13 |
| `KagiStore/Features/Tweaks/TweaksView.swift` | 13 |
| `KagiStore/Features/Updates/UpdatesView.swift` | 13 |

## Known gaps and readiness gates

1. **No local Apple build/test capability:** no Xcode/Swift toolchain or device is present in this environment. Simulator build, all XCTest/UI tests, signing/verification, iOS 17 compatibility and physical iPhone behavior remain unverified.
2. **Pending staged IPA thinner:** `KagiStoreKit/Sources/IPA/Modification/IPAArchitectureThinner.swift`, its four-test file, `KagiStore/Features/Tools/IPAInspectionView.swift`, and `NOTICE` were already staged before this readiness request. They are in scope only as IPA Inspector validation, but have not compiled or run. Do not commit/ship them until a macOS/Xcode run passes format, lint, Swift tests and device build. Their package extractor intentionally rejects symbolic links; test representative real IPAs and document that result.
3. **Real Apple services:** Apple ID/2FA, native session/Anisette service, App Store Connect mutations, OCSP, certificates and profiles require authorized test accounts, online Apple services and revocable test assets. Unit tests do not validate live service contracts. UI-described session refresh/revocation behavior is known unavailable pending authenticated-contract validation.
4. **Real device install:** pairing, TLS/protocol, OTA/tunnel transport and device acknowledgement must be validated separately on actual devices. A profile, pairing record, local server, generated manifest, signed IPA or unit test is not an install receipt. Preserve the known transport/authentication/TLS/protocol blocker as a blocker; it must not be represented as success.
5. **Generated branding/header drift fixed:** `scripts/rebrand.sh --check` initially failed. Running the repository generator refreshed its outputs and corrected the first-party copyright header on the two new IPA-thinning Swift files. `scripts/rebrand.sh --check` now passes. This does not validate Swift compilation or app runtime. No security gate was weakened.
6. **Location test feature is local-only:** the prior Settings `NSAppleMusicUsageDescription` claimed location simulation use but no Apple Music or Core Location authorization API exists in the app; the actual route player only interpolates points for its own UI. Removed the misleading privacy key and changed `KagiStore/Features/Tools/ToolsView.swift`, `KagiStore/Features/Tools/LocationView.swift`, and `KagiStoreKit/Sources/Devices/Location/GPXRoute.swift` to state the real local-preview boundary. No remote/device GPS feature was added. Verify the permission prompt is absent and the copy is accurate on device.
7. **Fail-fast UIKit decoder path removed:** `KagiStore/DesignSystem/Components/AppIconView.swift` previously trapped in `init(coder:)`. It now runs the same placeholder/accessibility initialization as the programmatic constructor. AppIconView is currently created programmatically, so this was defensive crash hardening; build/UI validation is still required.
8. **CI evidence:** this audit did not download or reinterpret inaccessible CI log archives as local test results. A CI result is useful only when its tested SHA matches the fetched branch and its full failure/success summary is reviewed.

## Test suite index (repository regression coverage, not pass claims)

- Package: `KagiStoreKit/Tests/` grouped under Accounts, Backup, Certificates, Devices, Downloads, Files, IPA, Installation, Jobs, OnDevice, Provisioning, Shared, Signing, Sources, and SystemServices.
- App: `KagiStoreTests/` grouped under App, Account, Backup, Certificate, Container, Device, Download, Installation, JIT, Job, Persistence, Provisioning, Regression, Security, Signing, Source, Tweak, and Update.
- UI: `KagiStoreUITests/` includes Smoke, Store, Library, Search, Settings, Certificates, Devices, Installation, OnDevice, Files, Tools, and Signing Mode flows.
- CI configuration: `.github/workflows/ci.yml`; project targets/scheme and iOS 17 minimum: `project.yml`; package/toolchain: `KagiStoreKit/Package.swift`, `scripts/check_swift_toolchain.sh`.
