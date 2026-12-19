# Architecture Blueprint — True Modular, Zero-Maintenance, Automated

A target-state map for this repository: how the architecture looks once
modularity is enforced by the compiler instead of convention, and how
every maintenance chore is absorbed by automation. Status markers used
below: **✅ exists** (live today, enforced), **⏳ proposed** (this
blueprint), **❌ non-goal** (deliberately out of scope).

---

## 1. Where the repository stands today

| Dimension | Current state | Status |
| --- | --- | --- |
| Kit layout | One Swift package, 21 subsystem folders, 131 files, single target — folders are organizational, not isolated | ✅ |
| App layout | 23 feature folders + `App/` concerns + `DesignSystem`, 91 Swift files, one composition root (`AppEnvironment`) | ✅ |
| Extensions | Share, Widgets, AppIntents as separate targets | ✅ |
| Dependency policy | Zero third-party packages; `IMPORT_ALLOWLIST` rejects any import outside Apple frameworks + this package | ✅ |
| UI separation | Kit imports SwiftUI in **zero** files — domain layer is UI-free | ✅ |
| Boundary rules | `docs/Engineering/SubsystemBoundaries.md` pinned by `check_repo` `REQUIRED_DIRS`; Signing/Backends/Injection/Verification contracts documented and machine-checked | ✅ |
| Guardrails | `scripts/check_repo.py`: layout, required files, folder allowlists, import allowlist, secret-log regex, forbidden tokens, single-child rules — 63 script tests | ✅ |
| Project generation | `*.xcodeproj` is gitignored; `project.yml` → xcodegen is the single source of truth | ✅ |
| Pipelines | `ci.yml` (hygiene + kit tests + simulator build/tests), `pages.yml` (site deploy), `release.yml` (tag → IPA → feed → release), `unsigned-ipa.yml` (every push → unsigned artifact) | ✅ |
| Generated artifacts | `docs/website/source.json` feed, GitHub Pages site, Xcode project — all derived, never hand-edited | ✅ |
| Provenance | `docs/Engineering/References.md` ledger of every inspected source and what was/wasn't ported | ✅ |

**The one real gap:** the kit is a *single compile unit*. Any file can
reference any other file across subsystem folders. Boundaries are held
by static checks and review discipline — not by the compiler. True
modularity means the build itself fails when a boundary is crossed.

---

## 2. Target architecture — one picture

```mermaid
flowchart TB
    subgraph L4["L4 · Composition (app target)"]
        APP["KagiStoreApp · AppEnvironment<br/>deep links · stores · wiring"]
    end

    subgraph L3["L3 · UI (app target)"]
        FEAT["Features/*  (23 modules)<br/>never import each other"]
        DS["DesignSystem<br/>theme · components · styles"]
    end

    subgraph L2["L2 · State & services (app target)"]
        STORES["State/*Store · Clipboard · Routing · Lifecycle"]
    end

    subgraph L1["L1 · Domain modules (KagiStoreKit — split into compile-time targets)"]
        ACC["KagiStoreAccounts"]
        SIG["KagiStoreSigning"]
        CAT["KagiStoreCatalog"]
        DEV["KagiStoreDevices"]
        LIB["KagiStoreLibrary"]
        FIL["KagiStoreFiles"]
        CORE["KagiStoreCore"]
    end

    subgraph L0["L0 · Platform"]
        APPL["Apple frameworks only · zero third-party packages"]
    end

    APP --> FEAT
    APP --> STORES
    FEAT --> DS
    FEAT --> STORES
    STORES --> L1
    ACC --> SIG
    SIG --> FIL
    CAT --> FIL
    DEV --> SIG
    DEV --> FIL
    LIB --> FIL
    FIL --> CORE
    SIG --> CORE
    CAT --> CORE
    DEV --> CORE
    LIB --> CORE
    CORE --> APPL
```

Rules of the picture:

- **Arrows point one way.** No module ever imports a module above it.
- **The app target is the only place wiring exists.** Features observe
  stores; they never reach sideways into another feature.
- **Extensions are leaves.** Share/Widgets/AppIntents depend on the
  narrowest domain target that serves them (Share → Files only).

---

## 3. The kit target map (compile-time modularity)

Proposed split of `KagiStoreKit/Sources/` into **seven targets** —
grouped by the boundaries `SubsystemBoundaries.md` already documents,
so the split formalizes rules that are already true in practice:

