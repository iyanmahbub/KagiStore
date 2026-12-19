# Subsystem Boundaries

KagiStoreKit is one Swift package with twenty-one subsystem folders.
Folder separation is organizational, not target-level isolation: any
file can reference any other, so boundaries are enforced statically
by `scripts/check_repo.py`.

The layout is flat and overlap-free: subsystems live directly under
`KagiStoreKit/Sources/`, test suites directly under
`KagiStoreKit/Tests/`, with no nested target-name wrapper.
`Package.swift` maps the single `KagiStoreKit` target onto that tree
with explicit `path` arguments, and the guards fail if a wrapper
folder is recreated.

## The rules

- **Top-level folders** must appear in `ALLOWED_KIT_DIRS`; an
  unknown subsystem folder fails the check.
- **Signing** may only contain the approved areas — Contracts,
  Selection, Backends (Core/Standard/Native), Injection, Hooking,
  Preparation, AppModification, Presets, Verification, Diagnostics.
- **Backends** may not reference installation machinery
  (`InstallPipeline`, `InstallRequest`, …); wiring goes through the
  `CodeSigner` contract and `SignerSelector`.
- **Installation** may not contain signing primitives; it resolves
  a signer through the contract.
- **Injection and Hooking** live outside every backend — a backend
  that declares `tweakInjection` capability routes through them, it
  does not embed them.
- **Shared** holds only genuinely cross-subsystem types.
- **Collisions**: a file cannot share its basename with a sibling
  directory, no directory nests inside itself, and `docs/SOURCES.md`
  stays deleted — attribution lives in commit and release notes.

## Folder boundaries

Similar names in different subsystems mean different jobs. Each
boundary directory is pinned in `REQUIRED_DIRS`, so moving one
without updating this document fails `check_repo`.

- **`Certificates/`** owns local and imported material: PKCS12
  identities, validation, expiry, and OCSP/revocation checks.
  Remote certificate work belongs to
  **`Accounts/DeveloperPortal/Certificates/`**, which is limited to
  developer-portal issuance and sync — requesting, listing, and
  downloading what the portal returns. Nothing in `Accounts/` parses
  or validates certificate bytes itself.
- **`Downloads/Transfer/` vs `Files/Transfer/`**: the Downloads side
  moves packages over the network — fetching, resume, progress, and
  retries against a remote URL. The Files side moves bytes locally
  inside the container — exports to Files, imports from the share
  inbox, and relocations that never touch the network.
- **`Installation/Diagnostics/` vs `Files/Diagnostics/`**: install
  failures (transport errors, method mismatches, device
  communication) are reported by Installation; file and archive
  health (unreadable, malformed, unsafe to extract) is reported by
  Files. A failed install never files its report under Files, and a
  corrupt archive never lands under Installation.
- **`Backup/Migration/`** is for backup schema migration only —
  evolving the on-disk backup format across versions. General
  database migrations live in `SystemServices/Database/Migrations/`
  and must not be added here.
- **`Apps/Extensions/` vs `Extensions/`**: the kit folder models and
  modifies embedded app-extension bundles — manifests, Info.plist
  edits, and compatibility checks for extensions inside an IPA.
  `Extensions/` at the repository root is the real share, widget,
  and App Intents targets that compile into the app's extension
  targets and share the app group. Kit code never reaches for
  extension-target APIs, and the root targets never contain bundle
  modification logic.
- **`Signing/Verification/` vs `Signing/Backends/`**: Verification is
  the shared pre/post-sign checking layer — structural verification
  of a finished package and the embedded-entitlements reader that
  preflight, keychain merging, and diagnostics all use, regardless of
  which backend signed. Backend-scoped checkers stay with the backend
  that declares the capability: deep signature re-parsing lives under
  `Backends/Native/Verification/` because only Native declares
  `deepVerification`.

## Why it matters

The guards exist so refactors fail loudly in CI instead of quietly
growing a dependency the architecture forbids. When subsystems
stabilize, the natural split is one target per bounded context with
explicit `import` edges; until then, the checks are the contract.
