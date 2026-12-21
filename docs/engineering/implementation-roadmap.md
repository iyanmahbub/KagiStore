# Implementation roadmap

Ordering principle: mandatory deliverables first, then the theme port
(owner-mandated, lowest risk, same-license), then information
architecture, then hardening that uses the selected test evidence,
then contracts, then polish. Every milestone lands as focused
Conventional Commits, stays green on the python battery, and is
presented for authorization before any push (mission rule: no push
without authorization).

Legend: **E** = evidence anchor from the evidence matrix · **V** =
verification gate · **S** = status at roadmap publication.

## M0 — Audit mission baseline · S: **done**

- Research workspace cloned (27/27 repositories, SHAs recorded) and
  ignored (`.research/`, `check_repo` skip).
- Five deliverables under `docs/engineering/` created and pinned in
  `REQUIRED_LAYOUT`; forbidden-token exemption scoped to that path
  (`is_audit_doc`).
- Battery green: `check_repo`, `check_website`, `generate_feed
  --check`, 65 script tests.
- V: reproduce commands in the baseline audit §7.

## M1 — Complete VexSign theme system port · S: **done**

Scope (complete, per mission): palettes, typography, accents,
appearance behavior, persistence, settings UI, motion.

- Port `Theme.swift`, `ThemePalettes.swift`, `ThemeTypography.swift`,
  `AppStyle.swift` (visual themes, font families, preference keys),
  `AppearanceStore` semantics (publish + `nonisolated snapshot()`,
  clamped font scale, animation flag), user-tint helpers, appearance
  settings views, motion modifiers. **E:** VexSign @ `5190283`
  (paths listed in evidence rows).
- Replace package imports (`NimbleViews`, `AltSourceKit`) with local
  constants/helpers; rename `VexSign*` identifiers; prefix persisted
  keys with the KagiStore namespace; migrate existing
  `StoreConfiguration.Appearance` values.
- Rewrite against KagiStore's `Localizable.strings` (en + bn).
- Delete/absorb the old 77-line `Theme.swift` so exactly one theme
  authority exists (no parallel system).
- New tests: appearance persistence round-trip, default-equals-today,
  font-scale clamping, theme color-scheme mapping.
- V: battery + `swift test` in CI + visual smoke in simulator (CI
  workflow) + device smoke listed as outstanding.
- Risk: medium (persistence migration) — mitigated by defaults that
  reproduce current behavior byte-for-byte.

## M2 — Five-tab information architecture · S: **done**

Target: **Today · Games · Apps · Library · Search**; Sources inside
Store; Signing Studio inside Profile Hub.

- Promote existing `Features/Store/Today/TodayView` to the Today tab
  (move, not rewrite).
- New `Features/Games`: catalog classification over existing source
  data (no new backend), empty-state, deep links; kit-side category
  field only if parsing requires it (`Sources/`), otherwise pure
  presentation.
- Apps tab = current Store browse; nest `Features/Sources` under the
  Store feature; root-level Sources tab removed with redirect from
  `DeepLinkRouter` (route table updated + tests).
- Library and Search become root tabs (Search feature already
  exists).
- Profile Hub shell hosts Signing Studio (`Features/Signing`),
  certificates, accounts; Certificates/Tools root tabs retire with
  equivalent entry points preserved (no dead ends — every old deep
  link still resolves).
- V: `DeepLinkRouterTests` extended for every retired/added route;
  UI smoke tests updated; battery.
- Dependency: M1 can land in parallel but theme tokens make the new
  tabs look right on first render.

## M3 — Test-evidence hardening · S: **done**

Turn selected evidence into KagiStore regression tests (tests first,
code changes only where a test proves a gap).

- wax-signer @ `f5b745a` (Apache-2.0, NOTICE preserved): port
  scenarios for parser safety, code resources, fat Mach-O, profile
  selection, signing cancellation, bounded icons, PKCS#12 modern —
  written against KagiStore APIs in `KagiStoreTests/SigningTests/`.
- Quill @ `8c9dc0b` (GPL-3.0): install error explainer, payload
  range, release rules, transfer files → new
  `KagiStoreTests/InstallationTests/`.
- VexSign @ `5190283` NativeSigning scenarios: chained fixups,
  designated requirement, export trie, dyld bytecode, loader policy →
  KagiStore Native-engine tests; failing tests become either fixes
  (small, reviewed commits) or documented divergences in the risk
  plan.
- Apparition @ `85cd669` (MIT): privacy/no-telemetry and source-test
  structures re-written for KagiStore.
