// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import SwiftUI

/// Entry namespace for the Settings domain.
public enum SettingsFeature {
    /// Destination for the in-app about screen.
    public static let supportURL = URL(string: "https://github.com/iyanmahbub/KagiStore")!
}

/// Preferences for appearance, navigation, automation, backups, and diagnostics.
struct SettingsFeatureView: View {
    let container: AppContainer

    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false
    @State private var showingDebug = false

    var body: some View {
        List {
            AppearanceSettingsSection()
            tabBarSection
            AutomationSettingsSection(container: container)
            SigningSettingsSection()
            ConnectivitySettingsSection(container: container)
            SecuritySettingsSection(container: container)
            VaultBackupSection(container: container)
            DiagnosticsSettingsSection(
                container: container,
                logEntries: $logEntries,
                logExportURL: $logExportURL,
                showingLogs: $showingLogs
            )
            AboutSettingsSection(container: container)
        }
        .navigationTitle("Settings")
        .toolbar { EditButton() }
        .sheet(isPresented: $showingLogs) {
            DiagnosticLogView(entries: $logEntries, logger: container.logger) {
                showingLogs = false
            }
        }
        .sheet(isPresented: $showingDebug) {
            DebugMenuView(logger: container.logger)
        }
        .onChange(of: logEntries) { _, _ in
            removeLogExport()
        }
        .onDisappear {
            removeLogExport()
        }
    }

    private var tabBarSection: some View {
        Section {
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
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}
