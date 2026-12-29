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
6. **PEM handling.** CSR export now uses the PEM envelope expected by the portal; the automated submission uses the same encoder.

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