| Target | Subsystem folders | Depends on | Owns |
| --- | --- | --- | --- |
| `KagiStoreCore` | `Shared`, `SystemServices`, `Jobs` | — | errors, logging + redaction, keychain vault, configuration, job queue |
| `KagiStoreFiles` | `Files`, `IPA`, `Containers` | Core | staging, archives, inspection, container paths |
| `KagiStoreSigning` | `Signing`, `Provisioning`, `Certificates` | Files, Core | backends, selection, entitlements, profiles, local identities, OCSP |
| `KagiStoreAccounts` | `Accounts` | Signing, Core | relay authorizer, sessions, developer-portal issuance |
| `KagiStoreCatalog` | `Sources`, `Downloads`, `Updates` | Files, Core | feeds, catalog, network transfer, update checks |
| `KagiStoreDevices` | `Devices`, `Installation`, `JIT`, `OnDevice`, `Automation` | Signing *(via `CodeSigner` contract only)*, Files, Core | device link, install pipeline, JIT, on-device services |
| `KagiStoreLibrary` | `Apps`, `Tweaks`, `Backup` | Files, Core | library records, tweak vault, backup schema |

Sketch of the resulting `Package.swift` (flat layout preserved —
explicit `sources` lists per target, no nested wrapper folders):

```swift
.target(name: "KagiStoreCore",    path: "Sources",
        sources: ["Shared", "SystemServices", "Jobs"]),
.target(name: "KagiStoreFiles",   dependencies: ["KagiStoreCore"],
        path: "Sources", sources: ["Files", "IPA", "Containers"]),
.target(name: "KagiStoreSigning", dependencies: ["KagiStoreFiles", "KagiStoreCore"],
        path: "Sources", sources: ["Signing", "Provisioning", "Certificates"]),
// … Catalog, Accounts, Devices, Library likewise
```

> **Phase-1 spike (day 1):** confirm SPM accepts disjoint `sources`
> lists sharing one `path`. Fallback if it does not: one folder per
> target under `Sources/` — a single, documented exception recorded in
> `SubsystemBoundaries.md` and pinned in `REQUIRED_DIRS`.

What the split buys:

1. **Illegal references stop compiling** — Devices cannot touch
   Accounts internals because the symbol is not visible, no grep needed.
2. **A deliberate public API.** Today everything is internal-by-
   proximity; after the split, `public` becomes a reviewed decision.
   A public-API snapshot test **⏳** makes drift visible in CI.
3. **Parallel, targeted CI.** `swift test --target` per module in a
   matrix; failures name the module, not "the package".
4. **Smaller blast radius.** A change in Catalog rebuilds only its
   dependents.

---

## 4. The boundary constitution (rules that never bend)

| # | Rule | Enforced by |
| --- | --- | --- |
| R1 | Zero third-party imports, ever | ✅ `IMPORT_ALLOWLIST` in `check_repo` |
| R2 | Kit stays SwiftUI-free | ✅ (0 imports today) + ✅ allowlist omits nothing — keep it that way in review |
| R3 | One-directional target DAG (§3) | ⏳ compiler after Phase 1 |
| R4 | Signing backends never see installation; injection/hooking live outside backends | ✅ `SubsystemBoundaries.md` + `REQUIRED_DIRS` |
| R5 | Secrets only through `CredentialVault` / `CertificateVaultKeys` / `AnisetteRecordVault`; logs only through `LogRedactor` | ✅ secret-log regex + code review |
| R6 | Features never import features; cross-feature flow goes through stores or the composition root | ⏳ `check_repo` `check_features()` heuristic (Phase 2) |
| R7 | Every layout rule lives in exactly one doc **and** one check — docs and checks move together | ✅ `REQUIRED_DIRS` ↔ `SubsystemBoundaries.md` |
| R8 | Nothing generated is committed (`*.xcodeproj`, feed, site) | ✅ `.gitignore` + `generate_feed.py --check` |

---

## 5. Automation map

```mermaid
flowchart LR
    subgraph every_push["Every push · any branch"]
        U["unsigned-ipa.yml<br/>device build → artifact"]
        H["ci.yml · hygiene<br/>check_repo · site · feed · 63 tests"]
        T["ci.yml · kit tests<br/>swift test + simulator build"]
        P["pages.yml<br/>site deploy"]
    end
    subgraph pr["Pull request"]
        H2["same hygiene gate"]
        T2["same test gate"]
    end
    subgraph tag["Tag v*"]
        R["release.yml<br/>signed IPA → checksum → feed → GH release"]
    end
    subgraph local["Laptop"]
        B["scripts/battery ⏳<br/>same steps as CI, one command"]
    end
    subgraph scheduled["Nightly ⏳"]
        A["audit.yml<br/>full battery · doc freshness · API snapshot"]
    end
    U --> DONE["Green main"]
    H --> DONE
    T --> DONE
    P --> DONE
    H2 --> PR_OK["Mergeable"]
    T2 --> PR_OK
    R --> DONE
    B --> DONE
    A --> DONE
```

