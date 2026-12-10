// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct CertificateRowView: View {
    let certificate: StoredCertificate
    let deviceUDID: String
    var nickname: String? = nil
    var groupName: String? = nil

    private var daysRemaining: Int? {
        guard let expiry = certificate.expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: .now, to: expiry).day
    }

    private var udidMatched: Bool? {
        if certificate.provisionsAllDevices { return true }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else { return nil }
        return certificate.provisionedDevices.contains { UDIDMatcher.normalizeUDID($0) == normalized }
    }

    var body: some View {
        HStack(spacing: 14) {
            ExpiryCountdownRing(expirationDate: certificate.expirationDate, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(nickname?.isEmpty == false ? nickname ?? certificate.name : certificate.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(certificate.teamName ?? certificate.teamIdentifier ?? "Developer Team")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let groupName, !groupName.isEmpty {
                    Label(groupName, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    OCSPBadgePill(status: certificate.revocationStatus)
                    if let udidMatched {
                        Label(
                            udidMatched ? "UDID Included" : "UDID Missing",
                            systemImage: udidMatched ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(udidMatched ? .green : .orange)
                    }
                }
            }
            Spacer()
            if let daysRemaining {
                Text(daysRemaining >= 0 ? "\(daysRemaining)d" : "Expired")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(daysRemaining > 7 ? Color.secondary : Color.red)
            }
        }
        .padding(.vertical, 4)
    }
}
