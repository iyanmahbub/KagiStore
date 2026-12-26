# Provenance record

The exact record of what came from where. Two entries.

## 1. OPACK codec — reused from BariStore (MIT)

- Source: BariStore `2fd0900a4e363a0556179a7af061876d6e8e6f2f`, its OPACK archive codec.
- KagiStore file: `KagiStoreKit/Sources/Devices/Pairing/OPACK.swift`, tests in
  `KagiStoreTests/DeviceTests/OPACKTests.swift`.
- Licence: MIT © 2026 contributors. Notice in `NOTICE`; full text in
  `KagiStoreKit/Dependencies/LICENSE-BariStore`.
- Modifications: reimplemented as a Swift type with KagiStore's error surfaces, backed by
  reference-byte tests (`d3090a0b` for `[1,2,3]`, `360000000000000c40` for `3.5`, and
  negatives for truncated/invalid streams).
- Dependency check: BariStore's own tree uses no dependency whose licence reaches this
  file; the codec is self-contained.

## 2. RemotePairing control-channel facts — observed, not copied

- Sources: SideInstaller `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f`
  (`rust-core/src/pairing.rs`, `rust-core/src/pair_verify_tests.rs`), iLoaderX
  `51e0aa8337bc26f3119b8a021b49a824a249a6f4` (`rust-core/src/direct.rs`). Both call the
  same third-party device crate, which is where the wire layout is actually defined.
- KagiStore file: `KagiStoreKit/Sources/Devices/Communication/RemotePairingFrame.swift`.
- Observed: 9-byte `RPPairing` marker, 2-byte big-endian body length, JSON body;
  `originatedBy`/`sequenceNumber`; `_0`/`_1` single-key wrappers; double-wrapped
  `handshake`; host announces `wireProtocolVersion` 19, device answered 26; pairing data as
  base64 TLV8 under `verifyManualPairing` with types 0x03/0x06/0x07.
- Not observed, therefore not implemented: message bodies with cryptographic content, the
  tunnel, pair-verify's own steps, and any naming of TLV state values.
- Nothing was copied or translated. The decoder (value-typed JSON tree, streaming frame
  reader, depth-limited search, sequence monitor) is KagiStore's own design.

## Removed provenance claims

Earlier documents referenced 14 pinned repositories and a 27-source matrix whose local
snapshots were outside this tree. Those claims could not be reproduced and are not
repeated here; no product code depends on them.
