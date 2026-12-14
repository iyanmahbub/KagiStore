// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

extension AppleIDSignInSheet {
    @ViewBuilder
    var udidProfileAction: some View {
        Button("Prepare local CA trust profile") {
            exportUDIDEnrollmentRootProfile()
        }
        .font(.caption)
        if let exportedUDIDRootProfileURL {
            ShareLink(item: exportedUDIDRootProfileURL) {
                Label("Step 1 · Share KagiStore local CA profile", systemImage: "lock.shield")
                    .font(.caption)
            }
        }
        Toggle(
            "I enabled Full Trust in Settings → General → About → Certificate Trust Settings",
            isOn: $udidEnrollmentLocalRootTrusted
        )
        .font(.caption)
        .tint(AppTheme.accent)
        Text("Step 1: install KagiStore’s local root CA profile, then enable Full Trust in Settings → General → About → Certificate Trust Settings. Step 2: install the UDID enrollment profile below. This local HTTPS option requires that trust setup on this device.")
            .font(.caption)
            .foregroundStyle(.secondary)
        if isValidDeviceUDID {
            Button {
                Task { await startUDIDEnrollment() }
            } label: {
                Label("Change / Re-detect", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .disabled(isStartingUDIDEnrollment || !udidEnrollmentLocalRootTrusted)
            .accessibilityHint("After trusting the KagiStore local root CA, request this device's UDID using Apple's local profile service.")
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
            .disabled(isStartingUDIDEnrollment || !udidEnrollmentLocalRootTrusted)
            Text("Step 2: Tap Allow → Open Settings → Profile Downloaded → Install. KagiStore will reopen automatically.")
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
