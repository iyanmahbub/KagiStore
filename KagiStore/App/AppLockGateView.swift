// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

/// Full-window gate shown until device-owner authentication succeeds.
struct AppLockGateView: View {
    let isAuthenticating: Bool
    let message: String?
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                Text("KagiStore is Locked")
                    .font(.title2.bold())
                Text(message ?? "Authenticate with Face ID, Touch ID, or your device passcode to continue.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(action: onUnlock) {
                    if isAuthenticating {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Unlock", systemImage: "faceid")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(isAuthenticating)
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(24)
        }
        .accessibilityAddTraits(.isModal)
    }
}
