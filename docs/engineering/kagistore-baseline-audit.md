# KagiStore baseline audit

Verified starting point for the source-implementation audit mission.
Every number below was measured from the working tree at audit time,
not recalled from documentation.

## 1. Verified baseline

| Item | Value |
| --- | --- |
| Repository | `iyanmahbub/KagiStore` |
| Branch | `arena/2e081702-kagistore` |
| Baseline commit | `d2511f9` ("chore: sync checks and docs after owner removed docs/Engineering") |
| Branch base | `f186e4bc` (recorded base of this branch) |
| Upstream `master` at audit time | `37c6794` ("chore(anisette): refresh server rankings") |
| Working tree | clean; branch in sync with `origin/arena/2e081702-kagistore` |
| License | GPL-3.0 (`LICENSE`) |

Note: the sandbox was re-cloned between sessions; the branch was
restored to its exact remote state (`d2511f9`) before any audit work
began. All prior session work (port `0820149`, workflow `b7c35c6`,
blueprint `4c9150e`, engines rename `05f6a76`, doc removal sync
`d2511f9`) is present in history.

### Quality gates at baseline (all green)

| Gate | Command | Result |
| --- | --- | --- |
| Repository policy | `python3 scripts/check_repo.py` | OK |
| Website integrity | `python3 scripts/check_website.py` | OK |
| Feed consistency | `python3 scripts/generate_feed.py --check` | OK |
| Script test suite | `python3 -m unittest discover -s scripts/tests` | 65 tests OK |
| Swift test suite | `swift test --package-path KagiStoreKit` + app/UI tests | CI only (no local toolchain) |

CI workflows (the only four allowed): `ci.yml`, `pages.yml`,
`release.yml`, `unsigned-ipa.yml`.

## 2. Code inventory

| Area | Count | Notes |
| --- | --- | --- |
| KagiStoreKit subsystems | 21 | flat under `Sources/`, single SwiftPM target |
| KagiStoreKit Swift files | 131 | UI-framework free (0 `import SwiftUI`) |
| KagiStoreKit test files | 28 | signing, jobs, IPA, regression |
| App feature modules | 21 | see list below |
| App Swift files | 92 | SwiftUI, iOS 17 deployment target |
| App test files | 24 | plus 11 UI-test files |
| Extension files | 9 | Share, Widgets, AppIntents — import `KagiStoreKit` only |
| Python checks | 3 | `check_repo.py`, `check_website.py`, `generate_feed.py` |

App features: Accounts, Activity, Automation, Backup, Certificates,
Containers, Devices, Files, Import, Installation, JIT, Library,
OnDevice, Search, Settings, Signing, Sources, Store, Tools, Tweaks,
Updates.

## 3. Working functionality that must be preserved

These flows are implemented, wired, and covered by the baseline
battery; the mission may adapt but never regress them.

| Capability | Where it lives | State |
| --- | --- | --- |
| IPA/file import + clipboard watcher | `Features/Import`, `App/Clipboard/`, `AppEnvironment+FileImports` | working (task 1 port, `0820149`) |
| Certificate import / vault / export | `Features/Certificates`, `Certificates/Import`, `DeveloperCertificateAuthorizer`, `CertificateVault` | working (task 1) |
| Apple Account / 2FA / Anisette | `Features/Accounts` (sign-in stepper, anisette sheet), `OnDevice/Anisette/` (`AnisetteRecordVault`, URL validation) | working via relay (task 1); presets deliberately absent |
| Signing — three engines | `Signing/Engines/{Native, Standard, Core}` + `Signing/Orchestration` (`SignerSelector`, controlled fallback) | working; engine containers renamed to target layout at `05f6a76` |
| Native-first hybrid Core | `Signing/Engines/Core/Signing/CoreSigner.swift` | **active exception** — preserved until standalone parity (see `docs/Architecture/CoreHybridException.md`) |
| Shared verification | `Signing/Verification/` (`EmbeddedEntitlements`, `StructuralVerifier`) | working; ownership pinned by `check_repo` |
| PlistDiff / EscapeScan | `Signing/Diagnostics/PlistDiff`, `Signing/Diagnostics/EscapeScan` | working |
| Provisioning selection | `Provisioning/` (`ProfileProvisioner.bestMatch`, certificates folder) | working |
| Install lifecycle mapping | `docs/Architecture/InstallLifecycle.md` (8 stages, readiness/failure/recovery) | documented; folders unchanged |
| Pairing / tunnel / on-device install | `Devices/`, `OnDevice/{Bootstrap, PairingFiles, SelfPairing, Tunnel, WirelessInstallation, LocalServer}`, `Installation/` | implemented; device-dependent |
| Downloads & jobs | `Downloads/{Queue, Transfer}`, `Jobs/{Queue, Recovery, Retry, Cancellation}` | working; idempotent/cancellable |
| Sources / catalog | `Sources/`, `Store/` feed + `scripts/generate_feed.py` | working |
| Extensions | `Extensions/{Share, Widgets, AppIntents}` | working (claim path, intents) |
| Sanitization policy | `check_repo` forbidden tokens, import allowlist, zero-source-doc policy | enforced (one scoped exception, see §6) |

