// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

/// Brief cold-launch reveal that yields immediately when Reduce Motion is enabled.
struct LaunchTransitionView: View {
    let onComplete: () -> Void

    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isRevealed = false
    @State private var shimmerOffset: CGFloat = -150

    var body: some View {
        ZStack {
            Rectangle()
                .fill(reduceTransparency ? Color(uiColor: .systemBackground) : Color.clear)
                .background {
                    if reduceTransparency {
                        Color(uiColor: .systemBackground)
                    } else {
                        Rectangle().fill(.ultraThinMaterial)
                    }
                }
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image("LaunchMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 92, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay {
                        GeometryReader { geometry in
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.72), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: geometry.size.width * 0.55)
                            .rotationEffect(.degrees(18))
                            .offset(x: shimmerOffset)
                        }
                        .mask {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(.clear)
                            .crystalGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .scaleEffect(isRevealed ? 1 : 0.84)
                    .opacity(isRevealed ? 1 : 0.72)
                    .shadow(color: AppTheme.accent.opacity(0.3), radius: isRevealed ? 22 : 4, y: 8)

                Text("KagiStore")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .opacity(isRevealed ? 1 : 0.65)
            }
            .padding(28)
            .background {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(.clear)
                    .crystalGlass(in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }
            .scaleEffect(isRevealed ? 1 : 0.94)
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else {
                onComplete()
                return
            }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                isRevealed = true
            }
            withAnimation(.easeInOut(duration: 0.45)) {
                shimmerOffset = 150
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            onComplete()
        }
    }
}
