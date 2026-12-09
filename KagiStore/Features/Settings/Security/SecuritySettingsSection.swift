// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Vault hygiene, workspace cleanup, and privacy controls.
struct SecuritySettingsSection: View {
    let container: AppContainer

    @State private var lastCleanup: Date?
    @State private var statusMessage: String?
    @AppStorage("appLockEnabled") private var appLockEnabled = false

    var body: some View {
        Section("Security") {
            Toggle("App Lock", isOn: $appLockEnabled)
            Text("Require Face ID, Touch ID, or the device passcode when KagiStore returns to the foreground.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                let report = WorkspaceCleaner().purgeTemporaryWorkspace()
                lastCleanup = .now
                let reclaimed = ByteCountFormatter.string(fromByteCount: report.reclaimedBytes, countStyle: .file)
                statusMessage = "Purged \(report.removedCount) items (\(reclaimed))."
            } label: {
                Label("Purge temporary workspace", systemImage: "trash")
            }

            if let lastCleanup {
                Text("Last purge \(lastCleanup.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                container.refreshCertificateHealthWidget()
                statusMessage = "Certificate health republished to the widget."
            } label: {
                Label("Republish widget snapshot", systemImage: "arrow.triangle.2.circlepath")
            }

            Text("""
    Certificates and Apple ID credentials are stored in the Keychain with
    `AfterFirstUnlockThisDeviceOnly` protection. Nothing is synced to iCloud.
    """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .alert("Security", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }
}
