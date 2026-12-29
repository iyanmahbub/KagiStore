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
    @State private var pendingRemovals: [PairingRemovalCandidate] = []
    @State private var exportPayload: String?
    @State private var exportName = ""
    @State private var showExport = false
    @State private var discoveryService = DeviceDiscoveryService()
    @State private var nearbyDevices: [DiscoveredDevice] = []
    @State private var isDiscovering = false
    @State private var discoveryError: String?

    private var pairingGuideSection: some View {
                Section("Pairing guide") {
                    Label("Pairing record setup", systemImage: "lock.shield")
                        .font(.headline)
                    Text("Pairing is an Apple device-authentication workflow, not just finding a device on Wi‑Fi. Create a pairing record with a supported Apple host workflow, then import the record here. Imported records are credentials and are stored in the device-only Keychain.")
                        .font(.footnote)
                    Label("1. Pair with a supported host", systemImage: "1.circle")
                    Label("2. Import the resulting pairing file", systemImage: "2.circle")
                    Label("3. Authenticate a session before device operations", systemImage: "3.circle")
                    Text("This build can manage pairing records and inspect local RemotePairing advertisements, but has no authenticated device-session transport. Discovery results are untrusted and cannot authorize installation. Use OTA handoff or IPA export for delivery.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    // The guide is where the four connection routes are written
                    // out; a second copy here would drift from the site.
                    if let loopbackGuide = PublishedGuides.loopbackURL {
                        Link(destination: loopbackGuide) {
                            Label("Connection routes and the loopback bridge", systemImage: "book")
                                .font(.footnote)
                        }
                        .accessibilityIdentifier("pairing.guide.loopback")
                    }
                }

    }

    private var nearbyServicesSection: some View {
                Section("Nearby RemotePairing services") {
                    Button {
                        Task { await discoverDevices() }
                    } label: {
                        Label(isDiscovering ? "Scanning local network…" : "Scan local network", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .disabled(isDiscovering)
                    if isDiscovering {
                        Button("Cancel scan", role: .cancel) {
                            discoveryService.cancel()
                        }
                    }
                    if let discoveryError {
                        Text(discoveryError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(nearbyDevices) { device in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.serviceName)
                                .font(.subheadline.weight(.medium))
                            Text("\(device.serviceType) · \(device.domain) · unverified advertisement")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            // The tag is evidence the address is the device this
                            // phone paired with; its absence is shown too, because
                            // a bare name is not an identity.
                            Label(
                                device.authTag == nil
                                    ? "No authentication tag advertised"
                                    : "Authentication tag advertised",
                                systemImage: device.authTag == nil ? "questionmark.circle" : "checkmark.seal"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Text("Bonjour discovery only observes a network advertisement. Verify the device through Apple pairing before trusting its identity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

    }

    private var savedRecordsSection: some View {
        Section {
                    if store.records.isEmpty {
                        ContentUnavailableView(
                            "No pairing records",
                            systemImage: "cable.connector",
                            description: Text("Import a pairing record produced by a supported host. Importing a file does not connect to or authenticate the device."))
                    } else {
                        ForEach(store.records) { record in
                            PairingRow(record: record)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedRecord = record }
                                .contextMenu {
                                    Button("Export pairing file…", systemImage: "square.and.arrow.up") {
                                        exportPayload(record)
                                    }
                                    Button("Use as preferred", systemImage: "star") {
                                        store.setPreferred(record)
                                    }
                                }
                        }
                        .onDelete { offsets in
                            pendingRemovals = offsets.sorted().map { offset in
                                let record = store.records[offset]
                                return PairingRemovalCandidate(
                                    id: record.id, deviceName: record.deviceName)
                            }
                        }
                    }
                    Button("Export pairing file…") {
                        exportPayload(store.records.first)
                    }
                    .disabled(store.records.isEmpty)
        } header: {
            Text("Saved pairing records")
        } footer: {
            Text("Pairing records contain device secrets. Share them only with devices you trust.")
        }
    }

    var body: some View {
        ZStack {
            screenBackground()
            List {
                pairingGuideSection

                nearbyServicesSection

                LoopbackVPNSection()

                savedRecordsSection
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
        .confirmationDialog(
            Text(
                pendingRemovals.isEmpty
                    ? "Replace the saved pairing credential?"
                    : "Remove saved pairing credential(s)?"),
            isPresented: Binding(
                get: { !pendingRemovals.isEmpty || store.pendingReplacement != nil },
                set: {
                    if !$0 {
                        pendingRemovals = []
                        store.cancelReplacement()
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            if !pendingRemovals.isEmpty {
                Button(
                    pendingRemovals.count == 1 ? "Remove credential" : "Remove credentials",
                    role: .destructive
                ) {
                    for candidate in pendingRemovals {
                        store.remove(id: candidate.id)
                    }
                    pendingRemovals = []
                }
                Button("Keep credentials", role: .cancel) {
                    pendingRemovals = []
                }
            } else {
                Button("Replace credential", role: .destructive) {
                    store.confirmReplacement()
                }
                Button("Keep existing", role: .cancel) {
                    store.cancelReplacement()
                }
            }
        } message: {
            if !pendingRemovals.isEmpty {
                Text(removalConfirmationMessage)
            } else if let candidate = store.pendingReplacement {
                Text(
                    "A different credential for this same imported identity is already stored for "
                        + "\(candidate.deviceName). Replacement affects only this credential; "
                        + "it does not verify or revoke device trust.")
            } else {
                Text("The existing credential will remain unchanged unless replacement is confirmed.")
            }
        }
    }

    private var removalConfirmationMessage: String {
        let names = pendingRemovals.map(\.deviceName).joined(separator: ", ")
        return "Remove the saved credential for \(names)? This removes only local Keychain pairing data; Library and installation history are unchanged."
    }

    @MainActor
    private func discoverDevices() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        nearbyDevices = []
        discoveryError = nil
        defer { isDiscovering = false }
        do {
            nearbyDevices = try await discoveryService.discover()
            if nearbyDevices.isEmpty {
                discoveryError = "No RemotePairing advertisements were found. Confirm the device is on the same local network and has its supported pairing service enabled."
            }
        } catch is CancellationError {
            discoveryError = "The local-network scan was cancelled."
        } catch {
            discoveryError = error.localizedDescription
        }
    }

    private func exportPayload(_ record: PairingRecord?) {
        guard let record, let data = store.exportData(record) else { return }
        exportName = record.exportFileName
        exportPayload = data.base64EncodedString()
    }
}

private struct PairingRemovalCandidate: Identifiable {
    let id: String
    let deviceName: String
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
                    text: "credential only",
                    color: Theme.warning)
            }
            Text("\(record.identityKind == .deviceIdentifier ? "device ID" : "host identity") · \(record.format.rawValue) · \(record.tag)")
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

    @State private var link = TunnelDeviceLink()

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Name", value: record.deviceName)
                    LabeledContent(
                        record.identityKind == .deviceIdentifier
                            ? "Record device ID (unverified)"
                            : "RemotePairing host ID (not device UDID)",
                        value: record.deviceUDID)
                    LabeledContent("Tag", value: record.tag)
                    LabeledContent("Format", value: record.format.rawValue)
                    LabeledContent("Created", value: Theme.shortDate(record.createdAt))
                    if let origin = record.originDescription {
                        LabeledContent("Origin", value: origin)
                    }
                }
                Section("Authenticated connection") {
                    LabeledContent("Session", value: "Not connected")
                    LabeledContent("Transport", value: "Unavailable in this build")
                    Text(transportAvailability.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(link.diagnostics.recovery)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("The saved pairing payload is a credential, not evidence that this record is current or that a session was authenticated. Device installation and app listing stay disabled until a supported adapter verifies the peer and negotiates capabilities.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Use as preferred") {
                        store.setPreferred(record)
                    }
                } footer: {
                    Text("Preferred record is a convenience for future authenticated adapters; it does not make this record current or trusted.")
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

    private var transportAvailability: DirectDeviceInstallAvailability {
        DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
            transportConfigured: link.hasTransport)
    }

    private func selectedDone() {
        Task { await link.disconnect() }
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
                .adaptiveMaterialBackground(SurfaceMaterials.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
