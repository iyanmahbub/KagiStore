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
    @State private var poolProbeSummary: String?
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
                    Button {
                        guard !savedServerURLs.isEmpty else {
                            errorMessage = "Save at least one trusted endpoint before selecting Auto."
                            return
                        }
                        serverURLString = "auto"
                        errorMessage = nil
                        poolProbeSummary = "Sign-in will try your saved endpoints and fail over when one is unavailable."
                    } label: {
                        Label("Use saved endpoint pool (Auto)", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(savedServerURLs.isEmpty)
                    Text("Auto uses only endpoints you saved. KagiStore does not silently trust a public server.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                        Button {
                            Task { await checkSavedServerPool() }
                        } label: {
                            HStack {
                                Label("Find fastest healthy server", systemImage: "speedometer")
                                Spacer()
                                if isChecking { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(isChecking)
                    }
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
                if let poolProbeSummary {
                    Section("Server pool") {
                        Text(poolProbeSummary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
            StoreLog.shared.capture(
                error, category: "anisette", context: "Anisette endpoint validation")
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
    private func checkSavedServerPool() async {
        guard !isChecking else { return }
        let candidates =
            ([validServerURL].compactMap { $0 }
                + savedServerURLs.compactMap { AnisetteServerURL.validatedServerURL($0) })
        let pool = AnisetteServerPool()
        var seen = Set<String>()
        let endpoints = Array(
            candidates.filter {
                seen.insert($0.absoluteString).inserted
            }.prefix(pool.maximumCandidateCount))
        guard !endpoints.isEmpty else {
            errorMessage = "Add at least one valid Anisette endpoint before testing the pool."
            return
        }

        isChecking = true
        errorMessage = nil
        poolProbeSummary = nil
        defer { isChecking = false }

        // Provision sequentially: parallel requests could race while a server
        // creates or renews this device's machine-identity record.
        var results: [AnisetteServerProbeResult] = []
        var headerCounts: [URL: Int] = [:]
        var failures = 0
        for endpoint in endpoints {
            let started = Date.now
            do {
                let provider = ProvisionedAnisetteProvider(
                    serverURL: endpoint,
                    vault: environment.credentialVault,
                    deviceName: UIDevice.current.name)
                let headers = try await provider.headers()
                let latency = max(0, Int(Date.now.timeIntervalSince(started) * 1_000))
                let outcome: AnisetteServerProbeResult.Outcome =
                    latency <= pool.maximumProbeLatencyMilliseconds ? .healthy : .tooSlow
                results.append(
                    AnisetteServerProbeResult(
                        endpoint: endpoint,
                        latencyMilliseconds: latency,
                        outcome: outcome))
                headerCounts[endpoint] = headers.count
            } catch {
                StoreLog.shared.capture(
                    error, category: "anisette", context: "Anisette endpoint pool probe")
                failures += 1
                results.append(
                    AnisetteServerProbeResult(
                        endpoint: endpoint,
                        latencyMilliseconds: nil,
                        outcome: .unhealthy))
            }
        }

        let ordered = pool.orderedHealthyEndpoints(from: results)
        guard let fastest = ordered.first,
            let result = results.first(where: { $0.endpoint == fastest })
        else {
            latencyMilliseconds = nil
            headerCount = nil
            deviceIdentifier = nil
            poolProbeSummary =
                "No saved endpoint returned a complete Anisette identity within the \(pool.maximumProbeLatencyMilliseconds)-ms latency limit."
            errorMessage =
                failures == endpoints.count
                ? "Every saved Anisette endpoint failed. Check the URLs and server availability."
                : "The saved endpoints responded, but none met the health and latency requirements."
            return
        }

        serverURLString = fastest.absoluteString
        latencyMilliseconds = result.latencyMilliseconds
        headerCount = headerCounts[fastest]
        let record = AnisetteRecordVault.load(
            serverURL: fastest,
            vault: environment.credentialVault)
        deviceIdentifier = record?.identifierBase64
        health = AnisetteHealthReport(
            serverURL: fastest,
            lastSuccessAt: Date.now,
            lastAttemptReachedServer: true)
        poolProbeSummary =
            "Selected \(fastest.host ?? "the fastest endpoint") at \(result.latencyMilliseconds ?? 0) ms. \(ordered.count) healthy; \(failures) failed; \(endpoints.count - ordered.count - failures) too slow."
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
