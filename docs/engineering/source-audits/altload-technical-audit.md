# AltLoad — technical audit

- Repository: `https://github.com/mirazbakis/AltLoad`
- Commit: `1282eb48d5342766f497f9b61b69d51ae79f2507` (tarball SHA-256 re-verified)
- Licence: **"AltLoad License", Version 6.0, November 2026, © 2026 mirazbakis** —
  sections include *What you may do*, *Distribution*, **"Reusing code"**,
  *No commercial use*, *Name and identity*, *Protecting users*, *Third-party
  components* [OBS headings]. Custom, restrictive. The earlier review in this
  repository read it as permitting portions only for a non-commercial project that
  is not the software or a substantially similar app, with notices and prescribed
  credit [OBS in `docs/engineering/source-provenance-index.md`]. KagiStore relies on
  none of that permission.
- Size: 119 Swift files, 25 Rust files, 1 Python file [OBS]

**Reuse boundary.** Same as the other restrictive sources: structure, documented
behaviour, failure modes and prerequisites were read; nothing was copied. AltLoad's
licence has a clause about reusing code, which is precisely why this audit quotes
only its own documentation and never its implementations.

What makes AltLoad worth auditing anyway: it is the only one of the four that
separates the *computer-side* role (AltServer) from the *device-side* role in one
codebase and documents the boundary between them explicitly.

## 1. Shape

```
altload/
├── core/            Rust: the protocol and install work, plus a sign-in dylib
│   ├── src/         announce.rs, lib.rs, loopback.rs, install/*.rs
│   ├── signin/      SignIn.m, build.sh, AltLoadSignIn.dylib
│   └── tests/       Rust tests
├── ios/App/         SwiftUI application
│   └── Core/        Account, AltServer, Device, Install, JIT, Logging, Pairing, Shortcuts
├── signing/         certs, scripts, source-news.json
├── site/            its own website
└── altpair/         empty in this tarball [OBS]
```

`core/signin/` contains a **prebuilt Mach-O dylib** (`AltLoadSignIn.dylib`) beside
objective-C source and a build script [OBS]. A binary artefact of that kind cannot
be audited by reading it, and none of its behaviour may be relied on here [UNK:
what the dylib exports and whether the committed build matches the committed
source].

The Swift application is much more evenly divided than SideInstaller's [OBS]:

| File | Lines |
|---|---|
| `ios/App/Core/Install/InstallController.swift` | 1984 |
| `ios/App/Features/Install/InstallFlowView.swift` | 976 |
| `ios/App/UI/Components.swift` | 776 |
| `ios/App/Core/Install/StoreCatalog.swift` | 713 |
| `ios/App/Features/Tools/CertificatesView.swift` | 686 |
| `ios/App/Features/Settings/SettingsView.swift` | 671 |
| `ios/App/Core/AltServer/AltServerHost.swift` | 602 |
| `ios/App/Core/Pairing/PairingController.swift` | 420 |
| `ios/App/Features/Install/VPNGuideView.swift` | 420 |

Feature markers across Swift files [OBS by grep]: `JIT` 27, `anisette` 25,
`WireGuard` 11, `RemotePairing` 9, `LiveContainer` 5, `lockdown` 2,
`installation_proxy` 1, `AFC` 1, `misagent` 1 — and **`GrandSlam` 0, `SRP` 0,
`RSD` 0, `TLS` 0**. That distribution is the second finding of this audit: the
cryptographic and tunnel work lives in Rust, and the Swift layer talks to it
through an FFI boundary rather than reimplementing it.

## 2. The pipeline, as its own documentation states it

`core/src/install/mod.rs` describes the on-device version of what AltServer does
from a computer [DOC]:

> 1. Sign in to the user's Apple ID (GrandSlam SRP + anisette headers), falling back
>    to the next anisette server when Apple rejects one.
> 2. Open a tunnel to *this* iPhone: through LocalDevVPN (which reflects packets sent
>    to `10.7.0.1` back into the device), connect to its own RemotePairing service on
>    port `49152` with the RPPairing file from the Pair tab, pair-verify, ask it for a
>    TCP listener, wrap that in the TLS-PSK "CDTunnel", run a userspace TCP stack over
>    it and do the RemoteServiceDiscovery handshake.

This is the same four-stage pipeline BariStore documents (§2 of its audit), stated
in different words by an independent project. Two independent descriptions of the
same pipeline is the strongest evidence in this whole exercise that the pipeline is
real — while still not being evidence that KagiStore can perform it.

`core/src/install/device.rs` adds what the tunnel is *for* [DOC]:

