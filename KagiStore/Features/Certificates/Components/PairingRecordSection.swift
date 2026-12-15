// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI
import UIKit

/// Validated Lockdown and Remote Pairing records with safe exports and tunnel diagnostics.
struct PairingRecordSection: View {
    let container: AppContainer

    @AppStorage("deviceUDID") private var deviceUDID = ""
    @State private var records: [PairingRecordItem] = []
    @State private var tunnelAvailable = false
    @State private var isCheckingTunnel = false
    @State private var isCheckingRemoteSession = false
    @State private var showingImporter = false
    @State private var errorMessage: String?
    @State private var connectionDiagnostic: String?

    var body: some View {
        Section {
            NavigationLink {
                ConnectionDiagnosticsView(container: container)
                    .id(ConnectionDiagnosticsView.routeIdentifier)
            } label: {
                Label("Fix My Connection", systemImage: "stethoscope")
            }

            HStack {
                Label("Device tunnel · 10.7.0.1:62078", systemImage: "cable.connector")
                    .font(.subheadline)
                Spacer()
                Text(tunnelAvailable ? "Available" : "Unavailable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tunnelAvailable ? Color.green : Color.secondary)
                Button {
                    Task { await checkTunnel() }
                } label: {
                    if isCheckingTunnel {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Check device tunnel")
            }

            if records.isEmpty {
                ContentUnavailableView(
                    "No Pairing Records",
                    systemImage: "iphone.gen3.badge.key",
                    description: Text("Import a trusted-device record to use pairing tunnel workflows.")
                )
            } else {
                ForEach(records) { item in
                    pairingRecordRow(item)
                }
            }

            Button {
                showingImporter = true
            } label: {
                Label("Import Pairing Record", systemImage: "square.and.arrow.down")
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Text("Pairing files contain private device credentials. Share only with a trusted recipient.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("Pairing Records")
        }
        .task {
            await reload()
            await checkTunnel()
        }
        .sheet(isPresented: $showingImporter) {
            PairingImportSheet(onPick: importRecord)
        }
    }

    private func pairingRecordRow(_ item: PairingRecordItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(item.url.lastPathComponent)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(item.format == .lockdown ? "Lockdown" : "Remote Pairing")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (item.format == .lockdown ? Color.green : Color.orange).opacity(0.14),
                        in: Capsule()
                    )
            }
            HStack(spacing: 6) {
                Image(systemName: item.matchesDevice ? "checkmark.circle.fill" : "questionmark.circle")
                Text(item.deviceStatus)
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .foregroundStyle(item.matchesDevice ? Color.green : Color.secondary)
            if let metadata = item.deviceMetadata {
                pairingMetadata(metadata)
            }
            HStack {
                ShareLink(item: item.url) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .font(.caption)
                if let transport = item.activeTransport {
                    Label(
                        "Selected: \(transport.rawValue == "remotePairing" ? "Remote Pairing" : "Classic Lockdown")",
                        systemImage: "checkmark.shield"
                    )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Target iOS version is not supported", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            if item.format == .remotePairing {
                Button {
                    Task { await checkRemoteSession(for: item) }
                } label: {
                    if isCheckingRemoteSession {
                        Label("Checking remote session…", systemImage: "hourglass")
                    } else {
                        Label("Test Remote Pairing session", systemImage: "network")
                    }
                }
                .disabled(isCheckingRemoteSession || item.activeTransport == nil)
                .font(.caption)
            }
            if let connectionDiagnostic {
                Text(connectionDiagnostic)
                    .font(.caption2)
                    .foregroundStyle(
                        connectionDiagnostic.localizedCaseInsensitiveContains("established")
                            ? Color.green : Color.secondary
                    )
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    private func pairingMetadata(_ metadata: PairingDeviceMetadata) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let udid = metadata.udid { Label(udid, systemImage: "number") }
            if let name = metadata.name { Label(name, systemImage: "iphone") }
            if let model = metadata.model { Label(model, systemImage: "cpu") }
            if let version = metadata.operatingSystemVersion { Label("iOS \(version)", systemImage: "gear") }
        }
        .font(.caption2.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    @MainActor
    private func reload() async {
        if let recoveredUDID = await container.populateDeviceUDIDFromPairingRecordIfMissing() {
            deviceUDID = recoveredUDID
        }
        do {
            let urls = try await container.pairingFileStore.records()
            var loaded: [PairingRecordItem] = []
            for url in urls {
                guard let record = try? await container.pairingFileStore.readRecord(from: url) else { continue }
                let normalizedDevice = UDIDMatcher.normalizeUDID(deviceUDID)
                let normalizedRecord = UDIDMatcher.normalizeUDID(record.deviceIdentifier ?? "")
                let matches = normalizedDevice != nil && normalizedDevice == normalizedRecord
                let status: String
                if record.deviceIdentifier == nil {
                    status = "Device identifier unavailable"
                } else if normalizedDevice == nil {
                    status = "Set the current UDID to verify device match"
                } else {
                    status = matches ? "Matches this device" : "Different or unknown device"
                }
                loaded.append(PairingRecordItem(
                    url: url,
                    format: record.format,
                    deviceStatus: status,
                    matchesDevice: matches,
                    activeTransport: try? PairingTransportSelector.select(
                        for: record,
                        targetOSVersion: record.deviceMetadata?.operatingSystemVersion
                    ),
                    deviceMetadata: record.deviceMetadata ?? PairingDeviceMetadata(
                        udid: record.deviceIdentifier,
                        name: nil,
                        model: nil,
                        operatingSystemVersion: nil
                    )
                ))
            }
            records = loaded
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func importRecord(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            return
        }
        Task {
            do {
                let maximumSize = Int64(PairingFileValidator.maximumFileSize)
                let data = try await Task.detached(priority: .userInitiated) {
                    let staged = try SecurityScopedFileCopier.copy(
                        from: url,
                        to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                        maximumSize: maximumSize
                    )
                    defer { try? FileManager.default.removeItem(at: staged) }
                    return try BoundedFileReader.read(from: staged, maximumSize: maximumSize)
                }.value
                _ = try await container.pairingFileStore.importFile(
                    data,
                    suggestedName: url.deletingPathExtension().lastPathComponent
                )
                errorMessage = nil
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func checkRemoteSession(for item: PairingRecordItem) async {
        guard !isCheckingRemoteSession else { return }
        isCheckingRemoteSession = true
        connectionDiagnostic = "Opening the Remote Pairing control channel."
        defer { isCheckingRemoteSession = false }
        do {
            let record = try await container.pairingFileStore.readRecord(from: item.url)
            let session = try await RemotePairingDeviceSession.connect(
                host: AFCTunnelInstaller.defaultHost,
                record: record,
                targetOSVersion: record.deviceMetadata?.operatingSystemVersion
            )
            let serviceCatalog = await session.serviceCatalog
            connectionDiagnostic = "Remote Pairing tunnel established; discovered "
                + "\(serviceCatalog.servicePorts.count) device services."
            await session.close()
        } catch {
            connectionDiagnostic = "Remote Pairing connection failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func checkTunnel() async {
        guard !isCheckingTunnel else { return }
        isCheckingTunnel = true
        defer { isCheckingTunnel = false }
        tunnelAvailable = await TunnelHeartbeatChecker().isAvailable()
    }
}

private struct PairingRecordItem: Identifiable, Sendable {
    let url: URL
    let format: PairingFileFormat
    let deviceStatus: String
    let matchesDevice: Bool
    let activeTransport: PairingTransportMode?
    let deviceMetadata: PairingDeviceMetadata?

    var id: String { url.path }
}
