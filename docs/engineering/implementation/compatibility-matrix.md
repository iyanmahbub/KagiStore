# Compatibility

## Platforms

- iOS 17.0 minimum (`project.yml`), Swift 6 language mode with complete strict
  concurrency, `TARGETED_DEVICE_FAMILY` "1,2".
- Newer APIs are used behind availability checks with iOS 17 fallbacks; the design system
  is the single source of appearance behaviour, so no feature degrades into an unstyled path.

## Feature prerequisites

| Feature | Needs | State |
| --- | --- | --- |
| Pairing record import | A `.plist`/`.mobiledevicepairing` file, Keychain access | Works from user-supplied files |
| Install (export/OTA handoff) | Nothing device-specific | Available; it is a handoff, not device installation |
| Device session | An authenticated transport | **Not available** — see `implementation/known-limitations.md` |
| Service calls (install/list/remove/profile) | A session, an RSD or lockdown service channel | **Not available** |
| JIT | Device-specific attach path, debug entitlement | **Not available**; models exist, no enablement |
| LiveContainer | Container app installed on the device | **Not available** |
| Apple Account sign-in | Network, Anisette data | Code exists; unverified here |

## Honest statements kept in the UI

The Devices screen labels a stored credential as a credential and a past confirmed
attempt as "used before" — never "connected". The capability list keeps discovery,
identity, credential, transport, session, authorisation and installation as separate
rows, because conflating any two of them is how an installer ends up claiming a device is
ready when it is not.
