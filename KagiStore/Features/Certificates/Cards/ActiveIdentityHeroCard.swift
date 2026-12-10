// Copyright (c) KagiStore. All rights reserved.

import Signing
import Storage
import SwiftUI

/// Selected signing identity with expiry, revocation, and device-provisioning state.
struct ActiveIdentityHeroCard: View {
    let certificate: StoredCertificate
    let nickname: String
    let colorTag: String
    let deviceUDID: String
    let onEdit: () -> Void
    let onSetActive: () -> Void

    private var tint: Color {
        switch colorTag {
        case "red": .red
        case "orange": .orange
        case "green": .green
        case "purple": .purple
        case "teal": .teal
        default: .blue
        }
    }

    private var deviceIsProvisioned: Bool {
        if certificate.provisionsAllDevices { return true }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else { return false }
        return certificate.provisionedDevices.contains {
            UDIDMatcher.normalizeUDID($0) == normalized
        }
    }

    private var countdown: String {
        guard let expiry = certificate.expirationDate else { return "Expiry unavailable" }
        let interval = max(0, expiry.timeIntervalSinceNow)
        let days = Int(interval / 86_400)
        let hours = Int(interval.truncatingRemainder(dividingBy: 86_400) / 3_600)
        return "\(days)d \(hours)h remaining"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ExpiryCountdownRing(expirationDate: certificate.expirationDate, size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(nickname.isEmpty ? certificate.name : nickname)
                        .font(.headline)
                        .lineLimit(1)
                    Text(certificate.teamName ?? certificate.teamIdentifier ?? "Developer identity")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(countdown)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(tint)
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Edit Identity", systemImage: "pencil", action: onEdit)
                    Button("Set as Active", systemImage: "checkmark.seal", action: onSetActive)
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Identity actions")
            }
            HStack(spacing: 8) {
                OCSPBadgePill(status: certificate.revocationStatus)
                Label(
                    deviceIsProvisioned ? "Device Provisioned" : "UDID Missing",
                    systemImage: deviceIsProvisioned ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(deviceIsProvisioned ? .green : .orange)
                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .crystalSurface(cornerRadius: 20, tint: tint)
        .accessibilityElement(children: .contain)
    }
}
