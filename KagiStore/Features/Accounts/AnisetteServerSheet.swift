//
//  AnisetteServerSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import KagiStoreKit

/// Configures and tests anisette endpoints. The sheet stores only URLs the
/// user enters themselves — no built-in endpoints ship with the app — and
/// every check records a provisioning marker in the credential vault.
struct AnisetteServerSheet: View {
    @Binding var serverURLString: String

    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @AppStorage("anisetteSavedServerURLs") private var savedServerURLsRaw = ""
    @State private var latencyMilliseconds: Int?
    @State private var headerCount: Int?
    @State private var deviceIdentifier: String?
    @State private var errorMessage: String?
    @State private var isChecking = false
    /// What is known about this endpoint right now. The status is computed from
    /// the checks above rather than assumed, so a stale or plain-HTTP address is
    /// named before a sign-in fails on it.
    @State private var health = AnisetteHealthReport(serverURL: nil)
    @State private var showingScanner = false

    private var savedServerURLs: [String] {
        savedServerURLsRaw.split(whereSeparator: \.isNewline).map(String.init)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("HTTPS or LAN HTTP server URL", text: $serverURLString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button("Save endpoint to pool", systemImage: "plus.circle") {
                        saveCurrentEndpoint()
                    }
                    .disabled(
                        validServerURL == nil
                            || savedServerURLs.contains(validServerURL?.absoluteString ?? ""))
                    Button {
                        showingScanner = true
                    } label: {
                        Label("Scan server QR code", systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        Task { await checkServer() }
                    } label: {
                        HStack {
                            Label("Check server", systemImage: "network.badge.shield.half.filled")
                            Spacer()
                            if isChecking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isChecking || validServerURL == nil)
                } header: {
                    Text("Server")
                }

                if !savedServerURLs.isEmpty {
                    Section {
                        ForEach(savedServerURLs, id: \.self) { endpoint in
                            HStack {
                                Button(title(for: endpoint)) {
                                    serverURLString = endpoint
                                    errorMessage = nil
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button(role: .destructive) {
                                    removeSavedEndpoint(endpoint)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .accessibilityLabel("Remove saved anisette endpoint")
                            }
                        }
                    } header: {
                        Text("Saved endpoints")
                    }
                }
                if let latencyMilliseconds, let headerCount {
                    Section {
                        LabeledContent("Latency", value: "\(latencyMilliseconds) ms")
                        LabeledContent("Headers returned", value: "\(headerCount)")
                        LabeledContent(
                            "Machine identity",
                            value: deviceIdentifier == nil ? "Not provisioned" : "Present")
                        if let deviceIdentifier {
                            Text(String(deviceIdentifier.prefix(24)))
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                        LabeledContent("Health", value: health.status().title)
                        Text(health.status().detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Connection diagnostics")
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.footnote).foregroundStyle(Theme.danger)
                        if let remedy = AccountFailureRemedy.guidance(for: errorMessage) {
                            Text(remedy).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Text(
                        "Only select a server you trust. Its provisioning response supplies machine headers "
                            + "used for account authentication."
                    )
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
                QRScannerView(
                    onScanned: { value in
                        applyScannedServer(value)
                    },
                    onDenied: {
                        showingScanner = false
                        errorMessage = "Camera access is needed to scan a server QR code."
                    }
                )
                .ignoresSafeArea()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var validServerURL: URL? {
        AnisetteServerURL.validatedServerURL(serverURLString)
    }

    private func title(for url: String) -> String {
        URL(string: url)?.host ?? "Configured server"
    }

    private func saveCurrentEndpoint() {
        guard let endpoint = validServerURL?.absoluteString,
            !savedServerURLs.contains(endpoint)
        else { return }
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
        latencyMilliseconds = nil
        defer { isChecking = false }
        let started = Date.now
        do {
            let provider = ProvisionedAnisetteProvider(
                serverURL: serverURL,
                vault: environment.credentialVault,
                deviceName: UIDevice.current.name)
            let headers = try await provider.headers()
            latencyMilliseconds = max(0, Int(Date.now.timeIntervalSince(started) * 1_000))
            headerCount = headers.count
            health = AnisetteHealthReport(
                serverURL: serverURL,
                lastSuccessAt: Date.now,
                lastAttemptReachedServer: true)
            let record = AnisetteRecordVault.load(
                serverURL: serverURL,
                vault: environment.credentialVault)
            deviceIdentifier = record?.identifierBase64
        } catch {
            errorMessage = error.localizedDescription
            let reached = !(error is URLError)
            health = AnisetteHealthReport(
                serverURL: serverURL,
                lastSuccessAt: health.lastSuccessAt,
                lastFailure: error.localizedDescription,
                lastAttemptReachedServer: reached)
        }
    }

    @MainActor
    private func applyScannedServer(_ value: String) {
        let scanned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AnisetteServerURL.validatedServerURL(scanned) != nil else {
            errorMessage = "The QR code must contain an HTTPS URL or a LAN HTTP URL without credentials or query data."
            return
        }
        serverURLString = scanned
        errorMessage = nil
        showingScanner = false
    }
}
