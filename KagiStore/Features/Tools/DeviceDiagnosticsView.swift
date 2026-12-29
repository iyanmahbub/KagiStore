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

    private var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}
