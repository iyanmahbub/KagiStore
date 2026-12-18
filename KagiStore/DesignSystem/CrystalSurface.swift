// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI

/// A theme-tinted translucent surface with native iOS 26 glass and a crystal-material fallback.
struct CrystalSurface: ViewModifier {
    var cornerRadius: CGFloat = 18
    var tint: Color = AppTheme.accent
    @AppStorage("glassSurfaceIntensity") private var surfaceIntensity = 55.0
    @AppStorage(AppTheme.surfaceThemeStorageKey)
    private var surfaceThemeRawValue = AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue
    @AppStorage(AppTheme.pureBlackDarkThemeStorageKey) private var pureBlackDarkTheme = false
    @AppStorage(AppTheme.presetStorageKey) private var themePresetRawValue = AppTheme.Preset.storeBlue.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// One point stays pixel-aligned on 2x and 3x displays, which keeps the glass rim crisp.
    private static let rimWidth: CGFloat = 1

    private var theme: AppTheme.SurfaceTheme {
        AppTheme.SurfaceTheme(rawValue: surfaceThemeRawValue) ?? .crystalLiquidGlass
    }

    private var visualProfile: ThemeVisualProfile {
        ThemeVisualProfile.Theme(rawValue: themePresetRawValue)?.visualProfile
            ?? ThemeVisualProfile.Theme.storeBlue.visualProfile
    }

    private var resolvedCornerRadius: CGFloat {
        let profileRadius = cornerRadius <= 20 ? visualProfile.tileCornerRadius : visualProfile.cardCornerRadius
        return min(cornerRadius * theme.cornerScale * CGFloat(profileRadius / 20), 32)
    }

    private var resolvedShadowRadius: CGFloat {
        CGFloat(visualProfile.shadowRadius) * 0.72
    }

    private var needsOpaqueSurface: Bool {
        reduceTransparency || contrast == .increased
    }

    private var tintOpacity: Double {
        guard !needsOpaqueSurface, !(pureBlackDarkTheme && colorScheme == .dark) else { return 0 }
        return min(max(surfaceIntensity, 0), 100) / 100 * theme.overlayOpacity
    }

