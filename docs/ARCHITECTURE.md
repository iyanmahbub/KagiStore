# KagiStore architecture

The final target layout, dependency rules, computer-free install
lifecycle, and the active Core hybrid exception live in
`docs/Architecture/`.

KagiStore is one product in two build units: a Swift package
(`KagiStoreKit`) that contains every behavior worth testing, and an iOS
app target (`KagiStore`) that is almost entirely SwiftUI and wiring.

```
┌─────────────────────────── KagiStore (app) ───────────────────────────┐
│  KagiStoreApp → AppEnvironment (composition root)                     │
│  App/Navigation  RootTabView, tab layout                              │
│  App/Routing     deep-link router                                     │
│  App/State       SourceStore · LibraryStore · DownloadStore ·         │
│                  SigningStore · SettingsStore · PairingStore          │
│  App/Environment AppEnvironment (wiring, bootstrap)                   │
│  Features/       Today · Games · Apps · Library · Search · ProfileHub │
│  DesignSystem/   components, themes, share sheet, QR                  │
└───────────────────────────────┬───────────────────────────────────────┘
                                │ import KagiStoreKit
┌───────────────────────────────▼───────────────────────────────────────┐
│                        KagiStoreKit (package)                         │
│  Accounts        AppleID · DeveloperPortal · Sessions                 │
│  Apps            Extensions                                           │
│  Automation      Rules                                                │
│  Backup          Encryption · Export · Migration                      │
│  Certificates    Identity · Revocation                                │
│  Containers      GuestApps                                            │
│  Devices         Communication · Location · Pairing                   │
│  Downloads       Queue · Transfer                                     │
│  Files           Diagnostics · Import · Transfer                      │
│  IPA             Archive · Inspection · Modification · Preflight      │
│  Installation    Diagnostics · InstallationService                    │
│  JIT             Sessions                                             │
│  Jobs            Cancellation · Persistence · Queue · Recovery · Retry│
│  OnDevice        Anisette · Bootstrap · DeviceRegistration            │
│                  · Installation · LiveContainer · LocalHTTPS          │
│                  · LocalServer · PairingFiles · SelfPairing           │
│                  · Signing · Tunnel · WirelessInstallation            │
│  Provisioning    Matching · Profiles                                  │
│  Shared          Errors · Models · Utilities                          │
│  Signing         AppModification · Engines/{Core, Standard, Native}   │
│                  · Contracts · Diagnostics · Hooking · Injection      │
│                  · Preparation · Presets · Orchestration · Verification│
│  Sources         Parsing · Providers · Refresh · Repository · Security│
│  SystemServices  BackgroundExecution · Cache · Database · FileSystem  │
│                  · Keychain · Logging · Networking · Security         │
│                  · Storage                                            │
│  Tweaks          Injection · Packages                                 │
│  Updates         ProfileRefresh                                       │
└───────────────────────────────────────────────────────────────────────┘
```

## Subsystem layout

`KagiStoreKit/Sources/` is organized as the target
subsystem list: `Accounts`, `Certificates`, `Provisioning`, `Signing`,
`IPA`, `OnDevice`, `Installation`, `Devices`, `Sources`, `Apps`,
`Downloads`, `Updates`, `Tweaks`, `Containers`, `JIT`, `Files`,
`Automation`, `Backup`, `Jobs`, `SystemServices`, `Shared`. Folders that
present as boundaries: `Jobs` carries the `JobState` lifecycle
contract (`queued → preparing → running → verifying → completed`, plus
`failed`, `interrupted`, `retryPending`, `cancelled`); the boundary
folders that remain — `Apps/Extensions`, `Accounts/DeveloperPortal/
Certificates`, `Downloads/Transfer`, `Files/Transfer`,
`Files/Diagnostics`, `Backup/Migration`, `Installation/Diagnostics` —
wait for their first implementation. The folder list is enforced by
`scripts/check_repo.py`.

The subsystem folders sit directly under `KagiStoreKit/Sources/` and
the suites directly under `KagiStoreKit/Tests/` — no nested
target-name wrapper anywhere. `Package.swift` is a single
`.target`/`.testTarget` pair with explicit `path: "Sources"` and
`path: "Tests"` mappings onto that flat layout; the guards fail if a
`Sources/KagiStoreKit` or `Tests/KagiStoreKitTests` wrapper folder is
ever recreated.

