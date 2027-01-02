# Unit 2 — Apple Account source synthesis

## Scope

This record consolidates the Unit 2 findings from the earlier source review and the later SayoSign/Quill review. It is an architecture and behavior comparison only. KagiStore implementations are independently authored; no third-party source code or UI is copied.

Excluded user-owned repositories (SofuTest, IyanZign, VexSign, KlyxSign) are not used.

## Consolidated source findings

| Source | Unit 2 behavior observed | KagiStore disposition |
|---|---|---|
| BariStore | Account-scoped Anisette routing, endpoint retry, cached feed/provider state, request-attempt snapshots | Existing endpoint-bound session identity, server circuit breaker, snapshot cache and catalog flow cover the applicable behavior; retain account/session isolation. |
| SideInstaller | FIFO sign-in tickets, Anisette provider catalog and identity affinity, richer verification challenge handling | FIFO sign-in serialization, endpoint identity affinity and challenge-account binding already exist. |
| AltLoad | Trusted-device verification, SMS/voice delivery, phone selection and resend handling | Dynamic trusted phone list, SMS/voice choice, selected phone ID, bounded resend and challenge restoration already exist. |
| iLoader / iLoaderX | Secure credential storage, multi-account sessions, cancellation, token reuse and expiry-aware session reuse | Keychain-backed account sessions, cancellation/generation guards, account switching, portal token persistence and expiry checks already exist. |
| RyukSign | Standard Apple sign-in request/session handling and error classification patterns | Native GrandSlam/SRP implementation and structured Apple authentication errors are already present; keep failover limited to Anisette-origin failures. |
| SayoSign | Anisette v3 client-info/User-Agent discovery, persistent `adi_pb`, identity reset on provisioning rejection, header freshness, trusted-device/SMS flows and Apple error-code distinctions | Client-info discovery, persisted provisioning record, header snapshot cache, reset path and 2FA flows already exist. The source's fixed SMS phone identifier is not adopted. |
| Quill | Provider failover, bounded identity attempts, provisioning retry, isolated GSA HTTP session, short header cache, per-step WebSocket deadlines, bounded 502/503/504 retry, consistent Xcode client headers and token-expiry parsing | Provider/circuit-breaker and identity policies, cache, token expiry and client headers already exist. Isolated GrandSlam HTTP sessions and bounded transient HTTP retry were missing and are implemented in this Unit update. |

## Newly implemented from the synthesis

- GrandSlam SRP requests now use a fresh ephemeral URLSession with cookie storage and URL cache disabled. Session continuity remains explicit in validated Apple response headers, not implicit shared cookie state.
- GrandSlam requests retry only HTTP 502, 503 and 504, with a hard maximum of three attempts and bounded backoff.
- Authentication failures, rate limits, other HTTP statuses and transport errors are not retried by this policy.
- Added a regression test for the retry allowlist and attempt ceiling.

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

## Remaining verification boundary

This source synthesis does not establish that every source repository has received a complete repository-wide audit. It records the Unit 2-relevant findings available from the previous reports and the SayoSign/Quill deep review. The project-wide native build, XCTest and device validation remain deferred until the planned final validation stage.
