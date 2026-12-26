# Protocol evidence

Four sections, kept apart because they carry different weight.

## 1. Observed in pinned source

- **Control channel** (see `sources/source-provenance.md`): 9-byte `RPPairing` marker,
  2-byte big-endian length, JSON body; `originatedBy`, `sequenceNumber`; `_0`/`_1`
  wrappers; double-wrapped `handshake`; host announces version 19, device answered 26;
  pairing data as base64 TLV8 under `verifyManualPairing`; TLV types 0x03 (32-byte public
  key), 0x06 (state), 0x07 (error).
- **RemotePairing endpoint**: port 49152, cited in the same sources.
- **Host-side pairing** (BariStore): Pair-Setup uses SRP with the `Pair-Setup` label and
  HKDF-SHA512 for `Pair-Setup-Encrypt-*` and accessory-sign derivations.

## 2. Independently verified public facts

- TLS-PSK cipher suites `0x00AF` and `0x008C` are the ones the RemotePairing tunnel uses;
  neither is exposed to third-party iOS apps.
- Curve25519 public keys are 32 bytes; that is the only length assertion made in code.

## 3. Deductions

- A device that answers the handshake with a higher version than announced must be read
  from its own fields, not from the host's expectation — implemented as "the device's
  answer wins".
- Because the marker is fixed-length and the length field is 16-bit, a stream reader must
  buffer partial bodies rather than treating a short read as a short message — implemented.

## 4. Unknown, and therefore not implemented

- Pair-verify message bodies, key-derivation labels for that flow, and the RSA host
  signature's position in the exchange.
- The mapping from TLV state numbers to named protocol steps.
- RSD service enumeration and per-service message formats.
- installation_proxy, AFC and misagent command/response encodings.

Anything in section 4 appears in code only as a typed boundary waiting for evidence. No
value in this repository was invented to fill one.