## 4. Current UX structure (the gap the mission targets)

Current root tabs (`KagiStore/App/Navigation/RootTabView.swift`):
**Store · Library · Certificates · Tools · Settings**.

Agreed target structure: **Today · Games · Apps · Library · Search**,
with Sources nested inside Store and Signing Studio inside Profile
Hub. Observed deltas:

- `Features/Store/Today/TodayView.swift` already exists (today feed
  rendered inside Store) — promotion candidate, not a rewrite.
- `Features/Search` exists as a top-level feature — becomes a root tab.
- **Games has no implementation anywhere** (no feature folder, no
  catalog handling) — net-new work.
- Certificates and Tools are root tabs today; both must move into
  Profile Hub / Settings orbits without losing entry points.
- Appearance is a single `StoreConfiguration.Appearance`
  (system/light/dark) persisted in `StoreConfiguration` — no palettes,
  no typography scale, no tint, no per-theme accents.

## 5. Known limitations carried into the mission

Recorded so the roadmap does not silently "discover" them later:

1. **No local Swift toolchain** — compile/test verification happens in
   CI only; every Swift change must be presented with that caveat.
2. **Device-dependent behaviors** (pairing, tunnel, OTA install,
   anisette health, keychain access) cannot be exercised in the audit
   sandbox; they stay behind `docs/Guides/RealDeviceValidation.md`.
3. Direct Apple-portal account stack (server failover, machine
   provisioning, UDID enrollment) is intentionally relay-based; portal
   reference code exists in references (see evidence matrix) but was
   never ported.
4. No HSA2, no SwiftData, no Spotlight automation, no bulk import
   actions — deliberate earlier scope cuts.
5. Anisette preset catalogs were removed as third-party host
   references; only user-entered URLs are accepted.
6. CI is the only compile gate for the 63→65 script tests plus the
   Swift suites; the unsigned-IPA workflow has not yet run to
   completion on this baseline (device smoke outstanding).

## 6. Policy state relevant to this audit

| Policy | State at baseline | Change made by this mission |
| --- | --- | --- |
| Zero-source-doc policy (`docs/SOURCES.md` must stay deleted) | enforced by `check_repo` | unchanged for the product tree; `docs/engineering/` audit deliverables are an owner-mandated, path-scoped exception (`is_audit_doc` in `check_repo`) |
| Forbidden upstream tokens (10) | scanned repo-wide | still scanned everywhere except `docs/engineering/` and the ignored `.research/` clone workspace |
| Third-party dependencies | import allowlist, zero SPM/CocoaPods deps | unchanged; blocked sources are recorded as blocked, not ported |
| Attribution in commits/releases | "attribution lives in commit and release notes" | audit deliverables additionally cite source commits as required evidence |

## 7. Reproducing this baseline

```sh
git status --short                 # empty
git log -1 --format=%H             # d2511f9…
python3 scripts/check_repo.py      # OK
python3 scripts/check_website.py   # OK
python3 scripts/generate_feed.py --check
python3 -m unittest discover -s scripts/tests   # 65 tests OK
```
