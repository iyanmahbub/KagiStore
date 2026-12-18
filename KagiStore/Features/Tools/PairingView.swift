import SwiftUI
import KagiStoreKit

/// Pairing records: list, import, export, and connection status.
struct PairingView: View {
    @StateObject private var store = PairingStore()

    @State private var showImporter = false
    @State private var selectedRecord: PairingRecord?
    @State private var exportPayload: PairingPayload?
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
                            PairingRow(record: record, store: store)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRecord = record
                                }
                        }
                        .onDelete { offsets in
                            for offset in offsets.sorted(by: >) {
                                store.remove(at: offset)
                            }
                        }
                    }
                    Section {
                        Button("Export pairing file…") {
                            if let record = store.records.first {
                                exportPayload = store.export(record)
                                showExport = true
                            }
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            store.importFrom(url)
        }
        .sheet(item: $selectedRecord) { record in
            PairingDetailSheet(record: record, store: store)
        }
        .sheet(isPresented: $showExport) {
            if let exportPayload {
                PairingExportSheet(payload: exportPayload)
            }
        }
    }
}

private struct PairingRow: View {
    let record: PairingRecord
    let store: PairingStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "iphone.gen3")
                    .foregroundStyle(Theme.accent)
                Text(record.displayName)
                    .font(.subheadline.weight(.medium))
                Spacer()
                StatusPill(text: record.isPaired ? "paired" : "needs pairing",
                           color: record.isPaired ? Theme.success : Theme.warning)
            }
            Text(record.host ?? "unknown host")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct PairingDetailSheet: View {
    let record: PairingRecord
    let store: PairingStore

    @State private var connection: DeviceConnection?
    @State private var busy = false
    @State private var statusText = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Name", value: record.displayName)
                    LabeledContent("Model", value: record.modelIdentifier ?? "unknown")
                    LabeledContent("UDID", value: record.udid)
                    LabeledContent("iOS", value: record.systemVersion ?? "unknown")
                    LabeledContent("Tunnel", value: record.interfaceIdentifier)
                }
                Section("Connection") {
                    Button(busy ? "Connecting…" : "Connect") {
                        Task { await connect() }
                    }
                    .disabled(busy)
                    if let connection {
                        LabeledContent("Host", value: connection.host)
                        LabeledContent("Round trip",
                                       value: connection.roundTrip.map { "\($0) ms" } ?? "—")
                        LabeledContent("Tunnel", value: connection.isTunnelUp ? "up" : "down")
                    }
                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(record.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { connection = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func connect() async {
        busy = true
        statusText = "Probing the tunnel interface…"
        defer { busy = false }
        let link = TunnelDeviceLink(host: record.host ?? "127.0.0.1", port: 0)
        do {
            let opened = try await link.connect(to: record)
            connection = opened
            statusText = "Link established with \(opened.host)."
        } catch DeviceConnectionError.timeout {
            statusText = "Timed out. Make sure the loopback tunnel is configured."
        } catch DeviceConnectionError.serviceUnavailable {
            statusText = "The device did not advertise a tunnel service."
        } catch {
            statusText = error.localizedDescription
        }
    }
}

private struct PairingExportSheet: View {
    let payload: PairingPayload

    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(payload.base64Encoded)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("Pairing file")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: copied ? "Copied" : "Copy payload",
                              systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = payload.base64Encoded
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

extension PairingRecord: Identifiable {}

