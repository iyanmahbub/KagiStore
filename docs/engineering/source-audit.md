# KagiStore source-repository audit

Audit date: 2027-01-02

## Scope and method

This is a targeted feature and architecture review of the 15 currently authorized source repositories. Repository metadata, default-branch trees, README feature descriptions, license metadata, and selected implementation files for pairing, direct device transport, signing, JIT, location, tweak injection, WebDAV, backup, certificate status, shortcuts, and self-test were inspected.

This is not a claim that every line of every upstream repository was exhaustively audited. Source implementations are treated as behavioral/protocol evidence only. KagiStore's implementation remains independently authored; no third-party source code, UI, assets, or dependencies were copied.

## Authorized repositories

| Repository | License metadata observed | Reviewed feature areas |
|---|---|---|
| [BariStore](https://github.com/barismd/BariStore) | MIT | on-device pairing, Anisette routing, module/runtime architecture, JIT and command actions, refresh behavior |
| [SideInstaller](https://github.com/FrizzleM/SideInstaller) | GitHub reports NOASSERTION / Other; custom restrictions require treating it as non-portable | pairing lifecycle, direct Lockdown transport, JIT, location simulation, install workflow, tweak workflow |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | GitHub reports NOASSERTION / Other; custom non-commercial restrictions; no code porting | Apple Account/Anisette, trusted-device verification, JIT, location, side-by-side setup, app refresh and Shortcuts |
| [iLoader](https://github.com/nab138/iloader) | MIT | computer-assisted usbmuxd/Lockdown, AFC, InstallationProxy and pairing operation sequence |
| [iLoaderX](https://github.com/iamgasgass/iLoaderX) | GitHub reports NOASSERTION / Other; license text is not treated as permission to port | direct Lockdown, pairing identity/authTag, side-by-side setup, app/device workflows |
| [RyukSign](https://github.com/faroukbmiled/RyukSign) | GPL-3.0 | automatic signing, local package offload, WebDAV and app lifecycle |
| [Ksign](https://github.com/Nyasami/Ksign) | GPL-3.0 | signing, TLS/WebDAV server and package workflows |
| [Feather](https://github.com/claration/feather) | GPL-3.0 | signing, tweak injection, payload extraction and extension handling |
| [KorSign](https://github.com/korboybeats/KorSign) | GPL-3.0 | Web Manager, TLS and signing workflows |
| [Odysseus](https://github.com/mirazbakis/Odysseus) | GPL-3.0 | certificate-chain and OCSP status checking, responder-signature verification |
| [SignOs](https://github.com/ihateios/SignOs) | GPL-3.0 | one-view installation workflow, tweak vault and device transport |
| [Quill](https://github.com/NuzProjects/Quill) | GPL-3.0 | app-data backup, provider failover and diagnostics |
| [NexStore](https://github.com/NexSideloading/NexStore) | GPL-3.0 | source publication, certificate-status snapshots and refresh |
| [DefianceSign](https://github.com/Ventspew/DefianceSign) | GPL-3.0 | TLS installer server and signing/install workflow |
| [SayoSign](https://github.com/Asuka4scape-team/SayoSign) | GPL-3.0 | signing self-test, certificate validation, local install server and localization |

## License and source-use policy

- MIT-licensed sources were still used only as behavioral references because the KagiStore project policy requires independent implementation.
- GPL-3.0 sources were not copied, translated, or adapted into KagiStore. Only high-level behavior and protocol requirements were reviewed.
- Repositories with NOASSERTION/custom restrictions were not treated as permission to port code. Their observable behavior and documented protocol sequence were considered only.
- Required upstream legal notices remain in their original repositories; this audit does not remove or rewrite them.
- The user-excluded repositories SofuTest, IyanZign, VexSign, and KlyxSign were not used.

## KagiStore parity findings

### Implemented or reconciled in KagiStore

- Apple Account, Anisette, 2FA and account/session isolation.
- Native signing, provisioning, certificate handling, revocation status and automatic signing.
- Pairing and authenticated RemotePairing Packet Tunnel installation, app listing and post-install verification, with Apple entitlement/profile and real-device gates stated separately.
- Store/source aggregation, Library lifecycle, package management, tweak injection, WebDAV, automation, backup and diagnostics.
- Local package offload: retained IPA bytes are removed transactionally while the Library row, source provenance and installed-device facts remain. Exact original source/version/link is used for re-download; no publisher/version substitution is permitted.
- Single-app and all-eligible-app profile refresh App Intents now invoke real refresh services. JIT Shortcut wording is readiness-only and does not claim that JIT is enabled.
- GPX route input now has document-size, point-count, coordinate, root-element and timestamp-order validation.

### Remaining feature gaps

1. JIT debugger attachment: no authenticated DVT/debugger attach transport is wired. The existing local script runner and session state do not enable JIT.
2. Device-wide location simulation: the current GPX workflow previews a route locally; it does not override the paired device's location.
3. Direct no-VPN Lockdown transport: the shipped direct-install route uses the Packet Tunnel provider. A separate authenticated direct service transport is not implemented.
4. KagiStore in-app self-replacement: release discovery exists, but an identity-preserving self-update flow is not implemented.
5. AltServer-compatible refresh: KagiStore's own profile-refresh and WebDAV services are not AltServer protocol compatibility.
6. Dynamic module runtime: no safe, signed and permissioned third-party module runtime exists. Feed-provided scripts must not be executed as trusted modules.
7. Dedicated side-by-side onboarding: remote pairing and selectable install targets exist, but the complete guided companion-device setup UX is not yet a separate workflow.
8. Broader Shortcuts parity: core refresh, download/install and connection actions exist; JIT/location actions cannot be exposed as working actions until their transports are implemented.

An OS-level operation to offload another installed app while preserving iOS-managed app data is distinct from local IPA offload and is not claimed.

## Validation boundaries

Source-level repository checks can establish that the relevant code and integration paths exist. They cannot prove Apple entitlement issuance, provisioning approval, iOS background scheduling, DVT availability, device-side behavior, or successful end-to-end installation. Xcode/XCTest, real-device validation and the latest GitHub Actions gates must be reported separately from source inspection.
