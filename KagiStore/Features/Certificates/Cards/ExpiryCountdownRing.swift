// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// Visual circular progress ring representing remaining certificate validity.
struct ExpiryCountdownRing: View {
    let expirationDate: Date?
    var size: CGFloat = 56

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedProgress = 0.0

    private var progress: Double {
        guard let expirationDate else { return 0.5 }
        let remaining = expirationDate.timeIntervalSinceNow
        if remaining <= 0 { return 0 }
        let yearSeconds: Double = 365 * 86_400
        return min(1.0, max(0.04, remaining / yearSeconds))
    }

    private var tintColor: Color {
        guard let expirationDate else { return .secondary }
        let days = expirationDate.timeIntervalSinceNow / 86_400
        if days <= 0 { return .red }
        if days <= 7 { return .orange }
        return .green
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tintColor.opacity(0.18), lineWidth: 5)
            Circle()
                .trim(from: 0, to: displayedProgress)
                .stroke(tintColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: progress > 0 ? "checkmark.seal.fill" : "xmark.seal.fill")
                .font(.system(size: size * 0.36))
                .foregroundStyle(tintColor)
        }
        .frame(width: size, height: size)
        .onAppear { updateProgress(to: progress) }
        .onChange(of: expirationDate) { _, _ in updateProgress(to: progress) }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled { displayedProgress = progress }
        }
    }

    private func updateProgress(to target: Double) {
        guard !reduceMotion else {
            displayedProgress = target
            return
        }
        withAnimation(.spring(response: 0.72, dampingFraction: 0.86)) {
            displayedProgress = target
        }
    }
}
