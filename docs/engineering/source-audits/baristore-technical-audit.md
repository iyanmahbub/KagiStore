# BariStore — technical audit

- Repository: `https://github.com/barismd/BariStore`
- Commit: `2fd0900a4e363a0556179a7af061876d6e8e6f2f` (tarball SHA-256 re-verified against codeload)
- Licence: MIT, `LICENSE` — *"Copyright (c) 2026 BariStore contributors"*. Permits reuse with notice.
- Language: Python 3 (89 files), no Swift, no Rust in this tree [OBS]
- Runs: on the device itself, under a-Shell, as a local HTTP application [DOC]

BariStore is the only one of the four sources whose licence allows reuse, and the
only one written in a language that says exactly what each step of the protocol
does. It is also the only one that documents its own wire-level decisions inline,
which is why this audit can quote specifics instead of describing shapes.

## 1. Shape of the project

`baristore/` is a single Python package. The largest modules, by line count [OBS]:

| Module | Lines | Role as documented | Label |
|---|---|---|---|
| `app.py` | 3718 | the HTTP application; 206 functions, route table and screens | [OBS] |
| `modules.py` | 1613 | module registry and menu composition | [OBS] |
| `web.py` | 1093 | page rendering, 41 functions | [OBS] |
| `install.py` | 1084 | install orchestration, 61 functions | [OBS] |
| `bridge.py` | 1048 | bridge between the HTTP app and the a-Shell host | [OBS] |
| `store.py` | 1024 | source/app catalogue, 70 functions | [OBS] |
| `apple/gsa.py` | 875 | GrandSlam client, 51 functions | [OBS] |
| `main.py` | 686 | entry point, 37 functions | [OBS] |
| `http.py` | 703 | HTTP plumbing, 50 functions | [OBS] |

The device and signing layers are carved into subpackages:

| Package | Files | Notable members |
|---|---|---|
| `device/` | 8 | `session.py` 718, `jit.py` 764, `tcp.py` 398, `services.py` 373, `xpc.py` 358, `jsjit.py` 342, `rppairing.py` 316, `tls_psk.py` 221 |
| `pairing/` | 10 | `announcer.py` 334, `opack.py` 172, `mdns.py` 115, `identity.py` 105, `netinfo.py` 214, `tlv8.py` 41, `siphash.py` 48 |
| `apple/` | 3 | `anisette.py` 474, `gsa.py` 875, `portal.py` 404 |
| `sign/` | 5 | `bundle.py` 968, `codesign.py` 573, `p12.py` 350, `zipwriter.py` 179 |
| top level | — | `srp.py` 153, `crypto.py` 128, `der.py` 178, `lcapps.py` 401, `enterprise.py` 307, `doctor.py` 250, `devices.py` 518 |

## 2. The device session (the part that matters most)

`device/session.py` opens with the clearest statement of the architecture found
in any of the four projects [DOC]:

> One live connection to this device: control channel + TLS-PSK CDTunnel + our TCP
> stack + RSD service map. A loopback VPN hands what is sent to `10.7.0.1` back to
> the device: its own RemotePairing service (port `49152`, or another dynamic port).

Read as a pipeline, that is four stages [DOC] + [INF from the module list]:

1. **Loopback VPN** carries packets a local app sends to `10.7.0.1` back into the
   device's own network stack.
2. **RemotePairing** (`device/rppairing.py`) runs pair-verify against the saved
   record, then asks the device for a TCP listener.
3. **TLS-PSK** (`device/tls_psk.py`) wraps that listener.
4. **A userspace TCP stack** (`device/tcp.py`) runs inside the tunnel, and
   **RSD** (`device/services.py`, `device/xpc.py`) maps services over it.

Same docstring states a constraint that no other source mentions explicitly: on
mobile data the loopback VPN carries the connection but the device's services
refuse it, so installing and refreshing need Wi-Fi, and that is reported before any
port is probed [DOC]. That is a user-visible precondition worth copying in
substance.

### 2.1 TLS-PSK specifics

`device/tls_psk.py` documents, and its constants match [OBS]:

