// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

/// Four shortcuts into the existing transfer, install, sandbox, route, and vault tools.
struct HomeToolboxGrid: View {
    let container: AppContainer

    @AppStorage("preferredTransportEngine") private var transport = "automatic"
    @AppStorage("transferBasicAuthEnabled") private var requiresPassword = false
    @AppStorage("transferBasicAuthUsername") private var transferUsername = ""
    @AppStorage("transferBasicAuthPassword") private var transferPassword = ""
    @State private var transferURL: URL?
    @State private var pairingCount = 0
    @State private var tunnelReachable = false
    @State private var isCheckingTunnel = false
    @State private var statusMessage: String?
    @State private var showingFiles = false
    @State private var showingBackup = false
    @State private var showingLoopback = false

    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Toolbox", systemImage: "square.grid.2x2.fill")
            LazyVGrid(columns: columns, spacing: 10) {
                transferTile
                transportTile
                sandboxTile
                backupTile
                loopbackTile
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal)
        .task {
            await reloadStatus()
            await checkTunnel()
        }
        .sheet(isPresented: $showingFiles) {
            NavigationStack {
                FilesView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingFiles = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingBackup) {
            NavigationStack {
                Form { VaultBackupSection(container: container) }
                    .navigationTitle("Encrypted Vault")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingBackup = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingLoopback) {
            NavigationStack {
                Form { LoopbackTunnelSettingsSection(container: container) }
                    .navigationTitle("Local Loopback Tunnel")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingLoopback = false }
                        }
                    }
            }
        }
    }

    private var transferTile: some View {
        ToolboxTile(title: "Wi-Fi / WebDAV", symbol: "wifi.router", tint: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                Text(transferURL?.absoluteString ?? "Server stopped")
                    .font(.caption2.monospaced())
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(transferURL == nil ? "Start" : "Stop") {
                        Task { await toggleTransfer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Open") { showingFiles = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private var transportTile: some View {
        ToolboxTile(title: "Install Transport", symbol: "cable.connector", tint: .blue) {
            Menu {
                Button("Local HTTPS / Manifest") { transport = "localServer" }
                Button("Pairing / AFC Tunnel") { transport = "pairingTunnel" }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(transport == "pairingTunnel" ? "Pairing / AFC Tunnel" : "Local HTTPS / Manifest")
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(tunnelReachable ? Color.green : Color.gray)
                            .frame(width: 7, height: 7)
                        Text(tunnelReachable ? "10.7.0.1:62078 reachable" : "10.7.0.1:62078 unavailable")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await checkTunnel() }
                        } label: {
                            if isCheckingTunnel {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Check device tunnel")
                    }
                    Text(pairingCount == 0 ? "No pairing records saved" : "\(pairingCount) pairing file(s) saved")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }

    private var sandboxTile: some View {
        ToolboxTile(title: "Profiles & GPX", symbol: "square.stack.3d.up", tint: .purple) {
            VStack(alignment: .leading, spacing: 8) {
                NavigationLink {
                    VirtualContainerListView(container: container)
                } label: {
                    Label("Sandbox Profiles", systemImage: "shippingbox")
                        .font(.caption.weight(.medium))
                }
                NavigationLink {
                    GPXLocationSimulatorView(container: container)
                } label: {
                    Label("Preview GPX Route", systemImage: "map")
                        .font(.caption.weight(.medium))
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var backupTile: some View {
        ToolboxTile(title: "Encrypted .kgbackup", symbol: "lock.doc.fill", tint: .green) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Portable, passphrase-protected vault backup")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button("Create or Restore") { showingBackup = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    private var loopbackTile: some View {
        ToolboxTile(title: "Local Loopback Tunnel", symbol: "point.3.connected.trianglepath.dotted", tint: .teal) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tunnel profiles for 10.7.0.1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button("Open tunnel tools") { showingLoopback = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    @MainActor
    private func reloadStatus() async {
        transferURL = await container.transferHubServer.currentAddress()?.url
        pairingCount = (try? await container.pairingFileStore.records().count) ?? 0
    }

    @MainActor
    private func checkTunnel() async {
        guard !isCheckingTunnel else { return }
        isCheckingTunnel = true
        defer { isCheckingTunnel = false }
        tunnelReachable = await TunnelHeartbeatChecker().isAvailable()
    }

    @MainActor
    private func toggleTransfer() async {
        do {
            if transferURL != nil {
                await container.transferHubServer.stop()
                transferURL = nil
                statusMessage = "Transfer server stopped."
                return
            }
            guard !requiresPassword else {
                showingFiles = true
                statusMessage = "Open transfer settings to provide the required credentials."
                return
            }
            try await container.transferHubServer.setDestination(.library)
            transferURL = try await container.transferHubServer.start()
            statusMessage = "Transfer server is available on the local network."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

private struct ToolboxTile<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            content
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .crystalSurface(cornerRadius: 18, tint: tint)
    }
}
