# SideInstaller — technical audit

- Repository: `https://github.com/FrizzleM/SideInstaller`
- Commit: `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` (tarball SHA-256 re-verified)
- Licence: **"SideInstaller License", © 2026 FrizzleM** — a custom licence with
  sections *Definitions*, *Grant of Rights*, *Restrictions*, *Attribution*,
  *Termination*, *Disclaimer of Warranty and Liability* [OBS]. Not an OSI licence.
  An earlier path-scoped review in this repository read it as permitting personal,
  educational, non-commercial use *with attribution and marked changes*, and
  prohibiting commercial use and redistribution of official releases [OBS in
  `docs/engineering/source-provenance-index.md`]. That is a reading, not advice:
  KagiStore takes nothing from this project either way.
- Size: 110 Swift files, 226 Rust files, 4 Python files [OBS]
- Ships: `ios-app/`, `rust-core/`, `ios-live-activity/`, `ios-tests/`,
  `SideInstallerDNS.mobileconfig`, `frizzlem.json` (a source feed), `project.yml`,
  `scripts/`, a side-loaded ElleKit copy under `ios-app/ElleKit` [OBS]

**Reuse boundary.** This audit records structure, responsibilities, call shape and
documented behaviour. No code, identifier-level algorithm or expression from this
repository was copied into KagiStore, and none may be without permission. Where an
idea is adopted, §9 records that it was re-derived.

## 1. Shape

The Swift application is dominated by a handful of very large files [OBS]:

| File | Lines | What it appears to own | Label |
|---|---|---|---|
| `ios-app/Engine.swift` | 6358 | the whole install/sign/auth engine | [OBS] size; [INF] role |
| `ios-app/SideBySideView.swift` | 3318 | the side-by-side install UI | [OBS] size |
| `ios-app/DeviceConnection.swift` | 2949 | exactly two types: `final class DeviceConnection` and `final class DebugServerSession` | [OBS] — `grep '^final class\|^class\|^struct\|^enum\|^actor'` returns those two lines |
| `ios-app/SideStoreDownloader.swift` | 2814 | source feed download and caching | [OBS] size |
| `ios-app/LocationView.swift` | 2659 | the spoofing/location screen | [OBS] size |
| `ios-app/ContentView.swift` | 1985 | root navigation | [OBS] size |
| `*Strings.swift` × 10+ | ~1900 each | localisation tables as Swift source | [OBS] |

That distribution is itself the audit's first finding: the protocol work is not
split into small services on the Swift side. One class spans discovery, pairing,
transport and service calls, and a second class owns the debug-server session that
JIT needs. Feature markers appear across many files [OBS, file counts by grep]:
`lockdown` 25, `LiveContainer` 38, `JIT` 26, `anisette` 23, `WireGuard` 20,
`RemotePairing` 10, `RSD` 7, `installation_proxy` 6, `AFC` 6, `TLS` 6,
`misagent` 4, `GrandSlam` 3, `SRP` 2.

## 2. The Rust core

`rust-core/src` holds 8992 lines across 17 modules [OBS]. The modules that matter
for protocol work, with sizes and roles inferred from names and call sites:

| Module | Lines | Role | Label |
|---|---|---|---|
| `account.rs` | 1404 | Apple Account flows | [OBS] name; [INF] role |
| `pairing_port.rs` | 1055 | the port a pairing listener is bound to | [OBS] name; [INF] role |
| `identity.rs` | 988 | host/device identity material | [OBS] |
| `wireguard.rs` | 896 | the loopback tunnel | [OBS] |
| `pairing.rs` | 855 | pair-setup / pair-verify | [OBS] |
| `lib.rs` | 651 | FFI surface | [OBS] |
| `certs.rs` | 628 | certificate handling | [OBS] |
| `apple_session.rs` | 548 | session/token state | [OBS] |
| `p12.rs` | 395 | PKCS#12 | [OBS] |
| `team.rs` | 374 | team selection | [OBS] |
| `deb.rs` | 332 | `.deb` packages | [OBS] |
| `entitlements.rs` | 308 | entitlement plists | [OBS] |
| `pair_verify_tests.rs` | 170 | pair-verify test module compiled beside the code | [OBS] |

`scripts/check_ffi_header.py` exists, which is evidence that the Swift↔Rust
boundary is guarded by a check rather than by hand [OBS file]; the check itself was
not read in detail [UNK: whether it compares the generated header or asserts a
committed one].

## 3. Tests

