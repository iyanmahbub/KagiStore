// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

struct SettingsTweakWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?

    private var jitScriptsDirectory: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? container.documentsDirectory)
            .appendingPathComponent("KagiStore/JITScripts", isDirectory: true)
    }

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.tweaks") {
                SettingsWorkflowRow("Tweak Vault & Injection Path", detail: "Manage .deb, .dylib, .framework, .bundle, and .appex files", symbol: "puzzlepiece.extension.fill", tint: .purple) {
                    SettingsAdvancedSettingsView(page: .tweaks, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowInfoRow(title: "JIT Scripts Directory", value: jitScriptsDirectory.lastPathComponent, symbol: "curlybraces", tint: .blue)
                SettingsRowSeparator()
                SettingsWorkflowRow("Guest Container Profiles", detail: "Manage isolated profiles and app data", symbol: "shippingbox", tint: .teal) {
                    VirtualContainerListView(container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.tweaks"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("TWEAKS, JIT & CONTAINERS") }
        .id("settings.tweaks")
    }
}

struct SettingsSourcesWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("wifiOnlyDownloads") private var wifiOnlyDownloads = false
    @AppStorage(ClipboardWatcher.enabledKey) private var clipboardPrompt = false

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.sources") {
                SettingsWorkflowToggleRow(title: "Wi-Fi Only Downloads", detail: "Pause new downloads on cellular data", symbol: "wifi", tint: .blue, isOn: $wifiOnlyDownloads)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Detect Copied Links", detail: "Off by default; only supported links can trigger a prompt", symbol: "doc.on.clipboard", tint: .orange, isOn: $clipboardPrompt)
                    .onChange(of: clipboardPrompt) { _, enabled in
                        container.clipboardWatcher.setEnabled(enabled)
                    }
                SettingsOSSettingsLinkRow(title: "Open Settings", detail: "Manage this app in iOS Settings", symbol: "gearshape")
                SettingsWorkflowPastePermissionRow()
                SettingsRowSeparator()
                SettingsWorkflowRow("Discover Row Order", detail: "Reorder and hide Discover sources", symbol: "list.number", tint: .purple) {
                    SourcesRootView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Advanced Catalog & Ingest", detail: "Source refresh, cache, searches, and handoff policy", symbol: "slider.horizontal.3", tint: .indigo) {
                    SettingsAdvancedSettingsView(page: .catalog, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.sources"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("SOURCES & DOWNLOADS") }
        .id("settings.sources")
    }
}

struct SettingsPairingWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("loopbackTunnel.enabled") private var loopbackEnabled = false
    @AppStorage(SigningAutomationRules.Key.deleteAfterInstalling) private var deleteAfterInstalling = false
    @State private var loopbackStatus = "Stopped"
    @State private var isLoopbackWorking = false

    private var osRecommendedMode: String {
        let parts = UIDevice.current.systemVersion.split(separator: ".").prefix(2).compactMap { Int($0) }
        guard parts.count >= 2 else { return "Automatic" }
        let version = parts[0] * 100 + parts[1]
        if version >= 2700 { return "Self-Pair" }
        if version >= 2604 { return "Remote" }
        if version >= 1704 { return "Pairing File" }
        return "Unavailable on this OS"
    }

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.pairing") {
                SettingsWorkflowToggleRow(title: "Loopback Tunnel", detail: loopbackEnabled ? "Local DNS responder · enabled" : "Local DNS responder · stopped", symbol: "point.3.connected.trianglepath.dotted", tint: .teal, isOn: $loopbackEnabled)
                    .disabled(isLoopbackWorking)
                    .onChange(of: loopbackEnabled) { _, enabled in
                        isLoopbackWorking = true
                        Task {
                            defer { isLoopbackWorking = false }
                            do {
                                if enabled {
                                    try await container.loopbackTunnelServer.start()
                                    loopbackStatus = "Running"
                                } else {
                                    await container.loopbackTunnelServer.stop()
                                    loopbackStatus = "Stopped"
                                }
                            } catch {
                                loopbackEnabled = false
                                loopbackStatus = "Could not start: \(error.localizedDescription)"
                            }
                        }
                    }
                SettingsRowSeparator()
                SettingsWorkflowButtonRow(title: "Loopback Tunnel Status", detail: loopbackStatus, symbol: "point.3.connected.trianglepath.dotted", tint: .blue, isDisabled: !loopbackEnabled || isLoopbackWorking) {
                    Task {
                        isLoopbackWorking = true
                        defer { isLoopbackWorking = false }
                        do {
                            if loopbackStatus == "Running" {
                                await container.loopbackTunnelServer.stop()
                                loopbackEnabled = false
                                loopbackStatus = "Stopped"
                            } else {
                                try await container.loopbackTunnelServer.start()
                                loopbackStatus = "Running"
                            }
                        } catch {
                            loopbackStatus = "Could not start: \(error.localizedDescription)"
                        }
                    }
                }
                SettingsRowSeparator()
                SettingsWorkflowInfoRow(title: "OS-Recommended Pairing", value: osRecommendedMode, symbol: "point.3.connected.trianglepath.dotted", tint: .indigo)
                SettingsRowSeparator()
                SettingsWorkflowRow("Installation Route & Pairing", detail: "Choose supported local, remote, pairing, or container workflows", symbol: "arrow.down.app.fill", tint: .blue) {
                    SettingsAdvancedSettingsView(page: .pairing, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Delete After Installing", detail: "Remove the source archive only after successful handoff", symbol: "trash", tint: .red, isOn: $deleteAfterInstalling)
                SettingsRowSeparator()
                SettingsWorkflowRow("Advanced Pairing & Queue", detail: "Tunnel, queue safety, night window, and rollback", symbol: "slider.horizontal.3", tint: .indigo) {
                    SettingsAdvancedSettingsView(page: .pairing, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.pairing"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("PAIRING & INSTALL") }
        .id("settings.pairing")
        .task {
            if loopbackEnabled {
                switch await container.loopbackTunnelServer.status() {
                case .listening: loopbackStatus = "Running"
                case .starting: loopbackStatus = "Starting"
                case .stopped: loopbackStatus = "Stopped"
                case .portInUse, .failed: loopbackStatus = "Needs attention"
                }
            }
        }
    }
}

struct SettingsLocalTransferWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("transferBasicAuthEnabled") private var requireBasicAuth = false
    @State private var serverRunning = false
    @State private var statusMessage = "Checking transfer server…"
    @State private var isWorking = false

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.transfer") {
                SettingsWorkflowToggleRow(title: "Wi-Fi / WebDAV Server", detail: statusMessage, symbol: "wifi.router", tint: .blue, isOn: Binding(
                    get: { serverRunning },
                    set: { enabled in Task { await toggleServer(enabled) } }
                ))
                .disabled(isWorking)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Require Basic Auth", detail: "Protect LAN access with a username and password", symbol: "lock.fill", tint: .green, isOn: $requireBasicAuth)
                SettingsRowSeparator()
                SettingsWorkflowRow("Transfer Directory & Snapshots", detail: "Choose upload destination and manage app data snapshots", symbol: "folder.badge.gearshape", tint: .purple) {
                    FilesView(container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.transfer"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("LOCAL TRANSFER") } footer: {
            if !requireBasicAuth {
                Text("HTTP transfer traffic is not encrypted. Use only a trusted local network; nearby devices may be able to access files.")
                    .foregroundStyle(.orange)
            } else {
                Text("Credentials are applied by the Files transfer controls. Use a trusted local network even with Basic Auth enabled.")
            }
        }
        .id("settings.transfer")
        .task { await refreshServerState() }
        .onChange(of: requireBasicAuth) { _, enabled in
            if enabled && serverRunning {
                Task { await container.transferHubServer.stop(); serverRunning = false }
            }
        }
    }

    @MainActor private func refreshServerState() async {
        serverRunning = await container.transferHubServer.currentAddress() != nil
        statusMessage = serverRunning ? "Running on the local network" : "Stopped"
    }

    @MainActor private func toggleServer(_ enabled: Bool) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        if !enabled {
            await container.transferHubServer.stop()
            serverRunning = false
            statusMessage = "Stopped"
            return
        }
        if requireBasicAuth {
            statusMessage = "Open Transfer Directory & Snapshots to set credentials first"
            return
        }
        do {
            let url = try await container.transferHubServer.start()
            serverRunning = true
            statusMessage = "Running at \(url.host ?? "local address") · HTTP is unencrypted"
        } catch {
            serverRunning = false
            statusMessage = error.localizedDescription
        }
    }
}

struct SettingsToolsStudioWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.tools") {
                SettingsWorkflowRow("UDID Inspector", detail: "View or validate the connected device identifier", symbol: "iphone.gen3", tint: .blue) {
                    CertificatesView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Certificate Checker", detail: "Inspect certificate health and provisioning data", symbol: "checkmark.shield", tint: .green) {
                    CertificatesView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Repository Creator", detail: "Create and validate a repository feed", symbol: "shippingbox", tint: .orange) {
                    SettingsAdvancedSettingsView(page: .catalog, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Repository Decoder", detail: "Inspect a repository feed", symbol: "doc.text.magnifyingglass", tint: .teal) {
                    SourcesRootView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Badge Studio", detail: "Create visual badges and tiles", symbol: "seal", tint: .purple) {
                    StudioView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Signed Firmware Status", detail: "Open update and integrity tools", symbol: "checkmark.icloud", tint: .indigo) {
                    UpdatesView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Studio & Automation", detail: "Studio defaults, location simulation, keyboard, and shortcuts", symbol: "slider.horizontal.3", tint: .pink) {
                    SettingsAdvancedSettingsView(page: .studio, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.tools"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("TOOLS & STUDIO") }
        .id("settings.tools")
    }
}
