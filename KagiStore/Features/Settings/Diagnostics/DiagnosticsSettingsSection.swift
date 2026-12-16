// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

/// Diagnostic log viewing and privacy-safe export of fixed activity events.
struct DiagnosticsSettingsSection: View {
    let container: AppContainer

    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool
    @AppStorage("diagnostics.markdownSummary") private var markdownSummary = true
    @AppStorage(DiagnosticPreferences.liveInstallConsoleKey)
    private var showLiveInstallLogs = DiagnosticPreferences.liveInstallConsoleDefault

    var body: some View {
        SelfTestRunnerView(container: container)

        Section {
            Toggle("Show Live Logs During Install", isOn: $showLiveInstallLogs)
            Text("Displays real-time signing and installation console steps on screen.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Live Install Console") }

        Section {
            Button("Activity & Diagnostic Logs") {
                Task {
                    logEntries = await container.logger.snapshot(limit: 500)
                    showingLogs = true
                }
            }
            Toggle("Export a Markdown summary", isOn: $markdownSummary)
            Button("Export Privacy-Safe Report") {
                Task { await exportLog() }
            }
            Button("Clear Diagnostic Buffer", role: .destructive) {
                Task {
                    await container.logger.clear()
                    logEntries = await container.logger.snapshot(limit: 500)
                    removeLogExport()
                }
            }
            if let logExportURL {
                ShareLink(item: logExportURL) {
                    Label("Share Diagnostic Export", systemImage: "square.and.arrow.up")
                }
            }
            Text(
                "The report contains fixed event labels and timestamps only; it omits credentials, file paths, "
                    + "and free-form errors."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Diagnostics Export") }
        .id("diagnostics.export")
    }

    private func exportLog() async {
        removeLogExport()
        let entries = await container.logger.timestampedSnapshot(limit: 500)
        let text: String
        let fileExtension: String
        if markdownSummary {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
            let events = entries.isEmpty
                ? "No diagnostic events are available."
                : entries.map { "- `\($0)`" }.joined(separator: "\n")
            text = "# KagiStore Diagnostic Summary\n\n"
                + "- Version: \(version)\n- Build: \(build)\n- Generated: \(Date.now.formatted())\n\n"
                + "## Activity\n\n\(events)\n"
            fileExtension = "md"
        } else {
            text = entries.isEmpty
                ? "No diagnostic events are available.\n"
                : entries.joined(separator: "\n") + "\n"
            fileExtension = "txt"
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Diagnostics-\(UUID().uuidString.prefix(8)).\(fileExtension)")
        do {
            try Data(text.utf8).write(to: destination, options: [.atomic, .completeFileProtection])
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
