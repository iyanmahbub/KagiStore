// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Anisette, certificate, and network-privacy connectivity diagnostics.
struct ConnectivitySettingsSection: View {
    let container: AppContainer

    @State private var dnsState = DNSConfigManager().state()
    @State private var profileURL: URL?
    @State private var serverURL = DNSConfigManager.defaultServerURL
    @State private var serverAddresses = DNSConfigManager.defaultServerAddresses.joined(separator: ", ")
    @State private var routesAppleOCSP = false
    @State private var statusMessage: String?

    var body: some View {
        Section("Network Privacy") {
            LabeledContent("Anisette server", value: container.configuration.anisetteServerURL?.host ?? "Default")
            LabeledContent("Certificate host", value: container.configuration.sslCertificateBaseURL?.host ?? "Default")
            LabeledContent(
                "OCSP domains routed",
                value: "\(routesAppleOCSP ? DNSConfigManager.defaultPinnedHosts.count : 0)"
            )

            TextField("DoH resolver URL", text: $serverURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Resolver bootstrap IPs", text: $serverAddresses)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("Route Apple OCSP domains to this resolver", isOn: $routesAppleOCSP)
            Text(
                "Routing does not install a blocklist. When enabled, choose a DoH resolver "
                    + "whose own policy denies the listed Apple OCSP and CRL names."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)

            if let profileURL {
                ShareLink(item: profileURL) {
                    Label("Share DNS privacy profile", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                exportDNSProfile()
            } label: {
                Label("Export removable DoH profile", systemImage: "network.badge.shield.half.filled")
            }

            if dnsState.isInstalled {
                Label("DNS profile marked installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.footnote)
            }
            Text(
                "The generated .mobileconfig can be removed in Settings › General › VPN & Device Management. "
                    + "Install it only after reviewing the resolver and matching domains."
            )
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
            let addresses = serverAddresses
                .split(whereSeparator: { $0 == "," || $0.isWhitespace })
                .map(String.init)
            let manager = DNSConfigManager(
                serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
                serverAddresses: addresses,
                routesAppleOCSPDomains: routesAppleOCSP
            )
            profileURL = try manager.exportProfile(to: FileManager.default.temporaryDirectory)
            dnsState = manager.state()
            statusMessage = routesAppleOCSP
                ? "Exported a removable DoH profile. The selected resolver must enforce the OCSP block policy."
                : "Exported a removable DoH profile using the selected resolver."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
