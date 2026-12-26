# System architecture as built

KagiStore is one iOS application plus one local Swift package, an app extension, and a
test bundle. Nothing here is aspirational: paths and target names are the ones in
`project.yml` and the tree.

## Targets

- **KagiStore** (iOS 17.0, Swift 6, strict concurrency) — the app: App shell, five tabs,
  Profile Hub, Settings, and the observable stores that hold UI state.
- **KagiStoreKit** — the domain package. One library target, organised by subsystem
  directory rather than by separate targets: `Accounts`, `Apps`, `Automation`, `Backup`,
  `Certificates`, `Containers`, `Devices`, `Downloads`, `Files`, `IPA`, `Installation`,
  `JIT`, `Jobs`, `OnDevice`, `Provisioning`, `Shared`, `Signing`, `Sources`,
  `SystemServices`, `Tweaks`, `Updates`, plus two C shims (`CCompression`,
  `CPKCS12Fallback`) and a vendored `SRP` C implementation.
- **Extensions/AppIntents** — App Intents surface, compiled into the app.
- **KagiStoreTests**, **KagiStoreUITests** — unit and UI test bundles.

Why one package target instead of one per department: separate SwiftPM targets are an
enforcement mechanism, and they cost a compile boundary each. With no Swift toolchain in
this environment, splitting now would trade verified boundaries for unverified build
configurations. Boundaries are therefore enforced by directory rules in
`scripts/check_repo.py` and by dependency direction, with a documented path to split when
a compiler is available. See `architecture/dependency-rules.md`.

## App shell

- `KagiStore/KagiStoreApp.swift` — entry point; builds `AppEnvironment`.
- `KagiStore/App/Environment/` — composition root (`AppEnvironment`), incoming-credential
  handling, install target resolution, remote install coordination.
- `KagiStore/App/State/` — the observable stores: `DownloadStore`, `LibraryStore`,
  `LibraryManagementStore`, `SourceStore`, `SigningStore`, `PairingStore`,
  `SettingsStore`, `AppearanceStore`, `PackageOptionsStore`, plus the batch signing and
  automatic signing coordinators.
- Five tabs exactly: Today, Games, Apps, Library, Search. Profile Hub opens from the
  avatar; there is no Settings tab. `DesignSystem/` holds the single token set and the
  shared components; `AppearanceStore` owns user appearance choices.

## Domain layout inside KagiStoreKit

Each subsystem directory is the home of one department's models and services. The
mapping — including what is implemented and what is a boundary waiting for evidence — is
in `architecture/department-boundaries.md` and
`implementation/implementation-status.md`.

## Data at rest

- Credentials and pairing payloads: device-only Keychain through `CredentialVault`, with
  `InMemoryCredentialVault` for tests. Keys are recorded in `CertificateVaultKeys`.
- Library, sources, downloads, settings: workspace JSON handled by the stores, with
  staged writes and size limits.
- Imported IPAs and signed output: files in the workspace directories; an original is
  never deleted by a failed operation.

## What the architecture deliberately does not contain

- No second install state machine: `InstallQueue` owns job state, and device service
  results are mapped onto `InstallProgress`/`InstallStage` rather than re-modelled.
- No vendor-specific forks of the app: source-repository functionality is integrated by
  domain, never as "the other installer" screens.
- No placeholder transport. There is no code that pretends to open a device session; the
  absence is recorded in `implementation/known-limitations.md`.
