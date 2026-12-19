# KagiStore target architecture

This folder holds the **final target architecture**: the diagram, the
dependency rules, the computer-free install lifecycle, and the one
active structural exception. The current-state overview lives in
[`docs/ARCHITECTURE.md`](../ARCHITECTURE.md); adoption is progressive —
only real, non-empty files move, and working behaviour never changes to
satisfy a rule.

## Target diagram

```mermaid
flowchart TB
    subgraph UI["App UI — KagiStore/ (SwiftUI only)"]
        APP["KagiStoreApp → AppEnvironment<br/>composition root"]
        FEAT["Features/* — one module per capability<br/>DesignSystem/ — shared visual components"]
    end
    subgraph STATE["Feature state &amp; actions — KagiStore/App/State + Environment"]
        STORES["SourceStore · LibraryStore · DownloadStore<br/>SigningStore · SettingsStore · …"]
    end
    subgraph CONTRACTS["KagiStoreKit public contracts"]
        CON["CodeSigner · SigningRequest/Result · SignerSelector<br/>InstallRequest/InstallPipeline · StoreError · vaults"]
    end
    subgraph CORE["KagiStoreKit core subsystems (single SwiftPM target)"]
        ENG["Signing/Engines/{Core, Standard, Native}<br/>Signing/Orchestration · Verification · Diagnostics"]
        INST["Installation/ · OnDevice/ · Devices/"]
        REST["IPA/ · Files/ · Sources/ · Accounts/ · …"]
    end
    subgraph SYS["System services"]
        SYS1["SystemServices/ — keychain vault · logging+redaction<br/>filesystem · database · networking"]
    end
    UI --> STATE --> CONTRACTS --> CORE --> SYS
```

## Dependency rules (mandatory)

1. **One direction only:** App UI → feature state & actions →
   KagiStoreKit public contracts → core subsystems → system services.
   Nothing points back up.
2. **Signing ⊥ Installation:** neither side touches the other's
   internals. Installation resolves a signer through `SignerSelector`
   (the `CodeSigner` contract); signing never references
   `InstallPipeline` / `InstallRequest` / install machinery. Enforced
   by `check_repo` (`ENGINES_BANNED`, `INSTALLATION_BANNED`).
3. **UI never calls engine internals.** Features talk to
   `SigningStore`; engine types (`CoreSigner`, `NativeSigner`,
   `CodeSignatureBuilder`, …) appear nowhere under `KagiStore/` or
   `Extensions/` — verified by audit, kept true by review.
4. **Extensions use contracts only.** `Extensions/{Share, Widgets,
   AppIntents}` import `KagiStoreKit` and Apple frameworks; nothing
   else.
5. **Kit stays UI-framework independent.** Zero `import SwiftUI`
   anywhere under `KagiStoreKit/Sources/`.
6. **Feature independence:** a feature never reaches into another
   feature's internals. Shared visual pieces live in
   `DesignSystem/Components/` (this round: `QRScannerView`,
   `AppIconView`); cross-feature screen pushes are shell navigation
   through `AppEnvironment` / `AppRoute`, not shared state.
7. **Single SwiftPM target.** `KagiStoreKit/Package.swift` stays one
   target; folder boundaries are enforced statically by
   `scripts/check_repo.py` and documented in
   [`../Engineering/SubsystemBoundaries.md`](../Engineering/SubsystemBoundaries.md).
   A multi-target split is explicitly *not* part of this adoption.

## Signing layout (target contract)

```
Signing/
├── Engines/{Core, Standard, Native}/…     # three engines (see below)
├── Orchestration/                          # SignerSelector: engine choice + controlled fallback
├── Verification/                           # shared pre/post-sign checks (EmbeddedEntitlements, …)
├── Diagnostics/                            # PlistDiff · SigningWarnings · EscapeScan
├── Preparation/ · Contracts/ · Injection/ · Hooking/ · Presets/ · AppModification/
```

Per-engine `{Preparation, Signing, Verification}` nesting is an
**approved exception only where real files back it** — today
`Engines/Native/{Signing, Verification}`, `Engines/Standard/Signing`,
`Engines/Core/Signing`. No empty placeholder folders are ever created.
`Preparation/ → Bundle/` and per-engine `Preparation/` remain deferred
pending a per-file ownership review.

