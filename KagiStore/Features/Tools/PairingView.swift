//
//  PairingView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Pairing records: list, import, export, and connection status.
struct PairingView: View {
    @EnvironmentObject private var store: PairingStore

    @State private var showImporter = false
    @State private var selectedRecord: PairingRecord?
    @State private var exportPayload: String?
    @State private var exportName = ""
    @State private var showExport = false

    var body: some View {
        ZStack {
            screenBackground()
            if store.records.isEmpty {
                EmptyStateView(
                    icon: "cable.connector",
                    title: "No devices paired",
                    message: "Import a pairing record produced on your computer to link a device over the loopback tunnel.")
            } else {
                List {
                    Section("Devices") {
                        ForEach(store.records) { record in
                            PairingRow(record: record)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRecord = record
                                }
                        }
                        .onDelete { offsets in
                            for offset in offsets.sorted(by: >) {
                                store.remove(id: store.records[offset].id)
                            }
                        }
                    }
                    Section {
                        Button("Export pairing file…") {
                            exportPayload(store.records.first)
                        }
                        .disabled(store.records.isEmpty)
                    } footer: {
                        Text("Pairing records contain device secrets. Share them only with devices you trust.")
                    }
                }
            }
        }
        .navigationTitle("Pairing")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            store.importFrom(url)
        }
        .sheet(item: $selectedRecord) { record in
            PairingDetailSheet(record: record, store: store)
        }
        .sheet(
            isPresented: Binding(
                get: { exportPayload != nil },
                set: { if !$0 { exportPayload = nil } }
            )
        ) {
            if let exportPayload {
                PairingExportSheet(payload: exportPayload, fileName: exportName)
            }
        }
        .alert(
            "Pairing record",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "The pairing operation could not be completed.")
        }
    }

    private func exportPayload(_ record: PairingRecord?) {
        guard let record, let data = store.exportData(record) else { return }
        exportName = record.exportFileName
        exportPayload = data.base64EncodedString()
    }
}

private struct PairingRow: View {
    let record: PairingRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "iphone.gen3")
                    .foregroundStyle(Theme.accent)
                Text(record.deviceName)
                    .font(.subheadline.weight(.medium))
                Spacer()
                StatusPill(
                    text: record.format == .lockdown ? "lockdown" : "remote",
                    color: Theme.accentSoft)
            }
            Text("\(record.deviceUDID.prefix(18))… · \(record.tag)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct PairingDetailSheet: View {
    let record: PairingRecord
    let store: PairingStore

    @EnvironmentObject private var libraryStore: LibraryStore
    @State private var link = TunnelDeviceLink()
    @State private var linkState: DeviceLinkState = .disconnected
    @State private var busy = false
    @State private var statusText = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Name", value: record.deviceName)
                    LabeledContent("UDID", value: record.deviceUDID)
                    LabeledContent("Tag", value: record.tag)
                    LabeledContent("Format", value: record.format.rawValue)
                    LabeledContent("Created", value: Theme.shortDate(record.createdAt))
                    if let origin = record.originDescription {
                        LabeledContent("Origin", value: origin)
                    }
                }
                Section("Connection") {
                    Button(busy ? "Connecting…" : "Connect") {
                        Task { await connect() }
                    }
                    .disabled(busy || linkState.isReady || !link.hasTransport)
                    if !link.hasTransport {
                        Text(
                            "Device session transport is not configured in this build. Pairing import/export remains available, but it cannot connect or register the device."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    LabeledContent("State") {
                        statePill
                    }
                    if linkState.isReady {
                        Button(busy ? "Reading device apps…" : "Sync installed apps to Library") {
                            Task { await syncInstalledApps() }
                        }
                        .disabled(busy)
                    }
                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Use as preferred") {
                        store.setPreferred(record)
                    }
                } footer: {
                    Text("Installs and renewals pick the preferred record when several are imported.")
                }
            }
            .navigationTitle(record.deviceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { selectedDone() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var statePill: some View {
        switch linkState {
        case .disconnected:
            StatusPill(text: "idle", color: .secondary)
        case .verifyingPairing:
            StatusPill(text: "verifying pairing", color: Theme.warning)
        case .openingTunnel:
            StatusPill(text: "opening tunnel", color: Theme.warning)
        case .negotiatingServices:
            StatusPill(text: "negotiating", color: Theme.warning)
        case .ready(let udid):
            StatusPill(text: "ready · \(udid.prefix(6))…", color: Theme.success)
        case .failed:
            StatusPill(text: "failed", color: Theme.danger)
        }
    }

    private func selectedDone() {
        Task { await link.disconnect() }
    }

    private func syncInstalledApps() async {
        guard linkState.isReady, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let apps = try await link.installedApps()
            let count = libraryStore.reconcileInstalledApps(apps)
            statusText = "Reconciled \(count) sideloaded app record\(count == 1 ? "" : "s") into the Library."
        } catch {
            statusText = "Installed apps could not be read from this paired device: \(error.localizedDescription)"
        }
    }

    private func connect() async {
        guard link.hasTransport else { return }
        busy = true
        defer { busy = false }
        statusText = "Probing the loopback tunnel…"
        do {
            try await link.connect(pairing: record)
            linkState = await link.state
            if case .ready(let udid) = linkState {
                statusText = "Linked with \(udid.prefix(12))…"
                store.setPreferred(record)
            }
        } catch StoreError.loopbackRequired {
            linkState = .failed("loopback required")
            statusText = "The loopback VPN is not active. Generate a configuration in Settings → Install first."
        } catch {
            linkState = await link.state
            if case .failed(let message) = linkState {
                statusText = message
            } else {
                statusText = error.localizedDescription
            }
        }
    }
}

private struct PairingExportSheet: View {
    let payload: String
    let fileName: String

    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(fileName)
                        .font(.subheadline.weight(.medium))
                    Text(payload)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding()
            }
            .navigationTitle("Pairing file")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(
                    title: copied ? "Copied" : "Copy payload",
                    systemImage: copied ? "checkmark" : "doc.on.doc"
                ) {
                    UIPasteboard.general.string = payload
                    copied = true
                }
                .padding()
                .background(.ultraThinMaterial)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