| Pipeline | Trigger | What it proves | Status |
| --- | --- | --- | --- |
| Hygiene | push to main + PR | layout, tokens, imports, feed, site, script tests | ✅ |
| Kit tests | push to main + PR | `swift test` + simulator build | ✅ |
| Unsigned IPA | **every push** + manual | device build compiles; testers get an artifact | ✅ |
| Pages | docs push | site renders, feed valid | ✅ |
| Release | `v*` tag | end-to-end signed IPA + feed + release notes, zero manual steps | ✅ |
| Local battery | human | `scripts/check_all.sh` mirroring CI byte-for-byte | ⏳ Phase 3 |
| Nightly audit | schedule | catches time-decay (toolchain, docs, API drift) without waiting for a push | ⏳ Phase 3 |
| Caching | always | SPM/DerivedData via `actions/cache`, path-filtered hygiene for docs-only pushes | ⏳ Phase 3 |

---

## 6. Zero-maintenance mechanisms

The "zero maintenance" claim is earned, not assumed — each rot vector
has a mechanism that fails loudly before a human notices:

| Rot vector | Mechanism | Status |
| --- | --- | --- |
| Dependency rot / supply chain | **No dependencies exist to rot.** Allowlist rejects any new import | ✅ |
| Project-file drift | xcodegen from `project.yml`; `.xcodeproj` never committed | ✅ |
| Layout drift | `REQUIRED_LAYOUT` + `REQUIRED_DIRS` + folder allowlists fail CI | ✅ |
| Boundary erosion (kit) | Static rules today → **compile-time targets** in Phase 1 | ⏳ |
| Boundary erosion (app) | `check_features()` — feature files may not name another feature's types | ⏳ Phase 2 |
| Secret leakage | forbidden tokens, secret-log regex, `StoreLog.redact`, redaction tests | ✅ |
| Release-process drift | one tag-driven workflow; no undocumented manual steps | ✅ |
| Test rot | 63 script tests guard the guardrails; kit/UI tests in CI | ✅ |
| Doc rot | required docs pinned; **freshness check** (internal links, heading drift) in nightly audit | ⏳ Phase 3 |
| Toolchain rot | `macos-latest` + nightly audit surfaces Xcode/Swift breakage on day 1, not at release time | ⏳ Phase 3 |
| Human bus-factor | `References.md` provenance + `SubsystemBoundaries.md` rules + this blueprint | ✅ |

---

## 7. Roadmap

```mermaid
flowchart LR
    P0["Phase 0 ✅<br/>static constitution<br/>guardrails · pipelines"] --> P1["Phase 1 ⏳<br/>compile-time kit split<br/>7 targets · public API audit"]
    P1 --> P2["Phase 2 ⏳<br/>feature isolation<br/>check_features()"]
    P2 --> P3["Phase 3 ⏳<br/>automation maturity<br/>battery script · nightly · caches"]
    P3 --> P4["Phase 4 ⏳<br/>self-maintaining docs<br/>freshness · generated diagrams"]
```

| Phase | Work | Exit criteria |
| --- | --- | --- |
| **0 — done** | Guardrail scripts, boundary docs, 4 pipelines, zero-dep policy | Battery green on every push |
| **1 — compile-time modularity** | Spike SPM multi-target on flat paths; split into 7 targets; make cross-module symbols `public` deliberately; per-target CI matrix; public-API snapshot test | An illegal cross-module import **fails `swift build`**; `check_repo` import rules shrink to the third-party allowlist |
| **2 — feature isolation** | `check_features()` in `check_repo`; feature template (folder = view + view-model + tests) | A feature-to-feature reference fails CI |
| **3 — automation maturity** | `scripts/check_all.sh` (local = CI parity), nightly `audit.yml`, `actions/cache`, path filters | One local command reproduces CI; nightly ping proves toolchain health without a push |
| **4 — self-maintaining docs** | Doc-freshness checker; architecture diagram generated from `Package.swift`; References ledger lint | Scheduled audit stays green for a release cycle with zero doc edits |

---

## 8. Non-goals (deliberately not done)

- ❌ **No third-party build tools or dependencies** — no external
  package managers, no code generators, no external actions beyond the
  official `actions/*` set. The allowlist is the product.
- ❌ **No 21 micro-targets** — subsystem folders stay folders; seven
  compile units match how the code actually clusters.
- ❌ **No rewritten app** — Features keep one app target; iOS app
  targets gain little from SPM splitting and lose simple `@testable`
  access.
- ❌ **No doc site generators** — hand-owned Markdown pinned by checks
  rots slower than generated trees that nobody regenerates.
- ❌ **No behavior changes** — Phases 1–4 move and guard code; the
  product does not change.

---

## 9. What "done" looks like

A new contributor clones the repo, runs **one command** (`scripts/battery`,
⏳ Phase 3), and gets the same verdict as CI. The compiler rejects
boundary violations before review sees them. Every push ships a testable
artifact; every tag ships a release with no manual steps. The only
calendar-driven work left is reading the nightly audit's green checkmark
— and this document, updated when a phase lands.
