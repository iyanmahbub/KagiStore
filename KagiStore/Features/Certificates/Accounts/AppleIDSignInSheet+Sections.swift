// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

extension AppleIDSignInSheet {
    @ViewBuilder
    var udidProfileAction: some View {
        if isValidDeviceUDID {
            Button {
                Task { await startUDIDEnrollment() }
            } label: {
                Label("Change / Re-detect", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .disabled(isStartingUDIDEnrollment)
            .accessibilityHint("Request this device's UDID again using Apple's local profile service.")
        } else {
            Button {
                Task { await startUDIDEnrollment() }
            } label: {
                HStack {
                    Label("Detect UDID via Profile", systemImage: "iphone.radiowaves.left.and.right")
                    Spacer()
                    if isStartingUDIDEnrollment { ProgressView().controlSize(.small) }
                }
            }
            .disabled(isStartingUDIDEnrollment)
            Text("Tap Allow → Open Settings → Profile Downloaded → Install. KagiStore will reopen automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var certificateReplacementSection: some View {
        Section {
            Toggle(
                "Replace existing development certificate automatically",
                isOn: $replaceExistingCertificateAutomatically
            )
            .tint(AppTheme.accent)
            .disabled(isSigningIn)
        } footer: {
            Text("If Apple reports an existing development certificate without a local signing key, "
                 + "KagiStore can revoke it and request a fresh one. This may invalidate apps signed "
                 + "with the replaced certificate.")
        }
    }
}