`ios-tests/` contains Swift test files whose names state the subject [OBS]:
`AccountStoreTests`, `AnisetteServersTests`, `BundledCertificateTests`,
`CertificateHandoffTests`, `CodeSignatureTests`, **`DirectLockdownTransportTests`**,
`EngineRulesTests`, `FailureMessagesTests`, `InstallActivityTests`,
`InstallPairingTests`, plus localisation/asset tests.

Two are architecturally interesting:

- `DirectLockdownTransportTests` — the lockdown transport is testable without a
  device, which sets the bar for KagiStore: a transport that cannot be exercised
  against a mock is a transport whose failure modes are unknown.
- `FailureMessagesTests` — the app treats readable failure text as a tested
  product surface, not as incidental string interpolation.

It was **not** verified whether these tests pass, or whether they need a device.
[UNK: CI configuration was not run or read.]

`scripts/test-rust.sh` exists, so the Rust side has its own runner [OBS file].

## 4. Services and protocol surface

Nothing here was executed, so every protocol statement is **[DOC] via names and
call sites**, not observation. What can be said:

- The service names `installation_proxy`, `AFC` and `misagent` appear [OBS by grep],
  which means the install path uses the same three Lockdown services a desktop
  tool would: install an application, copy files into an app container, install or
  remove provisioning profiles.
- `RSD` and `RemotePairing` appear separately from `lockdown`, i.e. modern
  service discovery is not conflated with the classic protocol [OBS].
- `WireGuard` appears in 20 files, and `ios-live-activity/` exists separately: the
  loopback tunnel and a pairing/install progress Live Activity [OBS directories].

## 5. KagiStore comparison

| Capability | SideInstaller | KagiStore today |
|---|---|---|
| Pairing record import + validation | yes | yes (`PairingRecord.importPlist`, typed errors, 1 MB cap) |
| Authenticated device transport | yes (Swift class + Rust core) | **no** — modelled as unavailable with a reason |
| installation_proxy / AFC / misagent | yes | **no** |
| RSD / RemotePairing service map | yes | **no** |
| Loopback tunnel | yes (WireGuard) | **no** — VPN interface detection only, kept distinct |
| Live Activity for install/pairing progress | yes | no |
| Mapped, tested failure messages | yes (`FailureMessagesTests`) | partial — `InstallFailureExplainer` exists |
| Three signing engines with explicit fallback | **no** (single engine) | yes |
| Profile-grant-only entitlement policy | [UNK] | yes, enforced |

The last two rows are the reason KagiStore should not have been rewritten to look
like this project: its engine architecture and entitlement policy are stricter.

## 6. Operation sequences that are documented well enough to reimplement

Only in outline, and only where the audit is confident:

1. **Install**: source → download package → sign with selected identity → open
   device session → `installation_proxy` install → report progress → on failure,
   map the device's message to a readable explanation. [INF from module and marker
   distribution; not traced function by function]
2. **Pairing**: advertise/reach the pairing service → pair-setup or pair-verify →
   persist the record → later reuse it to open a session. [INF]
3. **JIT**: launch under `debugserver`, keep the session, translate `brk` requests
   into memory preparation. [OBS: a `DebugServerSession` type exists; INF for the rest]

A function-level trace was not performed: the entry class is 2949 lines, and
tracing it without a debugger or a build produces a narrative rather than evidence.

## 7. Independent implementation requirements (clean room)

Reimplementable without this repository, in order of verifiability:

1. **Transport protocol boundary**: separate discovery, pairing, session and
   service-call states, each with typed errors, so a mock can stand in for the last
   one. KagiStore already has `DeviceLink`; what is missing is the lockdown/RSD
   call layer behind it.
2. **Failure mapping**: a table from device error strings to explanations, kept as
   data with tests, in the spirit of `FailureMessagesTests` but written from
   KagiStore's own code paths.
3. **Progress surface**: a Live Activity for a long install is a product decision
   that costs nothing protocol-wise and can be built and tested on-device later.

Not reimplementable here: the Rust↔Swift FFI layout, the WireGuard tunnel
configuration, and indeed anything that must run on iOS with the right
entitlements.

## 8. Evidence limits

- No build, no test run, no execution. Counts and type names are exact; roles are
  marked [INF] where they came from file names.
- The licence text was read, not interpreted by counsel. Its "Restrictions" idea —
  that reuse needs permission — is treated as absolute here. An open question for
  review: whether the licence's attribution clause would even permit a
  behaviour-only reimplementation; KagiStore's position is that it is safer to
  reimplement from public protocol documentation alone, which is what §7 describes.
