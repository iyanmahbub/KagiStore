# KagiStore integration specification

This is the bridge between the four source audits and KagiStore's own code: for each
capability, what exists today, what is missing, where the missing part belongs, what
it must be tested with, and whether it can be finished without hardware.

Nothing here is a porting plan for restricted code. Three of the four sources forbid
reuse; the fourth is permissively licensed and has contributed exactly one file (see
§7). Everything else is a specification an engineer can implement from public
protocol documentation, and the tests say how they would know it worked.

## 1. Vocabulary

Every capability below carries three independent marks, never collapsed:

- **Implemented** — code exists in the tree.
- **Tested** — an automated test exists; whether it has *run* is stated separately,
  because in this environment no Swift test can run.
- **Device verified** — a record exists under `docs/engineering/device-evidence/`.
  That directory is empty, so this is false everywhere and must stay false until
  someone runs the thing on a phone.

## 2. What exists today, and where

| Capability | KagiStore today | Location |
|---|---|---|
| IPA/TIPA import, inspection, bundle graph | implemented | `KagiStoreKit/Sources/IPA/`, `Import/` |
| Apple Account (GrandSlam, SRP-6a, 2FA, sessions) | implemented | `KagiStoreKit/Sources/Accounts/AppleID/`, `Sessions/` |
| Anisette contract (validation, identity per server+client info) | implemented | `KagiStoreKit/Sources/OnDevice/Anisette/`, `docs/website/data/anisette.json` |
| Certificates, profiles, entitlements, revocation surface | implemented | `KagiStoreKit/Sources/Certificates/{Import,Identity,Validation,Revocation}` |
| Three signing engines behind one contract | implemented | `KagiStoreKit/Sources/Signing/Engines/{Core,Standard,Native}` |
| Signing verification, staging, atomic commit | implemented | `Signing/Verification/`, `Signing/Orchestration/` |
| Pairing record import + typed validation | implemented | `Devices/Pairing/PairingRecord.swift` |
| Pairing codecs (TLV8, SipHash-2-4, OPACK) | implemented, tests written, **unexecuted** | `Devices/Pairing/{TLV8,SipHash,OPACK}.swift` |
| Pairing key-set audit (duplicates, PEM in DER fields, DER shape, size caps, key pair) | implemented, tests written, **unexecuted** | `Devices/Pairing/PairingKeySetAudit.swift` |
| Device runtime capability honesty (what a link can do) | implemented | `Devices/Communication/DeviceRuntimeCapabilities.swift` |
| Installation delivery channels (export, OTA) | implemented | `Installation/`, `KagiStore/App/Environment/InstallDelivery.swift` |
| Installation-method registry + evidence gate | implemented, tested (Python) | `docs/website/data/installation-methods.json`, `scripts/check_site_data.py` |
| Verified download bootstrap | implemented, tested (Python) | `scripts/bootstrap.py` |
| Authenticated device transport | **missing** | — |
| pair-verify state machine | **missing** | — |
| TLS-PSK tunnel | **missing, blocked by platform** | — |
| Userspace TCP + RSD service map | **missing** | — |
| `installation_proxy` / AFC / `misagent` | **missing** | — |
| Multi-device model | implemented, tests written, **unexecuted** | `Devices/Registry/DeviceRegistry.swift` |
| Install ledger | **missing** | — |
| LiveContainer integration, JIT | **missing** | — |

## 3. Build order

Each step depends only on the ones above it, and each states whether it can be
finished here.

1. **Codecs** — TLV8, SipHash-2-4, OPACK. *Done.* Pure, exercised by fixtures.
2. **Pairing record key-set validation** — per-format required keys, types and size,
   on top of the existing `PairingRecord.importPlist`. *Done* as a separate audit,
   deliberately not wired into import: import has to stay permissive enough to hold
   an old record, and the audit is what a transport consults before use. Still
   unexecuted; still not a statement that any device trusts the record.
3. **pair-verify state machine** — message sequence, key derivation, TLV error
   mapping (wrong code, wait, too many tries, unavailable, busy). Implementable as
   pure logic behind a byte-sink protocol; testable with recorded fixtures *if*
   fixtures exist. Without them: implemented, unit-tested against synthetic
   messages, **not** device verified.
4. **Lockdown client framing** — length-prefixed plist dictionaries over a byte
   stream, typed requests and responses. Pure framing; testable with a mock stream.
5. **Transport adapters** — `ClassicLockdownDeviceTransport` and
   `RemotePairingDeviceTransport` as separate conformances to the existing
   `DeviceLink` contract. The TLS-PSK layer inside RemotePairing has **no public iOS
   API**; that part is a platform blocker, not a design choice, and the adapter must
   fail closed rather than approximate it.
