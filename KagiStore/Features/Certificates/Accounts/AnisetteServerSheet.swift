// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SwiftUI

/// Configures and tests Anisette endpoints without duplicating the provisioning engine.
struct AnisetteServerSheet: View {
    let container: AppContainer
    @Binding var serverURLString: String

    @Environment(\.dismiss) private var dismiss
    @State private var health: AnisetteServerHealth?
    @State private var latencyMilliseconds: Int?
    @State private var deviceIdentifier: String?
    @State private var errorMessage: String?
    @State private var isChecking = false
    @State private var showingScanner = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    Picker("Preset", selection: $serverURLString) {
                        ForEach(AnisetteServerCatalog.serverURLStrings, id: \.self) { url in
                            Text(title(for: url)).tag(url)
                        }
                        Text("Custom / scanned endpoint").tag(serverURLString)
                    }
                    TextField("HTTPS server URL", text: $serverURLString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button {
                        showingScanner = true
                    } label: {
                        Label("Scan Server QR Code", systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        Task { await checkServer() }
                    } label: {
                        HStack {
                            Label("Check Server", systemImage: "network.badge.shield.half.filled")
                            Spacer()
                            if isChecking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isChecking || validServerURL == nil)
                }

                if let health {
                    Section("Connection Diagnostics") {
                        LabeledContent("Protocol", value: health.protocolVersion.uppercased())
                        LabeledContent("Latency", value: "\(latencyMilliseconds ?? 0) ms")
                        LabeledContent(
                            "Machine identity",
                            value: health.isProvisioned ? "Provisioned" : "Not provisioned"
                        )
                        LabeledContent("Machine headers", value: health.hasMachineHeaders ? "Available" : "Missing")
                        LabeledContent("Device ID", value: deviceIDDescription)
                        Text(health.clientInfo)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                        Text(health.userAgent)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section {
                    Text("Only select a server you trust. Its provisioning response supplies machine headers "
                        + "used for account authentication.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Anisette Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingScanner) {
                SourceQRScannerSheet(onScan: applyScannedServer)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var validServerURL: URL? {
        let input = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: input),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        return components.url
    }

    private var deviceIDDescription: String {
        guard let deviceIdentifier else { return "Not provisioned" }
        return String(deviceIdentifier.prefix(24))
    }

    private func title(for url: String) -> String {
        URL(string: url)?.host ?? "Configured server"
    }

    @MainActor
    private func checkServer() async {
        guard !isChecking, let serverURL = validServerURL else { return }
        isChecking = true
        errorMessage = nil
        health = nil
        defer { isChecking = false }
        let record = await AnisetteRecordVault.load(serverURL: serverURL, vault: container.vault)
        let started = Date.now
        do {
            let result = try await container.appleIDSigner.checkAnisetteServer(
                serverURL: serverURL,
                existingRecord: record,
                requestTimeout: container.anisetteRequestTimeout
            )
            latencyMilliseconds = max(0, Int(Date.now.timeIntervalSince(started) * 1_000))
            try await AnisetteRecordVault.save(
                result.updatedRecord,
                serverURL: serverURL,
                vault: container.vault
            )
            health = result.health
            deviceIdentifier = result.updatedRecord.identifierBase64
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func applyScannedServer(_ value: String) {
        let scanned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: scanned),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            errorMessage = "The QR code must contain an HTTPS server URL without credentials or query data."
            return
        }
        serverURLString = scanned
        health = nil
        errorMessage = nil
        showingScanner = false
    }
}
