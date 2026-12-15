// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import SwiftUI

struct LoopbackTunnelSettingsSection: View {
    let container: AppContainer

    @AppStorage("loopbackTunnel.enabled") private var isEnabled = false
    @State private var standardProfileURL: URL?
    @State private var yamlProfileURL: URL?
    @State private var statusMessage = "Responder stopped."

    private var exportName: String { container.configuration.displayName }

    var body: some View {
        Section {
            Toggle("Run local loopback responder", isOn: Binding(
                get: { isEnabled },
                set: { enabled in Task { await setEnabled(enabled) } }
            ))
            .tint(AppTheme.accent)

            Label(statusMessage, systemImage: isEnabled ? "dot.radiowaves.left.and.right" : "pause.circle")
                .font(.footnote)
                .foregroundStyle(statusMessage.localizedCaseInsensitiveContains("in use") ? Color.orange : Color.secondary)

            Button {
                Task { await exportStandardProfile() }
            } label: {
                Label("Generate \(exportName)-Loopback.conf", systemImage: "square.and.arrow.up")
            }
            if let standardProfileURL {
                ShareLink(item: standardProfileURL) {
                    Label("Share standard profile", systemImage: "paperplane")
                }
            }

            Button {
                exportYAMLProfile()
            } label: {
                Label("Generate \(exportName)-Loopback.yaml", systemImage: "square.and.arrow.up")
            }
            if let yamlProfileURL {
                ShareLink(item: yamlProfileURL) {
                    Label("Share YAML profile", systemImage: "paperplane")
                }
            }
        } header: {
            Text("Local Loopback Tunnel")
        } footer: {
            Text("The responder returns authenticated IPv4 packets addressed to 10.7.1.1 and binds only to 127.0.0.1:51820. Keep \(exportName) in the foreground while using the tunnel; iOS may suspend it in the background. If another process owns UDP port 51820, stop that responder before starting this one.")
        }
        .task { await refreshStatus() }
    }

    @MainActor
    private func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        if enabled {
            await startResponder()
        } else {
            await container.loopbackTunnelServer.stop()
            statusMessage = "Responder stopped."
        }
    }

    @MainActor
    private func startResponder() async {
        do {
            try await container.loopbackTunnelServer.start()
            statusMessage = (await container.loopbackTunnelServer.status()).message
        } catch {
            isEnabled = false
            statusMessage = (await container.loopbackTunnelServer.status()).message
            if statusMessage == "Responder stopped." { statusMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func refreshStatus() async {
        var status = await container.loopbackTunnelServer.status()
        for _ in 0..<20 where status == .starting {
            try? await Task.sleep(for: .milliseconds(100))
            status = await container.loopbackTunnelServer.status()
        }
        statusMessage = status.message
    }

    @MainActor
    private func exportStandardProfile() async {
        do {
            let identity = try await container.loopbackTunnelServer.profile()
            standardProfileURL = try identity.exportStandardConfiguration(brandName: exportName)
            statusMessage = "\(standardProfileURL?.lastPathComponent ?? "Profile") is ready to share."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func exportYAMLProfile() {
        do {
            yamlProfileURL = try LoopbackYAMLProfile.export(brandName: exportName)
            statusMessage = "\(yamlProfileURL?.lastPathComponent ?? "Profile") is ready to share."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
