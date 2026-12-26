# Cross-repository feature comparison

Four projects, one question each: does this feature exist, is it implemented or only
documented, what does it depend on, and may KagiStore reuse any of it?

Evidence labels are the ones defined in the [index](README.md). "Implemented" here
means *the repository contains code for it*, never "it was observed working".

## 1. Licences

| Project | Licence | Reuse | Note |
|---|---|---|---|
| BariStore | MIT, © 2026 contributors | **permitted with notice** | Python; the only reusable source |
| SideInstaller | "SideInstaller License", © 2026 FrizzleM | not permitted | custom, restrictive |
| AltLoad | "AltLoad License" v6.0, © 2026 mirazbakis | not permitted | custom, has a "Reusing code" clause |
| iLoaderX | SideInstaller License, © 2026 FrizzleM | not permitted | **derivative of SideInstaller** |

## 2. Language and placement

| Project | App language | Protocol work | Runs on |
|---|---|---|---|
| BariStore | Python (89 files) | in-process Python: `device/`, `pairing/`, `sign/` | the device, under a-Shell, as a local HTTP app |
| SideInstaller | Swift (110) + Rust (226) | split: a 2949-line Swift class and a Rust core | the device, plus Rust FFI |
| AltLoad | Swift (119) + Rust (25) + one dylib | Rust core; Swift UI | the device |
| iLoaderX | Swift (122) + Rust (226) | inherited from SideInstaller | the device |

## 3. Feature by feature

Legend: **Y** = code present, **D** = documented only, **—** = not found by this
audit, **?** = could not establish. "Files" counts are files containing the marker,
not proofs of implementation.

| Feature | BariStore | SideInstaller | AltLoad | iLoaderX |
|---|---|---|---|---|
| GrandSlam sign-in | Y (`apple/gsa.py`, 875) | Y (`GrandSlam` 3 files; Rust `account.rs` 1404) | Y (Rust `install/signin.rs`; marker 0 in Swift) | Y (inherited) |
| SRP-6a | Y (`srp.py`, both roles) | Y (marker 2) | Y (Rust) | Y (inherited) |
| Anisette | Y (`apple/anisette.py`, 474) | Y (23 files) | Y (25 files) | Y (23 files) |
| Developer portal / certs | Y (`apple/portal.py`, 404) | Y (`certs.rs` 628, `p12.rs` 395) | Y (`signing/`, portal view) | Y (inherited) |
| Codsign / Mach-O | Y (`sign/codesign.py`, 573; `bundle.py`, 968) | Y (`entitlements.rs`, tests) | Y (Rust `install/macho.rs`, `cert_sign.rs`) | Y (inherited) |
| Pairing record import | Y | Y | Y ("RPPairing file") | Y |
| pair-setup / pair-verify | Y (`pairing/flow.py`, `device/rppairing.py`) | Y (`pairing.rs`, `pair_verify_tests.rs`) | Y (Rust) | Y (inherited) |
| OPACK / TLV8 / SipHash | Y (172 / 41 / 48) | ? | ? | ? |
| mDNS advertisement | Y (`pairing/announcer.py`, `mdns.py`) | ? | Y (`announce.rs`) | Y + **unicast** (`UnicastMDNS`) |
| TLS-PSK CDTunnel | Y (`device/tls_psk.py`, 221) | Y (marker) | Y (documented "CDTunnel") | Y (inherited) |
| Userspace TCP stack | Y (`device/tcp.py`, 398) | ? | Y (documented) | Y (inherited) |
| RSD service map | Y (`device/services.py`, `xpc.py`) | Y (7 files) | Y (documented handshake) | Y (10 files) |
| installation_proxy | Y (`device/services.py`) | Y (6 files) | Y (Rust, documented) | Y (7 files) |
| AFC | Y | Y (6) | Y (Rust) | Y (6) |
| misagent | Y | Y (4) | Y (Rust) | Y (6) |
| Loopback VPN | Y (documented, `10.7.0.1`) | Y (WireGuard, 20 files) | Y (`loopback.rs`, WireGuard, documented) | Y (inherited) |
| JIT via debugserver | Y (`device/jit.py` 764, `jsjit.py` 342) | Y (26 files; `DebugServerSession`) | Y (27 files; Rust `install/jit.rs`) | Y (30 files, `JITShortcuts`) |
| LiveContainer enumeration | Y (`lcapps.py` 401, via house_arrest) | Y (38 files) | Y (5 files) | Y (39 files) |
| Free-account slot management | ? | ? | Y (documented "juggling") | ? |
| Multi-device records | Y (`devices.py` 518) | ? | ? | Y (`DeviceTargets`, `DevicesView`) |
| Live Activity for progress | — | Y (`ios-live-activity/`) | ? | Y (inherited) |

