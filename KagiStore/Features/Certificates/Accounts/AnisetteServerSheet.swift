// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SwiftUI

/// Configures and tests Anisette endpoints without duplicating the provisioning engine.
struct AnisetteServerSheet: View {
    let container: AppContainer
    @Binding var serverURLString: String
    @Binding var selectedPreset: String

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
                    Picker("Preset", selection: $selectedPreset) {
                        Text("Auto (Recommended)").tag("auto")
                        Text("iloader").tag("iloader")
                        Text("jkcoxson (Mac)").tag("jkcoxson")
                        Text("SideStore (new)").tag("sidestore")
                        Text("Custom Server...").tag("custom")
                    }
                    .onChange(of: selectedPreset) { _, selection in
                        applyPreset(selection)
                    }
                    if selectedPreset == "custom" {
                        TextField("Custom HTTPS server URL", text: $serverURLString)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                    }
                    Text("Apple requires Mac-based Anisette servers since October 2026.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    Section("Connection") {
                        Label("Online • \(latencyMilliseconds ?? 0)ms", systemImage: "circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption.weight(.semibold))
                        LabeledContent("Protocol", value: health.protocolVersion.uppercased())
                        LabeledContent("Latency", value: "\(latencyMilliseconds ?? 0) ms")
                        LabeledContent(
                            "Machine identity",
                            value: health.isProvisioned ? "Provisioned" : "Not provisioned"
                        )
                        LabeledContent("Machine headers", value: health.hasMachineHeaders ? "Available" : "Missing")
                        LabeledContent("Device ID", value: deviceIDDescription)
                        Label("Machine headers verified", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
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
            .onAppear { selectPresetForCurrentURL() }
            .sheet(isPresented: $showingScanner) {
                SourceQRScannerSheet(onScan: applyScannedServer)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var validServerURL: URL? {
        if selectedPreset != "custom" {
            return AnisetteServerCatalog.resolvedURL(forSelection: selectedPreset)
        }
        return AnisetteServerCatalog.validatedServerURL(serverURLString)
    }

    private func selectPresetForCurrentURL() {
        let value = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        switch value.lowercased() {
        case "", "auto", "default", AnisetteServerCatalog.defaultURLString:
            selectedPreset = "auto"
            serverURLString = AnisetteServerCatalog.defaultURLString
        case AnisetteServerCatalog.jkcoxsonURLString:
            selectedPreset = "jkcoxson"
        case AnisetteServerCatalog.sideStoreURLString:
            selectedPreset = "sidestore"
        default:
            selectedPreset = "custom"
        }
    }

    private func applyPreset(_ selection: String) {
        switch selection {
        case "auto", "iloader": serverURLString = AnisetteServerCatalog.defaultURLString
        case "jkcoxson": serverURLString = AnisetteServerCatalog.jkcoxsonURLString
        case "sidestore": serverURLString = AnisetteServerCatalog.sideStoreURLString
        case "custom":
            if AnisetteServerCatalog.serverURLStrings.contains(serverURLString) {
                serverURLString = ""
            }
        default: break
        }
        health = nil
        latencyMilliseconds = nil
        errorMessage = nil
    }

    private var deviceIDDescription: String {
        guard let deviceIdentifier else { return "Not provisioned" }
        return String(deviceIdentifier.prefix(24))
    }

    @MainActor
    private func checkServer() async {
        let serverURLs = selectedPreset == "auto"
            ? AnisetteServerCatalog.serverURLs(forSelection: nil)
            : validServerURL.map { [$0] } ?? []
        guard !isChecking, !serverURLs.isEmpty else { return }
        isChecking = true
        errorMessage = nil
        health = nil
        defer { isChecking = false }
        let started = Date.now
        var lastError: (any Error)?
        for serverURL in serverURLs {
            let record = await AnisetteRecordVault.load(serverURL: serverURL, vault: container.vault)
            do {
                let result = try await container.appleIDSigner.checkAnisetteServer(
                    serverURL: serverURL,
                    existingRecord: record,
                    requestTimeout: container.anisetteRequestTimeout
                )
                try await AnisetteRecordVault.save(
                    result.updatedRecord,
                    serverURL: serverURL,
                    vault: container.vault
                )
                latencyMilliseconds = max(0, Int(Date.now.timeIntervalSince(started) * 1_000))
                health = result.health
                deviceIdentifier = result.updatedRecord.identifierBase64
                serverURLString = serverURL.absoluteString
                return
            } catch {
                lastError = error
            }
        }
        errorMessage = lastError?.localizedDescription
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
        selectPresetForCurrentURL()
        health = nil
        errorMessage = nil
        showingScanner = false
    }
}
