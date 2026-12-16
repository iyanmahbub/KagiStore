// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// App lock, inactive-surface privacy, and temporary-workspace controls.
struct SecuritySettingsSection: View {
    let container: AppContainer

    @State private var lastCleanup: Date?
    @State private var statusMessage: String?
    @State private var showingPurgeConfirmation = false
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @AppStorage("appLockTimeoutSeconds") private var appLockTimeoutSeconds = 0
    @AppStorage("privacyBlurWhenInactive") private var privacyBlurWhenInactive = false

    var body: some View {
        Section {
            Toggle("App Lock", isOn: $appLockEnabled)
            Picker("Require authentication", selection: $appLockTimeoutSeconds) {
                Text("Immediately").tag(0)
                Text("After 30 seconds").tag(30)
                Text("After 1 minute").tag(60)
                Text("After 5 minutes").tag(300)
            }
            .disabled(!appLockEnabled)
            Toggle("Blur when app is inactive", isOn: $privacyBlurWhenInactive)
            Text("App Lock uses Face ID, Touch ID, or the device passcode. A device passcode is required.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("App Lock & Privacy") }
        .id("security.app-lock")

        Section {
            Button(role: .destructive) {
                showingPurgeConfirmation = true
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
            Text("Only KagiStore-owned temporary workspaces are removed; imported and signed Library files are kept.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Workspace Cleanup") }
        .confirmationDialog(
            "Purge temporary workspace files?",
            isPresented: $showingPurgeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Purge Temporary Files", role: .destructive, action: purgeTemporaryWorkspace)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Active imports and Library archives are not included.")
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

    private func purgeTemporaryWorkspace() {
        let report = WorkspaceCleaner().purgeTemporaryWorkspace()
        lastCleanup = .now
        let reclaimed = ByteCountFormatter.string(fromByteCount: report.reclaimedBytes, countStyle: .file)
        statusMessage = "Purged \(report.removedCount) items (\(reclaimed))."
    }
}
