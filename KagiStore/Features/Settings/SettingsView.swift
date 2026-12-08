// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Entry namespace for the Settings domain.
public enum SettingsFeature {
    /// Destination for the in-app about screen.
    public static let supportURL = URL(string: "https://github.com/iyanmahbub/KagiStore")
        ?? URL(fileURLWithPath: "/")
}

/// Preferences for appearance, automation, backups, diagnostics, and app tools.
struct SettingsFeatureView: View {
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    var body: some View {
        List {
            AppearanceSettingsSection()
            MoreToolsSettingsSection(container: container)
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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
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
}
