//
//  DeviceDiagnosticsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Privacy-preserving diagnostics built from public system APIs and existing
/// KagiStore state. It does not query private MobileGestalt symbols.
struct DeviceDiagnosticsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore

    private let device = DeviceDiagnosticsSnapshot.current()
    @State private var supportReportURL: URL?
    @State private var supportReportStatus: String?
    @State private var isPreparingSupportReport = false

    var body: some View {
        List {
            Section {
                LabeledContent("Hardware identifier", value: device.hardwareIdentifier)
                LabeledContent("OS", value: device.operatingSystem)
                LabeledContent("Process architecture", value: device.processArchitecture)
                LabeledContent("Logical processors", value: "\(device.processorCount)")
                LabeledContent(
                    "Physical memory",
                    value: ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: device.physicalMemoryBytes),
                        countStyle: .memory))
            } header: {
                Text("Device")
            } footer: {
                Text("Hardware facts use public POSIX and Foundation APIs. Private MobileGestalt calls are intentionally not made.")
            }

            Section("KagiStore") {
                LabeledContent("App version", value: appVersion)
                LabeledContent("Bundle identifier", value: Bundle.main.bundleIdentifier ?? "Unavailable")
                LabeledContent("Sources", value: "\(sourceStore.records.count)")
                LabeledContent("Library entries", value: "\(libraryStore.entries.count)")
                LabeledContent("Signing identities", value: "\(signingStore.identities.count)")
                LabeledContent("Apple ID accounts", value: "\(signingStore.accounts.count)")
            }

            Section {
                if let supportReportURL {
                    ShareLink(item: supportReportURL) {
                        Label("Export developer support report", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        Task { await prepareSupportReport() }
                    } label: {
                        Label(
                            isPreparingSupportReport ? "Preparing report…" : "Prepare developer support report",
                            systemImage: "doc.badge.gearshape")
                    }
                    .disabled(isPreparingSupportReport)
                }
                if let supportReportStatus {
                    Text(supportReportStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Developer support")
            } footer: {
                Text(
                    "The JSON report includes public device/runtime facts and up to 200 redacted diagnostic lines. It excludes UDID, serial number, pairing credentials and Apple account details. Review the file before sharing."
                )
            }

            Section {
                LabeledContent("Local install server", value: environment.installServer.isRunning ? "Running" : "Stopped")
                LabeledContent("Recent server requests", value: "\(environment.installServer.recentEvents.count)")
                NavigationLink {
                    AnyView(ActivityView())
                        .kagiEnvironment()
                } label: {
                    Label("Activity and redacted logs", systemImage: "list.bullet.rectangle")
                }
            } header: {
                Text("Operations")
            } footer: {
                Text(
                    "The iOS sandbox does not allow this app to enumerate other apps' private containers or read a device UDID/serial number here."
                )
            }
        }
        .navigationTitle("Device Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func prepareSupportReport() async {
        guard !isPreparingSupportReport else { return }
        isPreparingSupportReport = true
        defer { isPreparingSupportReport = false }
        do {
            let records = await AppDiagnosticLogger.shared.snapshot()
            let report = DeveloperSupportReport(
                device: device,
                appVersion: appVersion,
                bundleIdentifier: Bundle.main.bundleIdentifier ?? "Unavailable",
                diagnosticLines: records.map(\.line))
            let data = try report.encodedData()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-support-report-\(UUID().uuidString).json")
            try data.write(to: url, options: .atomic)
            supportReportURL = url
            supportReportStatus = "Report prepared. Review its contents before sharing."
        } catch {
            supportReportURL = nil
            supportReportStatus = "Could not prepare the report: \(error.localizedDescription)"
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}
