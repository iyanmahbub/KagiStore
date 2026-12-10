// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// A theme-tinted translucent surface with native iOS 26 glass and a crystal-material fallback.
struct CrystalSurface: ViewModifier {
    var cornerRadius: CGFloat = 18
    var tint: Color = AppTheme.accent
    @AppStorage("glassSurfaceIntensity") private var surfaceIntensity = 55.0

    private var tintOpacity: Double {
        min(max(surfaceIntensity, 0), 100) / 100 * 0.2
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if #available(iOS 26.0, *) {
                    shape.fill(.clear).glassEffect(.regular, in: shape)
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
                shape.strokeBorder(tint.opacity(0.15), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Applies a lightweight, adaptive crystal surface without changing the view's layout.
    func crystalSurface(cornerRadius: CGFloat = 18, tint: Color = AppTheme.accent) -> some View {
        modifier(CrystalSurface(cornerRadius: cornerRadius, tint: tint))
    }
}
