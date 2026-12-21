# Architecture gap analysis

Inputs: `docs/engineering/kagistore-baseline-audit.md` (what KagiStore
is today), `docs/engineering/source-implementation-evidence-matrix.md`
(what the references contain), and the standing target architecture in
`docs/Architecture/README.md` (dependency rules, signing layout,
install lifecycle).

## 1. Where the architecture already matches the target

| Target rule | Current evidence | Verdict |
| --- | --- | --- |
| App UI → feature state → kit contracts → core subsystems → system services | single direction enforced by review; zero engine-internal references from `KagiStore/` or `Extensions/` | ✅ hold |
| Signing engines in `Signing/Engines/{Core, Standard, Native}` + `Signing/Orchestration` | done at `05f6a76`; `check_repo` pins `REQUIRED_DIRS` | ✅ hold |
| Signing ⊥ Installation | `ENGINES_BANNED` / `INSTALLATION_BANNED` machine-checked | ✅ hold |
| Kit UI-framework independent, iOS 17, zero third-party deps | 0 `import SwiftUI` in kit; import allowlist; no SPM/CocoaPods deps | ✅ hold |
| Shared `Signing/Verification/` ownership | `EmbeddedEntitlements`, `StructuralVerifier` + required-dir pin | ✅ hold |
| Install lifecycle with readiness/failure/recovery | documented 8-stage map (`docs/Architecture/InstallLifecycle.md`) | ✅ documented; code alignment tracked per stage |
| Single SwiftPM target | `KagiStoreKit/Package.swift` unchanged; wax-signer comparison shows multi-module is possible but the split is explicitly declined this round | ✅ hold |

## 2. Gaps by class

### Missing (net-new)

| Gap | Evidence | Destination |
| --- | --- | --- |
| Five-tab IA: Today · Games · Apps · Library · Search | current tabs are Store · Library · Certificates · Tools · Settings (`RootTabView.swift`); no Games anywhere | `App/Navigation/RootTabView.swift` + new `Features/Games` |
| Sources nested inside Store | `Features/Sources` is a root-level feature and a peer tab concept | `Features/Store/Sources/…` (move, not rewrite) |
| Signing Studio inside Profile Hub | no Profile Hub exists; accounts live in `Features/Accounts` | new `Features/ProfileHub` (or renamed Accounts shell) hosting `Features/Signing` studio entry |
| Complete theme system | only `StoreConfiguration.Appearance` (system/light/dark) + 77-line `Theme.swift` | `KagiStore/DesignSystem/Styles|Typography` per evidence rows (VexSign @ `5190283`) |
| Appearance persistence beyond light/dark | no theme/font/tint keys | `SettingsStore` + migration of existing appearance value |
| Adaptive iPad layouts | **zero** hits for split views, size-class handling, `ViewThatFits` anywhere in `KagiStore/` | feature-level adaptive containers + `RootTabView` |
| Game catalog concept | nothing in kit or app knows about games as a category | `Sources/` parsing + `Features/Games` (catalog classification) |
| Revoked-identity awareness | VexSign contract: availability = expiry **and** revocation (`SigningIdentityAvailability`) | `Accounts/DeveloperPortal` + `Signing/Orchestration` preflight |
| Download admission identity rule | VexSign contract: one identity rule comparing object identity before enqueue | `Downloads/Queue` admission |
| Deep Native-engine behavior tests | VexSign `NativeSigning/Tests` covers chained fixups, export trie, designated requirement, dyld bytecode, loader policy — no KagiStore equivalents | `KagiStoreTests/SigningTests/` |

### Incomplete (exists but under-built)

| Gap | Evidence | Plan |
| --- | --- | --- |
| Accessibility | only 10 files reference reduce-motion/labels/dynamic type; no type-scale system | typography port (VexSign) + per-milestone a11y acceptance |
| Liquid Glass, restrained | no material/glass treatment anywhere; design language decision pending for iOS 17 baseline | adopt equivalent materials with availability guards; never block iOS 17 |
| Source update history/baseline UX | `Sources/` refreshes but stores no per-source history (SideKick concept) | roadmap M5, concepts only |
| Bounded-transfer hardening | `Downloads/Transfer` exists; bounded-copy/loopback session tests exist only in blocked references | roadmap M4 (re-derived tests) |
| Install error explanation coverage | `InstallFailureExplainer` exists; Quill has 4 test files we lack | roadmap M3 (GPL-compatible port) |
| Device smoke validation | CI compiles; pairing/tunnel/OTA untested on device in this environment | `docs/Guides/RealDeviceValidation.md` remains the gate |

### Duplicated-architecture risks (must NOT be introduced)

| Tempting source | Why it would duplicate | Decision |
| --- | --- | --- |
| feather-family `Zsign/` (C++ engine) | KagiStore ships three Swift engines + orchestration | never import |
| feather-family `NimbleKit/`, `AltSourceKit/`, `IDeviceKitten/` packages | KagiStore has `DesignSystem/`, `Sources/` parsing, `Devices/` | never import; adapt individual ideas into existing modules |
| `ARDecompression` (bz2/xz/tar) | KagiStore deliberately skipped the third-party compression port | stays skipped |
| AltStore/SideStore CoreData stacks | KagiStore uses JSON stores + `SchemaMigration` | concepts only (AGPL) |
| Rust `sideinstaller_ffi` cores | Swift tunnel/pairing/install already exist in `Devices/`+`OnDevice/` | never import |
| OpenSSL/ZIPFoundation (SwiftIPA, ForgeSign) | zero-dependency rule | never import |
| Parallel appearance systems | one theme authority only | VexSign port replaces, not supplements, the current `Theme` |

### Unsafe / prohibited regardless of reference