**The package is still a single Swift target.** Folder separation is
organizational, not target-level isolation: any file can reference any
other. Boundaries are therefore enforced statically —
`check_repo.py` fails on unknown subsystem folders, on signing code
referencing installation machinery, and on installation containing
signing primitives. When subsystems stabilize, the natural split is one
target per bounded context with explicit `import` edges.

The tests tree (`KagiStoreKit/Tests/`) mirrors the
same subsystem folders. App-level bundles live at the repository root:
`KagiStoreTests/` (unit tests against the app target — deep-link
routing) and `KagiStoreUITests/` (launch smoke), both wired into the
KagiStore scheme and the CI test step.

Extensions live under `Extensions/` (`Share`, `Widgets`) as separate
app-extension targets embedded by the app. App Intents sources live in
`Extensions/AppIntents/` and compile into the app target — Apple's
in-app App Intents pattern; a third extension target is not planned.

## Signing engines

`Signing/Contracts/` defines the `CodeSigner` contract, the request
and result value types, `SigningConfiguration`, and
`SigningCapabilities`. `Signing/Orchestration/` picks a signer: an explicit
choice, or the automatic selection that walks a compatibility table and
**fails closed** when no signer satisfies the required capabilities.
`Signing/Engines/` holds three independent implementations:

- **Core** — the original KagiStore pipeline (code directory, fixed-point
  CMS, entitlements policy) preserved as-is.
- **Standard** — staged resign flow (stage → modify → sign → verify)
  with its own structural post-sign verification.
- **Native** — the deep-verification signer: re-parses every signature
  it produced, re-hashes code-directory pages, and checks the embedded
  profile before reporting success.

Engines share low-level primitives through `Signing/Preparation`
(bundle support, code-signature builder, CMS, Mach-O image,
entitlements policy) and `Signing/Verification` (structural
verifier), plus `Shared`/`SystemServices` utilities (DER, SHA-256);
they never call each other, and they never reference `Installation`
types. `Signing/Injection/`, `Hooking/`, `AppModification/`,
`Presets/`, and `Diagnostics/` are separate boundaries — injection
and hooking never live inside an engine. `Installation` resolves its signer per request
through `SignerSelector` unless a caller injects one explicitly.

## Boundary guards

`scripts/check_repo.py` runs eight rule groups: root-website
references, forbidden legacy tokens, legacy metadata, required layout,
AI-era naming (plus the retired predecessor name of SystemServices), third-party
imports (Apple frameworks and first-party modules only), secret
redaction for log/print calls, and subsystem boundaries. The rules are
unit-tested in `scripts/tests/test_check_repo.py`.

## Data flow: one install

Sources feed the catalog; a tap enqueues a download; the download store
hands the finished archive to the install pipeline; the pipeline asks
the signing signer contract for a signature (signer chosen by the
selection policy), then the chosen installation method transfers the
signed package, verifies it on device, updates the library, and records
the activity.

## Persistence

- Credentials and sessions: Keychain (`CredentialVault`).
- Settings: JSON via `StoreConfiguration` (lenient decoding, so new
  fields never brick an older file).
- Sources, library, downloads: JSON documents in Application Support,
  written atomically.
- Signing workspace: scratch directory per run, removed on completion.

## Concurrency

- `DownloadManager`, `InstallQueue`, and `InstallPipeline` are actors;
  progress hops to the main actor before it reaches SwiftUI.
- Stores are `@MainActor` observable objects; the package never imports
  SwiftUI.
- The package is `Sendable`-clean so `swift test` and strict
  concurrency settings both stay quiet.

## Deep links

`kagistore://` URLs are parsed by `DeepLinkRouter` into either a
navigation `AppRoute` or a state-changing `Action`. Actions are applied
through `AppNavigation.apply`, which routes to the owning store and then
lands the shell on a sensible screen. See the scheme table in
[DEVELOPMENT.md](DEVELOPMENT.md).

## Website

All web assets live in `docs/website/` — GitHub Pages serves that
directory directly. `scripts/check_website.py` validates links and the
release feed; `scripts/check_repo.py` enforces that nothing web-related
grows anywhere else.

## Sources

Upstream references, licenses, and what was adapted from each are
recorded in commit messages and release notes rather than a
repository document.
