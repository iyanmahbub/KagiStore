# Implementation status

Statuses are separate on purpose. `Implemented` means the code exists and is wired into a
call site. `Unit-tested` means tests were written — `validation/validation-status.md` says
whether they ever ran.

| Component | Implemented | Integrated | Unit-tested | Build-verified | Device-verified |
| --- | --- | --- | --- | --- | --- |
| OPACK codec | yes | pairing record payload | written | no | no |
| TLV8, SipHash-2-4 | yes | pairing, control channel | written | no | no |
| Pairing import/validation/migration | yes | Pairing screen, Device Center | written | no | no |
| Pairing key-set audit | yes | import path, Device Center, session grant | written | no | no |
| Device registry + reconciliation | yes | `PairingStore`, Device Center | written | no | no |
| Control-channel frame codec | yes | library (no live transport) | written | no | no |
| Device session authorisation | yes | library (no live transport) | written | no | no |
| Device service coordinator (deadlines, cancellation, response validation) | yes | library (no live transport) | written | no | no |
| Install queue, pipeline, target selection | yes | Downloads, install flow | written | no | no |
| Signing engines (Core/Native/Standard) | yes | signing flow | written | no | no |
| Certificate provider (key match, window, purpose, team, chain) | yes | `SigningEligibility` gate, all engines | written | no | no |
| Profile validator (kind, coverage, team, prefix, certificate, device) | yes | `SigningEligibility` gate, main and nested | written | no | no |
| IPA/TIPA inspection, library lifecycle | yes | Library, import | written | no | no |
| Sources, catalog, updates | yes | Today/Games/Apps/Search | written | no | no |
| Release publishing and measurement (`scripts/publish_release.py`) | yes | `releases.json`, site build, release gate | 13 executed | n/a (Python) | n/a |
| iPhone-only first-install route | yes | install page, method registry, compatibility copy | site + data checks executed | n/a | no |
| Automatic release → website pipeline | yes | `publish-release.yml`, `release.yml`, site build | 32 executed (Python) | n/a | not run on GitHub |
| First-installation route evaluator | yes | `FirstInstallationEvaluator.swift`, site registry | 14 executed (Python gate) + 8 Swift tests written, not compiled | n/a | no device |
| Import → signer → install handoff | yes | `SignerHandoff.swift`, `SignerHandoffStore`, `SignerHandoffSection` | 9 executed (Python gate) + 8 Swift tests written, not compiled | n/a | no device, no signer |
| First-installation screen | yes | `FirstInstallationSection.swift`, `FirstInstallationStore.swift`, `AppEnvironment`, `KagiStoreApp`, `InstallationView` | wiring asserted by the gate | n/a | not run in Simulator |
| Release wiring preflight + rehearsal | yes | `scripts/preflight.sh`, `workflow_dispatch` dry run | 25 executed (Python) | n/a | `--remote` reports default-branch and Actions-permission blockers |
| A published IPA artifact | **no** — nothing to publish | — | — | — | — |
| Apple Account auth, Anisette, App Store Connect | yes | Accounts, device registration | written | **no** — no network or device evidence | no |
| Pair-verify handshake | **no** — components only | — | — | — | — |
| RemotePairing tunnel (TLS-PSK) | **no** | — | — | — | — |
| RSD service discovery | **no** | — | — | — | — |
| installation_proxy / AFC / misagent clients | **no** | — | — | — | — |
| JIT enablement | **no** | — | — | — | — |
| LiveContainer execution | **no** | — | — | — | — |
| Backup/restore end to end | partial | library recovery | written | no | no |

## Notes that stop the table lying

- Nothing in this repository has been compiled in this environment. There is no Swift
  toolchain, so `Build-verified` is `no` for every row, including code that has been in
  the tree for months.
- Tests are written, not passed. The Python repository checks do run; the Swift tests do
  not.
- The device service layer is deliberately unwired to a UI action: wiring it without a
  transport would only produce a button that cannot work.