- Keychain-isolation hacks (previously ported and reverted) — banned
  tokens remain in `check_repo`.
- Host-preset anisette catalogs (third-party hostnames) — user-entered
  URLs only.
- Direct Apple-portal credential flows — relay remains the shipped
  path; decided at M7 (2026-12-18): relay only, portal mode is out
  of scope (portal code, Odysseus `SideSign`, stays reference-only).
- Any code from AGPL or unlicensed repositories — blocked in the risk
  plan, not merely discouraged.

## 3. Shared contracts the mission requires

The mission mandates **one shared Identity Context, Action Engine,
capability system, and operation lifecycle**. Current state measured
against that mandate (semantics adopted from the VexSign integration
handbook @ `5190283`):

| Contract | KagiStore today | Required semantics | Gap work |
| --- | --- | --- | --- |
| **Identity Context** | signing identity = `PKCS12Identity` + `DeveloperCertificates` matching; Apple session = in-memory relay session; device identity = UDID in vault | one read path answering "is this identity *usable*?" = expiry **and** revocation **and** consent, with evidence instead of defaults | `SigningIdentityAvailability` equivalent in kit (`Accounts/` or `Signing/Orchestration/`), consumed by preflight and update planning |
| **Action Engine** | `Jobs/Queue/JobQueueStore` (states, persistence, retry, recovery, cancellation) + feature-level controllers | every user action is a typed operation with context, ordered events, one lease/run, generation-token cancellation, idempotent resume | formalize `JobState` transitions as the engine contract; add generation tokens to long-running device ops |
| **Capability system** | `SigningCapabilities` + `SigningCompatibility` fail-closed selection (already strong) | capability checks *refuse with evidence*; no silent default pass; same vocabulary for install/device operations | extend refusal reporting beyond signing (install readiness, device readiness) using the documented stage gates |
| **Operation lifecycle** | install stages documented; queue lifecycle implemented | one lease per app operation; download admission compares identity before enqueue; revoked identity never advertises an update | download-admission rule + revoked-identity check (rows in §2 "Missing") |

These four contracts are the filter every roadmap port must pass: a
reference feature may only land if it strengthens one of them instead
of creating a parallel mechanism.

## 4. Module ownership after the planned ports

| Module | Owns | Must not own |
| --- | --- | --- |
| `KagiStore/DesignSystem/` | theme tokens, typography, motion, shared visual components (incl. newly moved `QRScannerView`, `AppIconView`) | business state, network |
| `KagiStore/Features/Games` (new) | games catalog presentation | source parsing, signing |
| `KagiStore/Features/Store` | Today feed, Apps browse, Sources sub UI, games link-out | root-tab navigation policy |
| `KagiStore/Features/ProfileHub` (new shell) | profile identity overview, Signing Studio entry, certificates & accounts links | engine internals |
| `KagiStoreKit/Sources/Signing/` | engines, orchestration, shared verification, diagnostics | installation types (machine-checked) |
| `KagiStoreKit/Sources/Jobs/` | Action Engine: queue, states, retry/recovery/cancellation | feature-specific UI state |
| `KagiStoreKit/Sources/Downloads/` | transfer, queue admission (identity rule) | signing |
| `KagiStoreKit/Sources/Accounts/` | Identity Context providers, portal reference adapters, sessions | UI |
| `docs/engineering/` | audit deliverables (path-scoped attribution exception) | product documentation (stays in `docs/ARCHITECTURE.md`, `docs/Architecture/`) |

## 5. Architecture Decision Records (exceptions carried forward)

| ADR | Decision | Status |
| --- | --- | --- |
| ADR-1 | Core engine stays a Native-first hybrid with Standard fallback until standalone parity is explicitly approved | active (`docs/Architecture/CoreHybridException.md`) |
| ADR-2 | `docs/engineering/` audit deliverables may name reference repositories; forbidden-token scan exempted for that path only; `.research/` clones skipped entirely | active (this mission; `is_audit_doc` in `check_repo`) |
| ADR-3 | Single SwiftPM target retained; folder boundaries enforced statically; multi-target split declined | active — re-affirmed by the owner at M7 (2026-12-18) |
| ADR-4 | AGPL references (AltStore, SideStore, LiveContainer, MultiStore) are concept-only until the owner resolves licensing | active — owner decision at M7 (2026-12-18): concept-only stands; literal ports stay blocked |
| ADR-5 | Unlicensed/custom-licensed references (ForgeSign-iOS, SideKick, AltLoad, SideInstaller, iLoaderX, DLiPA) are inspection-only | active |
| ADR-6 | No Rust FFI, no OpenSSL, no compression libraries enter the build | active |
| ADR-7 | Per-engine `Preparation/` folders and `Preparation → Bundle` rename stay deferred until per-file ownership review (prior gap table) | active |

## 6. Migration requirements triggered by the ports

1. **Appearance persistence**: new keys (theme, font family, scale,
   tint, animations) with defaults equal to today's behavior; existing
   `StoreConfiguration.Appearance` maps into the new picker without
   data loss; `check_repo`-pinned regression test added.
2. **Localization**: all new UI strings enter `en.lproj` and
   `bn.lproj` (`Localizable.strings` are required files).
3. **Validation sync**: any folder moves update `project.yml` globs
   (source globs are directory-level — verify), `check_repo`
   `REQUIRED_*`, and `docs/Architecture/README.md` gap rows in the
   same commit.
4. **Naming discipline**: no `Manager`/`Helper`/`Common`/`Utility`
   placeholders, no AI-era identifiers (checker-enforced), nesting
   ≤ 4–5 levels with the engines exception only.
5. **Sanitization**: every ported file passes the forbidden-token,
   import-allowlist, and secret-logging scans before commit; GPL
   copyright headers preserved where code is copied verbatim.
