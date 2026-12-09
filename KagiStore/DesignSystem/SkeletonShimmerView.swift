// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Reusable placeholder shimmer that becomes a static crystal tint when Reduce Motion is enabled.
struct SkeletonShimmerView: View {
    var cornerRadius: CGFloat = 12
    var tint: Color = AppTheme.accent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAnimating = false

    var body: some View {
        GeometryReader { geometry in
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.opacity(0.12))
                .overlay {
                    if !reduceMotion {
                        LinearGradient(
                            colors: [.clear, tint.opacity(0.3), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(24, geometry.size.width * 0.65))
                        .offset(x: isAnimating ? geometry.size.width : -geometry.size.width)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .animation(
                    reduceMotion ? nil : .linear(duration: 1.15).repeatForever(autoreverses: false),
                    value: isAnimating
                )
        }
        .accessibilityHidden(true)
        .onAppear { isAnimating = !reduceMotion }
        .onChange(of: reduceMotion) { _, enabled in
            isAnimating = !enabled
        }
    }
}
