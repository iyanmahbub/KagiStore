//
//  AppleIDSignInStepper.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Compact progress rail for account setup, verification, and team confirmation.
struct AppleIDSignInStepper: View {
    let currentStep: Int

    private let titles = ["Account", "Verification", "Team"]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let step = index + 1
                VStack(spacing: 5) {
                    Text(step < currentStep ? "✓" : "\(step)")
                        .font(.caption.weight(.bold))
                        .frame(width: 26, height: 26)
                        .background(
                            Theme.accent.opacity(step <= currentStep ? 0.17 : 0.07),
                            in: Circle())
                    Text(title)
                        .font(.caption2.weight(step == currentStep ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(step <= currentStep ? Theme.accent : Color.secondary)
                .frame(maxWidth: .infinity)
                if index < titles.count - 1 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.22))
                        .frame(height: 1)
                        .frame(maxWidth: 24)
                        .padding(.bottom, 18)
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(currentStep) of 3: \(titles[currentStep - 1])")
    }
}