6. **RSD and TCP-over-tunnel** — depends on 5; blocked here.
7. **Service contracts** — `installation_proxy`, `misagent`, `AFC` as typed
   requests/responses over an abstract `DeviceServiceChannel`, driven end to end by
   a mock. Implementable and testable without a device.
8. **Install state machine** — `notStarted → preparing → connecting → authenticating
   → transferring → installing → verifying → completed | failed | cancelled`, with
   the rule that a finished transfer is not an installation and a service reply is
   not a completion. Pure; testable with the mock channel from 7.
9. **Multi-device model** — *done* as a value type beside `PairingVault`, keyed by
   transport plus identity so one phone can be known as both a lockdown record and a
   RemotePairing identity. It deliberately has no `.trusted` state and no inferred
   capabilities: a saved record is not a session, and a capability is only recorded
   when a session observed it. Wiring it into Device Center is the remaining step and
   needs the app to compile.
10. **Install ledger and slot accounting** — what went where under which identity;
    a three-app budget that warns and never deletes. Pure.
11. **UI integration** — Device Center, install progress, diagnostics. Needs the app
    to compile, which needs a Mac.

## 4. Interfaces to add

Sketches, not code, so the shapes can be argued about before they are written:

```swift
/// Every device operation goes through this, so a mock can stand in for a device.
public protocol DeviceServiceChannel: Sendable {
    func call(_ request: DeviceServiceRequest) async throws -> DeviceServiceResponse
}

public enum InstallationPhase: Sendable, Equatable {
    case notStarted, preparing, connecting, authenticating
    case transferring(progress: Double)
    case installing, verifying
    case completed, failed(InstallationFailure), cancelled
}

/// A pairing record is a credential; this says what is missing from it, never
/// that a device trusts it.
public enum PairingKeySetProblem: Error, Equatable {
    case missing(String), wrongType(String), tooLarge, unreadable
}
```

The rule that matters more than the shapes: **no type in this list may have a
method that reports success without a value to show for it.** A channel returns a
response or throws; a phase reaches `.completed` only from a verified reply.

## 5. Test strategy

| Unit | Runs here? | Fixture |
|---|---|---|
| Codecs | yes (Python gate + XCTest written) | bytes from the MIT reference implementation |
| Pairing key-set validation | XCTest written, unexecuted | two real formats, plus malformed variants |
| pair-verify | XCTest written, unexecuted | synthetic message pairs; real fixtures absent |
| Lockdown framing | XCTest written, unexecuted | plist dictionaries in a mock stream |
| Service contracts | XCTest written, unexecuted | mock channel with scripted replies |
| Install state machine | XCTest written, unexecuted | mock channel driving every transition and both terminals |
| Multi-device model | XCTest written, unexecuted | migration from a single-device store |
| Anything with a device | **no** | — |

Unexecuted is not passed. When a Mac is available, `swift test` and then the device
suite in `docs/engineering/physical-device-test-readiness.md` are the next steps.

## 6. Blockers, precisely

| Blocker | What it stops | Needed |
|---|---|---|
| No Swift toolchain here | compilation, XCTest | a Mac with Xcode 15+ |
| No iOS device | pair-verify, RSD, installs, JIT, LiveContainer | a device, a cable, a developer account |
| No public TLS-PSK API on iOS | the RemotePairing tunnel | platform capability, or a different transport |
| No recorded device traffic | honest pair-verify fixtures | one capture from a working client |

The last one is worth naming: without a capture, pair-verify can be written from
documentation and tested against messages I composed, which proves consistency and
not compatibility. That distinction is recorded in the audit rather than papered
over.

## 7. Provenance decisions

| Source | Decision |
|---|---|
| Permissively licensed Python source | One file reused: the OPACK codec, translated, with its licence text preserved under `KagiStoreKit/Dependencies`, an entry in `NOTICE`, and the upstream commit recorded in the provenance index. Three deltas documented in the file header. |
| Three restrictively licensed Swift/Rust projects | No code. Behaviour, architecture and failure modes only, as recorded in the audits. Even the file names were avoided in new code. |
| Anisette contract | Previously reimplemented from documented behaviour; no endpoint shipped. |

An open question for legal review, flagged rather than answered: whether a
behaviour-only reimplementation of the restricted projects' pairing and install
flows is entirely clear of their terms. KagiStore's position is the conservative one
— implement from public protocol documentation, and record the reasoning so a lawyer
can audit it later.

## 8. What "done" would look like

For each row of §2: implemented code, an executed test where one can be executed,
an honest "not device verified" until a record exists, and a registry row that agrees
with all of it. The registry and the evidence gate already enforce the last part;
the rest is the work listed in §3.