- TLS 1.2 with a pre-shared key, RFC 4279 [SPEC].
- Two suites: `TLS_PSK_WITH_AES_256_CBC_SHA384` (`0x00AF`, preferred) and
  `TLS_PSK_WITH_AES_128_CBC_SHA` (`0x008C`) [DOC].
- **Empty PSK identity**; the PSK itself is the X25519 secret from pair-verify [DOC].
- Client side only; the read and write halves are usable from two threads at once [DOC].

`VERSION = b"\x03\x03"`, `MAX_PLAINTEXT = 16384`, content types 20/21/22/23 [OBS].

### 2.2 RemotePairing specifics

`device/rppairing.py` [DOC]: pair-verify with the saved record, then a request for a
TCP tunnel listener; message shapes and key derivation follow `jkcoxson/idevice`,
**wire version 19**, one sequence counter shared by plain and encrypted messages,
with the X25519 secret used as the TLS-PSK. `WIRE_VERSION = 19` [OBS]. The module
imports `opack` and `tlv8`, so the pair-verify messages are OPACK-encoded
dictionaries carrying TLV8 fields [OBS]. TLV authentication codes are enumerated in
a comment: `2` = wrong code, `3` = wait, `5` = too many tries, `6` = unavailable,
`7` = busy [OBS].

### 2.3 OPACK

`pairing/opack.py` [DOC]: Apple's compact binary encoding for pair-setup M5/M6.
Values map to Python bool/int/float/str/bytes/list/dict. Decoding keeps a
back-reference table: every out-of-line scalar is interned on first appearance and
tags `0xA0..0xC4` point back into it; inline integers and collections are never
interned, "as idevice documents". The length ladder is inline up to `0x20`, then one
byte, then wider encodings [OBS in `_len`].

This is the single most reusable piece of protocol machinery in the four
repositories: a pure codec, no I/O, fully specified by its own module.

## 3. Pairing

| Module | What it does | Label |
|---|---|---|
| `pairing/identity.py` | host identity and pairing record model; `Peer`, `HostIdentity` | [OBS] |
| `pairing/flow.py` | the pair-setup conversation | [OBS] |
| `pairing/announcer.py` | mDNS advertisement so the device can see this host | [OBS] |
| `pairing/mdns.py` | record encoding/decoding for the advertisement | [OBS] |
| `pairing/netinfo.py` | local addresses to advertise | [OBS] |
| `pairing/tlv8.py` | TLV8 framing, 41 lines | [OBS] |
| `pairing/siphash.py` | SipHash-2-4, 48 lines | [OBS] |
| `pairing/ways.py` | the ways a device can be paired, as a menu | [OBS] |

`srp.py` implements both roles [DOC]: **server** for Apple pair-setup (3072-bit
group, SHA-512, user `Pair-Setup`) and **client** for GrandSlam (2048-bit group,
SHA-256), with the exact conventions listed — `k = H(N | PAD(g))`,
`u = H(PAD(A) | PAD(B))`, `K = H(S)`, `M1`, `M2`, and the note that `g'` is `g` for
pair-setup but `PAD(g)` for GrandSlam, because using `H(g)` makes Apple answer
`-22406` ("enter the correct password") [DOC]. Those constants are directly
checkable against RFC 5054 [SPEC].

## 4. Anisette

`apple/anisette.py` [DOC]: anisette v3, headers minted by a remote server that runs
Apple's ADI. The server never sees the Apple ID or the password — it receives a
random keychain identifier and relays Apple's provisioning blobs. Two facts the
module records about Apple's current behaviour:

- Servers on Apple's Android ADI library produce `-80046` at the token request, so
  only macOS- and Windows-library servers are used [DOC].
- A Mac older than 10.13 is answered `-23782`/`-22406` for some accounts [DOC].
- An identity is provisioned under the client info it signs in with, so **each
  (server, client info) pair keeps its own identity** [DOC]. This is the single rule
  KagiStore already implements.

## 5. JIT

`device/jit.py` [DOC] describes the whole dependency chain, and it is the most
specific JIT description among the four:

1. **Developer Disk Image**: on iOS 26.4+ a cryptex, installed through
   `com.apple.security.cryptexd.remote` with a Cryptex1 ticket signed by Apple's TSS
   for that device; image files come from `doronz88/DeveloperDiskImage`.
