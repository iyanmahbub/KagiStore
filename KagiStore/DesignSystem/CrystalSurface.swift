// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// A theme-tinted translucent surface with native iOS 26 glass and a crystal-material fallback.
struct CrystalSurface: ViewModifier {
    var cornerRadius: CGFloat = 18
    var tint: Color = AppTheme.accent
    @AppStorage("glassSurfaceIntensity") private var surfaceIntensity = 55.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// One point stays pixel-aligned on 2x and 3x displays, which keeps the glass rim crisp.
    private static let rimWidth: CGFloat = 1

    private var tintOpacity: Double {
        min(max(surfaceIntensity, 0), 100) / 100 * 0.2
    }

    /// Specular rim: a bright leading edge that cools into the theme tint on the far corner.
    private var rimGradient: LinearGradient {
        LinearGradient(
            stops: [
                Gradient.Stop(color: .white.opacity(rimOpacity(dark: 0.58, light: 0.90)), location: 0),
                Gradient.Stop(color: tint.opacity(rimOpacity(dark: 0.30, light: 0.34)), location: 0.4),
                Gradient.Stop(color: .white.opacity(rimOpacity(dark: 0.10, light: 0.34)), location: 0.62),
                Gradient.Stop(color: tint.opacity(rimOpacity(dark: 0.46, light: 0.46)), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// A faint hairline just inside the rim that gives the glass its bevelled depth.
    private var innerLipGradient: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(rimOpacity(dark: 0.16, light: 0.30)), .clear, tint.opacity(0.08)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Light surfaces need stronger highlights to stay visible, and Increase Contrast boosts both.
    private func rimOpacity(dark: Double, light: Double) -> Double {
        let base = colorScheme == .dark ? dark : light
        return min(base * (contrast == .increased ? 1.4 : 1), 1)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if #available(iOS 26.0, *) {
                    shape.fill(.clear).crystalGlass(in: shape)
                } else {
                    shape.fill(.regularMaterial)
                }
            }
            .overlay {
                shape.fill(
                    LinearGradient(
                        colors: [tint.opacity(tintOpacity), .clear, tint.opacity(tintOpacity * 0.36)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .allowsHitTesting(false)
            }
            .overlay {
                glassRim(in: shape)
            }
    }

    /// Drawn inside the shape's bounds, so the border never changes the surface's layout.
    private func glassRim(in shape: RoundedRectangle) -> some View {
        ZStack {
            shape.strokeBorder(rimGradient, lineWidth: Self.rimWidth)
            RoundedRectangle(cornerRadius: max(cornerRadius - Self.rimWidth, 0), style: .continuous)
                .strokeBorder(innerLipGradient, lineWidth: 0.5)
                .padding(Self.rimWidth)
        }
        .allowsHitTesting(false)
    }
}

/// Low-contrast accent bloom placed behind prominent scroll headers.
struct ThemeAmbientGlow: View {
    var tint: Color = AppTheme.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShifted = false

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
                if #available(iOS 26.0, *) {
                    Circle().fill(.clear).crystalGlass(in: Circle()).opacity(0.24)
                } else {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(tint.opacity(0.08)))
                        .opacity(0.32)
                }
            }
            .blur(radius: 20)
            .offset(x: isShifted && !reduceMotion ? 9 : -7, y: isShifted && !reduceMotion ? 4 : -3)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 6).repeatForever(autoreverses: true),
                value: isShifted
            )
            .onAppear { isShifted = true }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Applies an iOS 26 glass effect when the installed SDK provides it, otherwise a material surface.
    @ViewBuilder
    func crystalGlass<GlassShape: Shape>(in shape: GlassShape) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
        }
        #else
        self.background(.regularMaterial, in: shape)
        #endif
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
