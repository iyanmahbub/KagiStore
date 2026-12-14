// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SwiftUI

/// Configures and tests Anisette endpoints without duplicating the provisioning engine.
struct AnisetteServerSheet: View {
    let container: AppContainer
    @Binding var serverURLString: String

    @Environment(\.dismiss) private var dismiss
    @AppStorage("anisetteSavedServerURLs") private var savedServerURLsRaw = ""
    @State private var health: AnisetteServerHealth?
    @State private var latencyMilliseconds: Int?
    @State private var deviceIdentifier: String?
    @State private var errorMessage: String?
    @State private var isChecking = false
    @State private var showingScanner = false

    private var savedServerURLs: [String] {
        savedServerURLsRaw.split(whereSeparator: \.isNewline).map(String.init)
    }

    private var serverChoices: [String] {
        var seen = Set<String>()
        return (AnisetteServerCatalog.serverURLStrings + savedServerURLs).filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    Picker("Saved endpoint", selection: $serverURLString) {
                        ForEach(serverChoices, id: \.self) { url in
                            Text(title(for: url)).tag(url)
                        }
                        Text("Custom / scanned endpoint").tag(serverURLString)
                    }
                    TextField("HTTPS server URL", text: $serverURLString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button("Add HTTPS endpoint to pool", systemImage: "plus.circle") {
                        saveCurrentEndpoint()
                    }
                    .disabled(validServerURL == nil || savedServerURLs.contains(validServerURL?.absoluteString ?? ""))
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

                if !savedServerURLs.isEmpty {
                    Section("Saved server pool") {
                        ForEach(savedServerURLs, id: \.self) { endpoint in
                            HStack {
                                Button(title(for: endpoint)) {
                                    serverURLString = endpoint
                                    health = nil
                                    errorMessage = nil
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button(role: .destructive) {
                                    removeSavedEndpoint(endpoint)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .accessibilityLabel("Remove saved Anisette endpoint")
                            }
                        }
                    }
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

    private func saveCurrentEndpoint() {
        guard let endpoint = validServerURL?.absoluteString,
              !savedServerURLs.contains(endpoint) else { return }
        guard savedServerURLs.count < 8 else {
            errorMessage = "The saved endpoint pool is full. Remove an endpoint before adding another."
            return
        }
        savedServerURLsRaw = (savedServerURLs + [endpoint]).joined(separator: "\n")
        errorMessage = nil
    }

    private func removeSavedEndpoint(_ endpoint: String) {
        savedServerURLsRaw = savedServerURLs.filter { $0 != endpoint }.joined(separator: "\n")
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
