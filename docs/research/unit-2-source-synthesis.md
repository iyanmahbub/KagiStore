# Unit 2 — Apple Account source synthesis

## Scope

This record consolidates the Unit 2 findings from the earlier source review and the later SayoSign/Quill review. It is an architecture and behavior comparison only. KagiStore implementations are independently authored; no third-party source code or UI is copied.

Excluded user-owned repositories (SofuTest, IyanZign, VexSign, KlyxSign) are not used.

## Consolidated source findings

| Source | Unit 2 behavior observed | KagiStore disposition |
|---|---|---|
| reference repository D | Account-scoped Anisette routing, endpoint retry, cached feed/provider state, request-attempt snapshots | Existing endpoint-bound session identity, server circuit breaker, snapshot cache and catalog flow cover the applicable behavior; retain account/session isolation. |
| reference repository B | FIFO sign-in tickets, Anisette provider catalog and identity affinity, richer verification challenge handling | FIFO sign-in serialization, endpoint identity affinity and challenge-account binding already exist. |
| reference repository C | Trusted-device verification, SMS/voice delivery, phone selection and resend handling | Dynamic trusted phone list, SMS/voice choice, selected phone ID, bounded resend and challenge restoration already exist. |
| iLoader / reference repository E | Secure credential storage, multi-account sessions, cancellation, token reuse and expiry-aware session reuse | Keychain-backed account sessions, cancellation/generation guards, account switching, portal token persistence and expiry checks already exist. |
| RyukSign | Standard Apple sign-in request/session handling and error classification patterns | Native GrandSlam/SRP implementation and structured Apple authentication errors are already present; keep failover limited to Anisette-origin failures. |
| SayoSign | Anisette v3 client-info/User-Agent discovery, persistent `adi_pb`, identity reset on provisioning rejection, header freshness, trusted-device/SMS flows and Apple error-code distinctions | Client-info discovery, persisted provisioning record, header snapshot cache, reset path and 2FA flows already exist. The source's fixed SMS phone identifier is not adopted. |
| Quill | Provider failover, bounded identity attempts, provisioning retry, isolated GSA HTTP session, short header cache, per-step WebSocket deadlines, bounded 502/503/504 retry, consistent Xcode client headers and token-expiry parsing | Provider/circuit-breaker and identity policies, cache, token expiry and client headers already exist. Isolated GrandSlam HTTP sessions and bounded transient HTTP retry were missing and are implemented in this Unit update. |

## Newly implemented from the synthesis

- GrandSlam SRP requests now use a fresh ephemeral URLSession with cookie storage and URL cache disabled. Session continuity remains explicit in validated Apple response headers, not implicit shared cookie state.
- GrandSlam requests retry only HTTP 502, 503 and 504, with a hard maximum of three attempts and bounded backoff.
- Authentication failures, rate limits, other HTTP statuses and transport errors are not retried by this policy.
- Anisette v3 WebSocket provisioning now bounds each receive, send and Apple finish-provisioning callback to at most 15 seconds; a timed-out step cancels the WebSocket.
- Native Apple sign-in now uses one six-total-attempt/75-second failover budget. It can try up to five distinct alternate endpoints when no same-endpoint identity regeneration is needed; a one-shot regeneration after `-29004` consumes one of those six slots, leaving at most four alternate-endpoint attempts.
- GrandSlam machine-identity rejection (`-29004`) and client-header rejection (`-20970`) are now classified separately: only the former can trigger Anisette endpoint failover; the latter stops without rotating providers. A `-29004` response also gets one fresh ADI identity on the same endpoint before provider rotation; that regeneration consumes one of the same six total attempts and clears only that endpoint's Keychain-backed record.
- Added regression coverage for the transient HTTP retry allowlist/attempt ceiling, WebSocket deadline cancellation and the failover policy constants.

## Existing KagiStore protections retained

- Account-specific Keychain session storage and active-account selection.
- FIFO sign-in serialization and account/challenge binding.
- Trusted-device, SMS and voice-call challenge paths with dynamic trusted phone selection.
- Bounded verification resend, expiry, cancellation and restoration of the last confirmed challenge.
- Anisette endpoint identity affinity, persisted provisioning state, short-lived header snapshots, server health/circuit breaker and scoped failover.
- Apple portal token expiry metadata and pre-expiry interactive-sign-in requirement.
- No silent GrandSlam re-authentication or password persistence; no unsupported remote revocation.

## Deliberately not copied or enabled

- Hard-coded trusted-phone IDs.
- Unbounded retries or broad failover on arbitrary Apple authentication failures.
- Automatic Anisette identity rotation for errors that indicate invalid client headers or invalid credentials.
- Claims of complete GrandSlam session renewal: portal-token reuse/refresh is not equivalent to refreshing an expired GrandSlam session.

## Additional Unit 2 source cross-check

The following source families were checked against the existing source inventory and their pinned/reviewed repository evidence. This is a Unit 2 scope check, not a claim that every file in each repository has been audited.

