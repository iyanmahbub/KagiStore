// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

/// Anisette, certificate, and network-privacy connectivity diagnostics.
struct ConnectivitySettingsSection: View {
    let container: AppContainer

    @State private var dnsState = DNSConfigManager().state()
    @State private var profileURL: URL?
    @AppStorage("dnsDohServerURL") private var serverURL = DNSConfigManager.defaultServerURL
    @AppStorage("dnsBootstrapAddresses")
    private var serverAddresses = DNSConfigManager.defaultServerAddresses.joined(separator: ", ")
    @AppStorage("dnsRouteAppleOCSPDomains") private var routesAppleOCSP = false
    @State private var isTestingConnection = false
    @State private var statusMessage: String?

    var body: some View {
        Section {
            LabeledContent("Anisette server", value: container.configuration.anisetteServerURL?.host ?? "Default")
            LabeledContent("Certificate host", value: container.configuration.sslCertificateBaseURL?.host ?? "Default")
            LabeledContent(
                "OCSP domains routed",
                value: "\(routesAppleOCSP ? DNSConfigManager.defaultPinnedHosts.count : 0)"
            )

            TextField("DoH URL", text: $serverURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = serverURL }
                    Button("Test Connection", systemImage: "network") {
                        Task { await testResolverConnection() }
                    }
                    Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) { resetDNSSettings() }
                }
            TextField("Bootstrap IPs", text: $serverAddresses)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = serverAddresses }
                    Button("Test Connection", systemImage: "network") {
                        Task { await testResolverConnection() }
                    }
                    Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) { resetDNSSettings() }
                }
            Toggle("Route Apple OCSP domains to this resolver", isOn: $routesAppleOCSP)
            Button {
                Task { await testResolverConnection() }
            } label: {
                if isTestingConnection {
                    Label("Testing Connection…", systemImage: "network")
                } else {
                    Label("Test Connection", systemImage: "network")
                }
            }
            .disabled(isTestingConnection)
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
        } header: { Text("Dynamic DNS & Network Privacy") }
        .id("connectivity.dns")
        .alert("Connectivity", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    @MainActor
    func testResolverConnection() async {
        guard let url = URL(string: serverURL),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            statusMessage = "Enter a valid HTTPS DoH URL before testing the connection."
            return
        }
        isTestingConnection = true
        defer { isTestingConnection = false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse {
                statusMessage = "Reached \(host) (HTTP \(httpResponse.statusCode)). "
                    + "DoH services may not support HEAD health checks."
            } else {
                statusMessage = "Reached \(host). The server responded to the connection check."
            }
        } catch {
            statusMessage = "Could not reach \(host): \(error.localizedDescription)"
        }
    }

    private func resetDNSSettings() {
        serverURL = DNSConfigManager.defaultServerURL
        serverAddresses = DNSConfigManager.defaultServerAddresses.joined(separator: ", ")
        routesAppleOCSP = false
        profileURL = nil
        statusMessage = "Dynamic DNS preferences reset to their defaults."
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