2. The app is launched through CoreDevice's app service (launched stopped when it
   asks for JIT itself).
3. **debugserver** (`com.apple.internal.dt.remote.debugproxy`) attaches once the
   image is present. On devices with TXM, apps that ask for JIT memory
   (`brk #0xf00d`, `brk #0x69`) are served by scripts; any other app is detached
   at once, which is all JIT needs there.

`device/jsjit.py` (342 lines) holds the script side. Neither module can be checked
here: both end in a handshake with hardware.

## 6. LiveContainer

`lcapps.py` [DOC]: LiveContainer's apps are read **through house_arrest**, as
LiveContainer itself lists them — each `Documents/Applications/*.app`, its
`Info.plist`, `LCAppInfo.plist` and `_icon`. Hidden and locked apps are excluded
because LiveContainer asks for Face ID first; apps shared with LiveContainer's
copies live in its app group, which `house_arrest` does not open, so they are not
shown. An app runs with JIT the way LiveContainer's own JIT launch does: LiveContainer
started under the debugger with the app's folder selected, read by
`LiveContainerMain` from the launch argument `-selected FOLDER`; an app that has
never run gets its data container created first (`give_container`) [DOC].

## 7. What KagiStore has, and what it does not

| Capability | BariStore | KagiStore today |
|---|---|---|
| Anisette endpoint validation, one identity per (server, client info) | yes | **yes** — `docs/website/data/anisette.json` + gate; no endpoint shipped |
| GrandSlam / SRP-6a client | yes | yes (existing `Accounts` module), untested here |
| Pairing record parse/validate | yes (own model) | yes — `PairingRecord.importPlist`, 1 MB cap, typed errors |
| mDNS advertisement, TLV8, SipHash, OPACK | yes | **no** |
| pair-verify state machine | yes | **no** |
| TLS-PSK transport, userspace TCP, RSD | yes | **no** |
| installation_proxy over that stack | yes (`device/services.py`) | **no** |
| LiveContainer enumeration via house_arrest | yes | **no** |
| JIT via cryptex + debugserver | yes | **no** |

## 8. Independent implementation requirements

Because the licence permits reuse, a port is legally open — but a line-by-line
Python→Swift translation would be both bad engineering and indistinguishable from
copying. What should be implemented in KagiStore, in order of what can be verified
without hardware:

1. **OPACK codec** (pure function, testable against fixed vectors). The interning
   rule is the subtle part: intern only out-of-line scalars, never inline integers
   or collections.
2. **TLV8 codec** — framing, grouping of same-type runs, empty values. Pure.
3. **SipHash-2-4** — has published vectors, so a port is verifiable to the bit.
4. **Pairing record validation** — KagiStore has an import path; the missing piece
   is key-set validation against each of the two formats, which is pure and testable.
5. **pair-verify state machine** — the message sequence is documented above and in
   public idevice-derived write-ups; the cryptography (X25519, HKDF, AES-GCM) is
   available in CryptoKit. Testable with recorded fixtures only if fixtures exist;
   otherwise it stays "implemented, unexecuted".
6. **TLS-PSK** — no public API for it on iOS; must not be faked. Blocked.
7. **RSD / TCP stack / services** — blocked on 6.

## 9. Test strategy

- Vectors for OPACK and TLV8 derived from the format description, not from the
  source's fixtures (copying fixtures would be copying, and they would prove the
  copy rather than the format).
- SipHash against the reference vectors in the SipHash paper [SPEC].
- Pairing-record fixtures: the two formats, plus malformed variants (truncated
  plist, missing key, wrong type, oversized) — the last four already exist in
  `PairingRecord.importPlist` and its tests.
- No device test is possible here, and none is claimed.

## 10. Evidence limits

- Nothing was executed. Line counts, symbols and docstrings were read at the pinned
  commit; the claims inside docstrings are the project's, not observations.
- The wire version (`19`) and the TLS suite IDs are the project's statement; they
  match public idevice-derived documentation [SPEC] as far as this audit checked,
  which was not far.
- Whether Apple accepts a given pairing flow on a given iOS build is unknowable
  without hardware. Every such statement here is **[DOC]**, and KagiStore ships no
  claim that depends on it.