- V: `swift test` CI must be green; any behavior change ships in its
  own commit with the failing test kept.
- Landed: 12 new test files (`SigningTests/` ×8 incl.
  `ProvisioningTests/ProfileSelectionTests`, new `InstallationTests/`
  ×3, root `LogRedactionTests`) + two test-proven gap fixes in their
  own commits (icon payload validation, unreadable-image refusal in
  package verification). Divergences recorded in
  `risk-and-regression-plan.md` §7. Battery green locally; CI
  `swift test` runs on the first authorized push.

## M4 — Operation lifecycle & identity contracts · S: **done**

Implements the four shared contracts from the gap analysis §3.

- Identity Context: `usable identity` = expiry ∧ revocation ∧
  consent, one provider in the kit, consumed by signing preflight and
  update planning (VexSign availability semantics @ `5190283`).
  Landed as `Signing/Orchestration/SigningIdentityAvailability`
  (verdict + `hasUsableIdentity` + `installationExpiry`), consumed by
  `SigningStore.signingMaterial`/`preferredIdentity` (the expiry-only
  fallback is gone; refusals name the failed leg) and by the update
  gate `LibraryStore.checkForUpdates(catalog:hasUsableIdentity:)`
  (four call sites in Library/Today; a revoked or expired identity
  clears every advertised flag).
- Download admission: single identity rule before enqueue (object
  identity comparison), typed refusal events. Landed as
  `Downloads/Admission/DownloadAdmission` (`===` on
  `PKCS12Identity` + the shared verdict → `Refusal.identityMissing` /
  `.identityNotRegistered` / `.unusable(evidence)`), wired into
  `InstallPipeline.run` as stage 0 — before any download row exists —
  and re-checked at signing so a re-import mid-transfer cannot borrow
  admission.
- Generation-token cancellation for device operations; one-lease rule
  documented and asserted in `JobState` tests. `InstallQueue.cancel`
  on a running job now retires `operationGeneration` and signals the
  stored worker task; the worker lands `.cancelled` (never a stale
  `.succeeded`/`.failed`), ignores `CancellationError` as a failure,
  and frees the slot only in its single `defer` cleanup. `JobState`
  docs carry the one-lease contract; `JobTests` pin the full 21-pair
  matrix, terminal absorption, and preparing-only entry into
  `running`.
- Bounded transfer + loopback session teardown re-derived from
  ForgeSign concepts (no license → written from scratch) with tests
  mirroring `BoundedTransferTests`/`LoopbackInstallServerTests`
  scenarios. New: advertised-length pre-check in
  `URLSessionHTTPClient.bytes` (refuse before consuming the body) and
  `InstallServer.route` — the token/routing decision extracted as a
  pure function. Tests: `DownloadTests/BoundedTransferTests`
  (budget enforcement, exact bytes, size/checksum refusals produce no
  IPA, cancel removes the partial, byte limit reaches the transport),
  `DeviceTests/LoopbackServingTests` (token on every path, exact
  bytes, 404/500, fresh tokens, stop clears the package, health
  gating).
- V: new unit tests + existing 65-script battery + CI Swift suites;
  device tunnel behaviors deferred to RealDeviceValidation (see
  risk plan §8).

## M5 — Sources depth & store polish · S: done

- Per-source provenance landed: `SourceChangeSummary.diff(from:to:)`
  (`KagiStoreKit/.../SourceChangeSummary.swift`; `nil` when there is
  no previous baseline — a first check claims no delta), `SourceRecord`
  fields `lastChecked` / `failureStreak` / `lastChange`
  (`decodeIfPresent` migration), and `SourceStore.refresh` snapshots
  the cached manifest before fetching (a 200 would overwrite it) so
  the delta compares against the last accepted feed. Failures stamp
  `lastChecked`, count the streak, and leave `lastRefreshed` /
  `lastChange` untouched. `SourceRow` shows checked/updated stamps, a
  failure-streak pill, and one delta line (+n added / n updated /
  −n removed / no changes); en+bn strings added.
- Store detail polish (presentation only): expandable About with the
  developer website link, and an app-scoped News section fed by the
  existing `SourceNewsItem` data filtered by bundle identifier.
  Parity audit vs NexStore: screenshots and a Permissions section are
  feed-schema gaps (documented in `risk-and-regression-plan.md` §9);
  the Versions section already matches the version-history view by
  content.
