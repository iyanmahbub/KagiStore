# Test strategy

## Swift tests (written; execution status in `validation-status.md`)

| Area | Where | What they pin down |
| --- | --- | --- |
| Pairing codec | `KagiStoreTests/DeviceTests/PairingCodecTests.swift` | Import validation, payload preservation, vault behaviour |
| OPACK | `DeviceTests/OPACKTests.swift` | Reference bytes, truncation, back-references |
| TLV8, SipHash | `DeviceTests` | Round trips, fragmentation, known vectors |
| Key-set audit | `DeviceTests/PairingKeySetAuditTests.swift` | Duplicates, DER shape, size cap, required keys |
| Device registry | `DeviceTests/DeviceRegistryTests.swift` | Stable identity, credential states, per-device attempts, reconciliation |
| Service channel | `DeviceTests/DeviceServiceChannelTests.swift` | Authorisation boundary, response shape, deadlines, cancellation, isolation |
| Control channel | `DeviceTests/RemotePairingFrameTests.swift` | Exact outbound bytes, malformed bodies, streaming, replay |
| Pairing store ↔ registry | `AppTests/PairingStoreDeviceTests.swift` | Real import/delete paths, audit surfacing, relaunch behaviour |
| Everything else | remainder of `KagiStoreTests` | Existing coverage of signing, IPA, sources, library, accounts |

Test doubles are labelled as such. `ScriptedDeviceChannel` says in its own documentation
that it is a recorder with a script and not evidence about a device.

## Repository checks (run in this environment)

- `scripts/swift_syntax.py --strict` — grammar parse of every Swift file.
- `scripts/check_repo.py` — token bans, subsystem membership, header shape.
- `scripts/rebrand.py --check` — header consistency.
- `scripts/tests` (unittest) — the checks' own tests.
- `scripts/check_website.py`, `scripts/check_site_data.py` — website consistency.
- `make check` — the aggregate preflight.

## Rules

- A test that cannot fail is not a test; every new one asserts a refusal or a state
  transition, not just a construction.
- Fixtures synthesised for a protocol are labelled as documents written to its shape, never
  as captures.
- No claim of device verification may rest on anything in this repository.