    /// Specular rim: a bright leading edge that cools into the theme tint on the far corner.
    private var rimGradient: LinearGradient {
        LinearGradient(
            stops: [
                Gradient.Stop(color: .white.opacity(rimOpacity(dark: 0.28, light: 0.58)), location: 0),
                Gradient.Stop(color: tint.opacity(rimOpacity(dark: 0.16, light: 0.24)), location: 0.4),
                Gradient.Stop(color: .white.opacity(rimOpacity(dark: 0.05, light: 0.16)), location: 0.62),
                Gradient.Stop(color: tint.opacity(rimOpacity(dark: 0.22, light: 0.30)), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// A faint hairline just inside the rim that gives the glass its bevelled depth.
    private var innerLipGradient: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(rimOpacity(dark: 0.08, light: 0.16)), .clear, tint.opacity(0.04)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Light surfaces need stronger highlights to stay visible, and Increase Contrast boosts both.
    private func rimOpacity(dark: Double, light: Double) -> Double {
        let base = colorScheme == .dark ? dark : light
        let profileFactor = visualProfile.subtleEdgeOpacity / 0.17
        return min(base * profileFactor * (contrast == .increased ? 1.4 : 1), 1)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)
        content
            .background { surfaceFill(in: shape) }
            .overlay {
                shape.fill(
                    LinearGradient(
                        colors: [tint.opacity(tintOpacity), .clear, tint.opacity(tintOpacity * 0.72)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .allowsHitTesting(false)
            }
            .overlay { glassRim(in: shape) }
            .shadow(color: shadowColor, radius: resolvedShadowRadius, x: 0, y: resolvedShadowRadius * 0.42)
    }

    @ViewBuilder
    private func surfaceFill(in shape: RoundedRectangle) -> some View {
        if let token = AppearanceSurfaceToken.primarySurface(
            pureBlack: pureBlackDarkTheme,
            darkMode: colorScheme == .dark,
            reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased
        ) {
            shape.fill(Color(red: token.red, green: token.green, blue: token.blue))
        } else if reduceTransparency {
            shape.fill(Color(uiColor: colorScheme == .dark ? .secondarySystemBackground : .secondarySystemGroupedBackground))
        } else {
            themedSurfaceFill(in: shape)
        }
    }

    @ViewBuilder
    private func themedSurfaceFill(in shape: RoundedRectangle) -> some View {
        switch theme {
        case .crystalLiquidGlass:
            switch visualProfile.surfaceStyle {
            case .liquidGlass:
                if #available(iOS 26.0, *) {
                    shape.fill(.clear).crystalGlass(in: shape)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            case .editorialSoft:
                shape.fill(.regularMaterial)
            case .tactileMinimal:
                shape.fill(Color(uiColor: colorScheme == .dark ? .secondarySystemBackground : .secondarySystemGroupedBackground))
            }
        case .oledMatrixGrid:
            shape.fill(colorScheme == .dark ? Color.black.opacity(0.94) : Color(uiColor: .secondarySystemGroupedBackground))
        case .appStoreFrost:
            shape.fill(.thickMaterial)
        case .obsidianDepth:
            let fill = colorScheme == .dark
                ? Color(red: 0.09, green: 0.10, blue: 0.13)
                : Color(uiColor: .secondarySystemGroupedBackground)
            shape.fill(fill.opacity(colorScheme == .dark ? 0.92 : 1))
                .background(shape.fill(.ultraThinMaterial))
        case .royalVelvet:
            let fill = colorScheme == .dark
                ? Color(red: 0.18, green: 0.09, blue: 0.25)
                : Color(uiColor: .secondarySystemGroupedBackground)
            shape.fill(.thinMaterial)
                .background(shape.fill(fill.opacity(colorScheme == .dark ? 0.80 : 1)))
        case .midnight:
            let fill = colorScheme == .dark
                ? Color(red: 0.10, green: 0.12, blue: 0.23)
                : Color(uiColor: .secondarySystemGroupedBackground)
            shape.fill(.thinMaterial)
                .background(shape.fill(fill.opacity(colorScheme == .dark ? 0.78 : 1)))
        }
    }

    private var shadowColor: Color {
        (theme == .appStoreFrost ? Color.black : tint).opacity(theme.shadowOpacity * 0.55)
    }

    /// Drawn inside bounds, so theme-specific borders never change layout.
    private func glassRim(in shape: RoundedRectangle) -> some View {
        let border: Color = switch theme {
        case .crystalLiquidGlass: tint.opacity(0.16)
        case .oledMatrixGrid: tint.opacity(visualProfile.subtleEdgeOpacity * 0.65)
        case .appStoreFrost: Color.primary.opacity(visualProfile.subtleEdgeOpacity * 0.4)
        case .obsidianDepth: Color.white.opacity(visualProfile.subtleEdgeOpacity * 0.65)
        case .royalVelvet: Color.purple.opacity(visualProfile.subtleEdgeOpacity * 0.7)
        case .midnight: Color.blue.opacity(visualProfile.subtleEdgeOpacity * 0.7)
        }
        return ZStack {
            if needsOpaqueSurface {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.90 : 0.65), lineWidth: 1.5)
            } else if theme == .crystalLiquidGlass {
                shape.strokeBorder(rimGradient, lineWidth: Self.rimWidth)
            } else {
                shape.strokeBorder(border, lineWidth: Self.rimWidth)
            }
            if !needsOpaqueSurface {
                RoundedRectangle(cornerRadius: max(resolvedCornerRadius - Self.rimWidth, 0), style: .continuous)
                    .strokeBorder(innerLipGradient, lineWidth: theme == .crystalLiquidGlass ? 0.5 : 0.25)
                    .padding(Self.rimWidth)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Low-contrast accent bloom placed behind prominent scroll headers.
struct ThemeAmbientGlow: View {
    var tint: Color = AppTheme.accent
    @Environment(\.appReduceMotionEnabled) private var appReduceMotion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var isShifted = false

    private var reduceMotion: Bool { appReduceMotion || systemReduceMotion }

    @ViewBuilder
    private var bloom: some View {
        if #available(iOS 18.0, *) {
            Circle().fill(
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        SIMD2<Float>(0, 0), SIMD2<Float>(0.5, 0), SIMD2<Float>(1, 0),
                        SIMD2<Float>(0, 0.5), SIMD2<Float>(0.5, 0.5), SIMD2<Float>(1, 0.5),
                        SIMD2<Float>(0, 1), SIMD2<Float>(0.5, 1), SIMD2<Float>(1, 1)
                    ],
                    colors: [
                        .clear, tint.opacity(0.10), .clear,
                        tint.opacity(0.08), tint.opacity(0.28), tint.opacity(0.08),
                        .clear, tint.opacity(0.10), .clear
                    ]
                )
            )
        } else {
            Circle().fill(
                RadialGradient(
                    colors: [tint.opacity(0.25), tint.opacity(0.08), .clear],
                    center: .center,
                    startRadius: 4,
                    endRadius: 84
                )
            )
        }
    }

    var body: some View {
        bloom
            .overlay {
                Circle().fill(.clear).crystalGlass(in: Circle()).opacity(0.24)
            }
            .blur(radius: 20)
            .offset(x: isShifted && !reduceMotion ? 9 : -7, y: isShifted && !reduceMotion ? 4 : -3)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 6).repeatForever(autoreverses: true),
                value: isShifted
            )
            .onAppear { isShifted = !reduceMotion }
            .onChange(of: reduceMotion) { _, enabled in isShifted = !enabled }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

private struct AdaptiveCrystalGlass<GlassShape: Shape>: ViewModifier {
    let shape: GlassShape

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppTheme.pureBlackDarkThemeStorageKey) private var pureBlackDarkTheme = false

    private var useSolidSurface: Bool {
        reduceTransparency || contrast == .increased || (pureBlackDarkTheme && colorScheme == .dark)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if useSolidSurface {
            content.background(solidSurface, in: shape)
        } else {
            fallbackOrNativeGlass(content)
        }
    }

    private var solidSurface: Color {
        if pureBlackDarkTheme && colorScheme == .dark { return .black }
        return Color(uiColor: colorScheme == .dark ? .secondarySystemBackground : .secondarySystemGroupedBackground)
    }

    @ViewBuilder
    private func fallbackOrNativeGlass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape.stroke(
                    LinearGradient(
                        colors: [.white.opacity(colorScheme == .dark ? 0.22 : 0.48), .white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Uses interactive iOS 26 glass, or a subtle material-and-specular fallback on iOS 17–25.
    func crystalGlass<GlassShape: Shape>(in shape: GlassShape) -> some View {
        modifier(AdaptiveCrystalGlass(shape: shape))
    }

    /// Adds a shared identity to a native glass effect when the installed SDK provides it.
    @ViewBuilder
    func crystalGlassID(_ id: String, in namespace: Namespace.ID) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Applies a lightweight, adaptive crystal surface without changing the view's layout.
    func crystalSurface(cornerRadius: CGFloat = 18, tint: Color = AppTheme.accent) -> some View {
        modifier(CrystalSurface(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Uses the native scroll-edge fade on iOS 26 and later without affecting older OS versions.
struct AppScrollEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}
