// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Diagnostic log viewing and redacted export.
struct DiagnosticsSettingsSection: View {
    let container: AppContainer

    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool

    var body: some View {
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
            Button("Clear Diagnostic Buffer", role: .destructive) {
                Task {
                    await container.logger.clear()
                    logEntries = await container.logger.snapshot()
                    removeLogExport()
                }
            }
            if let logExportURL {
                ShareLink(item: logExportURL) {
                    Label("Share Diagnostic Export", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private func exportLog() async {
        removeLogExport()
        let entries = await container.logger.timestampedSnapshot()
        let text = entries.isEmpty ? "No diagnostic events are available.\n" : entries.joined(separator: "\n") + "\n"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Diagnostics-\(UUID().uuidString.prefix(8)).txt")
        do {
            try Data(text.utf8).write(to: destination, options: .atomic)
            logExportURL = destination
        } catch {
            logExportURL = nil
        }
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}
