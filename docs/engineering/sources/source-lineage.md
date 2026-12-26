# Source lineage

Lineage matters because inherited code is not independent evidence: two repositories that
share an upstream confirm one implementation, not two.

## Observed

- **iLoaderX ships SideInstaller's licence text.** Read in both trees at the pins in
  `source-register.md`. Its pairing and direct-connection Rust core follows the same
  structure, which makes their agreement about the control channel *one* observation
  repeated, not corroboration. KagiStore's provenance note says so explicitly.
- **BariStore is independent** of the other three: Python, a different host model
  (the phone is the host), and its own store/source handling.
- **AltLoad is independent** of SideInstaller in structure: a Rust core plus Swift app,
  with its own install/tunnel module split.

## Consequence for evidence

Where two repositories agree because one derives from the other, this repository records
the fact once and states that the second adds no independent confirmation. Where a claim
rests on a shared third-party crate (both Rust projects call the same device library), the
crate is named as the actual source of the wire facts in `security/protocol-evidence.md`.

## Not established

No lineage claim is made for the 22 repositories without pins. Fork relationships in that
group are unknown here.
