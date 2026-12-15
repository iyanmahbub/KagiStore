// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sequential network, tunnel, pairing, identity, and Anisette checks with privacy-safe export.
struct ConnectionDiagnosticsView: View {
    static let routeIdentifier = "settings.connectionDiagnostics"

    let container: AppContainer

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var appleIDAccounts: [StoredAppleIDAccount]
    @State private var pathMonitor = CellularDownloadMonitor()
    @State private var rows: [ConnectionDiagnosticRow] = []
    @State private var isRunning = false
    @State private var showingDeveloperModeHelp = false
    @State private var showingDiagnosticReportImporter = false
    @State private var reportURL: URL?
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task { await runChecks() }
                } label: {
                    if isRunning {
                        Label("Checking…", systemImage: "hourglass")
                    } else {
                        Label(rows.isEmpty ? "Run Connection Check" : "Run Again", systemImage: "stethoscope")
                    }
                }
                .disabled(isRunning)
                Button("Import JITProbe or Crash Reports", systemImage: "doc.badge.plus") {
                    showingDiagnosticReportImporter = true
                }
                if let statusMessage {
                    Text(statusMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text(
                    "Checks run in order and inspect status only. Pairing keys, Apple ID tokens, passwords, "
                        + "and certificate bytes are never added to the report."
                )
            }

            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            Label(row.check.title, systemImage: row.icon)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(color(for: row.state))
                            Text(row.summary).font(.footnote).foregroundStyle(.secondary)
                            if let remediation = row.remediation {
                                Text(remediation).font(.caption).foregroundStyle(.secondary)
                            }
                            remediationButton(for: row.check)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Results")
                }
                Section {
                    Button("Create redacted report", systemImage: "doc.text.magnifyingglass") {
                        createReport()
                    }
                    if let reportURL {
                        ShareLink(item: reportURL) {
                            Label("Share report", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("Privacy-safe report")
                }
            }
        }
        .navigationTitle("Fix My Connection")
        .navigationBarTitleDisplayMode(.inline)
        .task { await runChecks() }
        .task { pathMonitor.start() }
        .fileImporter(
            isPresented: $showingDiagnosticReportImporter,
            allowedContentTypes: [.data, .json, .plainText],
            allowsMultipleSelection: true
        ) { result in
            Task { await importDiagnosticReports(result) }
        }
        .sheet(isPresented: $showingDeveloperModeHelp) {
            NavigationStack {
                List {
                    Text(
                        "On the iPhone, open Settings → Privacy & Security → Developer Mode, enable it, "
                            + "then restart and confirm the prompt."
                    )
                    Text(
                        "Developer Mode availability is not exposed through a public iOS API, so "
                            + "KagiStore cannot verify this setting automatically."
                    )
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .navigationTitle("Enable Developer Mode")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingDeveloperModeHelp = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .onDisappear {
            pathMonitor.stop()
            removeReport()
        }
    }

    private func color(for state: ConnectionDiagnosticRow.State) -> Color {
        switch state {
        case .pass: .green
        case .warning: .orange
        case .failure: .red
        }
    }

    @ViewBuilder
    private func remediationButton(for check: ConnectionDiagnosticCheck) -> some View {
        switch check {
        case .loopback:
            if rows.first(where: { $0.check == .loopback })?.state == .pass {
                EmptyView()
            } else if rows.first(where: { $0.check == .loopback })?.summary == "The local responder is stopped." {
                Button("Start loopback responder") {
                    Task {
                        do { try await container.loopbackTunnelServer.start() }
                        catch { statusMessage = "Responder start failed. Check the reported UDP port status." }
                        await runChecks()
                    }
                }
                .font(.caption.weight(.semibold))
            } else {
                Button("Open Settings") { container.tabs.settingsPresented = true }
                    .font(.caption.weight(.semibold))
            }
        case .pairing, .appleID:
            Button(check == .pairing ? "Open Certificates & Pairing" : "Open Apple ID Accounts") {
                container.tabs.select(.certificates)
            }
            .font(.caption.weight(.semibold))
        case .developerMode:
            Button("How to enable") { showingDeveloperModeHelp = true }
                .font(.caption.weight(.semibold))
        case .anisette:
            Button("Open Settings") { container.tabs.settingsPresented = true }
                .font(.caption.weight(.semibold))
        case .jitProbe, .crashLogs:
            Button("Import Local Diagnostic Reports") { showingDiagnosticReportImporter = true }
                .font(.caption.weight(.semibold))
        case .network:
            EmptyView()
        }
    }

    @MainActor
    private func importDiagnosticReports(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        var imported = 0
        for url in urls {
            let name = url.lastPathComponent.lowercased()
            guard [".ips", ".crash", ".jitprobe.json"].contains(where: name.hasSuffix) else { continue }
            do {
                if name.hasSuffix(".jitprobe.json") {
                    _ = try JITEnablerService.importProbeReport(from: url, to: container.importedArchivesDirectory)
                } else {
                    _ = try SecurityScopedFileCopier.copy(from: url, to: container.importedArchivesDirectory)
                }
                imported += 1
            } catch {
                statusMessage = "A selected report could not be copied into local storage."
            }
        }
        statusMessage = imported > 0
            ? "Imported \(imported) local report file(s). Run the connection check to parse them."
            : "Choose .ips, .crash, or .jitprobe.json report files. No files were uploaded."
        await runChecks()
    }

    @MainActor
    private func runChecks() async {
        guard !isRunning else { return }
        isRunning = true
        rows = []
        statusMessage = nil
        defer { isRunning = false }
        rows = await ConnectionDiagnosticsRunner.run(
            container: container,
            accounts: appleIDAccounts,
            pathMonitor: pathMonitor
        )
        statusMessage = "Completed \(rows.count) sequential checks."
    }

    private func createReport() {
        removeReport()
        let lines = rows.map { "\($0.check.title): \($0.state.rawValue.uppercased()) — \($0.summary)" }
        let report = DiagnosticRedactor.sanitize(([
            "KagiStore Connection Diagnostics",
            "Generated: \(Date.now.formatted())",
            "No credentials, pairing payloads, URLs, tokens, or certificate bytes are included.",
            ""
        ] + lines).joined(separator: "\n") + "\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Connection-Check-\(UUID().uuidString.prefix(8)).txt")
        do {
            try Data(report.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            reportURL = url
        } catch {
            statusMessage = "The redacted report could not be created."
        }
    }

    private func removeReport() {
        if let reportURL { try? FileManager.default.removeItem(at: reportURL) }
        reportURL = nil
    }
}