> **Active exception:** `Engines/Core` is a hybrid (Native-first with a
> Standard fallback), not a standalone engine — see
> [CoreHybridException.md](CoreHybridException.md).

## Computer-free install lifecycle

Eight stages, each with readiness, structured failure handling, and
recovery — mapped to real folders in
[InstallLifecycle.md](InstallLifecycle.md).

```
Bootstrap → Device Preparation → Transport Readiness → IPA Preparation
          → Signing → Delivery → Installation Verification → Recovery
```

## Current-vs-target gap status

| Area | Current | Target | Action |
| --- | --- | --- | --- |
| App folders | `App · DesignSystem · Features · Resources · PreviewContent` | same five | ✅ keep |
| Kit package | single target, 21 flat subsystems | single target | ✅ keep (multi-target split declined) |
| Engine containers | `Backends/{Core, Standard, Native}` (pre-rename) | `Signing/Engines/{…}` | ✅ **moved** (git mv, content untouched) |
| Native signer folder | `Engines/Native/CSigner` | `Engines/Native/Signing` | ✅ **moved** |
| Engine selection | `Selection/` (pre-rename) | `Signing/Orchestration/` | ✅ **moved** (selector + fallback) |
| Per-engine `Verification` | Native only | where real files exist | ✅ keep; no empty siblings created |
| Per-engine `Preparation` | none (shared `Preparation/`) | per-engine when backed by files | ⏳ defer — shared layer serves all engines |
| `Signing/Bundle` | folded into `Preparation/` | `Bundle/` | ⏳ defer — needs per-file ownership review |
| Shared `Verification/` | EmbeddedEntitlements + StructuralVerifier | shared layer | ✅ keep (preserved ownership) |
| Core engine | Native-first hybrid + Standard fallback | standalone Core (future) | ⏳ **exception** — untouched until explicitly approved |
| Lifecycle alignment | folders scattered across `OnDevice/` + `Installation/` | 8 named stages | ✅ mapped in InstallLifecycle.md; no folder moves |
| Feature isolation | 12 cross-feature references found | generic components in DesignSystem | ✅ moved `QRScannerView`, `AppIconView`; ⏳ `GitHubInstallSheet` (install flow, wrong layer for DesignSystem); remaining refs are shell navigation (accepted) |
| `.githooks/` | absent | listed in target layout | ⏳ defer — no hooks to host; empty folders forbidden |
| `scripts/validation/` | absent; `scripts/check_repo.py` at `scripts/` | `scripts/check_repo.py` (kept) | ✅ keep current path; no empty folder created |
| Swift language mode | Swift 5 + `SWIFT_STRICT_CONCURRENCY = complete` | incremental Swift 6 alignment | ⏳ flip only after CI toolchain verification (rule: verify before flipping) |
| Deployment target | iOS 17.0 | keep | ✅ keep |
| Kit UI independence | 0 SwiftUI imports | UI-free kit | ✅ keep |
| Third-party dependencies | none (import allowlist) | none | ✅ keep |
| Empty / decorative folders | none (`Manager`, `Helper`, `Common`, `Utility` scan clean*) | none | ✅ verified |

\* `Shared/Utilities/` holds three real utilities (DER, expiry,
version parsing) — substantive code, not a decorative catch-all.

## Enforcement map

| Rule | Enforced by |
| --- | --- |
| Folder allowlists, import allowlist, signing/install bans, stale paths, required layout | `scripts/check_repo.py` + its 63 tests |
| Signing ⊥ Installation, boundary directories | `check_repo` + [`../Engineering/SubsystemBoundaries.md`](../Engineering/SubsystemBoundaries.md) |
| Hybrid exception pinned | selection tests (`NativeSigningTests`, `VerificationSigningTests`) + [CoreHybridException.md](CoreHybridException.md) |
| UI never touches engine internals | audit (this adoption) + review |
| Single-target package, iOS 17, zero dependencies | `Package.swift`, `project.yml`, import allowlist |