> Device operations over the same LocalDevVPN → RemotePairing → RSD tunnel that
> installs use, without an Apple ID. […] These ops do what AltServer's
> `ALTDeviceManager` does with libimobiledevice (`installation_proxy`, AFC,
> `misagent`), including its free-account profile juggling for the 3-active-apps
> limit.

Three consequences worth recording:

1. **Install operations do not need an Apple Account.** Signing does; putting a
   signed package on the device does not. KagiStore's registry already separates
   `account` from `channel`; this is the source that confirms the split is real.
2. **The free-account limit is enforced by juggling profiles**, i.e. by removing and
   reinstalling provisioning profiles around a 3-slot budget — not by anything in
   the UI. KagiStore's `FreeDeveloperProfileAppLimit` *parses* the device's refusal;
   it does not manage slots.
3. `installation_proxy`, AFC and `misagent` are used as a set, which matches the
   classic division of labour: install, copy, profiles.

`core/src/install/signin.rs` documents a boundary that has nothing to do with
protocols and everything to do with user safety [DOC]: the Apple ID of an install
is handed to the app it installed, via a small library that moves the sign-in file
into the target app's own storage on first launch and then deletes it, because
AltStore/SideStore/Catalyst keep theirs in the Keychain and their database. The
module states plainly that no other app is ever given the password. KagiStore's
position is stricter still: credentials never leave the app that collected them,
and there is no hand-off path in the code at all.

`core/src/loopback.rs` documents the tunnel's stewardship [DOC]: AltLoad's loopback
is the other end of the "AltLoad" tunnel in the WireGuard app, using the same keys,
addresses and port as SideStore's `em_proxy`, so whichever app is open answers it.
That is a compatibility arrangement between applications, and a reminder that this
kind of tunnel is a *shared device-wide resource*, not something a single app
privately owns.

## 3. JIT

`core/src/install/jit.rs` [DOC]: JIT sessions are "an app launched (or found) and
held by debugserver, driven one packet at a time from Swift, where a JavaScript
script decides what to send". Being attached once is enough for most apps because
the process then counts as debugged and may map executable memory; on devices that
check each executable page, emulators stop on `brk` instructions and ask the
attached debugger to prepare memory. The script decides what to answer.

That is the same mechanism BariStore describes (debugserver + `brk` handling), with
the script surface exposed to the user as an importable file [DOC]. Two independent
projects agreeing on debugserver as the JIT vector is the useful part of the
finding; the script contents are implementation expression and were not read for
reuse.

## 4. KagiStore comparison

| Capability | AltLoad | KagiStore today |
|---|---|---|
| On-device signing (certificate + entitlements + Mach-O) | yes, in Rust | yes, three engines in Swift |
| Apple Account sign-in with anisette fallback | yes | yes (existing), no endpoint shipped |
| Pairing record import | yes ("Pairing tab", RPPairing file) | yes, with typed validation |
| Authenticated transport / RSD / TLS-PSK | yes, Rust | **no** |
| installation_proxy + AFC + misagent | yes, Rust | **no** |
| Loopback tunnel via WireGuard | yes | **no** |
| Free-account slot management (3 apps) | yes | **no** — the refusal is parsed, not prevented |
| LiveContainer | 5 files touch it [INF] | **no** |
| JIT via debugserver | yes | **no** |

The row that is easy to miss and worth naming: KagiStore can *explain* the
three-app limit but cannot *avoid* it. AltLoad can. Preventing it means removing
profiles the user did not choose, which is a product decision KagiStore has not
made and should not make silently.

## 5. Independent implementation requirements

Implementable without this repository, and without hardware, in order:

1. **Install state machine** — the enumerations (`notStarted` … `completed`,
   `failed`, `cancelled`) and the rule that a transfer is not an install. This is
   pure logic and testable; it is the piece KagiStore lacks most.
2. **Service call contracts** — typed request/response shapes for
   `installation_proxy` install, `misagent` profile install and `AFC` file copy, as
   protocols with a mock transport, so the state machine can be driven end to end.
3. **Slot accounting** — a model of the three-app budget computed from installed
   profile data, which can *warn* without deleting anything.
4. **Prerequisite reporting** — the Wi-Fi/loopback/VPN requirement, stated before
   the attempt, as BariStore does.

Blocked, and to be labelled as such: TLS-PSK, RSD, pair-verify against a live
device, and anything requiring the loopback tunnel.

## 6. Evidence limits

- No build, no execution, no Rust tests run. Module roles come from their own
  docstrings ([DOC]) or from names ([INF]), and both labels appear above.
- `altpair/` is empty in the tarball: possibly a submodule that codeload does not
  include [INF]. Any claim about what it contains would be invention.
- The shipped dylib is unaudited binary. KagiStore has no use for it: nothing in
  this project may be loaded as a binary dependency.
