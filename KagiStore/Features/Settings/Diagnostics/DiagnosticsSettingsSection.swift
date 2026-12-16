// Copyright (c) KagiStore. All rights reserved.

import CoreFoundation
import Foundation
import Storage
import SwiftUI
import UIKit

private struct PortableSettingsExportPreview: Identifiable, Sendable {
    let id = UUID()
    let settingKeys: [String]
    let maskedValueCount: Int
    let payload: String
    let fileExtension: String
}

/// Diagnostic log viewing and privacy-safe export of fixed activity events.
struct DiagnosticsSettingsSection: View {
    let container: AppContainer

    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool
    @AppStorage("diagnostics.markdownSummary") private var markdownSummary = true
    @AppStorage(DiagnosticPreferences.liveInstallConsoleKey)
    private var showLiveInstallLogs = DiagnosticPreferences.liveInstallConsoleDefault
    @State private var exportPreview: PortableSettingsExportPreview?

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
                Task { await prepareExportPreview() }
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
                "The report contains changed persisted settings and a bounded diagnostic tail. "
                    + "Emails, certificate serials, team IDs, and device UDIDs are redacted before export."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Diagnostics Export") }
        .id("diagnostics.export")
        .sheet(item: $exportPreview) { preview in
            NavigationStack {
                List {
                    Section {
                        if preview.settingKeys.isEmpty {
                            Text("No persisted settings differ from their registered defaults.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(preview.settingKeys, id: \.self) { key in
                                Text(key).font(.caption.monospaced())
                            }
                        }
                    } header: { Text("Changed settings") }
                    Section {
                        LabeledContent("Email, serial, team ID & UDID values masked", value: String(preview.maskedValueCount))
                        Text("Only changed persisted settings and the bounded diagnostic log tail are included.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } header: { Text("Privacy") }
                }
                .navigationTitle("Export Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { exportPreview = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Export") { writeExport(preview) }
                            .accessibilityIdentifier("settings.export.confirm")
                    }
                }
            }
        }
    }

    @MainActor
    private func prepareExportPreview() async {
        removeLogExport()
        let defaults = UserDefaults.standard
        let domainName = Bundle.main.bundleIdentifier ?? ""
        let persistedDomain = defaults.persistentDomain(forName: domainName) ?? [:]
        let registeredDomain = defaults.volatileDomain(forName: "NSRegistrationDomain")
        let differences = PortableSettingsDiff.differences(
            persisted: persistedDomain.mapValues(Self.portableString),
            registeredDefaults: registeredDomain.mapValues(Self.portableString)
        )
        let events = await container.logger.timestampedSnapshot(limit: 500)
        let settingsLines = differences.map { "\($0.key): \(Self.jsonString($0.value))" }
        let eventLines = events.isEmpty ? ["No diagnostic events are available."] : events.map { "- \($0)" }
        let rawPayload = portablePayload(settingsLines: settingsLines, eventLines: eventLines)
        let redacted = PortableExportRedactor.redact(rawPayload)
        exportPreview = PortableSettingsExportPreview(
            settingKeys: differences.map(\.key),
            maskedValueCount: redacted.maskedValueCount,
            payload: DiagnosticRedactor.sanitize(redacted.text),
            fileExtension: markdownSummary ? "md" : "txt"
        )
    }

    @MainActor
    private func portablePayload(settingsLines: [String], eventLines: [String]) -> String {
        let settings = settingsLines.isEmpty ? ["No settings differ from registered defaults."] : settingsLines
        if markdownSummary {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
            return "# KagiStore Portable Settings and Diagnostics\n\n"
                + "- Version: \(version)\n- Build: \(build)\n- Generated: \(Date.now.formatted())\n\n"
                + "## Changed settings\n\n\(settings.map { "- \($0)" }.joined(separator: "\n"))\n\n"
                + "## Activity\n\n\(eventLines.joined(separator: "\n"))\n"
        }
        return "KagiStore Portable Settings and Diagnostics\n"
            + settings.joined(separator: "\n") + "\n"
            + eventLines.joined(separator: "\n") + "\n"
    }

    @MainActor
    private func writeExport(_ preview: PortableSettingsExportPreview) {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Diagnostics-\(UUID().uuidString.prefix(8)).\(preview.fileExtension)")
        do {
            try Data(preview.payload.utf8).write(to: destination, options: [.atomic, .completeFileProtection])
            logExportURL = destination
        } catch {
            logExportURL = nil
        }
        exportPreview = nil
    }

    private static func portableString(_ value: Any) -> String {
        if let string = value as? String { return string }
        if let date = value as? Date { return ISO8601DateFormatter().string(from: date) }
        if let data = value as? Data { return data.base64EncodedString() }
        if let dictionary = value as? [String: Any] {
            let pairs = dictionary.keys.sorted().map { key in
                "\(key): \(portableString(dictionary[key] ?? NSNull()))"
            }
            return "{\(pairs.joined(separator: ", "))}"
        }
        if let array = value as? [Any] {
            return "[\(array.map(portableString).joined(separator: ", "))]"
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return String(describing: value)
    }

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else { return "\"\(value)\"" }
        return string
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}
