# Phase 4 — installation transport evidence and implementation status

**Branch:** arena/a12cfe26-kagistore  
**Reference policy:** behavior/protocol review only; no third-party source code or UI was copied or ported.  
**Scope:** OTA, pairing, VPN/loopback, direct device connection, LiveContainer handoff, device-to-device delivery, and export fallback.

## Reference repository review

The following 14 repositories were checked for Phase 4 behavior. The listed SHAs are the pinned review snapshots used for this pass; the source search was path-scoped and is not a claim that every upstream file or dependency was exhaustively audited.

| Repository | Reviewed Phase 4 evidence | Reuse decision |
|---|---|---|
| [BariStore](https://github.com/barismd/BariStore/tree/068828d45fb95052b9afba6e83bc3da55b6a2e5e) 068828d45fb95052b9afba6e83bc3da55b6a2e5e | baristore/device/rppairing.py, baristore/device/session.py, baristore/install.py: RPPairing frame/Pair-Verify, listener creation, host-side device operations and install lifecycle. install.py also classifies LiveContainer and related handoff targets; its LiveContainer certificate path is not evidence of a general public IPA-install URL scheme. | MIT source reviewed; behavior only. No code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller/tree/2a805e1c0082d5e759e549acdfb5a8d9def2cd5c) 2a805e1c0082d5e759e549acdfb5a8d9def2cd5c | ios-app/DeviceConnection.swift, Engine.swift, rust-core/include/idevice.h, vendored idevice service paths: direct/loopback connection selection, RemotePairing, RSD, AFC, InstallationProxy and recovery classification. | Custom non-commercial/restricted terms and vendored dependency closure. Reference only; no code copied. |
| [AltLoad](https://github.com/mirazbakis/AltLoad/tree/62a0a5f483a3405fbedbd679057c44ecc85ec859) 62a0a5f483a3405fbedbd679057c44ecc85ec859 | core/src/install/device.rs and docs/HOW-IT-WORKS.md: RemotePairing → LocalDevVPN → RSD → AFC/InstallationProxy/Misagent operations; app install staging and progress. | Custom non-commercial/restricted terms. Reference only; no code copied. |
| [iLoaderX](https://github.com/iamgasgass/iLoaderX/tree/37b6bf720ff2facd875ed1e162f078c781339dc9) 37b6bf720ff2facd875ed1e162f078c781339dc9 | Matching SideInstaller-family DeviceConnection.swift/FFI and NOTES.md paths. It is shared lineage with SideInstaller, not independent corroboration. | Custom non-commercial/restricted terms. Reference only; no code copied. |
| [RyukSign](https://github.com/faroukbmiled/RyukSign/tree/ab42e0b7d726de95a8e51cd0926a1fc25a399aa9) ab42e0b7d726de95a8e51cd0926a1fc25a399aa9 | Scoped Phase 4 search did not surface a separate authenticated RemotePairing/RSD device-install transport. Relevant value is signing, package/archive and app-management behavior. | GPL-3.0 and nested notices; behavior only. |
| [Ksign](https://github.com/Nyasami/Ksign/tree/c14dedc0c9dadb669021cce83435b14f781b8412) c14dedc0c9dadb669021cce83435b14f781b8412 | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is source/catalogue, archive and signing. | GPL-3.0 and nested notices; behavior only. |
| [Feather](https://github.com/claration/feather/tree/dcd33d8483120d6c59cf20add4993e9920c39226) dcd33d8483120d6c59cf20add4993e9920c39226 | Scoped Phase 4 search did not surface a separate authenticated RemotePairing/RSD transport; relevant scope is source/download, Library, archive and signing. | GPL-3.0 and nested notices; behavior only. |
| [KorSign](https://github.com/korboybeats/KorSign/tree/f20892f43177476ef769b2ac76fc038f87d963ec) f20892f43177476ef769b2ac76fc038f87d963ec | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is archive/import lifecycle, download queue and backup. | GPL-3.0 and nested notices; behavior only. |
| [Odysseus](https://github.com/mirazbakis/Odysseus/tree/6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd) 6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd | Scoped Phase 4 search did not surface an independently usable device-install transport; reviewed source scope primarily covers SideSign/Anisette/portal/archive. | GPL-3.0; nested SideSign and other components separately licensed; behavior only. |
| [SignOs](https://github.com/ihateios/SignOs/tree/a424b3542590ebab0ec46f6bfaf458556f2b11cb) a424b3542590ebab0ec46f6bfaf458556f2b11cb | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is signing, update and source behavior. | GPL-3.0 and nested notices; behavior only. |
| [Quill](https://github.com/NuzProjects/Quill/tree/8c377862f7c1f10dd5657dc31aa3d28f92fc16b0) 8c377862f7c1f10dd5657dc31aa3d28f92fc16b0 | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is source, certificates, transfer and package inspection. | GPL-3.0 and nested notices; behavior only. |
| [NexStore](https://github.com/NexSideloading/NexStore/tree/d4c7fc15cf187de1f0704ed6d23b36236e614a16) d4c7fc15cf187de1f0704ed6d23b36236e614a16 | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is source/version, certificate, signing and archive. | GPL-3.0 and nested notices; behavior only. |
| [DefianceSign](https://github.com/Ventspew/DefianceSign/tree/f56aae30baab1cf32e8d78e29446af5212aa9668) f56aae30baab1cf32e8d78e29446af5212aa9668 | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is source, signing, archive and app/storefront services. | GPL-3.0 and nested notices; behavior only. |
| [SayoSign](https://github.com/Asuka4scape-team/SayoSign/tree/69fb936b56992dc6d287c0fce56408de76374344) 69fb936b56992dc6d287c0fce56408de76374344 | Scoped Phase 4 search did not surface a separate authenticated device transport; relevant scope is installer/native signing core and tests. | GPL-3.0; nested native components require separate provenance review; behavior only. |

**Security note from source review:** SideInstaller/iLoaderX contain a vendored TLS path whose sampled code configures an empty OpenSSL verification mode. KagiStore must not reproduce that trust policy. A successful TCP connection, Bonjour advertisement, imported pairing file, or tunnel handshake is not by itself permission to install.

## KagiStore implementation inventory

| Area | Existing implementation | Phase 4 status |
|---|---|---|
| OTA | Local HTTPS install server, generated OTA manifest, CA trust preflight, signed-package inspection and itms-services handoff. The server now retains up to eight token-scoped package handoffs. If OTA preparation/opening fails, KagiStore verifies and atomically exports the signed IPA, then records a distinct fallback receipt. | Implemented at source level; device acceptance not verified. |
| Export fallback | Atomic export, collision-safe naming, copied-byte SHA-256 verification and read-only publication. | Implemented at source level. |
| Pairing | Lockdown/RemotePairing record import/export, device-only credential storage, Bonjour discovery, Pair-Verify state machine, encrypted RPPairing control channel and listener negotiation; listener requests now support both TCP and QUIC. | Protocol components exist; production app flow is not wired end to end. |
| VPN | Keychain-backed loopback identity, Noise responder, IPv4 reflection, WireGuard-compatible profile generation. Added a Pairing-screen control to start/stop the responder and share its profile. | Local loopback setup is exposed. It is not a general VPN, remote-device bridge, or installation transport. |
| CDTunnel | Handshake codec/session, IPv6 packet validation/bridge contracts, QUIC datagram adapter, raw-public-key-pinned Network.framework QUIC DATAGRAM connection factory, and NetworkExtension packet-flow adapter. | Partial: QUIC listener negotiation and authenticated datagram connection are implemented at source level; CDTunnel handshake/packet routing integration and a Packet Tunnel Provider target/entitlement remain absent. |
| RSD | Strict RSD handshake payload catalogue parser; new bounded HTTP/2 frame decoder and RemoteXPC message-envelope codec with XPC object-header validation. | Partial: the framing layer now exists, but HPACK, HTTP/2 stream/SETTINGS/window state, XPC object serialization, authenticated RSD client and service connection remain absent. |
| Device services | Validated InstallationProxy/Misagent/AFC request/response contracts and operation coordinator. | Incomplete: no concrete production DeviceServiceChannel is connected to an authenticated RSD service. |
| Direct/device-to-device install | TunnelDeviceLink intentionally fails closed and advertises no capabilities. | Not implemented. |
| LiveContainer | LiveContainerBridge models the three variants and URL handoff. This pass adds a dedicated Installation screen action, allowlisted scheme detection, package inspection, trusted local-HTTPS serving, safe URLComponents query encoding, and a callback to KagiStore. | Integrated at source level; actual guest installation and callback behavior still require physical-device verification. |
| Installation verification | Pipeline distinguishes signing/export/OTA handoff from confirmed device installation. | Source-level lifecycle exists; remote installed-app listing is unavailable without a concrete service channel. |

## Changes in this Phase 4 pass

- Added KagiStore/Features/Devices/LoopbackVPNSection.swift and integrated it into the Pairing screen. The user can start/stop the Keychain-backed local responder and share its generated WireGuard-compatible profile through the system share sheet; the UI states that it is local-only and does not enable remote-device installation.
- Added KagiStore/Features/Installation/LiveContainerHandoffSection.swift and integrated it into Installation. It checks installed LiveContainer variants, inspects the selected IPA, requires trusted local HTTPS, stages the package, and opens the selected container's install URL.
- Hardened LiveContainerBridge URL construction with URLComponents, rejects credential-bearing HTTPS URLs and unsafe callback schemes, and restores the v1/v2/v3 variants in newest-first selection order.
- Updated InstallServer to retain up to eight token-scoped packages, preventing a new OTA/LiveContainer handoff from silently replacing a different active package. Added routing and URL-boundary regression tests.

- Added selectable TCP/QUIC RemotePairing `createListener` requests. The QUIC path now builds a Network.framework QUIC DATAGRAM connection with the device's raw public key pinned against the key returned inside the authenticated Pair-Verify control channel. TLS-PSK is intentionally not used for QUIC because Apple's Network.framework documents that its TLS-PSK support does not work with QUIC/TLS 1.3.
- Added tests for QUIC listener request serialization, exact peer-key pin matching, malformed listener identity and datagram-size rejection. These XCTest cases are authored but have not been run in this environment.

- Added `RemoteXPCWireCodec.swift`: a bounded incremental HTTP/2 frame codec (9-byte frame header, stream-ID reserved-bit validation, frame-size and receive-buffer limits) plus RemoteXPC message envelope framing and XPC object header/version checks. This is a protocol foundation only; it intentionally does not claim a complete HTTP/2/HPACK or XPC implementation.
- Added `RemoteXPCWireCodecTests.swift` covering partial reads, coalesced frames, stream-ID validation, frame limits, message round trips, malformed headers and object-version rejection. These tests are authored but have not been run.
- Source research for the framing boundary used public protocol descriptions and the independently reviewed iOS device-service ecosystem; no third-party source code was copied. See [Apple Network framework](https://developer.apple.com/documentation/network), [Apple TN3213](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework), and [RPPairing/RemoteXPC protocol notes](https://jkcoxson.com/blog/rppairing-spec).

## Remaining blockers — do not mark Phase 4 complete yet

1. **QUIC/CDTunnel:** connect the new pinned QUIC DATAGRAM flow to the correct CDTunnel control-handshake and packet lifecycle, including timeout, cancellation, MTU and reconnect behavior. The current factory only proves QUIC TLS peer-key authentication and opens a datagram flow; it does not claim a usable IP tunnel.
2. **VPN provider:** add and sign a Packet Tunnel Provider only if the required Network Extension entitlement is actually available. The current project.yml has no Packet Tunnel Provider target; the current free developer setup cannot be assumed to have the entitlement.
3. **RSD/RemoteXPC:** finish HPACK, HTTP/2 stream/SETTINGS/window management, XPC object serialization, handshake UUID/session negotiation, authenticated service opening and peer/service identity validation. The new frame codec is not yet a network client.
4. **AFC/InstallationProxy/Misagent:** implement concrete service channels, staged package transfer, install operation status/cancellation, profile operations and post-install reconciliation.
5. **Device-to-device:** wire discovery → authenticated peer verification → tunnel → RSD → service authorization → install → result verification. No step may infer trust from discovery metadata.
6. **LiveContainer verification:** run the new handoff on supported LiveContainer v1/v2/v3 builds, confirm the exact install URL contract and guest-app result, and verify callback/recovery behavior. KagiStore currently records only that iOS opened the container URL; it does not claim the guest app was installed.
7. **Validation:** run Swift/XCTest and an Xcode build on an Apple-platform runner, then test with two physical iOS devices and the required entitlements. No such run is claimed in this pass.


## Follow-up implementation — HTTP/2 control-frame validation

Added `RemoteXPCHTTP2ControlFrame.swift` with bounded decoding for HTTP/2 SETTINGS and WINDOW_UPDATE frames. It validates stream-zero requirements, ACK payload rules, six-byte SETTINGS tuples, known setting value ranges, 31-bit window increments and rejects zero increments. Unknown setting identifiers are ignored per HTTP/2 behavior. Tests cover valid settings, ACK, malformed values, flow-control increments and invalid flags/lengths.

This is a protocol primitive only. It does **not** implement an HTTP/2 connection state machine, SETTINGS acknowledgement scheduling, HPACK, stream lifecycle, flow-control accounting, RSD handshake over the carrier, or RemoteXPC object serialization. It therefore does not yet enable a working RSD service connection or device installation.