- V: `SourceBaselineTests` (diff semantics + record migration) and
  `SourceRefreshProvenanceTests` (five scripted-refresh scenarios:
  baseline-without-delta, version delta, failure honesty with streak,
  recovery, 304 no-change), parser feed-safety tests (HTML body,
  download-less entry, empty catalog), three new `generate_feed`
  fixtures (date-insensitive `--check`, missing feed, changelog
  reader); battery green at 68 script tests.

## M6 — Design language: Liquid Glass, iPad, accessibility · S: done

- Restrained glass: `SurfaceMaterials.bar` (ultraThin) plus a
  `navBarGlass()` modifier applied to all five tab roots. The
  treatment uses iOS-17-available materials only — no API newer than
  the deployment target is referenced anywhere, so no `#available`
  guard is needed and the iOS 17 target cannot regress.
- Adaptive iPad layouts: `LibraryView` switches to a
  `NavigationSplitView` (list column → detail column) on regular
  width while iPhone keeps the push stack — same `LibraryRow`, same
  `LibraryDetailView`, same chrome via shared `libraryToolbar` /
  `libraryChrome` / `rowsList` (push vs selection is the only
  difference). Apps and Games reflow to the `AdaptiveGridLayout`
  grid on regular width and keep the stack on compact — the same
  `StoreAppRow` in both. The Sources sheet is width-capped to a side
  panel on iPad (both Store entry points). `SourceRow` provenance
  uses `ViewThatFits` so the stamps/pill/error line stacks instead
  of truncating in a narrow column.
- Accessibility sweep: `Theme.Typography` is the single ramp — the
  orphaned `AppTypography` enum was deleted rather than left as a
  second source of truth; body copy uses semantic styles (no
  `dynamicTypeSize` clamps exist); reduce-motion was already honored
  by `AppMotion` and the press treatment (verified, not re-worked);
  a static scan found zero icon-only buttons without labels (every
  button uses `Label` or `Text`); `Theme.LogLevel` and
  `Theme.Accent` tokens were re-valued to clear WCAG (4.5:1 as text,
  3:1 as graphics) on light surfaces.
- V: `ThemeContrastTests` (five suites: Console, Flare, Overlay,
  LogLevel, Accent — ratios pre-verified before the assertions were
  written); CI now runs the full test suite a second time on an iPad
  simulator for size-class coverage (snapshot infrastructure does
  not exist in this lineage and was not invented for "where
  feasible" — visual checks live in the RealDeviceValidation M6
  matrix); battery green.

## M7 — Parked (owner decision required) · S: decided (2026-12-18)

| Item | Gate | Disposition after the M7 review |
| --- | --- | --- |
| AGPL-derived features (AltStore operations code, SideStore migrations code, LiveContainer diagnostics, MultiStore discovery) | ADR-4 owner licensing decision | concepts already re-expressed and shipped (Jobs queue + tests, `SchemaMigration` + migration tests, JIT features + tests, Sources discovery + tests); **owner decision at M7 (2026-12-18): concept-only stands** — literal ports stay blocked |
| Direct Apple-portal account mode (Odysseus/SideSign reference) | explicit product decision; relay stays default | **decided at M7 (2026-12-18): relay only** — portal mode is out of scope; the reference's session-reuse model (`apple_session`) was re-inspected during the audit and recorded in risk plan §11 |
| ForgeSign/SideKick direct ports | ADR-5 license grant or rewrite-from-concepts (M4/M5 already cover the concepts) | **closed**: concepts landed in M4/M5; direct ports are impossible without an upstream license that does not exist |
| Multi-target SwiftPM split | ADR-3 declined; revisit only with explicit approval | **re-affirmed at M7 (2026-12-18): single target retained** |
| Rust pairing/tunnel parity features | ADR-6; Swift implementations continue | audit complete — risk plan §11: Swift flows cover pairing/tunnel/install/loopback/OTA; idevice-only capabilities sit outside KagiStore's architecture; new coverage from the audit's checklist = `GPXRouteTests` + `AnisetteValidationTests` |

## Cross-milestone gates (every milestone)

1. `python3 scripts/check_repo.py` + `check_website.py` +
   `generate_feed.py --check` + `unittest discover` (68 tests after M5).
2. CI `swift test` green before the milestone is called done.
3. Sanitization scan of every touched file (forbidden tokens,
   imports, secret logging).
4. Conventional Commits with actual verification results in the
   message; **no push until authorized**.
5. Device-dependent items appended to `docs/Guides/RealDeviceValidation.md`
   rather than claimed complete.
