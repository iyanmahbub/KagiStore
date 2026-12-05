// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Storage
import SwiftUI

/// Anisette, certificate, and network-privacy connectivity diagnostics.
struct ConnectivitySettingsSection: View {
    let container: AppContainer

    @State private var dnsState = DNSConfigManager().state()
    @State private var profileURL: URL?
    @State private var statusMessage: String?

    var body: some View {
        Section("Network Privacy") {
            LabeledContent("Anisette server", value: container.configuration.anisetteServerURL?.host ?? "Default")
            LabeledContent("Certificate host", value: container.configuration.sslCertificateBaseURL?.host ?? "Default")
            LabeledContent("Pinned hosts", value: "\(dnsState.pinnedHostCount)")

            if let profileURL {
                ShareLink(item: profileURL) {
                    Label("Share network-privacy profile", systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    exportDNSProfile()
                } label: {
                    Label("Export network-privacy profile", systemImage: "network.badge.shield.half.filled")
                }
            }

            if dnsState.isInstalled {
                Label("Pinned-host profile installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.footnote)
            }
            Text("""
    The generated .mobileconfig pins Apple certificate and GrandSlam hosts to their
    documented addresses. Installing it is optional; review it in Settings › General ›
    VPN & Device Management first.
    """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .alert("Connectivity", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func exportDNSProfile() {
        do {
            let manager = DNSConfigManager()
            profileURL = try manager.exportProfile()
            dnsState = manager.state()
            statusMessage = "Exported \(dnsState.pinnedHostCount) pinned hosts."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
