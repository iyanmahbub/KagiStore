# Department ownership

Eight departments, mapped to the directories that actually exist. "Owner" means the
directory whose types define the contracts; other departments use those types through
their public surface and never reach past them.

| Department | Owning code | What it owns today |
| --- | --- | --- |
| Storefront | `Sources/`, `Apps/`, `Updates/`; app `SourceStore`, `Features/Store` | Source definitions, refresh, catalog models, app details, version history, update discovery |
| Package management | `IPA/`, `Files/`, `Downloads/`; app `LibraryStore`, `LibraryManagementStore` | Archive reading, IPA/TIPA inspection, metadata, bundle and extension inspection, library lifecycle, export |
| Signing | `Signing/` (`Engines/{Core,Native,Standard}`), `Certificates/`, `Provisioning/`; app `SigningStore`, batch signing | Signing orchestration, engines, certificates, profiles, entitlements, verification, diagnostics |
| Apple account | `Accounts/AppleID/`, `OnDevice/Anisette/`, `Provisioning/` | Apple Account authentication, Anisette generation, App Store Connect API, App IDs, device registration |
| Device | `Devices/{Pairing,Registry,Services,Communication}/`; app `PairingStore` | Pairing record import/validation, key-set audit, registry, reconciliation, control-channel framing, session authorisation |
| Installation | `Installation/`; app `DownloadStore`, `RemoteInstallCoordinator`, `Features/Installation` | Install queue, pipeline, target selection, progress, cancellation, recovery, OTA/export handoff |
| Runtime | `JIT/`, `Containers/`, `Tweaks/` | JIT capability models, LiveContainer-facing models, tweak inspection |
| Backup and recovery | `Backup/`; app Library recovery paths | Backup models, restore, validation, recovery diagnostics |

## Shared platform

`Shared/` (contracts, logging, small utilities), `SystemServices/` (Keychain vault,
networking, filesystem helpers) and the app's `DesignSystem/` are shared. They hold only
infrastructure: no feature state, no domain rules, no UI for a department.

`Jobs/`, `Automation/` and `Apps/` sit between departments: `Jobs` schedules work, and
`Automation` and `Apps` describe what a job acts on. They are consumed by the owning
department, not owned by them.

## Rules these boundaries impose

- A department's typed errors stay in its own module path; callers translate at the
  boundary rather than catching another department's internals.
- A device failure is recorded against one device identifier and cannot alter another
  device's record, the library, or Apple Account state.
- Store refresh failure cannot erase library state; signing failure cannot delete or
  rewrite the imported IPA.
- Capabilities are recorded only from what an authenticated session demonstrated. No
  department infers a capability from a transport type, a file existing, or a URL being
  accepted.

## Where department boundaries are still weak

- `DownloadStore` is a single store that both downloads and installs; the split of
  download versus install state is documented but not yet separated in code.
- Backup/recovery shares the library store's persistence rather than owning its own.
Both are recorded in `implementation/known-limitations.md` rather than "fixed" by moving
files around without a compiler to verify the result.
