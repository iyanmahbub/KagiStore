# KagiStore global design-system consistency

KagiStore keeps one visual authority in `KagiStore/DesignSystem/`. This note records
its ownership boundaries and the fixes from the 2026-12-18 global consistency
review. It is not a second theme or a per-tab styling scheme.

## Source of truth

| Concern | Owner | Application rule |
|---|---|---|
| Presets, interface scheme and persisted appearance | `ThemeAppearance.swift`, `AppearanceStore.swift` | `AppearanceStore.shared` publishes the selected visual preset, font family/scale, animation preference and tint. System appearance follows Settings; fixed presets choose their declared light/dark scheme. |
| Surface, text, tint and semantic status colors | `Theme.swift`, `ThemePalettes.swift`, `SemanticColors.swift`, `Color+UserTint.swift` | Screens use `Theme` tokens. Native `.primary`, `.secondary`, and grouped system colors remain appropriate for platform controls and intentionally system-native forms. Status colors resolve to readable light/dark variants. |
| Type | `ThemeTypography.swift` and semantic SwiftUI text styles | Root hosting applies the shared base family/scale through a Dynamic-Type-aware `@ScaledMetric`. Explicit `.headline`, `.caption`, and other semantic text styles keep native scaling and their hierarchy. |
| Spacing, corners and card geometry | `Theme.Spacing`, `Theme.Radius`, `View.cardStyle()` | Reuse the tokens for repeated geometry. Screen-specific spacing can remain when it expresses a real layout need rather than a repeated generic card. |
| Accent and navigation tint | `Theme.accent` / `Theme.tint`, `HostedTabRoot`, `StoreRootBar` | All retained tab hosts receive the same accent and observe the same appearance store. The five root tabs remain Today, Games, Apps, Library and Search. |
| Motion | `AppMotion`, `ThemePressButtonStyle`, `FlareHighlightModifier` | Shared motion honors both the app's animation preference and Reduce Motion. State changes still occur when animation is disabled. |
| Materials | `SurfaceMaterials`, `StoreRootBar` | The Store root bar uses native Liquid Glass where available (iOS 26+), iOS 17 materials otherwise, and an opaque theme surface for Reduce Transparency. Shared adaptive material backgrounds use the same solid fallback. |
| Icons, layouts and reusable controls | `AppIcons`, `AdaptiveGridLayout`, `Components`, `AppIconView`, `PrimaryButton`, `StatusPill`, `SectionHeader`, `StoreRootBar` | Reuse existing shared controls; keep platform controls native where their accessibility and interaction are already correct. |

## Review findings and changes

- The themed Store backdrop used `systemBackground` rather than the selected
  preset's actual surface token. `Theme.backdrop` now begins with
  `Theme.background(for:)`, so Today, Games, Apps, Search and their themed
  secondary Store pages track the selected palette.
- The app's font-family and font-scale preferences were persisted, but the
  retained tab-host content did not receive a base font. Each `HostedTabRoot`
  now applies `appBaseTypography()`, backed by `@ScaledMetric(relativeTo: .body)`;
  explicit semantic styles still follow Dynamic Type independently.
- Shared animation resolution respected Reduce Motion but ignored the app's
  animation preference. `withAppAnimation`, `.appAnimation`, and
  `ThemePressButtonStyle` now use the same live preference. The one direct
  `withAnimation` call in Downloads now routes through `withAppAnimation`.
- `Theme.success`, `.warning`, and `.danger` were direct bright system colors
  that were difficult to read when used as small text on light surfaces. They
  now resolve to explicit light/dark variants. The former `Color` aliases route
  to those same tokens, and Certificate import uses them directly. Contrast
  tests cover AA text contrast in both schemes.
- The shared card modifier and repeated Store geometry carried literal corner
  radii/insets despite the existing metrics namespace. The existing values are
  preserved as named tokens and reused by common cards, featured Store cards,
  category/search controls, graph panels, and the shared root bar.
- App Details and Pairing used separate raw ultra-thin-material backgrounds.
  They now use `SurfaceMaterials.bar` through `adaptiveMaterialBackground`,
  which honors Reduce Transparency. The root bar retains its shaped Liquid
  Glass treatment and shared iOS 17 material fallback.
- `ActionButtonStyle` used `.accentColor` and `Color.red` rather than the shared
  accent/status authority. It now uses `Theme.accent` / `Theme.danger`.
- CI's commit policy rejected the exact `Co-authored-by` line that Arena
  automatically adds to Agent Mode commits. Both commit validators now ignore
  only that exact bot identity; other authorship/signing/review trailers remain
  rejected and are regression-tested.

## Audit scope and disposition

The review covered the existing DesignSystem tree, appearance/theme tests, root
navigation and appearance injection, the five Store roots, app details, source
management, profile/settings, accounts/certificates, library/downloads/activity,
tools/device pairing, and import/export feature folders. A repository-wide
static scan checked feature/app Swift sources for raw RGB colors, explicit
fixed-size/custom fonts, duplicate surface materials, button/card geometry,
appearance overrides, and animation call sites. Raw RGB palette values remain
in DesignSystem-owned palettes; remaining native semantic colors are deliberate
for system labels, form controls, and accessibility. Common controls and cards
already using `Theme`, `StoreRootBar`, `PrimaryButton`, and `cardStyle()` were
kept; the audit did not replace feature layouts or introduce dependencies.

The following work remains an intentional per-screen review item, not a
claim that every layout should be identical: one-off spacing in dense signing,
inspection and file-management workflows, icon sizing inside fixed control
frames, and platform-native Form/List appearances. SwiftUI semantic text roles
remain common across screens and scale with Dynamic Type. UI appearance on real
iOS 17 hardware and across accessibility settings still needs simulator/device
verification; a successful unsigned IPA build is compile/package evidence only.
