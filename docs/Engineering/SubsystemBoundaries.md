# Subsystem Boundaries

KagiStoreKit is one Swift package with twenty-one subsystem folders.
Folder separation is organizational, not target-level isolation: any
file can reference any other, so boundaries are enforced statically
by `scripts/check_repo.py`.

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

## Why it matters

The guards exist so refactors fail loudly in CI instead of quietly
growing a dependency the architecture forbids. When subsystems
stabilize, the natural split is one target per bounded context with
explicit `import` edges; until then, the checks are the contract.