## 4. Where independent sources agree

Agreement between two unrelated codebases is the strongest evidence available in
this exercise that a pipeline is real — and it is still not evidence that KagiStore
can perform it.

1. **The transport pipeline.** BariStore (`device/session.py`) and AltLoad
   (`core/src/install/mod.rs`) independently describe the same four stages: loopback
   tunnel → RemotePairing on port 49152 → TLS-PSK "CDTunnel" → userspace TCP + RSD.
   One is Python, the other Rust; neither cites the other.
2. **JIT via debugserver.** BariStore (`device/jit.py`) and AltLoad
   (`core/src/install/jit.rs`) both describe attaching `debugserver`, and both handle
   devices that check executable pages by answering `brk` requests from a script.
3. **Wi-Fi is required.** BariStore states it explicitly (device services refuse the
   loopback connection over cellular); AltLoad's docs imply it by routing everything
   through LocalDevVPN. KagiStore should state it too, before an attempt.
4. **LiveContainer is read, not installed.** BariStore's `lcapps.py` reads
   LiveContainer's own container through `house_arrest`; it does not put apps inside
   LiveContainer by itself. Nothing in these audits shows a project that can install
   *into* LiveContainer without LiveContainer's cooperation.

## 5. Unique capabilities

| Capability | Only in |
|---|---|
| Full Python protocol stack with per-module documentation | BariStore |
| Rust↔Swift FFI for protocol work, with a header check | SideInstaller |
| Prebuilt sign-in dylib for other apps | AltLoad |
| Unicast mDNS discovery | iLoaderX |
| Free-account slot juggling | AltLoad |
| Install ledger / multi-device targeting | iLoaderX |
| Pairing Live Activity | SideInstaller (inherited by iLoaderX) |

## 6. Duplicated capabilities (do not double-count)

iLoaderX duplicates SideInstaller almost entirely — 122 files against 110, the same
Rust module count, the same licence, and the same tests plus four. Any claim of the
form "two projects implement X" is false where X is SideInstaller's.

## 7. What KagiStore should build next, without a device

Ranked by verifiability, not by ambition:

1. **OPACK codec** (BariStore documents the interning rule; the format is pure).
2. **TLV8 codec** (framing only).
3. **SipHash-2-4** (published vectors make a port checkable to the bit).
4. **Pairing-record key-set validation** for both formats, on top of the existing
   `PairingRecord.importPlist`.
5. **Install state machine** with typed states and a mock transport (AltLoad's own
   enumeration is the natural vocabulary; the logic is ours).
6. **Service call contracts** for `installation_proxy`, `misagent`, `AFC` as
   protocols, tested against a mock, never against a device claim.
7. **Multi-device model** and an install ledger.
8. **Slot accounting** that warns and never deletes.

What cannot be done here, by any amount of code: TLS-PSK (no public iOS API),
pair-verify against a live device, RSD negotiation, real installs, real JIT, real
LaunchContainer hand-off. Those stay unimplemented and labelled, and
`docs/engineering/device-evidence/` stays empty until someone runs them on hardware.
