# Apple Account and Anisette lifecycle

This document records the native Apple Account boundary used by KagiStore. It is an implementation contract, not a promise that every Apple Developer Portal operation is available on every account.

## Credential boundaries

- Relay/provider `AccountSession.sessionToken` is never converted into an Apple credential.
- GrandSlam credentials, the Xcode developer token, and filtered session headers are represented by separate native types.
- Native Apple sessions and the active native-account pointer are stored in the device Keychain through `AppleIDSessionVault`.
- A selected Developer Program team is stored separately for each native Apple DSID. Team IDs are normalized to ten uppercase ASCII letters/digits before persistence or portal requests.
- Passwords are not persisted. A pending 2FA exchange holds its password only in actor memory, for at most five minutes. The authorizer caps pending challenges at four, expires them automatically, and releases them on cancellation or completion.

## Sign-in and recovery

1. The native authorizer performs the GrandSlam SRP exchange and obtains Apple session material.
2. If Apple requires 2FA, KagiStore starts the corresponding delivery flow and retains a bounded challenge context.
3. A successful verification completes the authenticated exchange and stores the native session in its own Keychain namespace.
4. The user can switch among stored native Apple sessions without changing relay-account selection or a signing certificate.
5. If the portal token has a parseable JWT `exp` claim, KagiStore refuses to send a token already known to be expired and offers re-authentication. URL-safe base64 JWT payloads are decoded correctly.
6. If expiry is unknown, KagiStore does not invent a lifetime; Apple's portal response remains authoritative. A portal `1100` refusal gets one retry with a regenerated Anisette identity, then the account is marked for sign-in again.

A full silent Apple Account refresh remains unavailable. Apple credentials are not refreshed by reusing a stored password, and the existing session is not overwritten by a failed re-authentication.

### Remote revocation boundary

KagiStore's native Apple login is GrandSlam plus an Xcode Developer Portal token. It is not Sign in with Apple OAuth. Apple's documented `/auth/revoke` endpoint revokes Sign in with Apple access/refresh tokens associated with an app client; KagiStore's GrandSlam session does not contain those token types or a matching Sign in with Apple client authorization. Calling that endpoint with an IDMS token, developer token, session cookie or session key would be a protocol error and is not implemented.

The inspected reference repositories do not supply a remote GrandSlam logout contract:
- SideInstaller and iLoaderX expose local account-session forgetting/removal; their certificate revoke operations revoke a certificate serial, not an Apple ID session.
- AltLoad's revoke operation is certificate-slot revocation; it is not session revocation.
- BariStore's `revoke` operation also revokes a development certificate by serial.
- No verified Apple Developer Portal or GrandSlam endpoint for revoking this native session was found.

Accordingly, `revokeSessionRemotely` remains fail-closed with `remoteRevocationUnavailable`. The account UI links to Apple's account security page for manual account/device security management, but does not claim that this action revokes a particular GrandSlam token. Local Keychain removal is separately available and must not be labelled remote revocation.

### Local session revocation and stale-operation isolation

The native authorizer now uses an in-memory session-generation fence scoped to
both normalized Apple ID email and DSID. Sign-in captures the email generation
before its first network request; after authentication, token exchange, and
2FA boundaries it checks that both scopes are still current before persisting
credentials. Account removal advances both generations before deleting the
Keychain session and clears pending 2FA challenges for that account. Refresh
operations similarly discard a token response if the account was removed while
the request was suspended.

A late network response may still finish at the transport layer, but it cannot
recreate or overwrite the removed local session. Caller cancellation continues
to cancel its async operation; generation invalidation is the additional
sign-out safety fence, not a claim that every underlying network request is
forcibly interrupted.

The local audit ring retains at most 32 events and stores only a SHA-256
fingerprint of the operation scope, timestamp, and reason. It does not persist
email addresses, DSIDs, tokens, cookies, or Anisette provisioning data. This is
local credential/session revocation only; the unsupported Apple-side
GrandSlam remote-revocation boundary above remains unchanged.

## Developer team selection

The current KagiStore QH65B2 client now reads the account-level `listTeams.action` response and presents its returned team records. Team membership is classified only when the response contains recognizable evidence; unknown or incomplete team types remain Unknown. The client also reads App ID and device inventory for the selected team.

- KagiStore never fabricates teams or interprets relay-account teams as native Apple membership.
- A returned team record is shown with the portal's membership classification. The user can also enter a Team ID manually or select a candidate from imported signing material; imported candidates are suggestions, not proof of membership.
- Team ID is validated and both App ID and device inventory operations are performed with that native Apple session before selection is saved.
- A non-empty inventory is recorded as evidence of team access. An empty inventory is allowed for a new team, but the UI labels it selected/unconfirmed rather than verified.
- Team selection is persisted per native Apple account. Removing that account also removes its team selection.
- App IDs can be explicitly registered from the Certificates screen; KagiStore checks existing inventory first and refreshes the authoritative list after registration. Profile provisioning reuses an existing App ID where possible.
- Devices can be registered from the account's selected team after a real UDID is supplied. KagiStore checks the existing device inventory before `addDevice`, avoids duplicate writes, and refreshes the authoritative device list afterward.
- Team discovery, device/App ID operations, certificate submission and certificate inventory resolution share the one-retry Anisette/session-expiry policy. Ambiguous CSR submission outcomes remain inventory-only on retry so the request is not duplicated.
- Imported certificates are associated with the selected team only when their certificate team matches and a valid, signature-verified profile for that team contains the exact leaf certificate DER. A matching team string alone is not enough.

The Developer Portal client also validates team IDs at each public operation boundary, so callers cannot bypass the format check.

## Anisette server pool

- Each configured endpoint has its own persisted provisioning record; records are not silently shared across unrelated hosts.
- The server picker probes candidates sequentially because provisioning may create or renew a machine-identity record. It considers at most the pool's configured candidate limit and ranks complete identities by measured latency.
- An endpoint is considered healthy for selection only when full provisioning succeeds within the configured latency threshold (two seconds by default).
- The selected endpoint is written through the existing settings binding. The UI reports endpoint latency, returned-header count, and whether a machine identity is present.
- Plain HTTP is permitted only for loopback/LAN endpoints under the existing URL policy. Account authentication uses the returned machine headers; users are told to select only a server they trust.

## Rate limits and diagnostics

- HTTP 429/503 responses are converted into a shared cooldown using Apple's `Retry-After` value when available. Requests during the cooldown are refused locally rather than sent repeatedly.
- A portal `1100` response is distinguished from an ordinary action refusal. A fresh Anisette identity is tried once; repeated retries are intentionally avoided.
- The App ID creation ledger records only App IDs KagiStore itself created during the rolling seven-day window. It is a local lower bound, not a complete view of activity performed elsewhere; the live portal inventory is shown separately.
- Diagnostics avoid logging passwords, IDMS tokens, developer tokens, cookies, or machine-identity blobs.

## Validation boundary

Regression coverage is maintained in:

- `NativeAppleAccountAuthorizerTests`
- `AppleIDSessionVaultTests`
- `AppleDeveloperPortalSessionTests`
- `AnisetteServerPoolTests`

These tests cover token expiry parsing, per-account team selection, vault rollback/removal, team-ID validation, empty versus non-empty inventory evidence, portal headers/result codes, and Anisette endpoint ordering. A test being present in the repository is not evidence that it has executed. Native XCTest, Xcode build, simulator, live Apple authentication, and physical-device validation must be reported separately from static or repository checks.
