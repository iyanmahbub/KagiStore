# Phase 4 — installation transport evidence and implementation status

**Branch:** arena/a12cfe26-kagistore  
**Reference policy:** behavior/protocol review only; no third-party source code or UI was copied or ported.  
**Scope:** OTA, pairing, VPN/loopback, direct device connection, LiveContainer handoff, device-to-device delivery, and export fallback.

## Reference repository review

The following 15 repositories were checked for Phase 4 behavior. The listed SHAs are the pinned review snapshots used for this pass; the source search was path-scoped and is not a claim that every upstream file or dependency was exhaustively audited.

| Repository | Reviewed Phase 4 evidence | Reuse decision |
|---|---|---|
| [BariStore](https://github.com/barismd/BariStore/tree/068828d45fb95052b9afba6e83bc3da55b6a2e5e) 068828d45fb95052b9afba6e83bc3da55b6a2e5e | baristore/device/rppairing.py, baristore/device/session.py, baristore/install.py: RPPairing frame/Pair-Verify, listener creation, host-side device operations and install lifecycle. install.py also classifies LiveContainer and related handoff targets; its LiveContainer certificate path is not evidence of a general public IPA-install URL scheme. | MIT source reviewed; behavior only. No code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller/tree/2a805e1c0082d5e759e549acdfb5a8d9def2cd5c) 2a805e1c0082d5e759e549acdfb5a8d9def2cd5c | ios-app/DeviceConnection.swift, Engine.swift, rust-core/include/idevice.h, vendored idevice service paths: direct/loopback connection selection, RemotePairing, RSD, AFC, InstallationProxy and recovery classification. | Custom non-commercial/restricted terms and vendored dependency closure. Reference only; no code copied. |
| [iloader](https://github.com/nab138/iloader/tree/6d88f5b0e30dc5e0deacf2af1893134c84ed1eec) 6d88f5b0e30dc5e0deacf2af1893134c84ed1eec | src-tauri/src/pairing.rs and src-tauri/src/device.rs: USB/usbmuxd device enumeration, lockdown pairing record retrieval, RemotePairing record generation, Wi-Fi debugging enablement, secure pairing storage and interoperability paths for SideStore/LiveContainer/Feather/StikDebug-family apps. This is a desktop companion workflow, not an iOS self-pair host. | MIT; behavior only. Its pairing-app destination matrix is useful for a later AFC handoff surface; desktop usbmuxd operations cannot run inside the iOS app sandbox. |
| [AltLoad](https://github.com/mirazbakis/AltLoad/tree/62a0a5f483a3405fbedbd679057c44ecc85ec859) 62a0a5f483a3405fbedbd679057c44ecc85ec859 | core/src/install/device.rs, ios/App/Core/Device/RemotePairingPort.swift and LoopbackVPN.swift: RemotePairing → loopback bridge → RSD → AFC/InstallationProxy/Misagent; dynamic Bonjour port resolution, bounded re-browse after refusal, last-known endpoint hints and responder ownership/release. | Custom non-commercial/restricted terms. Reference only; no code copied. KagiStore retains Bonjour-authoritative endpoints and does not probe guessed ports. |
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

## Additional source findings applied in this pass

- **Post-Pair-Setup discovery recovery:** SideInstaller/iLoaderX/AltLoad keep the pairing credential separate from the later device-connection attempt. KagiStore now performs four bounded Bonjour-only discovery attempts after self-pairing (5/7/7/7-second browse windows with 1/2/4-second backoff). Only transient `peerNotFound` and browser `failed` outcomes retry. Invalid identifiers and ambiguous peer matches still fail closed. Pair-Setup is never repeated, keys are never rotated, and no fixed/guessed port is dialled.
- **BariStore mDNS lifecycle:** BariStore's custom announcer documents short-TTL refreshes, explicit TTL-zero goodbye records, stale-announcement cleanup and listener recovery after suspension. KagiStore uses `NWListener.Service` and Network.framework cancellation instead of implementing a parallel raw mDNS responder; registration lifetime and goodbye are delegated to the OS. The remaining question is physical-device behavior after iOS suspends/resumes the app while PiP is active.
- **SideInstaller direct Lockdown route:** Its VPN-free Darwin socket route is specifically for classic Lockdown records and lockdownd. It does not make an iOS 27 self-paired RemotePairing record usable by lockdownd; the source itself documents that limitation. It is therefore not substituted for KagiStore's Pair-Verify/RSD path.
- **iloader (nab138):** The desktop app uses usbmuxd/Lockdown for cable enumeration and can generate both classic and RemotePairing pairing material, then write compatible files into other apps' containers. KagiStore already accepts the two plist families and exports portable RemotePairing credentials. Desktop usbmuxd cannot be embedded as an iOS on-device transport; AFC app-container handoff remains a separate feature gate, not falsely marked complete here.
- **Signing/store repositories:** RyukSign, Ksign, Feather, KorSign, Odysseus, SignOs, Quill, NexStore, DefianceSign and SayoSign did not surface a separate authenticated RemotePairing/RSD transport in the scoped Phase 4 review. Their relevant capabilities belong to signing, source, certificate, archive or app lifecycle units, not Unit 4. They are not counted as missing Unit 4 implementation.

## KagiStore implementation inventory

| Area | Current implementation | Phase 4 status |
|---|---|---|
| OTA | Local HTTPS install server, generated OTA manifest, CA trust preflight, signed-package inspection, token-scoped handoffs and verified atomic export fallback. | Implemented at source level; iOS OTA acceptance not physically verified. |
| Export fallback | Atomic collision-safe export, copied-byte SHA-256 verification, read-only publication and distinct handoff receipt. | Implemented at source level. |
| Pairing and trust | RemotePairing import/export, device-only Keychain credentials, user-confirmed Ed25519 peer pins, Bonjour locator discovery, Pair-Verify and encrypted RPPairing control channel. | App flow is wired; trust remains dependent on independent fingerprint confirmation and device validation. |
| Packet Tunnel | Embedded KagiStorePacketTunnel extension, provider principal class, App Group/shared Keychain boundary, manager start/stop, provider IPC and NEPacketTunnelFlow bootstrap. | Implemented in source; signed Network Extension entitlement and App Group provisioning remain unverified. |
| CDTunnel/QUIC | Authenticated Pair-Verify → TCP/TLS CDTunnel → negotiated packet settings → pinned QUIC DATAGRAM route, retained by the provider. | Integrated at source level; live route/MTU/reconnect behavior still needs physical-device validation. |
| RSD/RemoteXPC | Socket-backed RSD HTTP/2 control stream, catalogue decoding, expected-UDID validation, route lease checks and authenticated service plans. | Integrated at source level; interoperability and lifecycle remain unverified on real devices. |
| AFC/InstallationProxy | Parallel AFC package staging, aggregate byte progress, InstallationProxy Browse/Install/Uninstall, provider IPC, operation polling, cancellation and exact-path orphan cleanup. | Implemented at source level; device service behavior and error recovery need hardware validation. |
| Misagent/profile services | RSD-backed profile inventory, signature-verified Apple-issued profile install, and UUID-scoped removal are exposed through provider IPC and Pairing Details. | Implemented at source level. Profile creation/renewal remains an Apple Developer Portal operation and is not claimed by this transport. |
| Direct/device install | Install Queue preflight, confirmed trust-pin lookup, unique Bonjour match, provider session, signed-artifact digest binding, InstallationProxy receipt, Store/Library entry points and recovery journal. | Integrated at source level; no successful physical-device installation is claimed. |
| Device listing | Authenticated InstallationProxy Browse with bounded pagination and complete-list consistency checks, connected to DeviceListingService. | Implemented at source level; live app listing remains unverified. |
| LiveContainer | Variant-aware handoff, exact `livecontainer[2|3]://install?url=...` URL contract, package inspection, 2 GB bound, staged-copy SHA-256 verification and trusted local-HTTPS serving. | Handoff source is integrated; guest installation still needs device verification. |
| Installation verification | Device receipt bound to UDID + signed IPA SHA-256; interrupted operations remain unconfirmed and require reconciliation. | Source-level receipt/recovery logic and explicit user-confirmed Install Queue reconciliation are implemented; physical install confirmation still needs validation. |

## Changes in this Phase 4 pass

- Added KagiStore/Features/Devices/LoopbackVPNSection.swift and integrated it into the Pairing screen. The user can start/stop the Keychain-backed local responder and share its generated WireGuard-compatible profile through the system share sheet; the UI states that it is local-only and does not enable remote-device installation.
- Added KagiStore/Features/Installation/LiveContainerHandoffSection.swift and integrated it into Installation. It checks installed LiveContainer variants, inspects the selected IPA, requires trusted local HTTPS, stages the package, and opens the selected container's install URL.
- Hardened LiveContainerBridge URL construction with URLComponents, rejects credential-bearing HTTPS URLs and unsafe callback schemes, and restores the v1/v2/v3 variants in newest-first selection order.
- Updated InstallServer to retain up to eight token-scoped packages, preventing a new OTA/LiveContainer handoff from silently replacing a different active package. Added routing and URL-boundary regression tests.

- Added selectable TCP/QUIC RemotePairing `createListener` requests. The QUIC path now builds a Network.framework QUIC DATAGRAM connection with the device's raw public key pinned against the key returned inside the authenticated Pair-Verify control channel. TLS-PSK is intentionally not used for QUIC because Apple's Network.framework documents that its TLS-PSK support does not work with QUIC/TLS 1.3.
- Added tests for QUIC listener request serialization, exact peer-key pin matching, malformed listener identity and datagram-size rejection. These XCTest cases are authored but have not been run in this environment.

- Added `RemoteXPCHTTP2ConnectionMachine.swift`: coordinates the HTTP/2 client preface, initial SETTINGS construction/ACK accounting, peer SETTINGS application, PING acknowledgement matching, GOAWAY draining, WINDOW_UPDATE, RST_STREAM, PRIORITY validation, client stream registration, DATA flow-control accounting, and ordered HEADERS/CONTINUATION block assembly. Completed header blocks are decoded through the HPACK layer; unsupported PUSH_PROMISE is rejected and unknown frame types are ignored per HTTP/2 behavior. Eleven regression tests cover mandatory initial SETTINGS, SETTINGS acknowledgements, PING, GOAWAY, header continuation, DATA windows, receive-credit updates and push/unknown-frame behavior. This is a protocol state machine, not a socket-backed RSD connection; complete error-code handling, actual transport integration and RemoteXPC service negotiation remain required. Tests are authored but not run.
- Added `RemoteXPCFileTransferStreamRegistry.swift`: correlates file-transfer descriptors to monotonically increasing odd client stream IDs beginning after the root/reply control streams; enforces unique transfer IDs, a bounded concurrent-transfer count and no stream-ID reuse. Four tests cover allocation, duplicate/invalid descriptors, completion and concurrency limits. This registry does not yet send or receive file bytes over HTTP/2 DATA streams.
- Added `RemoteServiceDiscoveryHandshake.swift`: builds the version-7 RSD client handshake with a caller-supplied stable peer UUID, version flags, sensitive-property visibility, empty service request list, and the observed AlwaysSet/DataPresent wrapper flags. It refuses zero/out-of-range protocol versions and a zero version-flags value. Three tests cover wire fields, invalid inputs, and parsing through the native catalogue path. This builds the handshake payload only; it does not open a TCP connection or perform HTTP/2 stream negotiation.
- Integrated native RemoteXPC RSD decoding in `RemoteServiceDiscoveryCatalogue.decodeHandshakeObject`: the catalogue now accepts the version-5 XPC object dictionary directly and maps only JSON-compatible typed values into its existing strict service parser. Opaque Data properties are rejected rather than silently base64/string-coerced. Two tests cover a native handshake and unsupported binary properties.
- Added `RemoteXPCMessageStreamDecoder.nextObjectMessage`: combines incremental wrapper framing and object-graph decoding while preserving flags/message IDs; malformed object bodies poison the stream. Added an integrated pipeline regression test.
- Added `RemoteXPCObjectCodec.swift`: clean-room RemoteXPC object version 5 encoder/decoder for null, boolean, signed/unsigned 64-bit integers, finite doubles, nanosecond dates, data, UTF-8 strings, UUIDs, arrays, dictionaries and file-transfer descriptors. Enforces payload, string, recursion and object-count limits; validates lengths, UTF-8, NUL terminators, zero padding, duplicate keys, container boundaries and trailing bytes. Supports complete message encode/decode through the existing envelope codec. Eleven regression tests cover nested values, golden dictionary/array wire layouts, file-transfer descriptors, message metadata, deterministic dictionary ordering and malformed input. Unsupported kernel objects and other unobserved types are rejected rather than guessed; file-transfer descriptors are supported but the corresponding HTTP/2 data-stream transfer is not wired. Tests are authored but not run.
- Extended `RemoteXPCHTTP2ConnectionMachine.swift` to emit queued SETTINGS/PING acknowledgements, configure the advertised local per-stream receive window, and close flow-control state on RST_STREAM. The HTTP/2 connection-level receive window remains at the RFC default and must be explicitly increased with WINDOW_UPDATE when the transport integration is implemented.

- Added `RemoteXPCMessageStreamDecoder.swift`: incrementally assembles RemoteXPC message envelopes across arbitrary HTTP/2 DATA boundaries, emits coalesced messages in order, bounds buffering, and poisons the decoder after invalid framing. Five regression tests cover split/coalesced messages, integrated object decoding and malformed/oversized bodies. The envelope-only API retains opaque bodies; the `nextObjectMessage` path now decodes the supported version-5 object graph. A live RSD socket/session is still absent. Tests are authored but not run.

- Added `RemoteXPCHTTP2StreamState.swift`: client connection preface constant and client-initiated stream lifecycle tracking for request/response HEADERS, DATA, END_STREAM and RST_STREAM; enforces odd, monotonically increasing client stream IDs and peer concurrent-stream limits. Ten XCTest cases cover preface bytes, half-close/close transitions, invalid/reserved-bit IDs, response-header ordering, stream limits, remote-end enforcement and reset behavior. HPACK decoding and header-block assembly are provided by adjacent components; this state tracker remains a stream lifecycle component, not a complete RFC connection state machine. Tests are authored but not run.

- Added `RemoteXPCHTTP2FlowControl.swift`: bounded connection and per-stream send/receive windows, peer INITIAL_WINDOW_SIZE delta application, peer MAX_FRAME_SIZE tracking, validated WINDOW_UPDATE accounting, explicit receive-credit replenishment, and closed-stream/overflow rejection. Seven regression cases cover stream registration, SETTINGS deltas, negative windows and recovery, dual-window enforcement, receive-credit replenishment, overflow/closed streams, and frame-size tracking. This remains a flow-control state component, not a complete HTTP/2 implementation. HPACK decoding, HEADERS/CONTINUATION reassembly, stream lifecycle transitions, SETTINGS ACK orchestration, connection-preface constants, and RemoteXPC object serialization are separate components; socket-backed integration and complete RFC interoperability remain outstanding. Socket-backed integration and complete RFC interoperability remain outstanding. Tests are authored but not run.

- Added `RemoteXPCWireCodec.swift`: a bounded incremental HTTP/2 frame codec (9-byte frame header, stream-ID reserved-bit validation, frame-size and receive-buffer limits) plus RemoteXPC message envelope framing and XPC object header/version checks. This is a protocol foundation only; it intentionally does not claim a complete HTTP/2/HPACK or XPC implementation.
- Added `RemoteXPCWireCodecTests.swift` covering partial reads, coalesced frames, stream-ID validation, frame limits, message round trips, malformed headers and object-version rejection. These tests are authored but have not been run.
- Source research for the framing boundary used public protocol descriptions and the independently reviewed iOS device-service ecosystem; no third-party source code was copied. See [Apple Network framework](https://developer.apple.com/documentation/network), [Apple TN3213](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework), and [RPPairing/RemoteXPC protocol notes](https://jkcoxson.com/blog/rppairing-spec).

## Remaining blockers — do not mark Phase 4 complete yet

1. **Apple capability provisioning:** verify that the Developer Program team can enable the Network Extensions packet-tunnel-provider entitlement and the configured App Group, and that both host and extension provisioning profiles contain the matching signed entitlements. Source declarations do not prove Apple authorization.
2. **Project/build validation:** generate the Xcode project and compile the host app plus Packet Tunnel extension with Swift 6 strict concurrency. No XcodeGen/Xcode build or compiler validation has been run in this environment.
3. **Automated tests:** execute the KagiStoreKit and app XCTest suites, including the new provider IPC, recovery journal, AFC progress, receipt binding and lifecycle tests. Tests are authored but not run.
4. **Physical-device transport validation:** verify Pair-Verify, pinned peer identity, CDTunnel, QUIC DATAGRAM packet routing, RSD service catalogue identity, AFC upload, InstallationProxy Browse/Install/Uninstall, progress, cancellation and disconnect/reconnect on supported iOS devices.
5. **Recovery reconciliation:** after a host crash, Pairing Details requires the provider journal to report InstallationProxy completion, a fresh installed-app listing to contain the exact bundle on the same UDID, and explicit user confirmation. That confirmation transactionally completes the interrupted queue ledger/checkpoint. This workflow is implemented in source but still needs physical-device validation.
6. **Misagent/profile workflow:** device profile inventory, signature-verified install, and UUID-scoped removal are now implemented through authenticated provider IPC and Pairing Details. Profile issuance/renewal remains outside Phase 4 and must use the Apple Developer Portal provisioning workflow.
7. **LiveContainer verification:** test the v1/v2/v3 handoff contract on supported builds and confirm the guest-app result. The upstream install handler consumes the `url` query; KagiStore does not claim a callback or infer guest installation from opening the URL.
8. **Release gate:** validate extension lifecycle under app termination, provider termination, network loss, device lock, and insufficient App Group/Network Extension entitlements. Until these checks pass, Phase 4 remains source-implemented but not production-validated.

## Follow-up implementation — HTTP/2 control-frame validation

Added `RemoteXPCHTTP2ControlFrame.swift` with bounded decoding for HTTP/2 SETTINGS and WINDOW_UPDATE frames. It validates stream-zero requirements, ACK payload rules, six-byte SETTINGS tuples, known setting value ranges, 31-bit window increments and rejects zero increments. Unknown setting identifiers are ignored per HTTP/2 behavior. Tests cover valid settings, ACK, malformed values, flow-control increments and invalid flags/lengths.

This control-frame parser is integrated with the HTTP/2 connection machine, SETTINGS/PING acknowledgement queues, stream lifecycle, flow-control accounting and the RemoteXPC handshake/object codecs. A socket-backed RSD client, authenticated service opening and concrete device service channels remain absent, so this still does not enable a working device installation.


## Protocol references used for the RemoteXPC clean-room layer

The following public protocol references were consulted to cross-check the observed wire layout and transport sequence. No implementation source was copied into KagiStore; the Swift implementation is independently authored and bounded to the subset described above.

- Apple XPC Services documentation: https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html — Apple describes XPC serialization as opaque and not a stable ABI; KagiStore therefore treats the version-5 RemoteXPC wire codec as a compatibility-sensitive protocol implementation, not a public Apple API guarantee.
- go-ios RemoteXPC encoder/decoder: https://github.com/danielpaulus/go-ios/blob/main/ios/xpc/encoding.go — consulted for observed type IDs, container length/count framing, string/data alignment, and wrapper fields.
- pymobiledevice3 RemoteXPC implementation: https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/xpc_message.py and https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/remotexpc.py — consulted for message flags, version-7 RSD handshake fields, HTTP/2 stream roles and file-transfer descriptor behavior.
- idevice RSD/RemoteXPC overview: https://deepwiki.com/jkcoxson/idevice/3.2-remote-service-discovery-%28rsd%29-and-xpc-transport — cross-check for RSD handshake/service catalogue and HTTP/2 stream/flow-control layering.
- RPPairing protocol research: https://jkcoxson.com/blog/rppairing-spec — cross-check for pairing/tunnel-to-RSD sequence and RemoteXPC framing.

These references establish protocol observations, not Apple-supported public API contracts. Compatibility with future iOS releases and live device behavior remains unverified.


## RSD protocol-layer follow-up — HPACK and HTTP/2 response bodies

- Added a bounded HPACK decoder with the RFC 7541 static table, per-connection dynamic table, incremental indexing, never-indexed and non-indexed literals, table-size updates, and strict header/string/count limits.
- Implemented RFC 7541 Appendix B Huffman decoding using the published protocol code table. The decoder rejects the EOS symbol, invalid code paths, non-EOS padding, and padding longer than seven bits; decoded output remains bounded.
- Connected completed HTTP/2 header blocks to the decoder. A compression error closes the HTTP/2 connection and discards queued blocks because continuing with uncertain dynamic-table state would desynchronize all subsequent header decoding.
- Added XCTest cases for RFC Huffman vectors, EOS/padding rejection, dynamic-table behavior, bounds, and connection fail-closed behavior.

**Remaining boundary:** this is the compression layer only. It does not provide a socket-backed HTTP/2 client, request-header encoding, TLS/RSD peer authentication, or an authenticated service channel. XCTest and Swift compilation have not been run in this environment.


## Additional HTTP/2 response validation and DATA buffering

- Added strict response-header semantics after HPACK decoding: lowercase token names, pseudo-header ordering and uniqueness, required three-digit `:status`, forbidden connection-specific headers, `TE: trailers` validation, consistent duplicate content lengths, and bounded field count/aggregate bytes.
- Added a bounded per-stream DATA body collector. It accepts fragmented and zero-length DATA payloads, enforces configured maximum body size and declared Content-Length, rejects overrun/mismatch, and exposes a body only after END_STREAM.
- Added focused XCTest coverage for header semantics, malformed pseudo-headers, content-length conflicts, body fragmentation, size limits and premature reads.

**Still not an end-to-end transport:** these are reusable protocol components. The DATA collector is not connected to a socket-backed session or the RemoteXPC file-transfer registry, and it is not an AFC file-transfer implementation. No concrete AFC, InstallationProxy or Misagent service channel has been connected.


## Additional HTTP/2 request-side work

- HPACK response-string decoding now routes Huffman-coded strings through the bounded RFC 7541 Huffman decoder instead of rejecting them. Decoded output remains size-limited and malformed EOS/padding paths fail closed.
- Added a stateless HPACK request encoder. It uses indexed static-table entries where exact matches exist and literal-without-indexing representations otherwise; it does not mutate a dynamic table.
- Added request-header validation for pseudo-header ordering/uniqueness, required method/path and scheme-or-authority, lowercase names, bounded header count/size, control bytes, and forbidden connection-specific headers.
- Added HTTP/2 HEADERS/CONTINUATION frame splitting with bounded frame sizes and correct END_HEADERS / END_STREAM placement.
- Added regression tests for HPACK encode/decode round-trip, large header-block continuation splitting, invalid stream identifiers, pseudo-header ordering, and forbidden headers.

This is request framing only. It does not select or invent an RSD service path, open a socket-backed HTTP/2 session, implement a device service request, or prove AFC/InstallationProxy/Misagent interoperability. The implementation has not been run through XCTest or a device.


## HTTP/2 DATA delivery into stream consumers

- The connection machine now retains validated DATA payloads instead of discarding them after flow-control accounting.
- DATA padding is stripped before payload delivery, while the complete padded frame payload is still charged against HTTP/2 receive windows.
- Queue limits cap both pending frame count and aggregate retained bytes. Callers drain frames through a typed accessor and feed the payload into the per-stream RemoteXPC message decoder or bounded response-body collector.
- RST_STREAM now discards queued DATA and header blocks for the reset stream, releases queue accounting, and clears an unfinished CONTINUATION block for that stream.
- Updated regression coverage verifies response-HEADERS-before-DATA ordering, payload delivery, padding removal, and reset cleanup.

This completes the in-memory HTTP/2 DATA handoff layer only. It is not a socket-backed HTTP/2 client, does not open RSD services, and does not implement AFC/InstallationProxy/Misagent wire operations.


## RSD lockdown service and AFC socket follow-up

- Added `NetworkAFCStreamConnection`, a Network.framework TCP byte-stream adapter implementing the existing exact-read AFC stream contract. It has a bounded connection timeout, cancellation/close handling, exact-length incremental reads, and refuses I/O before the socket is ready.
- Added `RemoteServiceDiscoveryLockdownCheckinClient`. It serializes an XML plist with a four-byte big-endian length prefix, sends the documented `RSDCheckin` request (ProtocolVersion 2), validates the `RSDCheckin` acknowledgement, then validates the subsequent `StartService` reply and preserves a device-reported service error. An escrow bag is accepted only as an explicit caller-supplied byte value; it is never inferred or fabricated.
- Added `RemoteServiceDiscoveryNetworkServiceConnector`, which uses the exact service port from a validated RSD connection plan, opens the TCP stream, and completes RSDCheckin before returning it. It refuses RemoteXPC services rather than accidentally treating them as plist/lockdown services.
- Added tests for plist framing/request fields, both check-in responses, service rejection, empty escrow-bag rejection, and AFC stream safety gates. Tests are authored but not run.

Protocol cross-checks: [pymobiledevice3 RSD service implementation](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/remote_service_discovery.py) documents advertised service ports, `UsesRemoteXPC` routing and the two-response RSDCheckin sequence; [pymobiledevice3 service-connection reference](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/service_connection.py) documents four-byte length-prefixed plist framing. These references were used to independently implement the protocol boundary; no source code was copied.

**Remaining Phase 4 blockers — Phase 4 is still not complete:**

1. No socket-backed RSD RemoteXPC/HTTP2 client yet; the current RemoteXPC codecs and HTTP/2 state machine are still not integrated into an operational request/response session.
2. No RemoteXPC service request/response correlation, service entitlement negotiation, or verified service identity binding.
3. No AFC file-transfer session factory wired through authenticated RSD and RSDCheckin into `ParallelAFCUploader`; the new stream is a transport adapter, not a complete installation path.
4. No InstallationProxy install/browse/cancel state machine or Misagent provisioning-profile operations.
5. No end-to-end install orchestration, device-side result reconciliation, or real-device verification.
6. The QUIC datagram and CDTunnel packet bridge remain separate adapters without a proven live carrier integration. The app has no confirmed Packet Tunnel Provider target/entitlement; free Developer Program access must not be assumed to grant it.
7. LiveContainer handoff and all physical-device/Xcode/XCTest checks remain unverified.

Accordingly, this work advances the RSD lockdown/AFC transport layer but does not enable direct device installation or justify marking Phase 4 complete.


## RemoteXPC HTTP/2 bootstrap sequence

- Added `RemoteXPCHTTP2BootstrapSequence`, a clean-room byte-sequence builder for the modern RSD HTTP/2 startup: client connection preface, SETTINGS (100 concurrent streams and 16 MiB initial stream window), connection WINDOW_UPDATE, root-channel HEADERS/DATA, reply-channel HEADERS, and the two channel-control DATA wrappers.
- Preserves the observed ordering requirement: stream 3 HEADERS is emitted before the stream 1 termination marker; the reply-channel INIT_HANDSHAKE wrapper follows on stream 3.
- Added a separate helper for the actual RSD device Handshake dictionary at root-channel RemoteXPC message identifier 1, after the empty bootstrap message identifier 0. The previous helper's default message identifier was corrected from 0 to 1 for this post-bootstrap request.
- Added tests for exact HTTP/2 frame order/stream IDs, negotiated window settings, connection WINDOW_UPDATE amount, invalid limits, and the post-bootstrap RemoteXPC message identifier.

Protocol cross-check: the current `pymobiledevice3/remote/remotexpc.py` implementation documents the HTTP/2 preface, SETTINGS/WINDOW_UPDATE values, stream 1/3 channel setup, ordering constraint, and first device-handshake message sequence: https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/remotexpc.py. This was used as protocol evidence for an independent implementation; no source code was copied.

**Remaining:** this is a deterministic bootstrap encoder only. It is not yet connected to a Network.framework socket, does not wait for/ACK peer SETTINGS, does not send the device handshake over a live connection, and does not receive/decode peer_info. Consequently it does not close the socket-backed RSD/RemoteXPC blocker.


## Socket-backed RSD/RemoteXPC control session

- Added `NetworkRemoteXPCByteStream`, a bounded Network.framework TCP stream with explicit lifecycle, timeout/cancellation, exact-byte reads and closed-state handling.
- Added `RemoteServiceDiscoveryNetworkClient`. It sends the HTTP/2 bootstrap sequence, accepts peer WINDOW_UPDATE before peer SETTINGS, validates peer SETTINGS, sends SETTINGS ACK, sends the RSD device Handshake on root stream 1 with message identifier 1, and incrementally receives RemoteXPC messages until the peer Handshake catalogue is decoded.
- The live session retains the RSD control socket and exposes the validated catalogue plus a service-plan resolver.
- The RSD catalogue is bound to the exact `UniqueDeviceID` from the trusted pairing record supplied by the caller. Missing or mismatched device identity fails closed; IP address, Bonjour advertisement, and port are not treated as device identity.
- Added tests for pairing-UDID match/mismatch, missing identity, invalid identity input, and socket pre-connect/invalid-read safety.

**Scope boundary:** this is the first live RSD TCP/HTTP2/RemoteXPC control-session implementation, but it still requires a pre-existing authenticated, routable tunnel. It does not establish RemotePairing, complete Pair-Verify for the CoreDevice tunnel profile, create the TLS-PSK/CDTunnel packet carrier, or connect this session to `TunnelDeviceLink`. The current parser handles the bounded RSD bootstrap exchange; it is not a general multiplexed RemoteXPC client for arbitrary services. InstallationProxy and Misagent remain unimplemented. Tests are authored but not run, and no live iPhone interoperability is claimed.

Protocol basis: [pymobiledevice3 RemoteXPC connection](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/remotexpc.py) and [RSD service discovery](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/remote/remote_service_discovery.py). No third-party source code was copied.


## RSD AFC staging, InstallationProxy and Misagent operations

- Corrected the RSD AFC service identifier to the device-advertised `com.apple.afc.shim.remote` service (rather than the legacy lockdown name). The same RSD shim name is used by the RSD AFC cleanup operation.
- Added a reusable bounded XML-plist transport for lockdown-style RSD services. It uses four-byte big-endian lengths, rejects empty/oversized frames and malformed/non-dictionary property lists, and serializes each request/response workflow.
- Added AFC staged-file removal with packet-number, operation-code, response-size and device-status validation.
- Added an InstallationProxy client for the RSD shim service:
  - IPA file staging through the RSD AFC upload client.
  - `Install` request with the staged `PackagePath` and caller-provided `ClientOptions`.
  - Bounded progress/status consumption through `Complete`, including device error propagation and progress-value validation.
  - Best-effort removal of the staged package after success or failure; successful installation reports whether cleanup succeeded.
  - `Browse` installed-app enumeration with a result cap and `Uninstall` by exact bundle identifier.
- Added a Misagent client for `Install`, `Remove`, and `CopyAll` provisioning-profile operations. Raw profile bytes are passed unchanged; returned profiles are exposed as raw bytes and are not falsely represented as independently verified.
- Added tests for plist framing, malformed responses, InstallationProxy request contracts, Misagent request contracts and status handling. Tests are authored but not run.

Protocol evidence: [pymobiledevice3 InstallationProxy service](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/services/installation_proxy.py), [Misagent service](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/services/misagent.py), and [AFC service names and operations](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/services/afc.py). These were inspected for the wire-level command names and RSD shim identifiers; implementation is independently authored and no source code was copied.

**Remaining Phase 4 blockers:** the RSD client now has a socket-backed control session, but it still depends on an externally established, authenticated, routable tunnel. The existing RemotePairing/TLS-PSK/CDTunnel pieces are not wired into one production tunnel lifecycle; CoreDevice tunnel pairing/identity profile compatibility is not complete. RemoteXPC service connections are not yet generally multiplexed or correlated for arbitrary services. AFC/InstallationProxy/Misagent have code-level clients but no real-device interoperability, end-to-end install, result reconciliation, or cleanup validation. The Packet Tunnel Provider target/entitlement and free-account feasibility remain unverified. LiveContainer handoff remains unverified. Phase 4 is therefore not complete or install-capable until these transport and device-validation gates are closed.


## Phase 4 transport hardening follow-ups

- RemoteXPC message decoding now accepts valid zero-body channel-control wrappers while continuing to reject oversized/truncated frames. The RSD handshake reader can therefore skip protocol control markers without misclassifying them as peer_info.
- The full RSD HTTP/2 peer-settings + device-handshake + peer-info exchange now has one bounded overall handshake deadline, in addition to bounded TCP connect and per-read deadlines. Cancellation tears down the pending socket.
- Added a typed endpoint initializer from the authenticated CDTunnel handshake result (`serverAddress` + `serverRSDPort`), preventing callers from reconstructing those fields ad hoc.
- AFC network reads now have a bounded idle timeout and cancel the socket if a peer stalls mid-packet.
- Parallel AFC lane partitioning now uses quotient/remainder arithmetic to avoid `Int` multiplication overflow for very large packages while preserving balanced, non-overlapping ranges. The expected offsets were corrected to the actual balanced partition and an `Int.max` boundary test was added.
- RSDCheckin and lockdown service plist framing use XML plist with four-byte big-endian length prefixes, matching the service-connection protocol reference.


## QUIC carrier timeout hardening

- Added a bounded connection-establishment deadline to `RemotePairingQUICDatagramTransport.connect(timeout:)`. Invalid, non-finite, zero, negative, or over-60-second deadlines are rejected before starting the connection.
- A timeout transitions the transport out of `connecting`, cancels the Network.framework connection, and resumes the pending continuation exactly once with a typed timeout error. Ready, failed, cancelled, and explicit-close paths cancel the timeout work item.
- Added a test for invalid timeout rejection. XCTest has not been run in this environment.

**Integration boundary:** this closes a lifecycle safety gap in the QUIC adapter; it does not establish that QUIC is connected to the CDTunnel reliable-stream handshake or the RSD route. The current CDTunnel handshake client is defined over the TLS-PSK byte-stream abstraction, while the QUIC adapter exposes datagram semantics. Those transports must not be conflated or silently adapted. A verified QUIC stream implementation and protocol-correct CoreDevice tunnel lifecycle are still required before RSD can be routed through this carrier.


## Authenticated TLS-PSK → CDTunnel lifecycle coordinator

- Added `RemotePairingAuthenticatedCDTunnelLifecycle`, which composes the existing verified Pair-Verify listener negotiation, TLS 1.2 PSK connection, and CDTunnel reliable-stream handshake in strict sequence.
- The coordinator accepts only the existing `RemotePairingPairVerifySession` and listener negotiator; the lower-level tunnel session still refuses an unverified Pair-Verify state or missing 32-byte authenticated shared secret.
- CDTunnel handshake bytes are sent over the exact TLS-PSK stream established by the listener session. A successful handshake exposes the validated client/server IPv6 parameters and the RSD endpoint derived from the returned server address and RSD port.
- Invalid deadlines are rejected before opening the listener. Any listener/TLS/CDTunnel failure closes the tunnel. Cancellation closes both lifecycle layers and clears negotiated endpoint state.
- Added tests for the full fake-transport stage order, negotiated endpoint, invalid timeout rejection, malformed CDTunnel response cleanup, and cancellation.

**Strict boundary:** the lifecycle ends at `readyForPacketRoute`. It does not claim that an IPv6 packet route has been installed, that QUIC DATAGRAM is connected to this TLS stream, or that RSD is reachable. The repository still lacks a verified packet-carrier/Packet Tunnel Provider integration; callers must not open RSD or grant installation capabilities based solely on this state. XCTest has been authored but not run in this environment.


## Packet-route activation gate and NetworkExtension buffer hardening

- Added a RemotePairingCDTunnelPacketRoute activation contract. The packet bridge conforms only when its configured MTU fits inside the authenticated CDTunnel-negotiated MTU; its injected carrier must preserve complete packet boundaries.
- The authenticated lifecycle now distinguishes readyForPacketRoute, activatingPacketRoute, and ready. It will not expose an RSD endpoint until the route's activation callback succeeds. Activation failure closes the route and authenticated tunnel, clears negotiated state, and leaves the session failed.
- Cancellation closes an active packet route as well as the CDTunnel/TLS control lifecycle. Added regression cases for pre-activation RSD refusal, successful route promotion, route failure, and cancellation cleanup.
- The NetworkExtension packet-flow adapter now caps queued input at 64 IPv6 packets and 1 MiB, uses overflow-checked byte accounting, and fails closed instead of allowing an unbounded packet queue.

**Still not a production packet route:** the repository has no Packet Tunnel Provider extension target or confirmed packet-tunnel-provider entitlement, and the injected datagram carrier is not yet a protocol-verified CDTunnel packet carrier. The new activation contract prevents false readiness; it does not manufacture a carrier or bypass Apple's entitlement requirements. A free Apple Developer Program account must not be assumed to support this capability. No device route, RSD reachability, or direct install is claimed.


## RSD route authorization hardening

- Added an opaque RemoteServiceDiscoveryRouteAuthorization value whose initializer is module-internal. Only the authenticated CDTunnel lifecycle can mint it after packet-route activation, binding it to the negotiated RSD endpoint and the expected device UDID.
- The public RSD connect entry point now requires this authorization. Raw endpoint-based connection is module-internal, so an external caller cannot bypass the packet-route activation gate by constructing an endpoint from an address or imported pairing record.
- The RSD peer_info handshake still validates the catalogue's UniqueDeviceID against the authorization's expected UDID; the token does not replace peer identity verification.
- Lifecycle tests now verify that authorization cannot be minted before activation or after failure/cancellation, and that the successful token carries the expected UDID and negotiated endpoint.

- RSD route authorization is now revocable: each token retains its owning lifecycle, is validated before and after socket establishment, and is rejected after route failure or cancellation. The peer_info UniqueDeviceID check remains mandatory.
- Route authorization now checks packet-route liveness before minting and both before and after RSD socket establishment. If the bridge stops or fails, the lifecycle revokes its outstanding tokens, closes the tunnel, and refuses RSD access.


## Peer trust, route-bound service plans, and DeviceLink integration

- Added `RemotePairingPeerTrustPin`: a 32-byte Ed25519 peer public key is accepted only after the user types its complete SHA-256 fingerprint. The pin binds the peer pairing identifier and expected device UDID; advertisements, Bonjour names, and UDIDs alone never create trust.
- Added `RemotePairingPeerTrustStore`, backed by the existing device-only `CredentialVault`/Keychain implementation. Stored pins are revalidated against their public-key fingerprint before use. A new `RemotePairingPairVerifyCredential(record:trustedPeer:)` initializer requires a matching device-scoped pin and the host identity from the imported RemotePairing record.
- RSD service connection plans now carry the opaque, revocable route authorization minted by the authenticated CDTunnel lifecycle. Every lockdown service connector validates the lease before opening the service and again after RSDCheckin. AFC, InstallationProxy and Misagent operations revalidate the lease around their requests and response loops.
- Added `RemoteServiceDiscoveryDeviceSession` to bind InstallationProxy browse/install/uninstall and Misagent profile copy/install/remove to one route-authorized RSD session. Browse results are bounded, identity-validated, deduplicated and sorted. App distribution channel is not guessed from InstallationProxy metadata.
- `TunnelDeviceLink` now accepts only an already authenticated `RemoteServiceDiscoveryDeviceSession` and exposes the actually implemented install/list/remove capabilities. It remains fail-closed when no such session is supplied. Profile renewal is not advertised: installing a profile with Misagent is not the same as issuing/renewing one through Apple Developer Portal.

**Remaining production blockers:** the app still has no end-to-end factory that takes a saved pairing record plus the independently confirmed peer pin and completes the live raw-socket Pair-Verify exchange; Bonjour discovery currently does not retain a connectable service endpoint for that factory. The CDTunnel packet carrier is still not protocol-verified/wired to the packet bridge, and there is no Packet Tunnel Provider app-extension target/approved entitlement. Therefore a real live-device `TunnelDeviceLink` session cannot yet be bootstrapped by the app, even though its authenticated-session operation adapter is now implemented. No direct-install readiness is claimed.


## Live Pair-Verify bootstrap integration

- Added `DiscoveredDevice.remotePairingEndpoint` to reconstruct the Bonjour service locator without treating it as identity proof.
- Added `RemotePairingPairVerifyCoordinator`: it opens the raw RPPairing control channel, validates the peer handshake, performs the state-1/state-2/state-3/state-4 `verifyManualPairing` exchange with the saved host identity and Keychain-backed peer trust pin, and returns only after mutual Pair-Verify verification. Each callback stage has a bounded timeout and cancels the channel on failure.
- Added `RemotePairingDeviceSessionBootstrap.open`: composes the verified control channel, TCP listener negotiation, TLS-PSK tunnel, CDTunnel handshake, injected packet-route activation, route-authorized RSD handshake and `RemoteServiceDiscoveryDeviceSession` construction. The expected RSD UniqueDeviceID is bound to the imported pairing record.
- This removes the previous missing live Pair-Verify coordinator and session-bootstrap seam. The bootstrap still requires a real `RemotePairingCDTunnelPacketRoute` implementation supplied by a Packet Tunnel Provider integration; no placeholder transport is substituted.


## QUIC packet carrier and network-settings integration

- Added `RemotePairingQUICPacketRoute`. After the reliable TCP/TLS CDTunnel control handshake, it performs a second encrypted `createListener` request for QUIC, creates a QUIC DATAGRAM connection pinned to the device raw public key returned inside that authenticated control response, and connects it to the IPv6 packet bridge. It does not reinterpret QUIC datagrams as a reliable byte stream.
- Made the encrypted RPPairing control codec safely reusable for sequential authenticated listener negotiations on the same verified control session; it rejects attempts to reuse the codec with a different Pair-Verify session.
- Updated `RemotePairingDeviceSessionBootstrap` to build the QUIC route itself from the verified control session and an injected packet interface, removing the earlier dependency cycle.
- Added `RemotePairingNetworkExtensionSettings.make(from:)` to build the negotiated IPv6 tunnel address, full IPv6 route, excluded remote peer host route (to prevent carrier recursion), and MTU. The existing NetworkExtension packet-flow adapter remains bounded and fail-closed.
- The remaining platform boundary is now specifically the Packet Tunnel Provider extension target, its signed entitlement, and a live `NEPacketTunnelFlow`; the QUIC packet carrier itself is no longer a missing implementation.
- Added `RemotePairingDeviceSessionBootstrap.openLink`, which returns `TunnelDeviceLink` only after the saved pairing record and user-confirmed peer pin complete live Pair-Verify, the TCP/TLS CDTunnel control handshake, QUIC packet-route activation, and RSD UniqueDeviceID validation.
- The bootstrap now requires an explicit packet-tunnel configuration callback between CDTunnel negotiation and QUIC route activation. A provider can apply `RemotePairingNetworkExtensionSettings.make(from:)` through `setTunnelNetworkSettings` before any RSD service is exposed; a silent no-op default is not allowed.


## Phase 4 follow-up — packet-provider configuration is mandatory

- Removed the default no-op `configurePacketTunnel` closure from both the endpoint-based session bootstrap and `openLink`. Every caller must now provide the operation that applies the negotiated `RemotePairingNetworkExtensionSettings.make(from:)` result through its actual Packet Tunnel Provider before QUIC packet-route activation.
- This closes a false-success path where a caller could previously omit provider setup, allow bootstrap to proceed, and only discover the missing packet-flow configuration later.
- Rechecked `project.yml`: the project currently declares the main app, Share extension, Widgets extension, and test bundles only. There is no Packet Tunnel Provider target, provider Info.plist, or provider-specific `com.apple.developer.networking.networkextension` entitlement. The main app entitlement file does not declare `packet-tunnel-provider`.
- A provider target cannot be represented as operational merely by adding Swift source: it must be correctly embedded, signed with the matching Network Extension entitlement, configured through the app's VPN manager flow, and supplied a real `NEPacketTunnelFlow`. The current free-Developer-Program setup is not evidence that Apple has granted that managed capability. No entitlement was fabricated and no app target was given an unsupported entitlement.
- The app's current Devices screen also does not invoke `RemotePairingDeviceSessionBootstrap.openLink`; the bootstrap is a library capability, not yet a user-facing connection flow. Therefore direct paired-device install remains unavailable in the shipped app until the provider target, entitlement, shared credential/session handoff, and app UI orchestration are implemented and signed.
- Validation is source-level only. No Xcode build, XCTest, CI run, or physical-device test was performed.


## Phase 4 follow-up — user-confirmed peer trust workflow

- Added a Pairing UI flow for a discovered RemotePairing service to create a peer trust pin. The service advertisement remains an untrusted locator; it is never used as the source of peer key material.
- The user must select an imported RemotePairing record that carries a device identifier, provide the device UDID, peer identifier, and 32-byte Ed25519 public key obtained through an independent trusted channel, calculate the SHA-256 fingerprint, and type the complete fingerprint before the pin is saved to the device-only Keychain.
- Saving is rejected unless the typed fingerprint matches the public key and the entered UDID matches the selected pairing record. The UI does not initiate Pair-Verify or claim that the peer is currently connected.
- Hardened stored-pin validation to reject NUL characters in peer identifiers as well as device identifiers.
- Updated pairing guidance to describe the current library implementation and the still-missing signed Packet Tunnel Provider/app connection integration, rather than incorrectly stating that no authenticated transport components exist.
- Direct install remains fail-closed. The trust UI is now present, but there is no Packet Tunnel Provider target/entitlement or app-managed packet-flow handoff. This work does not claim live device installation.


- Pairing record details now display the stored peer fingerprint and confirmation date when a compatible trust pin exists, and provide an explicit destructive action to revoke that pin from the device-only Keychain. Revocation removes the local trust anchor; it does not claim to revoke a remote Apple pairing session.

## Phase 4 follow-up — Packet Tunnel extension and credential boundary

- Added an XcodeGen KagiStorePacketTunnel app-extension target, its com.apple.networkextension.packet-tunnel extension-point metadata, and the RemotePairingPacketTunnelProvider principal class. The containing app embeds the extension.
- The provider owns the real NEPacketTunnelFlow and invokes the existing authenticated RemotePairingDeviceSessionBootstrap: saved device-scoped host identity + separately pinned peer key → Pair-Verify → TCP/TLS CDTunnel → apply negotiated NetworkExtension settings → QUIC DATAGRAM packet route → RSD identity validation. It retains the authenticated RSD device session for the provider lifetime and closes it when iOS stops the tunnel.
- Added an explicit shared Keychain access-group capability to KeychainVault and a RemotePairingSharedCredentialStore. The app stages only the selected RemotePairing record and its independently confirmed trust pin into the shared device-only Keychain group. Provider configuration carries only bounded non-secret locator/identity fields; private keys and pairing payloads are not copied into VPN preferences or App Group files.
- Added a host-side RemotePairingPacketTunnelController to save/load the NETunnelProviderManager configuration and start/stop the provider. The peer-trust confirmation UI now stages the credential pair and exposes an explicit Connect action; the provider reports connecting/connected status only from its own lifecycle.
- Added shared-credential store XCTest coverage for successful stage/load, identity mismatch rejection, and removal. Tests are authored but not executed.
- The packet-tunnel-provider Network Extension entitlement is declared on both the containing app target (for NETunnelProviderManager configuration) and the Packet Tunnel extension target (for NEPacketTunnelProvider execution); the app and extension share the same explicit Keychain access group and existing App Group. This source configuration does not prove that the Apple Developer team has enabled the Network Extension capability or that the provisioning profile contains the entitlement. iOS may reject VPN configuration save/start until Apple grants and signs that capability.
- The provider intentionally returns an error when required configuration or staged credentials are absent. It does not accept peer keys or pairing secrets from providerConfiguration, and it does not fabricate a successful session.
- Source research was informed by the public BariStore no-computer pairing/loopback workflow, AltLoad's documented wireless/hotspot and install orchestration, and SideInstaller's on-device install setup. Their custom/non-commercial licensing restrictions were respected: no source code, UI, or implementation was copied; KagiStore's provider and credential boundary are independent native implementations.
- Remaining validation: confirm the Network Extension entitlement in the Apple Developer portal and provisioning profile, generate the Xcode project, compile both host and extension targets, run the new and existing XCTest suites, approve the VPN configuration on a device, and verify a real Pair-Verify/CDTunnel/QUIC/RSD install cycle. None of those runtime validations has been performed.


## Phase 4 follow-up — provider operation IPC

- Added a versioned, request-ID-bound provider message contract for status, installed-app listing, IPA installation, and application removal. The message schema contains no pairing payload, private key, or peer key.
- Added an app-to-provider IPA handoff through the existing App Group container. The host copies a selected IPA into a protected Transfers directory under a generated UUID filename, computes SHA-256 incrementally, and sends only the filename and digest. The extension rejects path traversal, non-regular files, symlinks, invalid digest syntax, and oversized packages, recomputes SHA-256 before calling InstallationProxy, and removes the staged file after the operation.
- Added authenticated installed-app listing IPC. The extension returns only the complete, normalized DeviceAppRecord page produced by the existing InstallationProxy browse client; the host wraps it with the selected device identity and retrieval time. Unavailable listing is never converted into an empty list.
- Added Pairing detail UI actions for refresh installed apps, install IPA, uninstall with confirmation, and disconnect. The UI reports installation success only after the provider returns a successful InstallationProxy result.
- Added XCTest coverage for request/response serialization, request correlation fields, app-list payloads, and bounded error messages. Tests are authored but not executed.
- The existing Devices readiness panel now distinguishes an embedded provider extension from a live authenticated session: embedding is detected from the installed .appex bundle, while peer verification, connection, device authorization, and install capability remain separate states.
- Still pending: compile-time validation of the new extension and host IPC code, Apple entitlement approval/signing, real provider status observation and error recovery, device listing/install/uninstall on hardware, and lifecycle handling when the host app or extension is terminated mid-transfer. No Xcode build, XCTest, CI, or device test was run.


Apple's current Xcode guidance explicitly requires enabling the Network Extensions capability on the containing app target; the provider extension also needs the matching signed provider entitlement. The project now declares packet-tunnel-provider in both targets, but only Apple-issued provisioning profiles can establish whether the team is authorized to use it.

- Trust revocation and credential deletion now stop the Packet Tunnel first and remove the extension-shared trust pin or staged pairing record. Deleting an imported RemotePairing record no longer leaves an extension-only copy usable; the app-side trust pin is retained only when the user deleted the pairing record rather than explicitly revoking peer trust.


## Phase 4 follow-up — Install Queue, Store, Library and device presence

- Removed the unconditional tunnel preflight rejection. Before signing begins, the queue resolves the requested device identifier to a saved RemotePairing record that explicitly contains a device identifier, loads the user's confirmed Ed25519 peer pin, and performs a fresh bounded Bonjour scan. Only one exact service-name match is accepted; zero or ambiguous matches fail before signing. The provider still performs Pair-Verify and authenticates the device identity; Bonjour is only a locator.
- If the same target already has an authenticated provider session, the preflight reuses it after a provider status request validates the route lease. Otherwise it stages the selected record and pin into the shared Keychain and starts the provider.
- The delivery stage now sends the signed IPA through provider IPC to InstallationProxy. A new deviceInstalled receipt binds the device identifier to the SHA-256 of the signed artifact. The pipeline rejects a receipt with a missing device identifier, a mismatched digest, or the wrong channel.
- Signing history now records deviceInstallConfirmed only after the provider returns a successful InstallationProxy result. Downloads activity distinguishes confirmed direct installation from export and OTA handoff.
- Added a provider-backed DeviceLink adapter. The shared DeviceListingService now reads authenticated provider state and app listings, so Library/device presence reconciliation no longer always uses the fail-closed placeholder link. Profile renewal remains unsupported.
- Added direct paired-device installation actions to Library retained packages, Library update candidates, and Store App Details. Each uses the same Install Queue and the same preflight/signing/delivery pipeline.
- Added receipt-validation XCTest cases for valid, empty-device, digest-mismatch, and wrong-channel direct-install receipts. XCTest remains unexecuted.
- Runtime gates remain: the Network Extension packet-tunnel-provider entitlement and App Group must be present in the signed provisioning profiles. Apple's current documentation says the entitlement is required and the App Group must be registered for the app/team. The source tree cannot establish whether the user's free Developer Program team can obtain either capability; no entitlement availability is assumed.
- Still pending: progress streaming from InstallationProxy into queue rows, cancellation propagation all the way into the provider's active installation operation, interrupted-transfer recovery semantics, extension entitlement/App Group provisioning confirmation, XcodeGen/build/XCTest and physical-device validation. No build or tests were run.


## Phase 4 follow-up — InstallationProxy progress and cancellation

- Provider installation is now a request-correlated operation rather than a long blocking IPC call. The host receives an operation ID, then polls bounded status messages while the extension performs InstallationProxy work.
- The provider reports validated percentage progress (only finite values in the 0–100 range); the host normalizes it to 0–1 and forwards it through the InstallPipeline delivery progress callback into the existing serialized queue and Downloads activity rows.
- The provider accepts cancellation for the matching operation ID. Cancelling the host install task stops the Packet Tunnel; provider shutdown cancels the active InstallationProxy task and closes the authenticated RSD/CDTunnel session. Staged IPA cleanup occurs on provider completion/cancellation and on the host transfer scope exit.
- Only a terminal provider state of installed becomes a deviceInstalled receipt. Failed, cancelled, unknown, or stale operation IDs never become success.
- Added IPC serialization assertions for operation IDs and progress metadata. No Xcode build, XCTest, CI, or hardware validation was run.

- Provider status now includes capability flags derived from the authenticated RSD catalogue: listing/removal require InstallationProxy; IPA installation and cancellation additionally require the advertised AFC staging service. The host DeviceLink no longer assumes capabilities merely because a VPN profile exists. Generic file-transfer capability and provisioning-profile renewal are not advertised.

- InstallationProxy progress now flows from the provider's bounded status poll through InstallPipeline into Downloads/Activity queue rows. Cancelling the queue task sends a correlated cancel request and then stops the provider; provider shutdown cancels and awaits the in-flight installation task before closing the route. The next transfer prunes only UUID-named regular IPA staging files older than 24 hours, recovering leftovers from a host crash without touching recent files.
- Device Center now reads live provider status and RSD-negotiated capabilities rather than displaying a permanently unauthenticated assessment. The installation-ready state is shown only when the session has authenticated the peer and the catalogue exposes both required services.

## Phase 4 follow-up — transfer progress and interrupted-install recovery

- AFC's parallel writer now reports acknowledged bytes across all lanes through a serialized aggregate counter. InstallationProxy progress now includes the AFC staging phase and the device-side install phase; the provider maps both onto one monotonic 0–100% progress scale.
- The containing app receives the current phase label as well as the fraction, and Pairing details distinguishes package transfer from the InstallationProxy install stage. The existing Install Queue continues to receive normalized progress.
- A bounded, versioned App Group journal records the operation ID, device UDID, UUID-only staged filename, signed-artifact SHA-256, start time, state, progress and bounded error. It is written atomically before InstallationProxy starts and updated as progress/terminal states change.
- If the extension process is relaunched while a journal says installing/cancelling, the operation is conservatively converted to interrupted. It is never promoted to installed without a live provider's matching terminal status. Pairing details reconciles a still-running provider operation and otherwise asks the user to verify the app on-device before retrying.
- AFC and RSD TCP send operations now close their underlying sockets when their Swift tasks are cancelled, complementing cancellation-aware receive paths.
- Added tests for journal round-trip, matching-operation clearing, unsafe staged filenames, malformed digests, invalid states/progress, and monotonic parallel AFC upload progress. Tests authored only; XCTest not run.

- The recovery journal now also records the exact remote AFC staging path, but accepts only `/PublicStaging/KagiStore-<UUID>.ipa`. The path is persisted before AFC upload starts. Before the next install on a newly authenticated session for the same UDID, the provider attempts to remove that exact orphaned staging file; cleanup failures retain the path for a later retry. Provider startup itself remains bounded and does not wait for orphan cleanup. No general device filesystem browsing or arbitrary-path deletion was introduced.
- Host cancellation now waits for provider cancellation/shutdown before deleting the shared IPA copy, avoiding a race where the provider could still be reading the file during AFC transfer.

- Remote staging recovery is now end-to-end: the provider persists the generated `/PublicStaging/KagiStore-<UUID>.ipa` path before upload begins; before the next install after reconnecting to the same UDID, it attempts to remove only that allowlisted UUID path. A failed cleanup remains journaled for another reconnect. The app does not gain general AFC browse/delete access.

- A new install is blocked if the previous journaled AFC staging file cannot be safely removed. This preserves the orphan path for retry instead of overwriting the only recovery record and leaking an unknown staged package on the device.

- The concrete `PacketTunnelDeviceLink.connect(pairing:)` now consumes only a saved RemotePairing device-identifier record, loads its user-confirmed Ed25519 trust pin, performs fresh Bonjour locator discovery, rejects zero/multiple same-name candidates, reuses a matching authenticated session, and stops a different active target before reconnecting. `AppEnvironment` injects its existing Keychain credential vault; the link no longer exposes a permanently unsupported connect method.

- Direct Install Queue delivery now computes the signed IPA digest before staging, requires the App Group copy to match that digest, and re-hashes the source after InstallationProxy completion. A changed source file cannot produce a device-installed receipt.

- A missing App Group journal can be created for a first install; an unreadable, malformed or oversized existing journal now blocks new provider installs instead of being overwritten. This preserves unknown recovery state and prevents losing the only record of an orphaned device staging file.

- AFC removal now treats the protocol's `AFC_E_OBJECT_NOT_FOUND` status (8) as an idempotent cleanup success. This prevents a failed transfer that never created the remote file from leaving a stale journal path that would block every future install. Unexpected AFC statuses remain hard failures.

- Manual installation from Pairing Details now exposes an explicit Cancel action. It cancels the host task, sends the correlated provider cancellation request, waits for provider shutdown, and only then removes the shared staged IPA.

- The journal now keeps up to 16 independent device-UDID entries, so a stale package on one device does not overwrite another device's recovery state. Only terminal entries without a remote staging path may be pruned when the bounded journal is full; active or orphaned entries are never discarded.

- The App Group recovery journal now stores up to 16 per-device records, migrates the earlier single-entry format, and loads/restores only the active session's UDID. This prevents switching paired devices from overwriting another device's interrupted-install or remote-staging recovery data.

- Packet-flow reads now observe task cancellation, close the packet interface, clear bounded pending buffers and resume the suspended read continuation with CancellationError. Provider startup/shutdown cancellation can therefore unwind a blocked NEPacketTunnelFlow read rather than waiting indefinitely for another packet.

- Provider shutdown now awaits the cancelled startup task before reporting the tunnel stopped. Cancellation also propagates through the authenticated CDTunnel lifecycle and QUIC listener negotiation, and the packet-flow read continuation is resumed on cancellation so a startup blocked waiting for an IPv6 packet can unwind.

- Bootstrap failure cleanup now covers Pair-Verify failures and QUIC packet-route construction failures as well as later CDTunnel/RSD failures. The provider-owned packet interface is closed on every failed bootstrap path, preventing an unconsumed packet-flow read from surviving a rejected connection attempt.

- Provider status suppresses install/cancel capabilities if the shared recovery journal is unavailable or corrupt. A live RSD service catalogue alone is not enough to advertise installation readiness; the provider must also be able to persist safe recovery state.

- Packet Tunnel route settings now exclude both the negotiated CDTunnel peer address and the resolved outer QUIC carrier IPv6 address. The latter is passed from the authenticated control connection into provider configuration so the default IPv6 tunnel route cannot recursively capture its own carrier. Added tests for both exclusions and invalid outer IPv6 metadata.

- The Install Queue's durable job UUID is now the provider operation ID. The recovery journal also retains the expected bundle identifier. If the provider journal says InstallationProxy completed and a fresh InstallationProxy Browse result contains that exact bundle on the same UDID, Pairing Details offers an explicit user confirmation. Confirmation transactionally updates the interrupted JobQueueStore ledger and checkpoint to completed/deviceReported; without matching device, bundle, and live listing evidence, the job remains interrupted.

- LiveContainer handoff now matches its documented URL contract exactly: livecontainer[2|3]://install?url=<HTTPS IPA URL>. Removed the unsupported callback query (LiveContainer's install handler consumes only the url parameter), and added tests for variant selection, URL shape, HTTPS/credential restrictions and missing containers. The handoff remains explicitly unconfirmed until the user verifies the guest in LiveContainer; the host app cannot infer guest installation from the open-URL result.

- Cancellation now targets only the matching InstallationProxy operation. When the provider confirms a terminal state, the Packet Tunnel stays connected for subsequent device actions; if cancellation cannot be verified within the bounded wait, provider shutdown is used as a safe fallback before the shared IPA is removed. Provider responses expose a terminal-state predicate, with tests covering installed/failed/cancelled versus active/unknown states.
- Provider recovery-journal update failures are no longer silently ignored. A failed write or operation-identity mismatch disables subsequent installs and exposes a manual-verification warning rather than pretending recovery state remains durable.
- Provider shutdown now matches KagiStore's exact `<host bundle id>.packet-tunnel` identifier; it no longer stops an unrelated VPN provider merely because its bundle identifier shares the `.packet-tunnel` suffix.


## Latest source-level hardening

The newest implementation updates are summarized here; earlier dated follow-up entries below preserve the historical progression and should not be read as the current blocker list. Cancellation now leaves the Packet Tunnel connected when the provider confirms a terminal operation state, and falls back to provider shutdown only when safe cancellation cannot be verified. Provider recovery-journal write/identity failures disable further installs instead of being silently ignored. Provider shutdown is scoped to the exact KagiStore extension bundle identifier. These changes are source-authored and still require the build, XCTest and device release gates above.

## Provider IPC and device-switch lifecycle hardening

- Provider install-status and cancellation responses now distinguish a successful IPC lookup from the outcome of InstallationProxy. A known operation in an installed, failed, cancelled, or interrupted state is a valid status response; only an unknown operation ID is a lookup failure.
- Cancellation responses include the bounded provider message and progress metadata. Unknown operation IDs are no longer acknowledged as accepted cancellation requests.
- Before replacing the extension-shared pairing credential, the host now checks the exact embedded provider configuration. A live session for the same UDID is reused only after authenticated provider status confirms it; a different or transitional session is stopped before the shared credential slot is restaged.
- These changes reduce the risk of overwriting credentials while a previous device session is still active and make provider IPC status semantics unambiguous.

**Validation boundary:** regression tests were added for known terminal status outcomes. XCTest, Xcode build, CI, and physical-device validation were not run.

## Phase 4 — cancellation-safe remote IPA staging and host rollback

- The host now deduplicates cancellation requests by operation UUID across controller instances. The task cancellation handler and the install task's catch path therefore share one provider cancellation/poll/shutdown sequence instead of racing duplicate stop requests.
- If a Packet Tunnel start fails after extension-shared credentials are staged, the host first waits for provider shutdown, then restores the prior shared pairing record and peer pin when both existed; otherwise it removes the newly staged credential set. If shutdown cannot be confirmed, credentials are preserved rather than deleted under a potentially live extension.
- Remote IPA staging is now retained on task cancellation or CancellationError across AFC upload, service connection, and InstallationProxy response handling. Closing the local control stream is not treated as proof that the device has stopped using the staged package. The exact remote path remains in the durable journal for cleanup on the next authenticated session, before another install can start.
- Added regression coverage for the cancellation/staging-retention decision. These changes do not claim that the remote device has completed or aborted an InstallationProxy transaction until its terminal state is observed.


- Host-side cancellation now returns an explicit cleanup-safety result. The App Group IPA copy is deleted only after the provider reports a terminal operation state or iOS confirms the exact provider has disconnected. If both IPC and shutdown confirmation fail, the staged IPA is retained for bounded stale-file cleanup rather than being removed while InstallationProxy may still be reading it.

**Validation boundary:** source and XCTest changes were committed remotely; XCTest, Xcode build, CI and physical-device validation were not run.


## Cancellation outcome reconciliation — source-level hardening

- A cancelled provider-side task is no longer recorded as a confirmed device-side `cancelled` outcome. It is recorded as `interrupted`, because cancelling the local AFC/InstallationProxy stream does not prove that the device stopped consuming or installing the staged IPA.
- The exact remote staging path remains in the durable per-device recovery journal.
- Automatic stale-staging cleanup now refuses to remove a path for an `interrupted` operation. This intentionally blocks a subsequent install on that device until a terminal device outcome is established; it is safer than deleting a package that InstallationProxy may still be reading.
- Added journal regression coverage proving that an interrupted outcome retains its exact remote staging path and operation identity.

**Validation limitation:** source changes and test coverage are committed, but XCTest, Xcode build, CI and physical-device validation were not run. The interrupted-state path requires real-device reconciliation before it can be considered operationally complete.


### Post-command uncertainty rule

- The InstallationProxy client now tracks whether the device's `Install` command was sent.
- Before command submission, ordinary upload/connection failures may clean up a remote staging file when cleanup succeeds.
- After command submission, transport loss, route failure, malformed progress, response-limit exhaustion and missing completion all preserve the remote staging path. Only an explicit device-reported install rejection is treated as a terminal failure eligible for cleanup.
- Regression coverage distinguishes pre-command failures, uncertain post-command failures, missing completion, and explicit device rejection.

This is a fail-closed source-level safeguard. It does not provide a device-side cancellation API or prove how a specific iOS version behaves after a control-stream failure.


### Recovery-journal write failure during an active transfer

- If the provider cannot persist the operation identity or remote staging path, it now cancels the active install task immediately and marks journal capability invalid.
- The install client's cancellation path preserves the remote staging path rather than attempting an unsafe delete. Subsequent installs remain disabled while journal integrity is invalid.
- This avoids continuing an installation after losing the only durable reference needed to reconcile or clean up its device-side staged package.

## Shared Keychain bootstrap and staging rollback hardening

- Corrected the containing app's Info.plist to publish KagiSharedKeychainAccessGroup, matching the extension's existing value and the access group declared by both signed entitlement files. The shared credential-store initializer reads this key from Bundle.main; without it, app-side credential staging failed before the provider could load the pairing record and peer trust pin.
- Added a source-contract regression test covering matching host/provider Keychain access groups, App Group identifiers, the embedded Packet Tunnel target, and the provider entitlement declaration.
- RemotePairingSharedCredentialStore.stage now snapshots the previous pairing record and confirmed peer pin before replacing either Keychain item. If the second write fails, it restores the previous pair (or removes newly created entries when no prior pair existed); rollback failure is surfaced distinctly instead of silently deleting a previously usable credential.
- Added a fault-injection regression test proving that a failed trust-pin write restores the previous record and pin.

**Validation boundary:** changes are committed to the PR branch. Python and XCTest suites, XcodeGen, host/extension signing, Apple entitlement provisioning, VPN approval, and physical-device connection/install validation have not been run in this remote-only session. The provider target and source workflow exist, but direct installation remains contingent on Apple-signed entitlements and real-device interoperability.

## Peer-trust save/revoke consistency hardening

- The trust-confirmation UI now stages the provider-visible pairing record and peer pin before saving the app-local pin. If the local write fails, it restores the previous shared credential pair (or removes the newly staged pair); a rollback failure is surfaced explicitly. This prevents the UI from reporting a failed save while silently leaving a new provider credential behind.
- Shared credential removal now snapshots the prior record and pin and restores them if the second Keychain deletion fails. This avoids leaving a half-removed provider credential pair.
- Added XCTest fault-injection coverage for a failed trust-pin deletion and restoration of the previous record/pin, plus source-contract checks for trust-save ordering and removal rollback.

**Validation boundary:** these tests are authored but not run. The changes do not remove the external Apple entitlement/signing, Xcode build, XCTest, or physical-device validation gates.

## Device-scoped provider operation enforcement

- Packet Tunnel controller operations now require the active provider configuration's UDID to match the requested device before sending app-list, install, uninstall, or status IPC. A mismatch returns an explicit device-mismatch error and sends no operation request.
- Device-scoped disconnect now refuses to stop a provider session configured for a different UDID. Pairing Details uses the record's UDID for status refresh, installation, app removal, disconnect, and trust revocation.
- Added source-contract regression coverage for UDID binding across the controller and Pairing UI. This prevents one device's Pairing Details screen from acting on another device merely because the extension has one globally active VPN session.

**Validation boundary:** source-contract checks and XCTest remain unrun; this change has not been compiled or exercised against multiple physical devices.

## Trust-pin rotation and active-session identity binding

- Reusing an already-connected provider session now requires the shared Keychain pairing record and peer trust pin to exactly match the current selected record and user-confirmed pin. If either changed, the old provider is stopped and a fresh Pair-Verify bootstrap is required; the app no longer silently reuses a session authenticated under a superseded trust decision.
- Added source-contract coverage for the session reuse gate. This complements the device-UDID scoping added to Pairing Details operations.


## Phase 4 — DeviceLink adapter identity-gate corrections

- Corrected the Packet Tunnel DeviceLink adapter to pass the active device UDID into the controller's required device-scoped IPA installation API. The generic DeviceLink route can no longer call the controller without the same identity binding used by the explicit Pairing UI.
- Removed the adapter's same-UDID/connected early return during reconnect. The controller's start method now always gets the opportunity to compare the exact staged pairing record and user-confirmed peer trust pin; if either has changed, it tears down and performs a fresh Pair-Verify bootstrap rather than silently reusing the old live session.
- Added repository-level regression assertions for the device-scoped install call and trust-rotation reconnect path.

**Validation boundary:** these changes were committed to the Phase 4 branch. Python tests and Swift/Xcode compilation were not run in this remote GitHub editing session. In particular, the new regression assertions are authored but not executed; Packet Tunnel entitlement approval, QUIC/RSD interoperability, and physical-device installation remain unverified.


## Phase 4 — journal-aware shared IPA retention

- Added a recovery-journal query that identifies shared IPA filenames belonging to installing, cancelling, or interrupted device operations.
- Age-based App Group transfer cleanup now preserves those journaled files. If the recovery journal is unavailable or unreadable, cleanup fails closed and removes nothing; it no longer risks deleting a transfer that an extension may still be consuming after an unconfirmed cancellation or interruption.
- Added XCTest coverage for retaining active/interrupted entries while excluding terminal installed entries.

**Validation boundary:** source and test changes are committed. XCTest/Python execution, Xcode build, and physical-device verification were not performed in this environment.


## Phase 4 — explicit interrupted-install reconciliation

- Added a versioned provider IPC operation for resolving an interrupted InstallationProxy operation after the user independently verifies that no installation is still running.
- The provider accepts this operation only for the matching device UDID, operation ID, and interrupted state with no live local install task. It records an "abandoned" outcome, never upgrades the unknown result to "installed", and retries remote staging cleanup on the next authenticated session if cleanup cannot complete immediately.
- Added a destructive confirmation step in Pairing Details. The user must explicitly confirm that installation is no longer running; the UI warns that the final outcome remains unknown and requires checking the device before retrying.
- Added tests for the new IPC operation, terminal cleanup classification, journal retention, and source-level UI/provider wiring.

**Validation boundary:** code and tests are committed, but no Python/XCTest execution, Swift build, Packet Tunnel entitlement validation, or physical-device recovery test has been run. The user-confirmation path is implemented at source level only.


## Phase 4 — unresolved-install retry gate, route teardown, and device-scoped cancellation

- Tightened provider install admission: a new install may replace only an idle or known terminal journal state. An interrupted operation is blocked even when no AFC staging path was recorded, because InstallationProxy may already have accepted the install command. Provider capabilities now withhold install/cancel until that interrupted outcome is explicitly reconciled.
- Added explicit authenticated-route revocation to the RSD route authorization. Provider shutdown now closes the RSD socket and then revokes the lifecycle, closing the QUIC packet bridge, datagram transport, packet interface, and authenticated CDTunnel control session rather than relying on object deallocation.
- Scoped cancellation, its provider-stop fallback, and install recovery to the exact selected device UDID. A stale operation for one device can no longer issue a stop against a different device occupying the single Packet Tunnel provider slot.
- Added regression assertions for unresolved-install retry gating, full route teardown, and device-scoped cancellation/recovery.

**Validation boundary:** implementation and regression tests are committed at source level. The Python suite and XCTest were not executed, and no Xcode/Swift build or physical-device validation was available in this session.


## Phase 4 — recovery persistence and provider reconnect cleanup

- Recovered InstallationProxy status is now written back to the durable journal before it is returned as reconciled UI state. This prevents a later provider relaunch from reinterpreting a confirmed terminal result as an old in-progress operation.
- Provider reconnect now attempts cleanup of the exact remote AFC staging path for a known terminal operation immediately after loading its journal. An interrupted operation is deliberately not cleaned or promoted; the cleanup gate continues to require explicit reconciliation.
- Pairing Details disables the new IPA action while the selected device has an unresolved interrupted operation and explains that recovery must be resolved first.
- The provider startup cancellation race now uses the same full route-revocation path as ordinary provider shutdown.
- Regression checks cover the durable status write, UI retry gate, startup cleanup, and both provider teardown paths.

**Validation boundary:** these changes are committed as source-level implementation. Automated tests have been authored but not run; Xcode compilation, XCTest execution, Apple entitlement approval, and physical-device interoperability remain outstanding.


## Latest Phase 4 recovery and packet-boundary hardening

- Corrected a critical install-recovery classification gap: when InstallationProxy's Install command may have reached the device but the response stream fails before a terminal status, the service client now emits a typed `outcomeUnknown` error. The Packet Tunnel Provider records that operation as `interrupted`, retains its exact remote AFC staging path, blocks a new install, and requires the existing explicit user-resolution flow. It no longer incorrectly records a transport-uncertain install as a terminal `failed` operation eligible for automatic staging cleanup.
- Explicit device-reported InstallationProxy rejection remains a terminal failure and can be cleaned up. A confirmed `Complete` response remains the only path to the `installed` state.
- Hardened the NetworkExtension packet interface: a mismatch between packet count and protocol-metadata count now poisons/closes the packet interface instead of allowing a later read to continue after an ambiguous packet batch.
- Added regression coverage for the unknown InstallationProxy outcome classification and fail-closed packet metadata handling.

**Current source-level boundary:** the Phase 4 implementation includes the host/provider bootstrap, authenticated RemotePairing trust, CDTunnel/QUIC packet route, RSD service session, AFC/InstallationProxy operations, LiveContainer and OTA/export handoffs, and interrupted-install recovery. The changes above close two remaining source-level safety gaps found in the final integration audit. Xcode/Swift compilation, XCTest and Python-suite execution, Apple-signed Network Extension entitlement availability, VPN approval, and physical-device end-to-end validation remain unperformed; these are validation gates, not claims of runtime success.


## Current authoritative Phase 4 source status (2026-12-31)

This section supersedes earlier historical blocker lists above where later implementation entries close a previously named source gap.

- Added user-facing device provisioning-profile management to Pairing Details: authenticated Misagent CopyAll inventory, bounded metadata response, CMS-signature-verified/current-profile installation, and UUID-validated profile removal.
- Profile bytes are staged in the protected App Group transfer directory, SHA-256 checked by the provider, and never sent through provider IPC as a large JSON payload. The provider rejects profiles whose CMS signature is not verified or whose validity window has elapsed.
- The UI explicitly distinguishes device profile management from profile issuance/renewal. KagiStore does not claim to renew profiles through Misagent.
- Added Swift IPC round-trip tests and Python source-contract assertions for the complete host → provider → RSD/Misagent → UI path.

**Source implementation status:** Phase 4 source work is complete for the currently scoped features: OTA/export handoff, authenticated pairing and peer trust, provider lifecycle, CDTunnel/QUIC routing, RSD/RemoteXPC, AFC, InstallationProxy, Misagent profile management, app listing/install/uninstall, and interrupted-operation recovery. No further source-only feature gap is currently identified in the Phase 4 inventory.

**Excluded validation gates:** Xcode/Swift build, XCTest and Python-suite execution, Apple entitlement/provisioning approval, VPN approval, and physical-device end-to-end validation remain unperformed. These are runtime/platform validation requirements and must not be represented as passed. Phase 4 is source-implemented, not production-validated.


## Unit 4 follow-up — self-pairing source audit and current gap

This follow-up separates **self-pair setup** from the already-present **pair-verify/device transport**. They are different protocol operations and one must not be represented as the other.

### Additional source evidence reviewed

| Repository | Exact source paths inspected | Finding | Reuse decision |
|---|---|---|---|
| [BariStore](https://github.com/barismd/BariStore) | `baristore/device/rppairing.py`, `baristore/pairing/host.py`, `baristore/srp.py`, `docs/pairing.md`, `tests/mock_pairing_device.py` | The host-side self-pair flow first attempts Pair-Verify, then runs `setupManualPairing` M1–M6 on the same RPPairing connection when the device reports the host is not paired. Pair-Setup uses SRP-6a with the 3072-bit group and SHA-512, then derives Pair-Setup encryption/signing keys and exchanges encrypted identity material. | MIT; protocol behavior only. No source code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller) | `ios-app/PairingController.swift`, `ios-app/PairingView.swift`, `ios-app/DeviceConnection.swift`, `rust-core/src/pairing.rs`, `NOTES.md` | Its own-device flow is an RPPairing host advertised to iOS Settings. It requests Local Network permission, runs a listener, surfaces the pairing code while the app is backgrounded, and persists the returned device record. Its notes explicitly gate self-pairing to iOS 27; older systems need an externally created pairing file. | Custom source-available/non-commercial restrictions and vendored dependency closure; reference only. |
| [iLoaderX](https://github.com/iamgasgass/iLoaderX) | `ios-app/PairingController.swift`, `ios-app/PairingManager.swift`, `ios-app/PairingView.swift`, `ios-app/DeviceConnection.swift`, `rust-core/src/pairing.rs`, `NOTES.md` | Confirms the same iOS 27 own-device self-pair flow and the separate Side-by-Side flow. SideInstaller and iLoaderX share implementation lineage, so they are not counted as two independent protocol implementations. | Custom source-available/non-commercial restrictions; reference only. |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | `core/src/install/device.rs`, `docs/HOW-IT-WORKS.md` | Confirms the downstream device-operation chain after a pairing credential exists: RemotePairing/LocalDevVPN → RSD → AFC, InstallationProxy and Misagent. It does not replace the Pair-Setup host implementation required to create the first credential. | Custom non-commercial/restricted terms; reference only. |

### KagiStore comparison

- KagiStore already has a separate Pair-Verify state machine, encrypted RPPairing control channel, listener negotiation, TLS-PSK/CDTunnel, QUIC packet route, socket-backed RSD session and Packet Tunnel provider integration. Those are transport/session components; they do not create the first host pairing identity.
- `SelfPairingSession` and `SelfPairingCoordinator` currently provide a state model and ordered-step guard. The app's existing Pairing screen imports a pairing plist and supports manual peer-key pin confirmation; it does not run a local RPPairing host or `setupManualPairing` M1–M6.
- Therefore the self-pairing portion of Unit 4 is **not implemented**. Do not label the current imported-record + Pair-Verify path as computer-free self-pairing.

### Remaining implementation work

1. Add a native, bounded RPPairing host listener and Bonjour advertisement for the current device; request Local Network permission and handle listener lifecycle/cancellation.
2. Implement the device-initiated handshake and Pair-Setup M1–M6 with SRP-6a 3072-bit/SHA-512, constant-time proof verification, Pair-Setup HKDF labels and ChaCha20-Poly1305 message protection. Never log pairing codes, SRP values, private keys or encrypted identity payloads.
3. Generate a fresh host Ed25519 identity, validate the returned device identity/key material, build the RemotePairing plist, and persist it atomically in the device-only Keychain. Preserve existing records until the new credential is fully verified and persisted.
4. Gate own-device self-pairing to iOS 27 or later. On older systems, retain the explicit pairing-file import path; do not imply that an unavailable system flow can work.
5. Integrate the pairing-code surface and foreground/background lifecycle into the Pairing UI, with explicit cancel, wrong-code retry, timeout and stale-callback handling.
6. Add protocol-vector, malformed-message, wrong-code, cancellation, expiry, record-persistence and UI-state regression tests. Then verify the full Pair-Setup → Pair-Verify → authenticated tunnel → RSD chain on supported physical devices.

**Status:** Unit 4 remains incomplete. The trust-pin validation hardening and regression tests in this pass do not close the Pair-Setup/self-pairing gap. Existing transport XCTest coverage is authored but not run; no Xcode build, CI run or physical-device validation is claimed.

## Unit 4 implementation pass — native Pair-Setup and pairable-host wiring

### Implemented in KagiStore

| File | Change |
|---|---|
| `KagiStoreKit/Sources/CSRP/include/CSRP.h` | Added opaque native Pair-Setup SRP server API. |
| `KagiStoreKit/Sources/CSRP/CSRP.c` | Added accessory-side SRP-6a using the RFC 5054 3072-bit group, generator 5 and SHA-512; 16-byte salt, fresh 256-bit exponent, full-width 384-byte B, M1 constant-time proof verification, and M2 generation. Raw SRP premaster values stay in the C/OpenSSL boundary. |
| `KagiStoreKit/Sources/Devices/Pairing/RemotePairingPairSetupSRPServer.swift` | Added a Swift owner for the native SRP context, six-digit code validation, output cleansing and one-shot failure semantics. |
| `KagiStoreKit/Sources/Devices/Pairing/RemotePairingPairSetupSession.swift` | Added M1→M2, M3→M4, M5→M6 state machine; Pair-Setup HKDF labels; ChaCha20-Poly1305 M5/M6; OPACK identity parsing; Ed25519 peer signature validation; host identity creation; pairing-record construction; and a non-forgeable peer-proof token for trust-pin creation. |
| `KagiStoreKit/Sources/Devices/Communication/RemotePairingSelfPairingHost.swift` | Added an iOS 27-gated Network.framework listener advertising `_remotepairing-pairable-host._tcp`, bounded RPPairing framing/sequence handling, handshake response, code issuance, Pair-Setup dispatch, timeout and cancellation. |
| `KagiStoreKit/Sources/Devices/Pairing/RemotePairingPeerTrustPin.swift` | Added trust-pin creation only from the Pair-Setup peer-proof token, in addition to the existing manual fingerprint confirmation route. |
| `KagiStore/Resources/Info.plist` | Declared the pairable-host Bonjour service and updated the local-network purpose string. |
| `KagiStore/App/State/PairingStore.swift` | Added persistence for the generated pairing record and authenticated peer pin, with rollback and optional Packet Tunnel shared-Keychain staging. |
| `KagiStore/Features/Tools/PairingView.swift` | Added a computer-free pairing entry point, code/status presentation, and host cancellation. |
| `KagiStoreKit/Tests/Devices/PairingAndTransportTests.swift` | Added SRP challenge, invalid-proof, M1/M2 state, malformed M1 and host auth-tag regression tests. |

### Important remaining gaps — do not mark Unit 4 complete

1. **Background code presentation / host liveness:** the current UI displays the code in the app, but does not yet provide the Picture-in-Picture overlay/background execution behavior needed while Settings is foreground. A live listener being created is not proof that iOS will keep the app process scheduled through the Settings hand-off.
2. **Physical-device interoperability:** no supported iOS 27 device has yet verified Bonjour listing, Settings tap-through, Pair-Setup M1–M6, record importability, or the immediate Pair-Verify follow-up.
3. **Protocol vectors:** native C SRP server code and Swift Pair-Setup session tests are authored but not executed; add independent known-answer SRP M1/M2 vectors and a complete mock-device M1–M6 exchange before final validation.
4. **Pairing retry UX:** wrong-code rejection closes the current connection and reports failure; a polished retry should retain the host listener, issue a fresh six-digit code on the next M1, and avoid losing the user's pairing screen state.
5. **Host model identity:** the current app entry supplies `UIDevice.current.model` (a generic device family string), not a hardware model identifier. Confirm the exact expected model metadata on supported hardware.
6. **Transport lifecycle:** reconnect, listener restart, stale callback suppression, and foreground/background transitions still need device-level verification.
7. **Pair-Verify/RSD continuation:** the generated record and peer pin are staged, but the newly generated record has not yet been used in a live Pair-Verify → CDTunnel → QUIC → RSD session.

### Source provenance

- BariStore MIT: protocol behavior reviewed for the device-initiated pairable-host service, handshake, SRP-6a parameters, TLV8 M1–M6, HKDF labels, ChaCha20-Poly1305 nonces, OPACK fields, host auth tag and record layout. No code copied.
- SideInstaller and iLoaderX: iOS 27 self-pair host workflow and foreground/background lifecycle were reviewed as restricted-source references only. No code copied; shared lineage counted once.
- Existing KagiStore OPACK, TLV8, SipHash24, PairingRecord, RemotePairing envelope and CryptoKit/OpenSSL boundaries were reused as first-party components.

**Status:** Pair-Setup and pairable-host source implementation has been added, but Unit 4 remains incomplete until background presentation/liveness, independent protocol vectors, full transport continuation and physical-device verification are complete. No XCTest, Xcode build, CI or physical-device result is claimed in this pass.

## Unit 4 follow-up — wrong-code recovery and hardware model metadata

- Pair-Setup now treats an incorrect six-digit proof as a failed exchange rather than terminating the pairable-host listener. It invalidates the failed SRP/session context, clears the displayed code, sends the protocol rejection, and leaves the host available for a fresh M1 exchange. A new code is generated only when the device begins that next exchange.
- Pairing UI now distinguishes the cleared-code/retry state from an active six-digit code and gives an explicit retry instruction.
- Pairable-host metadata now uses the concrete `hw.machine` hardware identifier (for example, `iPhone16,2`) rather than the generic `UIDevice.current.model` family label. A guarded fallback remains for environments where sysctl lookup is unavailable.

**Remaining boundary:** this does not solve iOS background execution or PiP. No artificial/blank PiP playback or audio background-mode workaround was added; PiP must be a genuine user-visible supported media experience, and the app's TCP listener cannot be assumed to remain scheduled while Settings is foreground. Independent SRP known-answer vectors, full mock-device M1–M6, live Pair-Verify → CDTunnel → QUIC → RSD continuation, and physical iOS 27 validation remain outstanding. Unit 4 is still incomplete.

## Unit 4 continuation audit — existing core route versus app/device verification

A follow-up inspection of the current branch confirms that the post-pairing transport stages are not wholly absent from the codebase:

- `RemotePairingPairVerifyCoordinator.verify(...)` performs the live RPPairing Pair-Verify handshake and requires a trust-store credential for the exact pairing record.
- `RemotePairingDeviceSessionBootstrap.open(...)` composes Pair-Verify, encrypted `createListener` negotiation, authenticated TLS-PSK/CDTunnel lifecycle, QUIC packet-route activation, RSD route authorization, and `RemoteServiceDiscoveryNetworkClient.connect`.
- `openLink(...)` returns a `TunnelDeviceLink` only after that chain succeeds; failures cancel the lifecycle, close the packet interface and close the verified control channel.
- The app's `RemotePairingPacketTunnelController` separately stages the selected record and user-confirmed trust pin into the shared Keychain and starts the Packet Tunnel extension.

**Remaining integration boundary:** the new self-pairing completion path persists a host pairing record and peer trust pin, but it does not yet discover/resolve the peer's independent RemotePairing control endpoint and invoke the bootstrap with a verified RSD peer UUID. The TCP peer endpoint used for incoming Pair-Setup is not a valid substitute for the peer's outgoing RemotePairing service endpoint. The existing bootstrap API therefore must not be represented as an automatically connected device session after Pair-Setup.

**PiP/background boundary:** the current project has no sample-buffer PiP implementation. iOS may suspend the app after Settings takes foreground; the existing NWListener has no OS-granted indefinite background execution entitlement. A fake video, silent-audio keepalive, or long-running background task is not an acceptable substitute. A real user-visible PiP implementation can be attempted, but its sample-buffer lifecycle, PiP transition and Settings hand-off must be validated on a supported physical iOS 27 device before computer-free pairing can be called reliable.

**Verification boundary:** independent deterministic SRP known-answer vectors and a complete simulated client-side M1–M6 exchange are still absent. The existing test suite covers server challenge width, malformed/incorrect proof handling and M1→M2, but it does not independently validate the full transcript or M5/M6 interoperability. No Xcode/XCTest/CI/device validation was run for this audit. Unit 4 remains incomplete.


## Unit 4 source-pool continuation — pairing and transport integration

The Unit 4 source pool was rechecked against the current KagiStore implementation. This is a behavioral/protocol audit; it does not authorize importing restricted code or UI.

| Source | Unit 4 evidence reviewed | KagiStore decision |
|---|---|---|
| [BariStore](https://github.com/barismd/BariStore) | Pairable-host handshake, SRP Pair-Setup M1–M6, OPACK identity exchange, Pair-Verify, tunnel listener and device transport. Its M6 host-info fields and identity layout were compared with KagiStore. | MIT protocol reference. Keep the independent native Swift/C implementation; no source copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller) | PairingController, PairingManager, PairingView, DeviceConnection, pairing host, pairing Live Activity/notification and Rust pairing core. | Custom non-commercial restrictions: behavioral reference only. Its Live Activity/notification is not proof of indefinite listener execution. |
| [iLoaderX](https://github.com/iamgasgass/iLoaderX) | Matching pairing controller/manager/view and device-connection lineage; same own-device and side-by-side pairing model. | Custom non-commercial restrictions. Shared SideInstaller lineage counted once, not as an independent protocol implementation. |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | RemotePairingPort and device/tunnel path: discover _remotepairing._tcp, prefer advertised port, retain last known port, and use bounded fallback probing before RSD/device operations. | Restricted custom terms: behavior reference only. KagiStore must keep endpoint discovery separate from the Pair-Setup listener endpoint and authenticate through Pair-Verify. |
| [Quill](https://github.com/NuzProjects/Quill) | OnDevicePairing, PairingHost usage, Wi-Fi gate, notification code surface, bounded background task, pairing health and Loopback VPN hand-off. | GPL-3.0: no code/UI reuse. Do not copy its background-audio keepalive approach; KagiStore must not fake audio or claim that a background task guarantees listener liveness. |
| [SideStore](https://github.com/SideStore/SideStore) | Bonjour discovery/resolution, local-network permission checks, pairing-file management and wireless pairing UI. | AGPL-3.0: reference-only for this clean-room implementation. Keep discovery metadata untrusted and Pair-Verify mandatory. |
| [AltStore](https://github.com/altstoreio/AltStore) | Desktop device discovery and pairing/install service integration. | AGPL-3.0: reference-only. Its computer-hosted flow does not solve computer-free iOS Pair-Setup. |
| [SayoSign](https://github.com/Asuka4scape-team/SayoSign) | Pairing-file import and tunnel-backed device check/install path. | GPL-3.0: reference-only. It assumes an existing RPPairing file; it is not a Pair-Setup host. |
| [RyukSign](https://github.com/iyanmahbub/RyukSign), [Ksign](https://github.com/Nyasami/Ksign), [Feather](https://github.com/claration/feather), [KorSign](https://github.com/korboybeats/KorSign), [SignOs](https://github.com/ihateios/SignOs), [DefianceSign](https://github.com/Ventspew/DefianceSign), [NexStore](https://github.com/NexSideloading/NexStore) | Pairing/tunnel settings and imported pairing-file flows were inspected. The Feather/IDeviceKitten-derived family shares substantial lineage; these are not seven independent Pair-Setup implementations. | GPL-3.0 family: no code/UI reuse in KagiStore. Preserve only the high-level requirement to distinguish imported credentials, VPN/tunnel availability and authenticated device state. |
| [Odysseus](https://github.com/odysseus-dev/odysseus) | Repository tree did not expose an iOS RemotePairing/Pair-Setup implementation in the inspected branch. | No Unit 4 feature selected from this repository. |

The remaining selected source pool contains no additional independent Pair-Setup host protocol beyond the BariStore/SideInstaller lineage and Quill's related own-device flow. The sources above also reinforce that pairing-file import, RemotePairing Pair-Setup, Pair-Verify and the later RSD tunnel are distinct lifecycle stages.

### New KagiStore integration defect fixed

Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift previously loaded the peer trust pin but discarded it, then called RemotePairingDeviceSessionBootstrap.open(..., rsdPeerIdentifier: UUID()). That supplied a newly generated, unrelated UUID to the RSD connection even though the verified Pair-Setup/peer-trust record already carried the peer identifier.

The provider now retains the loaded RemotePairingPeerTrustPin; checks that the pairing record and pin both belong to the requested device UDID; parses the authenticated trustPin.peerIdentifier as the RSD UUID; refuses tunnel startup with a typed invalidPeerIdentifier error if the value is not a valid UUID; and passes that exact verified identifier to the bootstrap rather than generating a random UUID.

A source-contract regression test was added to scripts/tests/test_remote_pairing_shared_entitlements.py. The test suite was not run, in accordance with the project instruction to defer validation until all 12 units are implemented.

### Remaining Unit 4 gates

1. Independent deterministic SRP known-answer vectors and a complete simulated client M1–M6 transcript still need to be authored and executed.
2. Pair-Setup completion still does not automatically resolve the peer's _remotepairing._tcp endpoint and initiate the authenticated bootstrap from the saved record. The incoming _remotepairing-pairable-host._tcp listener endpoint must never be reused as the outgoing peer service endpoint.
3. Background listener liveness during the Settings hand-off is not guaranteed by iOS. A genuine user-visible PiP design, if pursued, requires a real sample-buffer PiP lifecycle; fake media/audio keepalive is excluded.
4. Supported physical iOS 27 device verification is still required for Bonjour discovery, Settings hand-off, Pair-Setup M1–M6, pairing-record importability, Pair-Verify, CDTunnel/QUIC and RSD continuation.
5. Xcode build, XCTest and CI validation remain deferred by the user's project-wide instruction until all 12 units are implemented.

**Status:** the source audit and one concrete RSD identity integration defect are addressed in this continuation. Unit 4 is not marked complete because endpoint auto-discovery/bootstrap, background liveness and physical-device interoperability remain unresolved.


## Unit 4 implementation continuation — automatic peer discovery and authenticated bootstrap

### Source behavior used (clean-room)

- **AltLoad / RemotePairingPort.swift**: browse `_remotepairing._tcp`, resolve each Bonjour service to its port and address, read TXT `identifier` and `authTag`, and distinguish the local peer service from unrelated devices. Its fallback probes a last-known/usual port through a specific loopback-VPN target. KagiStore adopts the service-browser + resolved service endpoint + TXT identifier flow, but deliberately does not probe guessed ports: a service endpoint is the authoritative locator, and a blind fallback could connect to an unrelated listener. Pair-Verify remains mandatory.
- **BariStore / PairableHost**: Pair-Setup M5 identifies the connecting peer and M6 publishes the host identity. KagiStore therefore matches the post-pairing `_remotepairing._tcp` TXT `identifier` to the peer identifier authenticated in M5, not to the pairable-host service instance name or the host's own M6 identifier.
- **SideInstaller / iLoaderX**: their own-device pairing flow reinforces that pairable-host advertisement and the post-pairing device service are separate endpoints. Their restricted implementations remain behavioral references only.

### KagiStore code now wired

1. `DiscoveredDevice` now carries the `_remotepairing._tcp` TXT `identifier` separately from the Bonjour instance/service name. Missing or malformed identifiers are not inferred from the display name.
2. `DeviceDiscoveryService.discover(peerIdentifier:timeout:)` performs bounded Bonjour discovery and returns only a service whose TXT identifier parses to the exact UUID from the authenticated Pair-Setup peer proof. No match, malformed identity and ambiguous duplicate matches fail closed.
3. The self-pairing completion callback now saves the authenticated pairing record and trust pin, discovers the peer service, loads the saved trust pin, and starts `RemotePairingPacketTunnelController` automatically.
4. The app controller checks that the discovered TXT identifier equals the saved trust pin's peer identifier before staging credentials. It passes the peer identifier with the service endpoint into the Packet Tunnel configuration.
5. The Packet Tunnel Provider checks the configured peer UUID against the Keychain trust pin and uses that same pinned identifier for RSD. The bootstrap independently checks the discovered peer identifier against the Keychain pin before opening the service endpoint.
6. `NWEndpoint.service` is passed into the existing `NWConnection` control-channel implementation. Network.framework performs the Bonjour service resolution as part of connection establishment; the subsequent Pair-Verify, createListener, TLS/CDTunnel, QUIC and RSD stages remain authenticated and bounded by their existing timeout/cleanup paths.
7. Unit tests were added for TXT identifier extraction, case-insensitive UUID matching, refusal to infer identity from a service name, and bootstrap rejection when the advertised peer differs from the pinned peer. Source-contract checks cover the app → provider configuration hand-off and automatic post-pairing call.

### Current implementation boundary

The automatic peer discovery and bootstrap wiring is now present in source. The app's local-network permission text and `NSBonjourServices` declaration already include `_remotepairing._tcp`; no new permission declaration was required. The controller still relies on the Packet Tunnel entitlement and a usable signed provisioning profile. If Bonjour does not expose the peer service, the credential remains safely stored and the UI reports that automatic connection did not complete; it does not invent an address or port.

Validation has not been run: the project instruction is to defer tests, Xcode build, XCTest and CI until all 12 units are implemented. Physical iOS 27 validation is still required to confirm the actual system TXT identifier matches the M5 peer identifier and that the system service becomes visible after Settings completes Pair-Setup.


## Unit 4 continuation — strict TLV8 field boundaries

Additional clean-room source review:
- [BariStore `baristore/srp.py`](https://github.com/barismd/BariStore/blob/main/baristore/srp.py), reviewed blob `84b50bb856b6040ffa268e6165b9b3e902b307c9`: confirms Pair-Setup's 3072-bit group, SHA-512, (g=5), `Pair-Setup` identity, minimal integer encodings for proof transcripts, and the distinction between Pair-Setup's unpadded (H(g)) and GrandSlam's padded-generator variant.
- [siboot `minis/src/fake_iphone.rs`](https://github.com/FrizzleM/siboot/blob/main/minis/src/fake_iphone.rs), reviewed blob `aec24603263a9bb417d9abeb74cf0023b6eb7370`: supplies an independent device-role M1–M6 simulation shape, including verification of M4 and decryption/signature validation of M6. Used as a behavioral test reference only.
- The existing KagiStore SRP server's M1/M2 calculations were compared against BariStore's independently maintained client/server equations. The current server uses the Pair-Setup-specific unpadded generator hash, a 384-byte (B), minimal (A), SHA-512 (K=H(S)), and constant-time proof comparison. No transcript formula change was justified by this comparison.

Implementation:
- TLV8 decoding now joins same-type fragments only when the previous fragment filled the 255-byte wire limit. Adjacent short fields of the same type remain distinct; the 0xFF/0x00 separator ends a fragment run.
- Added `values(of:in:)` and `uniqueValue(of:in:)`. Pair-Setup now uses unique-field lookup for every parsed field, so duplicate state/method/key/proof/encrypted-data/identity fields fail closed instead of silently accepting the first value.
- Added regression source for adjacent duplicate fields, 255-byte fragmentation, separators, missing/duplicate unique fields, and duplicate Pair-Setup M1 fields.

Validation status:
- Changes are committed on the branch. XCTest, Python tests, CI and device validation remain intentionally unrun until the project's 12-unit implementation sequence reaches its final validation stage.
- This resolves a TLV8 parser ambiguity at the protocol boundary; it does not prove SRP interoperability with a physical iOS 27 device. A complete independent simulated M1–M6 execution and physical Settings hand-off remain open Unit 4 gates.


## Unit 4 continuation — per-pairing host metadata

- Removed the fixed M6 Bluetooth/MAC address and serial-number placeholders.
- Each generated host identity now carries a six-byte locally administered unicast address and a 12-character uppercase hexadecimal serial token. M6 emits the same address bytes in `mac` and the corresponding colon-separated `btAddr`; it does not claim a globally assigned physical NIC address.
- Added tests for address bit semantics, serial format, and separation between independently generated host identities.
- This is generated virtual-host metadata, not a hardware-derived Bluetooth identity. Whether iOS 27 accepts this metadata in the actual Settings hand-off remains a physical-device gate.


## Unit 4 continuation — deterministic SRP reference vector

- Added `scripts/tests/test_remote_pairing_srp_vector.py`: a standard-library-only independent Pair-Setup SRP-6a reference model with fixed salt, six-digit code, client exponent and server exponent.
- The fixture locks the expected 64-byte session key, M3 client proof and M4 server proof. It also checks that the production C bridge retains the Pair-Setup-specific group, identity, generator, transcript encoding and constant-time proof comparison.
- This is a deterministic reference-model/source-contract test. It does not call the production C implementation and is not a substitute for the full device-role M1–M6 interoperability test.
- As required by the project's implementation sequence, the new test was authored but not executed.


## Unit 4 continuation — device-role interoperability, export, and PiP

### Source review (behavior only; no third-party implementation copied)

- BariStore `baristore/pairing/host.py`, `identity.py`, `srp.py`, `tests/mock_pairing_device.py`, and `tests/test_pairing.py` at `5960f260dca3acd73a2f34b56a385b6c0260f92b`: independent device-role client sends `originatedBy=host`; the accessory/host replies as `originatedBy=device`. The simulator verifies M2 and M4, performs M5, decrypts M6 and checks the accessory Ed25519 signature. Its pairing-record export contains the portable host identity rather than peer catalogue metadata.
- SideInstaller at `46b4337ec4a52513efc0e337efcba51a23a0427a` and iLoaderX at `37b6bf720ff2facd875ed1e162f078c781339dc9`: reviewed their pairing manager, pairing lifecycle, cancellation and target-install organization. The iLoaderX/SideInstaller pairing stack substantially overlaps; neither was treated as independent protocol confirmation.
- AltLoad at `20f6728bda832749f641b1d7c4e2195d0413ec74`: reviewed Bonjour endpoint resolution and TXT identity/authTag handling. KagiStore continues to use the resolved service endpoint and authenticated peer identity; no guessed-port probing was added. AltLoad's silent-audio/location keep-alive implementation was not copied.
- The source repositories are behavior/protocol references only. KagiStore's implementation and test harness remain independently authored.

### Implementation changes

- **Fixed the RPPairing origin-role inversion.** The listener already configured its sequence monitor for the connecting `.host` peer, but its explicit origin guard incorrectly required `.device`. It now accepts incoming Settings/client frames as `.host` and continues to emit accessory responses as `.device`. This was a blocking wire-interoperability defect.
- Added `scripts/tests/remote_pairing_device_simulator.py`, an independent Python device-role simulator. It speaks the RPPairing frame format, negotiates wire v26, performs SRP-6a M1–M4, creates a signed M5 identity, decrypts M6 and verifies the host's Ed25519 signature and OPACK metadata. It requires the optional `cryptography` Python package and connects only to the explicitly supplied resolved Bonjour host/port; it does not scan guessed ports.
- Added a wire-role source-contract test covering the host/device origin direction and simulator M2/M4/M6 verification.
- RemotePairing file export now strips local `peer_*` catalogue metadata and emits the portable host identity fields while preserving unrelated unknown fields. This follows the interoperability shape of BariStore's `remote_only_xml` behavior.
- Added a real sample-buffer Picture-in-Picture pairing card using `AVSampleBufferDisplayLayer` and `AVPictureInPictureSampleBufferPlaybackDelegate`. The user explicitly starts PiP from the pairing screen; the code/status is rendered as visible video frames. The app uses the playback audio-session category and `UIBackgroundModes=audio` required by Apple's PiP guidance, but does not create an audio player, silent track, or location keep-alive. PiP availability and start failures are surfaced in the UI. Apple documents the playback category and PiP background mode as part of the sample-buffer PiP setup: https://developer.apple.com/videos/play/wwdc2021/10290/ .

### Remaining Unit 4 gates

- The independent simulator is authored but has not been run against an iOS listener. A reachable Bonjour endpoint, a physical second device or client, and the live six-digit code are required.
- Picture-in-Picture and Settings hand-off must be exercised on physical iOS 27 hardware. PiP can present the code but does not override iOS network/background scheduling guarantees.
- End-to-end Pair-Verify, authenticated CDTunnel/QUIC packet route, RSD connection, and provider entitlement behavior still require a physical iOS 27 device with the required signed Network Extension profile.
- No Xcode build, XCTest, Python suite or CI was run; validation remains deferred until all 12 implementation units are complete.


## Unit 4 source-pool continuation — endpoint discovery and retry behavior

Additional behavior-only review at the pinned source revisions:

- AltLoad `core/src/install/tunnel.rs` and `ios/App/Core/Device/RemotePairingPort.swift` distinguish the RemotePairing listener from the RSD endpoint, browse and resolve `_remotepairing._tcp`, inspect the TXT identity/authTag, and retain a tunnel only while a real service request still answers. AltLoad also has fallback port probing and tunnel reuse tied to its loopback-VPN architecture.
- SideInstaller `rust-core/src/pairing_port.rs` documents dynamic-port probing and a protocol handshake probe before dialing. Its implementation and iLoaderX's related pairing lineage are restricted/custom-source references, not code sources.
- KagiStore deliberately keeps the safer app-to-device path: exact Bonjour TXT peer-UUID matching, a resolved service endpoint, a separately pinned peer key, and authenticated Pair-Verify before tunnel setup. It does not scan dynamic ports, guess the default port, or treat a successful TCP connect as peer authentication. AltLoad's long-lived loopback-VPN tunnel reuse is not applicable to KagiStore's NetworkExtension packet route and was not copied.
- The previous UI said the native host itself was “in progress” even though its implementation now exists. The copy now identifies it as implemented while clearly retaining physical iOS 27 Settings/PiP/background validation as outstanding.
- Added a retry action after successful Pair-Setup when Bonjour discovery or Packet Tunnel startup fails. It reuses the saved pairing record and authenticated peer pin, rediscovers only the exact pinned UUID, and retries the authenticated provider start. It does not repeat Pair-Setup, rotate keys, or trust a new advertisement.

No third-party source code, UI, or implementation was copied. The source-pool revisions and licensing restrictions remain recorded above. Regression coverage was added but has not been executed; tests/build/CI remain deferred until the final 12-unit validation stage.

## Unit 4 final implementation reconciliation

The earlier continuation notes listed Pair-Verify, CDTunnel/QUIC, RSD, and Packet Tunnel entitlement wiring as if these were still absent. A full source-tree reinspection on the current branch confirms that the implementation is already present; these are now **integration/device validation gates**, not missing source modules:

- `RemotePairingPairVerifyCoordinator.swift`: opens the advertised `NWEndpoint.service`, sends the RemotePairing handshake, completes both `verifyManualPairing` messages, and returns only after the peer key is verified against the saved trust credential.
- `RemotePairingTunnelListenerNegotiator.swift` + `RemotePairingTunnelSession.swift` + `RemotePairingTLSPSKTunnel.swift`: authenticated `createListener`, TLS-PSK tunnel establishment and bounded cleanup.
- `RemotePairingAuthenticatedCDTunnelLifecycle.swift` + `RemotePairingCDTunnelSession.swift`: negotiates CDTunnel, enforces the packet-route activation boundary, and authorizes RSD only after route activation.
- `RemotePairingQUICPacketRoute.swift` + `RemotePairingQUICConnectionFactory.swift` + `RemotePairingQUICDatagramTransport.swift`: separately negotiates a QUIC DATAGRAM listener, pins the exact raw TLS peer public key returned over the authenticated control channel, and forwards complete IPv6 packets without stream framing.
- `RemotePairingNetworkExtensionPacketInterface.swift` + `RemotePairingPacketTunnelProvider.swift`: binds the packet bridge to `NEPacketTunnelFlow`, installs negotiated IPv6 routes, excludes the outer carrier, and opens RSD using the peer UUID from the shared Keychain trust pin.
- `project.yml`, `Extensions/PacketTunnel/Info.plist`, `Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements`, and `KagiStore/Resources/KagiStore.entitlements`: declare and embed the Packet Tunnel Provider target and its Network Extension/shared Keychain/App Group entitlement configuration. These declarations do not grant Apple's production entitlement; the signed provisioning profile must carry it.
- `RemotePairingPacketTunnelController.swift` and `PacketTunnelDeviceLink.swift`: stage only the selected record and confirmed peer pin in shared Keychain, start/reuse the provider only for the same device and exact trust decision, and expose DeviceLink readiness only after provider IPC reports an authenticated session.

### Additional failure-path correction

- `RemotePairingPacketTunnelProvider.startTunnel` installs the negotiated IPv6 interface before the later QUIC/RSD stages have all succeeded. A later failure could therefore leave partially installed routes while the provider reports startup failure. The provider now explicitly calls `setTunnelNetworkSettings(nil)` on startup failure and during stop, after cancelling/closing active work. The original connection error remains the reported startup error.
- Added a source-contract regression test for both cleanup paths in `scripts/tests/test_remote_pairing_shared_entitlements.py`. It was authored but not executed, consistent with the instruction to defer validation until all 12 units are implemented.

### Exact remaining external gates (not implementable from repository edits alone)

1. A physical iOS 27 Settings client must complete Pair-Setup against the listener and prove the TXT `identifier` is the same UUID returned by the authenticated M5 peer proof.
2. Run the independent `remote_pairing_device_simulator.py` against the live listener and six-digit code; then run the real Settings client through Pair-Setup → Pair-Verify → createListener → TLS/CDTunnel → QUIC DATAGRAM → RSD.
3. Exercise PiP/Settings hand-off, app suspension/resume, Bonjour advertisement recovery, and listener liveness on physical hardware. PiP is not a general background-network execution entitlement.
4. Sign/install the embedded Packet Tunnel extension using a Developer Program profile that actually includes `com.apple.developer.networking.networkextension` with `packet-tunnel-provider`; confirm iOS accepts the provider and shared Keychain access groups.
5. Confirm a real device can perform authenticated RSD service discovery and the supported device operations through the provider. A successful compile or a saved VPN profile is not evidence of a live device session.

These gates require a physical iOS 27 device, the paired second device or Settings client, and an Apple-signed profile with the entitlement. No repository-only change can honestly mark them complete. No tests, Xcode build, XCTest, CI, or device validation were run.


## Unit 4 — complete 15-repository source-pool reconciliation

The requested source pool is exactly the 15 repositories below. This table separates independent Unit 4 transport behavior from adjacent signing/storefront features; it does not imply that every feature in a sideloading application belongs in the device-transport unit.

| # | Repository and reviewed revision | Unit 4 behavior considered | KagiStore disposition |
|---:|---|---|---|
| 1 | [BariStore](https://github.com/barismd/BariStore) — `5960f260dca3acd73a2f34b56a385b6c0260f92b` | Pairable-host advertisement, SRP Pair-Setup M1–M6, OPACK identity payload, Pair-Verify, service announcement and device transport. | Implemented independently: host Pair-Setup, identity proof, portable record export, peer discovery, Pair-Verify, authenticated tunnel and RSD bootstrap. |
| 2 | [SideInstaller](https://github.com/FrizzleM/SideInstaller) — `46b4337ec4a52513efc0e337efcba51a23a0427a` | Pairing manager/controller lifecycle, own-device pairing, pairing target handling, notifications/Live Activity, direct Lockdown and device connection. | Pairing lifecycle and cancellation are implemented; explicit PiP pairing-code presentation is used instead of treating a notification/Live Activity as background execution. Direct Lockdown is not substituted for the authenticated RSD tunnel. |
| 3 | [AltLoad](https://github.com/mirazbakis/AltLoad) — `20f6728bda832749f641b1d7c4e2195d0413ec74` | Separate `_remotepairing._tcp` endpoint discovery, Bonjour resolution/TXT identity, tunnel health/reuse, and RSD-backed device operations. | Implemented the separate resolved service endpoint, exact authenticated peer-UUID match, trust-pinned Pair-Verify, Packet Tunnel lifecycle and RSD service catalogue. Deliberately excludes guessed-port scans and unauthenticated TCP probes. |
| 4 | [iLoader](https://github.com/nab138/iloader) — `6d88f5b0e30dc5e0deacf2af1893134c84ed1eec` | Desktop usbmuxd device discovery, Lockdown pairing-record generation, RemotePairing record generation and handoff/import targets. | Treats desktop usbmuxd as a computer-side transport only; it is not falsely represented as an on-device iOS transport. Pairing-record import/export interoperability is retained in KagiStore's pairing boundary. |
| 5 | [iLoaderX](https://github.com/iamgasgass/iLoaderX) — `37b6bf720ff2facd875ed1e162f078c781339dc9` | Pairing manager/controller/view, pairing target selection, device connection and pairing lifecycle. | Its SideInstaller lineage is counted once, not as a second independent protocol implementation. Equivalent lifecycle behavior is represented in KagiStore's own pairing coordinator and UI. |
| 6 | [RyukSign](https://github.com/faroukbmiled/RyukSign) — `a22f641735677f984ec6a614a0d742bbb2846cb0` | Existing pairing-file/tunnel settings and device-facing app workflows. | No additional independent Pair-Setup host or RSD transport was identified in the scoped Unit 4 review. Signing, download and library functions remain in their own roadmap units. |
| 7 | [Ksign](https://github.com/Nyasami/Ksign) — `c14dedc0c9dadb669021cce83435b14f781b8412` | Imported pairing/tunnel configuration and device-related application workflows. | No separate Pair-Setup host protocol identified; no duplicate transport implementation added. |
| 8 | [Feather](https://github.com/claration/feather) — `dcd33d8483120d6c59cf20add4993e9920c39226` | Tunnel/pairing settings, pairing-file use and device installation organization. | No independent Pair-Setup host protocol identified. Its broader signing and installation UI is outside Unit 4. |
| 9 | [KorSign](https://github.com/korboybeats/KorSign) — `f20892f43177476ef769b2ac76fc038f87d963ec` | Tunnel settings, pairing-file workflows and device-related services. | No separate Pair-Setup host protocol identified; shared Feather/IDeviceKitten lineage is not counted as independent confirmation. |
| 10 | [Odysseus](https://github.com/mirazbakis/Odysseus) — requested URL returned GitHub 404 during this review. | The exact requested repository could not be resolved, so its source files and license could not be authenticated. | No feature is attributed to this repository and no replacement repository is silently substituted. Re-review requires an accessible canonical URL. |
| 11 | [SignOs](https://github.com/ihateios/SignOs) — `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | Pairing/tunnel settings and imported pairing-file flows in the Feather-derived application family. | No independent Pair-Setup host protocol identified; no code/UI reuse. |
| 12 | [Quill](https://github.com/NuzProjects/Quill) — `cd77ff972365125601e8d5b96bbef5d2069bc4a2` | On-device pairing host usage, Wi-Fi/lifecycle gating, pairing health, notifications and loopback VPN handoff. | The relevant lifecycle and handoff requirements are covered by KagiStore's host, Bonjour discovery and authenticated provider flow. Background-audio keepalive is intentionally excluded; it cannot guarantee listener execution. |
| 13 | [NexStore](https://github.com/NexSideloading/NexStore) — `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | Pairing-file and tunnel configuration within a signing/storefront application. | No additional independent Pair-Setup/RSD transport identified. Adjacent certificate/signing features belong to other units. |
| 14 | [DefianceSign](https://github.com/Ventspew/DefianceSign) — `f56aae30baab1cf32e8d78e29446af5212aa9668` | Pairing/tunnel settings and Feather-derived device workflow. | No separate Pair-Setup host protocol identified; shared lineage is not counted as an independent transport source. |
| 15 | [SayoSign](https://github.com/Asuka4scape-team/SayoSign) — `69fb936b56992dc6d287c0fce56408de76374344` | Pairing-file import and tunnel-backed device check/install path. | Existing-record tunnel behavior is covered by KagiStore's trust-pinned RSD path; this source does not add an independent Pair-Setup host. |

### Unit 4 implementation conclusion

The distinct Unit 4 capabilities supported by the accessible source pool are already represented in KagiStore's implementation: own-device Pair-Setup, pairing identity and portable record handling, peer discovery through the separate RemotePairing service, authenticated Pair-Verify, listener/TLS-PSK/CDTunnel negotiation, QUIC DATAGRAM packet routing, RSD service discovery, provider lifecycle and authenticated device-session operations. The source families that only expose imported pairing files or tunnel settings do not justify adding duplicate protocol stacks.

This reconciliation does **not** mark Unit 4 complete. Remaining blockers are external interoperability/provisioning gates listed in the preceding section: a real iOS 27 Settings client and second device, actual Pair-Setup-to-RSD end-to-end confirmation, PiP/background handoff behavior on hardware, and an Apple-signed profile that actually grants the Packet Tunnel entitlement. These cannot be manufactured by source edits. The project instruction still defers all tests, Xcode build, XCTest and CI until all 12 implementation units are implemented.

No third-party source code, UI, or implementation was copied. The inaccessible Odysseus URL remains explicitly unresolved.


## Follow-up implementation from the source-history gap review

A second pass over the earlier BariStore / SideInstaller / AltLoad / iLoaderX source-history notes identified software-side lifecycle details that the first reconciliation had not explicitly implemented. These are now addressed in KagiStore's own code:

1. **Bonjour interface and exposure boundary** — `RemotePairingSelfPairingHost` now requires the Wi-Fi interface, accepts local-link peers only, and caps the listener at one inbound pairing connection. This keeps the six-digit pairing endpoint off cellular/routed interfaces and prevents concurrent Pair-Setup sessions from competing for the same host identity.
2. **Advertisement lifecycle diagnostics** — the host now observes Network.framework listener readiness, waiting and failure states, plus Bonjour service-registration changes. The Pairing UI receives these states rather than optimistically presenting "started" before the listener is ready. Cancelling the listener withdraws the Bonjour service through Network.framework; browser snapshots already replace the current result set so removed services do not remain stale.
3. **Provider start retry and concurrency** — `RemotePairingPacketTunnelController.start` now serializes starts per device across async suspension points. Only a bounded provider-start timeout is retried (maximum three attempts); each retry first confirms provider shutdown, applies backoff, and reloads the saved manager. Authentication, identity, entitlement and configuration errors are not retried.
4. **Secure pairing storage and migration** — rechecked the current `PairingStoreLoader`: records are migrated from the legacy file into the device-only Keychain; only a genuine missing Keychain key triggers migration; malformed/unreadable legacy data is left untouched; the legacy file is deleted only after the Keychain write succeeds. RemotePairing credentials and peer trust pins are staged together in the shared device-only Keychain with rollback on partial write failure. No duplicate weaker Application Support secret store is added.
5. **RemotePairing versus legacy Lockdown** — `PairingRecord.Format` and `DeviceRegistry.Transport` retain separate `lockdown` and `remotePairing` identities. The registry does not infer install/AFC/JIT capabilities from the record type, and the default `NullDeviceLink` fails closed. A legacy Lockdown record is therefore preserved/importable but is not falsely presented as a working on-device network transport. A genuine classic Lockdown adapter still requires a supported transport endpoint and pairing/session implementation; it is not fabricated by routing the legacy record into the RemotePairing provider.

A new source-contract test file, `scripts/tests/test_remote_pairing_lifecycle_hardening.py`, records these invariants. Per the current project instruction, it has **not** been run.

### Updated software-side Unit 4 status

The previously identified gaps for Wi-Fi interface selection, local-only listener exposure, Bonjour registration/readiness visibility, stale discovery snapshot replacement, same-device tunnel-start serialization, bounded transient retry, and safe legacy pairing migration are now represented in source. This reduces the software-side gap list; it does not remove the physical-device and Apple-provisioning gates above. The host's Wi-Fi restriction and Network.framework Bonjour lifecycle behavior still require real-device confirmation.


## Follow-up — stable host identity and authenticated Bonjour rediscovery

A second source-history pass identified a correctness gap in the first clean-room implementation: generating a fresh host Ed25519 key and altIRK every time the Pairing screen started would invalidate the previously paired peers' Pair-Verify trust and Bonjour authentication tag. The iLoaderX/SideInstaller history explicitly retains the host key and altIRK between runs.

| Reference | Pinned evidence | KagiStore disposition |
|---|---|---|
| [iLoaderX](https://github.com/iamgasgass/iLoaderX/tree/37b6bf720ff2facd875ed1e162f078c781339dc9) | `ios-app/PairingController.swift`: stable host altIRK; `ios-app/DeviceTargets.swift`: authTag matching; `ios-app/PairingController.swift` and `DeviceTargets.swift`: peer account identifier differs from the opaque TXT identifier. | Reimplemented with first-party Swift/CryptoKit and Keychain-backed host identity; no code copied. |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller/tree/46b4337ec4a52513efc0e337efcba51a23a0427a) | `NOTES.md`: host altIRK and Ed25519 key must survive subsequent Pair-Setup runs; old implementation's regenerated identity breaks existing pairing consumers. | Reimplemented; identity restoration is validated before use. |
| [BariStore](https://github.com/barismd/BariStore/tree/068828d45fb95052b9afba6e83bc3da55b6a2e5e) | `docs/pairing.md`: the pairing file separates the host identity from peer metadata; discovery and Pair-Verify are distinct trust steps. | Retained the distinction between local host credentials, peer metadata, and verified peer trust. |

### Implemented

- `RemotePairingPairSetupHostIdentity` now has a bounded, validated persistent representation containing the stable identifier, Ed25519 private key, altIRK, and the non-secret protocol metadata needed to reproduce M6.
- `PairingStore` stores that representation in the device-only Keychain. Pairing startup waits for vault restoration; it does not silently create a second identity when Keychain restoration fails.
- If the dedicated identity key is absent, the app migrates the most recent prior self-pairing identity from its own recorded Pair-Setup result. Synthetic Bluetooth-address/serial metadata is deterministically reconstructed because those fields were not retained in older records and are not trust credentials.
- Pair-Setup M5 now retains the peer's 16-byte `altIRK`, account identifier, model, and public key as peer metadata. The peer altIRK is kept distinct from the local host's `alt_irk`.
- Bonjour matching now verifies the advertised six-byte base64 `authTag` using SipHash-2-4 over the opaque TXT `identifier` and the paired peer's altIRK. Comparison is constant-time; account identifiers, service names, and TXT labels are not treated as peer authentication.
- The post-pair reconnect path uses the saved pairing record's peer altIRK to identify exactly one matching service. Missing tags, missing altIRK, or ambiguous matches fail closed.
- Added source-level XCTest coverage for host-identity round-trip, malformed identity rejection, opaque TXT identifier/authTag matching, and separation of peer altIRK from host altIRK. These tests are authored but intentionally not run under the project's all-12-units testing freeze.

### Compatibility note

Older self-pairing runs created before the Keychain identity was introduced may have generated different host keys. The migration preserves the most recent self-pairing identity that can be recovered from the saved Pair-Setup records; older peers tied to other historical ephemeral identities may need one new pairing. New Pair-Setup runs now reuse the same Keychain identity.

### Still requires physical / Apple-platform evidence

- Complete iOS 27 Settings Pair-Setup and post-pair Pair-Verify against a real device.
- Verify on supported iOS versions that Settings supplies the required 16-byte peer altIRK in M5. KagiStore now rejects a completed Pair-Setup result that omits or malforms this field, rather than saving a credential that cannot authenticate Bonjour rediscovery.
- Confirm Bonjour registration, Wi-Fi address changes, app suspension/resume, PiP hand-off, and recovery on hardware.
- Confirm the signed Apple provisioning profile grants the Packet Tunnel Network Extension entitlement and shared Keychain access group.
- Complete authenticated TLS/CDTunnel/QUIC/RSD operation and actual device installation.
- A classic Lockdown transport remains separate from RemotePairing; it is not silently substituted or represented as implemented by this work.

## Follow-up — close the Bonjour identity-binding gap

A final call-path review found that the low-level discovery helper correctly matched the peer's six-byte authTag with the saved peer altIRK, but two higher-level consumers still compared the Bonjour TXT identifier/service name with the Pair-Setup account identifier. Those identifiers are not interchangeable. This could reject a legitimate peer or make display metadata part of the identity decision.

Implemented in KagiStore:

- Added `DiscoveredDevice.matchesPairingRecord(_:)` as the shared, explicit advertisement check. It requires the RemotePairing service type and validates the TXT `authTag` against the saved peer `altIRK`; the opaque TXT identifier is used only as SipHash input.
- `PacketTunnelDeviceLink.connect` now calls `DeviceDiscoveryService.discover(pairingRecord:)` rather than choosing a service by `serviceName == pairing.deviceName`. Duplicate names no longer create ambiguity, and a name match cannot replace the keyed authTag check.
- `RemotePairingPacketTunnelController.start` independently rechecks the advertisement against the pairing record and requires the confirmed Ed25519 trust pin's peer identifier to equal the peer account identifier retained from Pair-Setup M5.
- `RemotePairingDeviceSessionBootstrap` applies the same binding before opening the Pair-Verify/tunnel/RSD sequence. It no longer parses the opaque TXT identifier as a UUID or treats it as the M5 account identifier.
- Replaced the previous UUID/name-based bootstrap tests with regression coverage proving that an opaque TXT identifier can differ from the M5 account identifier, a forged tag is rejected even when the service name matches, and a trust pin for a different peer is rejected.

The matching algorithm follows the distinct identifier/authTag roles described by the RemotePairing implementation references; see the [RPPairing protocol description](https://jkcoxson.com/blog/rppairing-spec) and the `AuthTag(altIRK, identifier)` API in [the independent rppair package documentation](https://pkg.go.dev/github.com/pavansaikodanda/Guide/ios/rppair).

Tests remain authored but not executed under the project-wide all-12-units validation freeze. This software fix does not remove the real iOS 27 Settings, Apple-signed Network Extension entitlement, physical tunnel/RSD, PiP/suspend-resume, or actual installation gates.

## Follow-up — complete software-side pairing identity and recovery checks

Further source-informed review used the behavioral ideas in BariStore's bounded Pair-Setup retry, Quill's distinction between a revoked pairing and a transient network failure, AltLoad's dynamic RemotePairing service discovery, and SideInstaller/iLoaderX's separation of classic Lockdown records from RPPairing. No source code or UI was copied.

Implemented:

- Pair-Setup now requires a 16-byte peer `altIRK`. A pairing result without it is rejected before persistence because KagiStore cannot safely match the peer's Bonjour authTag or discover its dynamic listener.
- `PairingRecord` exposes the M5-authenticated peer Ed25519 public key as local-only metadata, validates its 32-byte representation, and continues stripping it (along with peer UDID, account ID and altIRK) from portable host-identity exports.
- Pair-Verify credential construction now requires the stored trust pin to match both the Pair-Setup peer account identifier and the M5-authenticated peer public key. This closes the same-identifier/key-substitution case.
- `PairingStore.storeSelfPairing` verifies that the pairing record, M5 proof, peer identifier, peer public key and peer altIRK all agree before persisting the host record and trust pin.
- The self-pairing host counts invalid SRP code proofs across reconnects and ends the current pairing run after three failures; reconnecting no longer resets the counter.
- Pair-Verify errors now have actionable descriptions and stable, secret-free failure codes across the Network Extension boundary. An explicit peer rejection is surfaced as stale pairing; identity mismatch or bad signature remains a security failure, not a routine network timeout.
- Packet Tunnel startup checks `lastDisconnectError` when the provider disconnects during startup, preserving provider-side authentication failures rather than waiting out the generic connection timeout.
- The Pairing UI now stops before attempting direct transport when the shared Keychain access group is unavailable, and explains explicit pairing rejection and peer-authentication failures separately.
- Classic Lockdown records now receive an explicit unsupported-capability explanation from the computer-free RemotePairing Packet Tunnel rather than being mislabeled as stale RemotePairing credentials.
- Added source-level regression tests for required peer altIRK shape, retained peer public-key validation/export isolation, peer-key substitution rejection, and failure-code propagation.

### Classic Lockdown boundary

SideInstaller's `DirectLockdownTransport` is a distinct on-device path for a computer-generated classic Lockdown record and a local `lockdownd` service. Desktop iLoader's usbmuxd route is also a different transport. Neither is a substitute for iOS 27 self-pairing. The current product setup is computer-free and the authenticated Unit 4 route is RemotePairing → Pair-Verify → TLS/CDTunnel → QUIC → RSD; no unsupported Lockdown transport is claimed or silently selected.

All tests remain authored but not executed, as requested by the project-wide all-12-units validation freeze. No Xcode build, XCTest, CI, or physical-device run was started.
## Source-history correction — fresh identity per new Settings Pair-Setup

The earlier section titled **stable host identity and authenticated Bonjour rediscovery** is superseded for the *new Pair-Setup run* lifecycle. It correctly identified that an already-paired record must retain its own host key and peer trust pin, but incorrectly applied that requirement to the next, new Pair-Setup run.

A second, deeper source review resolved the distinction:

- [BariStore `announcer.py`](https://github.com/barismd/BariStore/blob/main/baristore/pairing/announcer.py) explicitly creates a fresh host identity for every pairing because a device that already knows the previous host may request Pair-Verify instead of presenting a new setup code.
- [AltLoad `PairingController.swift`](https://github.com/mirazbakis/AltLoad/blob/main/ios/App/Core/Pairing/PairingController.swift) clears the pairing identity at the start of a new run for the same reason.
- [iLoaderX `PairingController.swift`](https://github.com/iamgasgass/iLoaderX/blob/main/ios-app/PairingController.swift) distinguishes the per-run pairing identity from an install-scoped altIRK that can be retained for advertisement behavior.
- [Odysseus `ODPairingController.swift`](https://github.com/mirazbakis/Odysseus/blob/master/Feather/Backend/Odysseus/ODPairingController.swift) independently confirms the Settings-driven Pair-Setup lifecycle and replacement handling. Odysseus is GPL-3.0; no source code was copied.

Correct KagiStore model:

1. Each new Settings Pair-Setup gets a fresh host Ed25519 key and fresh host account identifier, ensuring Settings can treat it as a new Pair-Setup rather than attempting Pair-Verify against a host that only serves Pair-Setup.
2. The install-scoped host altIRK is retained in device-only Keychain, following the useful iLoaderX identity/advertisement separation.
3. Each successful pairing record retains its own host private key, peer identifier, peer public key, and peer altIRK. Existing paired-device reconnects use that record and its peer trust pin; they do not depend on the next run's fresh host identity.
4. The previous `pairing.self-host-identity.v1` entry is migrated only for its altIRK, then removed. Its signing key and identifier are not reused for a new Pair-Setup.

Implemented:

- Added a fresh-key/fresh-identifier initializer to `RemotePairingPairSetupHostIdentity` that accepts the retained 16-byte install altIRK.
- Replaced `PairingStore.loadOrCreateSelfPairingHostIdentity` with `makeSelfPairingHostIdentity`; it migrates the altIRK from the old Keychain identity or latest self-pairing record, persists only the altIRK, and returns a new signing identity for each run.
- Updated Pairing UI to request a fresh identity for every new Settings Pair-Setup.
- Added source-level tests asserting that consecutive runs get different identifiers and Ed25519 private keys while retaining the same altIRK, and that legacy migration carries forward only the altIRK.

This correction supersedes the old statements above that every new Pair-Setup should reuse the same host signing key and identifier. Existing records remain unchanged and keep their original per-device credentials.
## Follow-up — bounded network listener and per-attempt recovery

Further applying BariStore's suspension/rebind observations and Quill's connection-health distinction, the native host listener now:

- Recreates its Wi-Fi-only, local-link Bonjour/TCP listener after a transient listener failure, using bounded 1/2/4-second backoff and at most three recovery attempts per pairing run.
- Cancels only the failed in-flight connection when the listener is rebuilt; it does not discard the saved pairing records or trust pins.
- Treats a single Settings connection close, timeout, or malformed attempt as connection-scoped and keeps the listener available for another attempt. Three invalid SRP code proofs still terminate the current pairing run.
- Clears pending recovery work and stops cleanly when the user cancels or the recovery budget is exhausted.

This is native Network.framework recovery, not a claim that iOS will keep the app executing while suspended. PiP/OS scheduling behavior and real Wi-Fi handoff remain device-verification gates.