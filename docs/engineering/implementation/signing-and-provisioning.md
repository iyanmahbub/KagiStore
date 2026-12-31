# Signing and provisioning

## Apple Developer Portal session expiry

The Developer Portal's `resultCode` **1100** is classified as a session-expiry response, not as an ordinary account refusal. KagiStore presents the explicit **Session Expired — Sign In Again** recovery action and pre-fills the account email from the expired session.

The portal retry policy is bounded to **exactly one retry**. Before that retry, KagiStore regenerates the Anisette machine identity and clears the stale stored provisioning record. A second expiry ends the operation and asks the user to authenticate again; ordinary refusals are not retried.

## Certificate and profile boundaries

A successful Apple ID sign-in does not itself prove that a certificate or provisioning profile exists. Certificate issuance requires the appropriate Developer Portal operation and a valid CSR response. A profile is usable only when its signature, expiry, team and bundle-identifier coverage have been validated.

The app must not claim that a free Apple Developer account can renew a profile without re-signing, nor imply that a portal retry guarantees certificate issuance. Errors remain visible with their underlying recovery action.

## Source implementation

- `KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift`
- `KagiStore/App/State/SigningStore.swift`
- `KagiStore/Features/Certificates/CertificatesView.swift`
- `KagiStore/Features/Accounts/AppleIDSignInSheet.swift`
