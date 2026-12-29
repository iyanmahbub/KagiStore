# Device presence: what the device says it has installed

How KagiStore asks a device what is installed, what it refuses to conclude from
the answer, and how one answer reaches both the Library and the installation
queue.

## The rule

*An unavailable listing is not an empty one.*

Reporting a failed listing as `[]` would say "this device has no apps", which is a
claim nobody made. Every retrieval therefore returns one of two things:

| Result | Meaning |
| --- | --- |
| `.listed(page)` | The device answered. The page carries provenance and may be complete or partial. |
| `.unavailable(reason, device, at)` | No page was retrieved, with a typed reason. |

Reasons: `noSupportedTransport`, `unauthenticated`, `pairingRequired`,
`staleSession`, `capabilityNotNegotiated`, `timedOut`, `cancelled`,
`deviceRejected`. Each explains what happened and states that presence is *unknown,
not absent*.

## Provenance

Every page carries `DeviceListingProvenance`: the authenticated `deviceUDID`, an
optional opaque `sessionIdentifier`, `retrievedAt`, and a
`DeviceListingCompleteness` of `.complete` or `.incomplete(reason:)`. A partial page
may only be produced by a transport that can genuinely tell it truncated the
answer; nothing in this repository invents one.

`DeviceAppListing.accepted(expectation:now:)` refuses a page that:

* belongs to another device (`wrongDevice`),
* belongs to another session (`sessionMismatch`),
* is older than the caller's window (`stale`),
* does not exist (`unavailable`).

`DeviceListingService` adds one more check before the page is even applied: a page
whose device does not match the authenticated session's device is returned as
`.unavailable(.deviceRejected)`.

## Presence

| Answer | When |
| --- | --- |
| **Present** | A current listing page names the exact bundle identifier. The version is shown when the device gave one. |
| **Absent** | A *complete*, current, accepted page does not name the app. |
| **Unknown** | No listing, a failed listing, an incomplete page, an expired page, or a page for another device. |

`DevicePresenceSnapshot.canClaimAbsence()` is the only gate for an absence claim:
it needs a page, `completeness == .complete`, no newer failed attempt and an age
within the window. `Unknown` never renders as `Absent`, and the Python contract
test pins that every unknown reason explains itself.

Duplicate pages (same `retrievedAt`) are `.ignoredDuplicate`; an older page after a
newer one is `.ignoredOutOfOrder`. Neither changes the snapshot.

## One fetch, two consumers

`AppEnvironment.refreshDevicePresence()` calls
`DeviceListingService.refresh(expectation:now:)` exactly once. The returned
`DeviceListingRefresh` carries the listing, the apply outcome and the snapshot; the
Library receives the outcome and snapshot, and the installation queue receives the
same listing value. Neither store queries the device on its own.

* `LibraryStore.applyDevicePresence(_:snapshot:diagnostics:now:)` interprets the
  outcome. Only `.applied(page)` reconciles records. Presence sets `.installed` and
  the installed version; absence from a complete page clears `.installed` back to
  `.ready` (package retained) or `.imported`, with no error text invented.
* `InstallQueue.applyDeviceListing(_:expectation:now:)` accepts only a complete,
  accepted page and derives evidence through
  `DeviceInstallEvidence.evidence(in: page)`, which returns nothing at all for an
  incomplete page. Only then can an operation reach `deviceReported`. An empty
  complete page is absence, never installation success.

## DeviceLink

`DeviceLink.installedApps()` now returns `DeviceAppListing` rather than
`[DeviceAppRecord]`, so no conformer can return `[]` to mean "I could not ask".

* `NullDeviceLink` returns `.unavailable(.noSupportedTransport)`.
* `TunnelDeviceLink` returns `.unavailable(.unauthenticated)` when no session is
  open, `.unavailable(.capabilityNotNegotiated)` when the session did not negotiate
  the listing capability, and `.unavailable(.noSupportedTransport)` otherwise. It
  used to return `[]` after an authentication check.

The missing capability is specific: an implementation of the RemotePairing →
authenticated tunnel → RSD transport, plus a client for the device's installed-app
listing service. Neither ships. Until they do, a listing attempt produces a typed
unavailability, the Library shows Unknown with the reason, and no operation is
marked installed.

## Persistence

`DeviceListingRecord` is written beside the Library index as
`device-listing.json`: device identity, last success, last attempt, the last
unavailability, the app count and the completeness description. No bundle
identifiers, no app names, no credentials, no pairing payload, no session token.

Decoding is tolerant: missing keys fall back, and an unreadable record means "no
history". After a restart the snapshot holds no page, so presence reads Unknown
until the device answers again — history is not presence.

## Screens

`DevicePresenceSection` on the existing Installation screen shows the last listing
time, the device, completeness, the unavailability reason with its explanation and
recovery, a Present/Absent/Unknown pill for the first few Library apps, and one
button that calls the single refresh entry point. Library rows carry the same pill
and the entry detail shows the presence line with the last listing time and device.
The five tabs are unchanged.

## Verified, and not

Executed here: 40 Python contract tests for this unit (plus the existing suites),
and the Swift parser over every source file.

Not executed: the Swift unit tests — `DeviceAppListingTests` (20 cases) and
`DeviceListingServiceTests` (11 cases) — were written and parsed but never
compiled, because this environment has no macOS toolchain. No device listing has
ever been retrieved: no transport implementation exists to retrieve one, so every
runtime path ends at a typed unavailability, by design and by fact.