| Source | Unit 2-relevant evidence | Disposition |
|---|---|---|
| Ksign (Nyasami/Ksign, GPL-3.0) | Certificate and provisioning-file import, certificate service, signing options and Feather-derived source/download UI. The sampled project does not provide an independent GrandSlam/Anisette account-authentication implementation. | No new Apple Account feature to port. Keep its certificate-import/signing observations in the relevant later units; no code or dependency reuse. |
| Feather (claration/feather, GPL-3.0) | Source/download/Library and signing flows; sampled Apple Account references are explanatory UI copy, not a native GrandSlam/Anisette implementation. | No additional Unit 2 authentication behavior identified in the reviewed paths. |
| KorSign (korboybeats/KorSign, GPL-3.0) | Explicitly describes itself as a Feather/RyukSign-derived fork; features sampled here center on imported .p12/.mobileprovision, signing, sources and install/download workflows. | Treat as family-derived evidence, not an independent Apple Account implementation. No reuse. |
| SignOs (ihateios/SignOs, GPL-3.0) | Inventory pins it as a Feather-family source/signing/update/auto-sign variant; sampled paths did not identify an independent GrandSlam/Anisette implementation. | No distinct Unit 2 auth feature established. Its unique deltas remain a broader source-audit item. |
| DefianceSign (Ventspew/DefianceSign, GPL-3.0) | Reviewed paths focus on imported certificate/profile signing and a web/bootstrap signing service; its documented setup requires a developer certificate and provisioning profile. | No native Apple Account/GrandSlam/Anisette flow identified in the reviewed paths. Keep its computerless web installer/signing ideas for the relevant installation unit; no reuse. |

## Quill bounded-failover implementation

KagiStore already has endpoint health probing, endpoint-scoped ADI records, and a circuit breaker. The native Apple sign-in path now enforces the Quill-derived ceiling of six total attempts within one shared 75-second budget. A `-29004` machine-identity rejection may spend one additional attempt regenerating the identity on the same endpoint; that attempt reduces the remaining alternate-endpoint allowance, so the total never exceeds six. The deadline starts before the initial attempt and covers alternate-provider discovery, identity provisioning, and retries. Candidate discovery itself is cancellation-bounded by the remaining time; canonical endpoint duplicates and the initial endpoint are removed before the five-alternate limit is applied. Each network attempt is cancellation-bounded by the same remaining budget. A focused policy test records the six-total-attempt and 75-second limits.

KagiStore intentionally does not rotate ADI state across unrelated endpoints: each endpoint's identity remains isolated unless a verified compatibility group explicitly permits reuse. The bounded failover still excludes invalid credentials, rate limits, verification-code failures, and other non-Anisette account errors. Only structured Anisette-origin or explicit machine-identity rejection failures can move to another candidate.


## Final Unit 2 implementation review — provider provisioning failure isolation

- Split alternate-endpoint provisioning from the subsequent Apple GrandSlam sign-in attempt. A provider that fails during Anisette provisioning no longer aborts the entire failover sequence before the remaining configured candidates can be considered.
- Applied the same separation to the one-shot same-endpoint identity regeneration after `-29004`.
- Cancellation and the shared 75-second deadline remain terminal and are rethrown immediately; they are never converted into ordinary provider failures.
- Apple account/authentication failures retain their existing structured classification and do not become generic provider retries. Only endpoint provisioning failures are recorded against that endpoint and allow the bounded loop to continue.
- The same six-attempt budget and canonical endpoint de-duplication remain in force. Provisioning failures do not create extra Apple authentication attempts.

## Apple response-code classification cross-check

The current structured error classifier distinguishes the source-observed code families as follows:

| Code | KagiStore classification | Retry behavior |
|---|---|---|
| `-29004` | Anisette machine identity rejected | One fresh identity on the same endpoint, then bounded provider failover |
| `-20970` | Client headers required | Stop; do not rotate identities or providers |
| `-80045`, `-80046`, `-45061`, `-27952` | Anisette rejected | Provider failover only; no credential/2FA retry |
| `-22410`, `-22411`, `-21668`, `-20102` | Rate limited | Stop and surface rate-limit response |
| `-22406` | Invalid credentials | Stop; no failover |
| `-21669`, `-22421` | Invalid verification code | Stop; preserve challenge handling |
| `-20101` | Two-factor required | Enter the verification flow |
| `-20209`, `-20751` | Account locked | Stop and surface account recovery guidance |

These classifications are implemented in `AppleIDAuthenticationError`; the native sign-in retry gate checks the structured error kind and origin rather than localized text.

## Unit 2 completion boundary

The Unit 2 implementation review and the Unit 2-relevant source-path comparison are complete for the sources and paths documented above. The broader source inventory still contains partial-path reviews in repositories whose distinct features belong to later units; this report does not claim a repository-wide audit of every file in those projects. No excluded user-owned repository was used, and no third-party code, UI, or dependency was copied.

The user-requested final validation stage remains deferred: no new XCTest, full iOS build, or device interoperability run is claimed in this update. The existing tests are regression coverage, not evidence of execution. Production Anisette catalog trust remains disabled until an independently established public key is pinned.
