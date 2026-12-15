// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

/// A compact snapshot of signing health, remaining weekly App IDs, and the local responder.
struct HomeServiceStatusCard: View {
    let container: AppContainer
    let certificateStatus: String?
    let account: StoredAppleIDAccount?
    var embedded = false

    @State private var loopbackStatus: LoopbackTunnelServer.Status = .stopped

    private var ocspLabel: String {
        switch certificateStatus?.lowercased() {
        case "valid": "OCSP valid"
        case "revoked": "Revoked"
        case "checkfailed", "check_failed": "OCSP needs attention"
        default: "OCSP unknown"
        }
    }

    private var ocspColor: Color {
        switch certificateStatus?.lowercased() {
        case "valid": .green
        case "revoked", "checkfailed", "check_failed": .red
        default: .orange
        }
    }

    private var loopbackLabel: String {
        switch loopbackStatus {
        case .stopped: "Off"
        case .starting: "Starting"
        case .listening: "Active"
        case .portInUse: "Port busy"
        case .failed: "Unavailable"
        }
    }

    var body: some View {
        Group {
            if embedded {
                statusContent
            } else {
                statusContent.padding(13).crystalSurface(cornerRadius: 16, tint: AppTheme.accent).padding(.horizontal)
            }
        }
        .task { loopbackStatus = await container.loopbackTunnelServer.status() }
    }

    private var statusContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label(ocspLabel, systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ocspColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ocspColor.opacity(0.11), in: Capsule())
                Spacer(minLength: 0)
                Label("10.7.0.0/16 · \(loopbackLabel)", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(loopbackStatusColor)
                    .lineLimit(1)
            }
            if let account {
                HStack(spacing: 10) {
                    Label("Weekly App IDs", systemImage: "person.text.rectangle")
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                    Text("\(min(account.registeredAppIDCount, account.maxWeeklyAppIDs)) / \(account.maxWeeklyAppIDs)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                ProgressView(
                    value: Double(min(max(account.registeredAppIDCount, 0), max(account.maxWeeklyAppIDs, 1))),
                    total: Double(max(account.maxWeeklyAppIDs, 1))
                )
                .tint(AppTheme.accent)
                .accessibilityLabel("Weekly App ID quota")
                .accessibilityValue("\(account.registeredAppIDCount) of \(account.maxWeeklyAppIDs)")
            } else {
                Text("Add an Apple account to see weekly App ID usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var loopbackStatusColor: Color {
        if case .listening = loopbackStatus { return .green }
        if case .starting = loopbackStatus { return .orange }
        return .secondary
    }
}
