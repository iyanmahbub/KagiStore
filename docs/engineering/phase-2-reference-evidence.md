# Phase 2 — Apple account, certificate and provisioning implementation evidence

This note records the reference-source findings used to close the implementation gaps in Phase 2. It is an implementation/provenance record, not a claim that Apple live-service or physical-device validation has passed.

## Reference sources and license handling

| Source | Pinned source evidence | License decision |
|---|---|---|
| [BariStore](https://github.com/barismd/BariStore) | [portal.py](https://github.com/barismd/BariStore/blob/bf7b6927c7c7176c451f293697ff6217529001f7/baristore/apple/portal.py) | MIT. Used as an independently inspected protocol reference; no source code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller) | [certificates.rs](https://github.com/FrizzleM/SideInstaller/blob/09b3713133b558b4967271dc4ab06cdfcc4f61aa/rust-core/vendor/isideload/src/dev/certificates.rs), [teams.rs](https://github.com/FrizzleM/SideInstaller/blob/1a4cb6676ebd5fccd317e9c742ca7ce7eeac55f7/rust-core/vendor/isideload/src/dev/teams.rs), [Anisette serial findings](https://github.com/FrizzleM/SideInstaller/blob/2e5aefc6d7ce7ea011fad3f5c327258128e3bd1d/rust-core/vendor/isideload/README.md) | Custom license restricts commercial use without written permission. No source code copied or adapted; only protocol/workflow facts were independently implemented. |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | [certificates.rs](https://github.com/mirazbakis/AltLoad/blob/bfdcd9ecac9d70cd987ec28cadad564ba390836f/core/vendor/isideload/src/dev/certificates.rs), [slots.rs](https://github.com/mirazbakis/AltLoad/blob/b37b41f30808829ab1ac3f96655a2f96dad5dc55/core/src/install/slots.rs), [teams.rs](https://github.com/mirazbakis/AltLoad/blob/4c1477479dc5f07eee1b2890590bf7ed41d00792/core/vendor/isideload/src/dev/teams.rs) | Source-available, non-commercial; code reuse is restricted for substantially similar apps. No code copied. Protocols, file formats and ideas were implemented independently. |

## Findings applied to KagiStore

1. **Apple Developer Portal team discovery.** The reference implementations show the account-level `listTeams` action. KagiStore now calls the unscoped `QH65B2/listTeams.action` route and presents returned teams for selection. Membership is classified as Free/Paid using the inspected AltSign-compatible rule: Company/Organization and In-House are Paid; one Free membership or an Individual team with no membership entries is Free. Other incomplete team types remain **Unknown**.
2. **Development certificate issuance.** BariStore and the isideload implementations identify the `submitDevelopmentCSR` action and its `teamId`, PEM `csrContent`, `machineName` and `machineId` fields, followed by `listAllDevelopmentCerts` and the returned certificate content. KagiStore now submits once and polls the read-only inventory; it never resubmits a CSR merely because the certificate is not yet listed.
3. **RSA CSR compatibility.** AltLoad's certificate request path uses RSA/SHA-256. KagiStore's generated request has therefore been changed to a device-only RSA-2048 Keychain key. The PKCS#10 encoder now builds RSA SubjectPublicKeyInfo, proper X.501 Name RDN sequences, the context-specific empty attributes field, and a DER BIT STRING signature.
4. **Key binding and persistence.** The returned certificate is accepted only when its public key matches the generated Keychain private key and its team matches the selected team. The private key is not serialized into app storage. Certificate DER, chain and opaque Keychain tag are persisted for restore.
5. **Anisette identity.** KagiStore now supplies a stable non-zero serial header to both v3 and legacy Anisette request paths, with regression coverage.
6. **PEM handling.** CSR export now uses the PEM envelope expected by the portal; the automated submission uses the same encoder. A final source review also corrected the envelope delimiters to contain actual LF line endings (rather than literal backslash-n characters); the regression assertion now checks the actual PEM framing.

## KagiStore implementation locations

- `KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift`
  - Account-level team discovery.
  - Authenticated `submitDevelopmentCSR` and `listAllDevelopmentCerts` flow.
  - Existing portal session expiry, quota and transport error handling.
- `KagiStoreKit/Sources/Accounts/DeveloperPortal/CertificateIssuer.swift`
  - RSA-2048 device-only key creation, PKCS#10 DER/PEM encoding and key/certificate match.
- `KagiStoreKit/Sources/SystemServices/Keychain/KeychainPrivateKeyStore.swift`
  - Generated RSA Keychain lookup and cleanup.
- `KagiStoreKit/Sources/Certificates/Identity/PKCS12Identity.swift`
  - Issued-certificate identity creation and restore.
- `KagiStore/App/State/SigningStore.swift`
  - Team discovery, automatic issuance, certificate persistence and recovery.
- `KagiStore/Features/Accounts/AccountsView.swift`
  - Team discovery and Free/Paid/Unknown display.
- `KagiStore/Features/Certificates/CertificatesView.swift`
  - Automatic issuance action and manual PEM export/import fallback.

## Final Phase 2 completion work

- Added an explicit **Register App ID** action to the Certificates screen. It uses the active native Apple session and its selected team, validates the reverse-DNS identifier, checks the portal inventory first to avoid duplicate registration, and then refreshes Apple's authoritative App ID inventory.
- The Certificates screen now lists the registered App IDs returned by Apple. The existing **Download profile** action continues to create/reuse the App ID and accepts the returned provisioning profile only after CMS signature, team, expiry and bundle-identifier checks.
- Fixed a duplicate switch pattern in the certificate-submission error handler that would otherwise prevent the Swift source from compiling. Ambiguous transport/malformed outcomes still preserve the submitted state to prevent duplicate CSR requests; explicit portal refusals reset it for a safe retry.
- Account-scoped team selection, multiple native Apple sessions, per-app signing account preferences, two-factor challenge expiry/cancellation and local session removal remain separate from relay-account credentials.
- Portal inventory parsing now fails closed when the expected App ID/device arrays are absent instead of treating a malformed response as an empty team. Existing App ID identifiers are matched case-insensitively to avoid duplicate registration when Apple returns different casing. Regression tests cover malformed inventory and case-insensitive reuse; the team-list test fixtures now use valid ten-character Team IDs.
- Added an account-scoped **Register device with Apple** workflow in Accounts. It validates and normalizes the UDID, reads the team's existing device inventory before writing, treats an existing UDID as an idempotent result, and refreshes App ID/device inventory after registration. The UI exposes registered device names and UDIDs and does not invent a UDID; the user must provide a real device identifier.
- Provisioning-profile response handling accepts both XML-plist `Data` and base64-string encodings, enforces the existing profile-size ceiling, and rejects empty or malformed payloads before CMS parsing. App ID and device inventory rows are also validated strictly; malformed rows fail closed instead of being silently dropped and misrepresenting quota or device state. Regression tests cover both profile encodings and malformed inventory rows.
- Routed account-level team discovery and certificate submit/inventory resolution through the shared Anisette regeneration and expired-session policy. The 2FA verifier now executes the challenge context retained by the authorizer rather than trusting a caller-supplied challenge payload with the same identifier.

## Tests added or updated

- `CertificateIssuerTests`: RSA SubjectPublicKeyInfo, PKCS#10 subject/attributes, BIT STRING signature, PEM envelope and RSA-2048 device-only Keychain key.
- `AppleDeveloperPortalSessionTests`: account-level team-list route/membership classification and CSR submit plus read-only certificate inventory polling.
- `AppleDeveloperPortalSessionTests`: device registration reads inventory before writing, normalizes hyphenated UDIDs, and treats an already registered UDID idempotently; malformed App ID inventory and case-insensitive App ID reuse are also covered.
- `AnisetteGeneratorTests`: stable serial header in v3 and legacy output.
- `SigningStoreAvailabilityTests`: native-issued certificate metadata encoding and legacy identity-index decoding.

These tests are authored but have not been executed in this environment. Xcode, XCTest, a live Apple test account, and a physical device are not available here.

## Remaining external validation boundaries

- The QH65B2 actions are private Apple Developer Portal interfaces, not a public Apple API contract. Multiple independent reference implementations agree on the action names and payload shape, but KagiStore's live response parsing and Apple acceptance still require a real account test.
- Apple may refuse certificate issuance because of account membership, existing certificate quota, policy or a changed portal contract. KagiStore reports the portal refusal and does not fabricate a certificate.
- If the portal accepts the CSR but does not expose the matching certificate in inventory within the bounded polling window, the request remains pending and can be retried without submitting another CSR.
- Expired GrandSlam credentials still require interactive Apple sign-in; a saved expired session cannot be silently revived.
- Remote Apple Account session revocation is not implemented. Local removal from KagiStore is not represented as remote revocation.
- Free-team classification remains Unknown when Apple omits membership evidence. A team can be selected and portal-checked, but no Free/Paid claim is made from missing fields.


## Expanded audit — all 14 user-specified repositories

The following repositories were checked against their current default-branch trees on 2026-12-30. The tree SHA pins the inspected file inventory; individual source files are linked below. This was a Phase 2-focused audit, not a claim that every file in each repository was reviewed line by line.

| Repository | Inspected tree SHA | License observed | Phase 2 evidence and disposition |
|---|---|---|---|
| [BariStore](https://github.com/barismd/BariStore) | 068828d45fb95052b9afba6e83bc3da55b6a2e5e | MIT | baristore/accounts.py, baristore/apple/anisette.py: account-scoped session/team/Anisette identity isolation, endpoint ordering and identity continuity. Workflow reference only; no code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller) | 2a805e1c0082d5e759e549acdfb5a8d9def2cd5c | Custom, non-commercial | AccountStore.swift, DeveloperPortal.swift, rust-core/vendor/isideload/src/auth/grandslam.rs, and the dev/{teams,certificates,app_ids,app_groups,devices}.rs modules: multi-account storage, GrandSlam/2FA, QH65B2 portal operations, App ID deletion, certificate inventory/revocation, profile download and device registration. No code copied or adapted. |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | 62a0a5f483a3405fbedbd679057c44ecc85ec859 | Custom source-available, non-commercial; substantially similar app reuse restricted | AppleIDStore.swift, TeamSettings.swift, Rust GrandSlam/2FA, Anisette v3, certificate and team modules: account recovery, per-account team selection, session cleanup and portal flows. Ideas/protocol behavior only. |
| [iLoaderX](https://github.com/iamgasgass/iLoaderX) | 37b6bf720ff2facd875ed1e162f078c781339dc9 | SideInstaller custom license | AccountStore.swift, SigningTeams.swift, AnisetteClient.swift, Rust GrandSlam/certificate/team modules: account handoff, per-account team choice, Mac ADI and portal tooling. No code copied. |
| [RyukSign](https://github.com/faroukbmiled/RyukSign) | ab42e0b7d726de95a8e51cd0926a1fc25a399aa9 | GPL-3.0 | Certificate import/inspection, identity storage and signing-certificate metadata. No separate native Apple-ID portal implementation was identified in the inspected account/certificate path. |
| [Ksign](https://github.com/Nyasami/Ksign) | c14dedc0c9dadb669021cce83435b14f781b8412 | GPL-3.0 | Certificate import, PKCS#12 handling, profile pairing and certificate inspection. Used as a certificate-only workflow comparison. |
| [Feather](https://github.com/claration/feather) | dcd33d8483120d6c59cf20add4993e9920c39226 | GPL-3.0 | Baseline certificate/profile import and certificate metadata paths. No native Apple-ID Developer Portal workflow in the inspected tree. |
| [KorSign](https://github.com/korboybeats/KorSign) | f20892f43177476ef769b2ac76fc038f87d963ec | GPL-3.0 | Certificate selection, import/export and identity storage improvements over the Feather/RyukSign family. No separate native Apple-ID portal workflow identified. |
| [Odysseus](https://github.com/mirazbakis/Odysseus) | 6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd | GPL-3.0; vendored SideSign parts AGPL-3.0 | SideSign Authentication, Teams, Certificates, Devices, AppIDs, AppGroups and Profiles: second independent portal implementation, including App ID CRUD, group assignment and profile CRUD. No code copied. |
| [SignOs](https://github.com/ihateios/SignOs) | a424b3542590ebab0ec46f6bfaf458556f2b11cb | GPL-3.0 | Certificate management and revocation-oriented UI/health workflows; primarily a Feather-derived signing product, not a distinct Apple-ID portal implementation in the inspected paths. |
| [Quill](https://github.com/NuzProjects/Quill) | 7bb3257c0c241fe45172be82fcc3d92c46e10cc8 | GPL-3.0 | AppleIDAccount.swift, AppleIDAnisette.swift, AppleIDGrandSlam.swift, AppleIDDeveloperServices.swift: independent GrandSlam, Anisette v3, account-scoped credentials, and Developer Services implementation. No code copied. |
| [NexStore](https://github.com/NexSideloading/NexStore) | d4c7fc15cf187de1f0704ed6d23b36236e614a16 | GPL-3.0 | Certificate import and OCSP status paths; README describes Apple-ID signing as planned rather than implemented. No portal code copied. |
| [DefianceSign](https://github.com/Ventspew/DefianceSign) | f56aae30baab1cf32e8d78e29446af5212aa9668 | GPL-3.0 | Certificate-only import path, Keychain password handling and profile guidance; no native Apple-ID portal flow in the inspected tree. |
| [SayoSign](https://github.com/Asuka4scape-team/SayoSign) | 69fb936b56992dc6d287c0fce56408de76374344 | GPL-3.0 | app/Sources/AppleID.swift and AppleIDViews.swift: independent GrandSlam/SRP, trusted-device/SMS 2FA, Anisette v3 client-info matching, Mac-based endpoint selection and certificate OCSP checks. No code copied. |

### Cross-source conclusions applied

- **Account isolation:** BariStore, SideInstaller, AltLoad, iLoaderX and Quill all demonstrate that sessions, team choices and Anisette identities must remain scoped to the Apple Account. KagiStore already keeps native Apple sessions separate from relay sessions, stores team selection per account, and preserves per-app signing-account selection. This review found no basis to replace that architecture.
- **Anisette compatibility:** the current source set independently documents the need to keep Anisette client-info and user-agent aligned with the identity provider, preserve identity continuity per endpoint/ADI family, and distinguish a failed server from an Apple authentication refusal. KagiStore already has endpoint-scoped identity records, persistent endpoint health and strict signed-catalog verification. The production catalog remains disabled until a real public key is independently verified and pinned; no key or community endpoint was invented.
- **GrandSlam and 2FA:** SideInstaller, AltLoad, Quill and SayoSign corroborate the staged SRP authentication and trusted-device/SMS verification workflow. KagiStore already implements native GrandSlam, challenge-bound 2FA state and Keychain-backed native sessions. Expired GrandSlam sessions still require interactive sign-in.
- **Portal inventory and writes:** SideInstaller's QH65B2 deleteAppId action confirms the missing App ID deletion operation. KagiStore now implements it with a destructive confirmation, validates the selected App ID against the latest portal inventory, binds the write to the selected team/session, and refreshes Apple's App ID/device inventory after success.
- **Certificate lifecycle:** the references distinguish certificate inventory and server-side revocation from local certificate removal and OCSP status. KagiStore initially implemented native development-certificate inventory and serial-number revocation. A later extension adds a separate App Store Connect JSON:API flow for Apple Distribution CSR issuance, remote inventory and revocation; local identity removal remains separate from remote revocation.
- **Scope guard at the original audit point:** App Groups and full App Store Connect profile CRUD were broader than the locked Phase 2 minimum. The follow-up extension below implements App Group management through the authenticated native Developer Portal and profile lifecycle through the documented App Store Connect API. Unsupported or unverified Apple operations remain fail-closed.

## App ID deletion implementation added after the expanded audit

SideInstaller's delete_app_id implementation confirms the QH65B2 action name and payload (teamId, appIdId). KagiStore independently implements the equivalent operation:

- AppleDeveloperPortalClient.deleteAppID validates the team and selected App ID, then calls deleteAppId.action.
- SigningStore.deletePortalAppID requires the currently selected team and a matching entry in the latest remote inventory; after deletion it re-reads App IDs and devices.
- Certificates UI presents an explicit destructive confirmation and warns that dependent provisioning profiles may stop working.
- Regression coverage asserts the exact action route and team/App ID identifiers in the XML-plist request.

Commits: d5656b2 (portal operation), ebb1aba (store workflow), 5610b60 (confirmed UI), 7ab9b40 / 5df5a58 (request test and async assertion correction).

This operation is source-reviewed and committed, but its live Apple acceptance and the XCTest remain unverified.

## Remote development-certificate inventory and revocation

The expanded source audit identified certificate inventory and server-side revocation as separate lifecycle operations in SideInstaller and SideSign. KagiStore now:

- Reads the selected team's development-certificate inventory through the same QH65B2 listAllDevelopmentCerts action already used for CSR resolution.
- Parses only public metadata (certificate ID, serial number, name, status, platform and expiry). It never downloads or stores a private key from the portal.
- Rejects certificate rows that have neither a stable certificate ID nor a serial number, so the UI cannot present an unaddressable record as actionable.
- Displays the remote inventory separately from locally imported signing identities and local OCSP status.
- Requires explicit confirmation before server-side revocation and sends the serial number when available, matching the inspected QH65B2 contract. After success it refreshes the remote inventory.
- Keeps local identity removal and Apple-side revocation as separate actions.

Commits: 7693087 (typed inventory), 74361cc (store inventory refresh), b5e6c10 / ea60088 / 0d3efe8 (revocation refresh and serial-number contract), 713f021 (UI), ca59ae4 (regression tests).

The new XCTest cases are authored but not executed. Live Apple portal acceptance remains unverified. Distribution certificate issuance/inventory is not included in this development-certificate workflow.

## Phase 2 follow-up: App Groups, complete profile lifecycle and distribution certificates

The follow-up implementation used the inspected repositories as behavioural evidence only. No third-party source code, UI, or dependency was copied or adapted.

### Source evidence used

- **SideInstaller** tree \`2a805e1c0082d5e759e549acdfb5a8d9def2cd5c\`:
  - \`rust-core/src/portal.rs\`: \`listApplicationGroups\`, \`addApplicationGroup\`, \`updateApplicationGroup\`, \`deleteApplicationGroup\`, and \`assignApplicationGroupToAppId\` request contracts; profile inventory/download/delete flows.
  - \`ios-app/DeveloperPortal.swift\` and \`DeveloperPortalView.swift\`: account-scoped portal inventory, explicit CRUD actions and destructive confirmation patterns.
- **AltLoad** tree \`62a0a5f483a3405fbedbd679057c44ecc85ec859\`:
  - \`core/vendor/isideload/src/dev/app_groups.rs\`: list/create/assign App Group lifecycle and team scoping.
  - \`core/src/install/account.rs\`: App Group create/delete operations and profile download behaviour.
- **BariStore** tree \`068828d45fb95052b9afba6e83bc3da55b6a2e5e\`:
  - \`baristore/enterprise.py\`: wildcard profile and App ID coverage behaviour.
- **Apple's documented App Store Connect API** is the contract for JSON:API profile and certificate operations:
  - [Provisioning profiles](https://developer.apple.com/documentation/appstoreconnectapi/profiles)
  - [Certificates](https://developer.apple.com/documentation/appstoreconnectapi/certificates)
  - [Bundle IDs](https://developer.apple.com/documentation/appstoreconnectapi/bundle-ids)
  - [App Store Connect API overview](https://developer.apple.com/documentation/appstoreconnectapi)

SideInstaller carries a custom non-commercial license and AltLoad's vendored iSideload code is GPL-licensed. Those implementations were not copied. The QH65B2 request contracts were independently implemented in KagiStore's existing native Apple Developer Portal client.

### Implemented follow-up

| Capability | KagiStore implementation | Status |
|---|---|---|
| App Group inventory | \`AppleDeveloperPortalClient.appGroups\` | Implemented |
| App Group creation | Validated \`group.\` identifier; idempotent existing-group lookup | Implemented |
| App Group rename/delete | Rechecks current team inventory before write; explicit UI confirmation for delete | Implemented |
| App Group assignment | Replaces an explicit group-ID set for a verified App ID; rejects foreign/duplicate IDs | Implemented |
| Assignment profile refresh | Downloads and verifies a new app-specific team profile after assignment; imports it locally | Implemented |
| Profile inventory/read/create/delete | App Store Connect \`/v1/profiles\` API; CMS payload retrieval; destructive remote delete kept separate from local profile removal | Implemented |
| Wildcard profile request | Uses an existing wildcard Bundle ID resource and verifies that the returned profile grants a wildcard App ID covering the concrete target bundle | Implemented when the wildcard resource already exists in the API inventory |
| Device-subset profile request | Requires explicit device resource IDs and checks the returned profile's normalized UDID set against the requested set | Implemented |
| Distribution certificate issuance | Device-only RSA key + persisted CSR state; modern \`DISTRIBUTION\` certificate request; inventory-only recovery after an ambiguous submission; public certificate must match the saved Keychain private key before import | Implemented |
| Distribution certificate inventory/revocation | Lists modern and legacy iOS distribution certificate types; remote revocation is separate from local identity removal | Implemented |

The App Store Connect profile UI supports Development, Ad Hoc, App Store and In-House profile types. Development and Ad Hoc require explicit device selection. The UI can select an already-registered wildcard Bundle ID resource; it does not silently create wildcard App IDs.

### Explicit limitations / validation boundary

- App Store Connect Team API key access is required for the JSON:API profile and distribution-certificate workflows. A free Personal Team cannot issue an Apple Distribution certificate; Apple membership and API permissions remain authoritative.
- Wildcard profile creation depends on an existing wildcard Bundle ID resource being returned by Apple's API. KagiStore does not invent or silently register a wildcard identifier.
- Apple profile resources are immutable: regeneration is implemented as create/verify/import followed by an explicit remote delete, not an in-place update.
- **GrandSlam remote session revocation remains unsupported:** Apple's documented `/auth/revoke` endpoint applies to Sign in with Apple OAuth access/refresh tokens, not the GrandSlam IDMS token, Developer Portal token, session cookie or session key used here. SideInstaller/iLoaderX account-forget paths and BariStore/AltLoad revoke paths inspected in the supplied sources are local-session or certificate revocation, not GrandSlam session revocation. KagiStore keeps `revokeSessionRemotely` fail-closed, adds a regression test for that boundary, and links users to Apple Account security management. Local Keychain removal remains distinct.
- **Anisette production catalog trust is not yet provisioned:** `AnisetteCatalogTrust.trustedPublicKeys` is empty, the signer has no pinned public-key bytes, and the app's server-manifest URL remains disabled. The signer and gated workflow are scaffolding only; they cannot produce a trusted production envelope until the owner provisions a real keypair and matching GitHub Actions secret. No generated key or fingerprint is treated as production trust.
- These changes are code-level implementation only. XCTest, Xcode build, CI and physical-device validation have not been run; live Apple acceptance remains unverified.

## Final security follow-up — GrandSlam revocation boundary and Anisette trust root

### GrandSlam session revocation

The source audit did not reveal a valid remote session-revocation protocol. SideInstaller/iLoaderX's \`apple_session::forget\` removes the local account session; their certificate-revoke workflows address certificate serials. AltLoad's certificate-slot revoke and BariStore's \`revoke(team, serial)\` likewise revoke certificates, not the account's GrandSlam session.

Apple's documented Sign in with Apple \`/auth/revoke\` endpoint requires an app \`client_id\`, its Sign in with Apple client-secret JWT and a Sign in with Apple access/refresh token. KagiStore's current native sign-in obtains GrandSlam IDMS/session material and an Xcode Developer Portal token; these are not interchangeable with Sign in with Apple OAuth tokens. Sending one of those values to \`/auth/revoke\` would be incorrect and cannot be represented as successful remote logout.

KagiStore therefore:
- retains the explicit \`remoteRevocationUnavailable\` fail-closed result for native GrandSlam sessions;
- tests that remote revoke does not report success;
- explains local-only Keychain removal in the Accounts UI and links to Apple Account security management;
- does not claim that opening Apple's security page or removing local credentials revokes a particular server-side GrandSlam session.

### Production Anisette catalog trust

The production trust root is **not provisioned**. The current source confirms:
- `AnisetteCatalogTrust.trustedPublicKeys` is an empty dictionary.
- `scripts/sign_anisette_catalog.py` has an empty `PINNED_PUBLIC_KEY_BASE64` and refuses to sign.
- The workflow is gated by `ANISETTE_CATALOG_SIGNING_ENABLED` and still requires the matching `ANISETTE_CATALOG_SIGNING_KEY_BASE64` secret.
- The app manifest URL is disabled, so no downloaded catalog can influence endpoint selection.
- No production public-key fingerprint or private-key handoff is claimed.

To enable this safely, the repository owner must create an Ed25519 keypair in a trusted environment, pin the public key in the app and signer, add the matching private key as the GitHub Actions secret, review the catalog payload, and explicitly enable the workflow variable. Until those owner-controlled steps are completed, the catalog remains disabled.
## Phase 2 security boundary: Apple session revocation and Anisette production trust

### GrandSlam / Developer Portal session revocation

The native Apple account flow in KagiStore is GrandSlam/Developer Portal authentication, not Sign in with Apple OAuth. The inspected source repositories do not establish a supported remote revocation operation for the GrandSlam session credential. Apple's documented \`POST https://appleid.apple.com/auth/revoke\` endpoint revokes Sign in with Apple OAuth access/refresh tokens and requires the matching client ID and client-secret JWT; it does not accept GrandSlam session cookies or Developer Portal session material.

KagiStore therefore:
- Keeps \`revokeSessionRemotely\` fail-closed with an explicit unsupported-contract error.
- Keeps local Keychain removal as a separate operation and does not label it remote revocation.
- Does not send GrandSlam credentials to the Sign in with Apple OAuth endpoint.
- Does not claim that deleting local session material terminates Apple's server-side session.

Reference: [Apple Sign in with Apple token revocation](https://developer.apple.com/documentation/signinwithapplerestapi/revoke-tokens) and [Apple TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple).

### Anisette production signing-key pinning

A previous draft briefly contained an unverified public-key constant. It was removed before treating the change as production trust. KagiStore now has:
- Ed25519 signature verification and key-ID lookup infrastructure.
- A release signing script that refuses to sign unless the private key matches the app-pinned public key.
- A CI workflow gated behind the explicit \`ANISETTE_CATALOG_SIGNING_ENABLED\` repository variable.
- Regression coverage that asserts the production catalog remains disabled while no trust root is provisioned.
- No fabricated production public key and no committed private key.

**Not production-enabled:** the repository owner must generate/provision an Ed25519 keypair in a trusted environment, pin the public key in \`AnisetteCatalogTrust.trustedPublicKeys\`, store the matching private key as the GitHub Actions secret \`ANISETTE_CATALOG_SIGNING_KEY_BASE64\`, then enable the workflow variable. Until then, \`serverManifestURL\` remains nil and the catalog is not fetched or trusted. This is an intentional fail-closed state, not a completed production pin.

These two boundaries cannot be honestly marked complete without, respectively, an Apple-supported GrandSlam revocation contract and a real owner-controlled signing keypair. XCTest/Xcode/CI/device validation has not been run.


## Phase 2 completion pass — local revocation race closure and owner key provisioning

The implementation was extended after the earlier security-boundary review:

- Native sign-in now captures the account/email generation before network authentication and checks it after GrandSlam, 2FA and Developer Portal token exchanges.
- Keychain persistence now performs a post-write generation check. If sign-out races the write, the just-written session is removed before the operation returns; this closes the check-then-save reentrancy window.
- The Accounts store tracks active account-scoped Anisette/Developer Portal tasks. Removing an Apple session first tombstones the account and cancels those tasks; cancellation is propagated into the child request task. Results are checked again against the live session set before being returned to UI callers.
- The sign-in sheet already cancels its active task on dismissal; native authorization checks cancellation after Anisette URL-bag retrieval, GrandSlam exchange, 2FA execution and Developer Portal token refresh.
- Added `scripts/provision_anisette_signing_key.py`, which creates an owner-controlled Ed25519 keypair outside the repository by default, writes the private seed with mode 0600, writes the public key separately, prints only the public key and SHA-256 fingerprint, and refuses to overwrite an existing keypair. Added tests for key matching and overwrite refusal.
- The Anisette README now documents first-time key generation, safe GitHub secret/variable provisioning, signed-app Info.plist requirements, and bounded old/new key rotation.

### Remaining external prerequisites — not a code omission

- **GrandSlam remote revoke:** no supported Apple contract has been established. KagiStore's remote-revoke API intentionally remains unavailable. The local revocation/cancellation lifecycle is implemented, but it must not be described as server-side logout.
- **Production Anisette key pinning:** trust loading, signer validation, workflow gating, key generation and rotation are implemented. The actual trust root is still absent until the owner runs the provisioning helper, puts the public key and HTTPS catalog URL into the signed app Info.plist, stores the matching private seed in GitHub Actions secret `ANISETTE_CATALOG_SIGNING_KEY_BASE64`, sets the public-key and key-ID repository variables, and explicitly enables signing. No private key was generated or stored by this implementation session.
- **Validation:** XCTest, Xcode build, Python test suite, GitHub Actions and physical-device validation have not been executed in this pass. Test source is present but is not evidence of passing tests.

Accordingly, Phase 2's application-side implementation is substantially complete, but production trust activation and platform validation remain blocked by the owner-controlled and Apple-platform prerequisites above.
