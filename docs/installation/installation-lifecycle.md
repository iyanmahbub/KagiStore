# Installation lifecycle, failure mapping and recovery

How one installation operation moves, what each stage is allowed to claim, how a
real failure becomes a named obstacle, and what the app remembers after a restart.

The vocabulary is the same one the route plan on the Installation screen uses
(`InstallObstacle`), so the recovery a user reads before starting is the recovery
they get when it stops.

## The states

| State | Means | Installed? |
| --- | --- | --- |
| `queued` | Accepted; waiting for the queue's single worker. | no |
| `preparing` | Validating, downloading and inspecting the package. | no |
| `authenticating` | The attempt resumes a sign-in that previously blocked it. | no |
| `signing` | Signing the package. | no |
| `verifyingPackage` | Checking the signed output before it leaves the app. | no |
| `prepared` | A signed package exists in the workspace. | no |
| `handingOff` | Handing to iOS, another app or a files provider. | no |
| `handedOff` | The destination accepted the handoff. | no |
| `awaitingDeviceEvidence` | Waiting for a device report naming the app and version. | no |
| `deviceReported` | The device itself reported the app present. | **yes** |
| `failed` | Stopped with a named obstacle and a recovery plan. | no |
| `cancelled` | Stopped on request. | no |

`InstallOperationState.canTransition(to:)` is the only transition table. A failure
or a cancellation is reachable from work in flight and from a prepared or handed-off
package, never from a device report. A stopped operation restarts at `queued`; it
cannot jump back into signing or handing off.

The queue stays the only scheduler and the only journal owner. `InstallOperation`
is a view of a job (`InstallQueue.Job.operation`), not a second queue.

## What may be called installed

`InstallOperation.record(evidence:)` accepts a prepared package or a handoff and
moves the operation to the state that evidence supports. A
`.deviceReported(bundleIdentifier:version:)` value is refused there: it can only
arrive through `recordDeviceReport(bundleIdentifier:version:)`, which requires the
operation to be waiting for evidence and the identifier to match the operation's
own bundle.

At runtime the only entry point is `InstallQueue.applyDeviceListing(_:)`, fed by a
`DeviceLink.installedApps()` listing through
`DeviceInstallEvidence.evidence(in: page)`. `DownloadStore.applyDeviceListing` is
the app-side seam, and `AppEnvironment.refreshDevicePresence()` hands the same
listing to the Library and to the queue. No other code writes device evidence.

A listing is now a value with provenance (`docs/installation/device-presence.md`),
so an unavailable, partial, stale or wrong-device answer changes nothing at all.
There is a real limit here: no authenticated device session ships, so
`installedApps()` always returns `.unavailable(...)` in this build. An operation
therefore rests at `awaitingDeviceEvidence`, which is what it is — the package left
the app and the device has not answered. That state is not a success message.

## Failure mapping

`InstallObstacleMapper` turns a typed failure into a `RuntimeInstallObstacle`:

| Failure | Obstacle |
| --- | --- |
| `InstallTargetError.pairingRequired`, `.deviceUnknown` | `missingPairingRecord` |
| `InstallTargetError.unsupportedPairingIdentity`, `.channelUnavailable(.tunnel)` | `transportUnavailable` |
| `InstallFailure.identityUnavailable` | `missingSigningIdentity` |
| `InstallFailure.profileRejected` | `missingProfile` (or a keyword match) |
| `InstallFailure.signingFailed` | whatever the detail names, else *unmapped* |
| `InstallFailure.deliveryFailed` | timeout, disconnection, pairing or transport, else *unmapped* |
| `InstallFailure.invalidPackage` | `verificationFailed` for digest/integrity text, else *unmapped* |
| `InstallFailure.cancelled`, `CancellationError` | `cancelled` |
| anything else | *unmapped* — stage, redacted detail and generic steps only |

Keyword rules are ordered and first-match: pairing expiry, missing pairing, 2FA,
"sign in again" versus "sign-in refused", transport, identity, profile and
entitlements, signature, verification, timeout, disconnection, install rejection,
capability. An unmatched failure is never assigned a familiar cause; the record
says the cause is unknown and keeps the redacted detail.

`redacted(_:)` removes account names, `password:`-style values, 40+ character hex
digests, long base64 payloads, and caps the text at 240 characters. It runs before
anything is shown, stored or logged.

## Recovery

`InstallRecoveryPlan` names one action per operation and is derived from the
obstacle, not from the message:

* pairing → `importPairingRecord` / `renewPairingRecord`
* transport or disconnection → `reconnectTransport`
* authentication → `retryAuthentication`; 2FA → `continueTwoFactor`
* identity or profile → `correctSigningIdentity` / `correctProfile`
* signature or package verification → `resignPackage`
* install rejection → `reconcileDeviceEvidence` (check the device's list first)
* cancellation or timeout → `retryInstallation`
* unknown → `reviewAttempt`, with the statement that no cause is claimed

Retry eligibility is bounded by the queue's `RetryPolicy`: a retry is offered only
while attempts remain and only for a disposition that permits one. A failure that
needs a correction, or one where the previous attempt may already have finished,
shows no retry. Nothing here bypasses a signature, digest or capability check, and
no step is reported as done until the operation itself moves.

## Duplicate protection

`submit` refuses a second concurrent operation for the same
`InstallOperationKey` (package and device) and returns the identifier of the
operation already running. A double tap, two screens and a racing retry all join
one operation instead of competing for the workspace, the identity and the
delivery channel.

## Persistence

The existing per-job checkpoint gains one optional field,
`Checkpoint.OperationSnapshot`, written through the same atomic path as before:

`bundleIdentifier`, `deviceUDID`, `route`, `stage`, `startedAt`, `updatedAt`,
`obstacle`, `recoveryAction`, `recoveryAttempts`, `deviceReportedVersion`,
`outcome`.

No request, URL, password, token, certificate, key or pairing payload is stored.
Records written before this field existed still decode (`operation` is `nil`).

`JobRecoveryCoordinator` restores interrupted operations without replaying them.
`RecoveredJob.requiresPrerequisiteCheck` is true when the snapshot was at signing
or later, and its `outcomeDescription` says the work was not replayed. Requalifying
still requires an explicit `safeResumeStep`, which installation jobs never write.

## What is verified, and what is not

Executed here: the Python contract suite (mapping coverage, lifecycle table,
journal fields, queue wiring, UI rendering, preserved guards) and the Swift parser
over every source file.

Written but **not executed**: the Swift unit tests above (`xcodebuild`/`swift test`
needs a macOS toolchain, which this environment does not have). No installation has
been performed, and no device or simulator has rendered the new rows.
