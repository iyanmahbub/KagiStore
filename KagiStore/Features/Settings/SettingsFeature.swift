// Copyright (c) KagiStore. All rights reserved.

import CoreInfrastructure
import Foundation
import SwiftUI

/// Entry namespace for Settings and diagnostics.
public enum SettingsFeature {}

/// Preferences for appearance, navigation, background work, and local diagnostics.
struct SettingsFeatureView: View {
    let container: AppContainer

    @AppStorage("accentColor") private var accent = "blue"
    @AppStorage("appearanceStyle") private var appearance = "system"
    @AppStorage("autoRefreshEnabled") private var autoRefreshEnabled = true
    @AppStorage("ocspCheckFrequencyDays") private var ocspFrequencyDays = 1
    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    var body: some View {
        List {
            Section("Appearance") {
                Picker("Accent color", selection: $accent) {
                    Text("Blue").tag("blue")
                    Text("Purple").tag("purple")
                    Text("Green").tag("green")
                    Text("Orange").tag("orange")
                    Text("Red").tag("red")
                }
                Picker("Color scheme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
            }

            Section("Tab Bar") {
                ForEach(container.tabs.visibleTabs) { tab in
                    Label(tab.title, systemImage: tab.symbol)
                }
                .onMove { source, destination in
                    container.tabs.move(fromOffsets: source, toOffset: destination)
                }
                ForEach(AppTab.allCases.filter { !container.tabs.visibleTabs.contains($0) }) { tab in
                    Toggle(tab.title, isOn: Binding(
                        get: { container.tabs.visibleTabs.contains(tab) },
                        set: { container.tabs.setVisible(tab, $0) }
                    ))
                }
            } header: {
                HStack {
                    Text("Tab Bar")
                    Spacer()
                    EditButton()
                }
            } footer: {
                Text("Reorder visible tabs with Edit. Settings always remains available.")
            }

            Section("Background Refresh") {
                Toggle("Refresh eligible apps automatically", isOn: $autoRefreshEnabled)
                    .onChange(of: autoRefreshEnabled) { _, enabled in
                        container.autoRefreshScheduler.setEnabled(enabled)
                    }
                Text("KagiStore checks in the background when iOS permits it. Eligible apps are re-signed from local archives when valid signing credentials are available; profiles and revocation recovery still depend on the configured signing and device-service providers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Certificate Checks") {
                Picker("OCSP check frequency", selection: $ocspFrequencyDays) {
                    Text("Daily").tag(1)
                    Text("Every 3 days").tag(3)
                    Text("Weekly").tag(7)
                    Text("Every 2 weeks").tag(14)
                }
                Text("Revocation responses are checked against the certificate issuer and cached with the local certificate record.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Diagnostics") {
                Button("View Diagnostic Log") {
                    Task {
                        logEntries = await container.logger.snapshot()
                        showingLogs = true
                    }
                }
                Button("Export Redacted Log") {
                    Task { await exportLog() }
                }
                if let logExportURL {
                    ShareLink(item: logExportURL) {
                        Label("Share Diagnostic Export", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .toolbar { EditButton() }
        .sheet(isPresented: $showingLogs) {
            DiagnosticLogView(entries: $logEntries, logger: container.logger) {
                showingLogs = false
            }
        }
        .onChange(of: logEntries) { _, _ in
            removeLogExport()
        }
        .onDisappear {
            removeLogExport()
        }
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }

    private func exportLog() async {
        removeLogExport()
        let entries = await container.logger.snapshot()
        let text = entries.isEmpty ? "No diagnostic events are available.\n" : entries.joined(separator: "\n") + "\n"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Diagnostics-\(UUID().uuidString.prefix(8)).txt")
        do {
            try Data(text.utf8).write(to: destination, options: .atomic)
            logExportURL = destination
        } catch {
            await container.logger.record(.storageCleanupFailed)
        }
    }
}

private struct DiagnosticLogView: View {
    @Binding var entries: [String]
    let logger: KagiLogger
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    ContentUnavailableView("No diagnostics", systemImage: "text.alignleft", description: Text("Lifecycle events will appear here without credentials or file paths."))
                } else {
                    ForEach(entries.indices, id: \.self) { index in
                        Text(entries[index])
                            .font(.system(.footnote, design: .monospaced))
                    }
                }
            }
            .navigationTitle("Diagnostic Log")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: dismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        Task {
                            await logger.clear()
                            entries = []
                        }
                    }
                    .disabled(entries.isEmpty)
                }
            }
        }
    }
}
