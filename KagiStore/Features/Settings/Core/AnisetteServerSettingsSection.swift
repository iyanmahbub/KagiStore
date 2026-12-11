// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI

private struct SettingsAnisetteProbeResult: Sendable {
    let health: AnisetteServerHealth
    let record: AnisetteProvisioningRecord
}

/// Persisted Anisette presets and verified custom-server configuration.
struct AnisetteServerSettingsSection: View {
    let container: AppContainer

    @AppStorage("anisetteServerMode") private var savedMode = "default"
    @AppStorage("anisetteServerPresetIndex") private var savedPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") private var savedCustomURL = ""
    @AppStorage("anisetteRequestTimeoutSeconds") private var timeoutSeconds = 30

    @State private var selectedMode = "default"
    @State private var selectedPresetIndex = 0
    @State private var customURLDraft = ""
    @State private var isVerifying = false
    @State private var serverHealth: AnisetteServerHealth?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var selectedServerURLs: [URL] {
        switch selectedMode {
        case "preset":
            let presets = AnisetteServerCatalog.serverURLStrings
            guard presets.indices.contains(selectedPresetIndex) else { return [] }
            return [presets[selectedPresetIndex]].compactMap(AnisetteServerCatalog.validatedServerURL)
        case "custom":
            return Self.validatedHTTPSURL(customURLDraft).map { [$0] } ?? []
        default:
            let configured = container.configuration.anisetteServerURL?.absoluteString
            let candidates = AnisetteServerCatalog.serverURLs(forSelection: configured)
            return candidates.isEmpty ? [AppleIDSigningService.defaultAnisetteURL] : candidates
        }
    }

    private var selectedServerURL: URL? { selectedServerURLs.first }

    var body: some View {
        Section {
            Picker("Connection mode", selection: $selectedMode) {
                Text("Automatic").tag("default")
                Text("Presets").tag("preset")
                Text("Custom").tag("custom")
            }
            .pickerStyle(.segmented)

            if selectedMode == "preset" {
                Picker("Anisette preset", selection: $selectedPresetIndex) {
                    ForEach(Array(AnisetteServerCatalog.serverURLStrings.enumerated()), id: \.offset) { index, _ in
                        Text(Self.presetTitle(at: index)).tag(index)
                    }
                }
            } else if selectedMode == "custom" {
                TextField("HTTPS Anisette server URL", text: $customURLDraft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !customURLDraft.isEmpty && Self.validatedHTTPSURL(customURLDraft) == nil {
                    Label(
                        "Enter an HTTPS URL without credentials, query, or fragment.",
                        systemImage: "exclamationmark.triangle"
                    )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if let selectedServerURL {
                LabeledContent("Selected server", value: selectedServerURL.host ?? "HTTPS")
            }
            Stepper("Request timeout: \(timeoutSeconds) seconds", value: $timeoutSeconds, in: 10...60, step: 10)

            HStack {
                Button {
                    Task { await verifyAndSave() }
                } label: {
                    if isVerifying {
                        Label("Verifying…", systemImage: "hourglass")
                    } else {
                        Label("Verify & Save", systemImage: "checkmark.shield")
                    }
                }
                .disabled(isVerifying || selectedServerURL == nil)

                Spacer(minLength: 8)

                Button("Reset", role: .destructive, action: resetPreferences)
                    .disabled(isVerifying)
            }

            if let serverHealth {
                Label(
                    "Server verified · Anisette \(serverHealth.protocolVersion.uppercased())",
                    systemImage: "checkmark.circle.fill"
                )
                    .foregroundStyle(.green)
                LabeledContent("Machine headers", value: serverHealth.hasMachineHeaders ? "Available" : "Missing")
                LabeledContent("Provisioning state", value: serverHealth.isProvisioned ? "Reusable" : "Not provisioned")
                Text(serverHealth.clientInfo)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                Text(serverHealth.userAgent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Anisette v3")
        } footer: {
            Text(
                "Verify & Save probes the selected HTTPS endpoint and stores its updated provisioning record "
                    + "in the device Keychain for reuse by Apple ID sign-in."
            )
        }
        .id("core.anisette")
        .onAppear(perform: loadSavedPreferences)
        .onChange(of: selectedMode) { _, _ in
            serverHealth = nil
            statusMessage = nil
            errorMessage = nil
        }
        .onChange(of: selectedPresetIndex) { _, _ in
            serverHealth = nil
            statusMessage = nil
            errorMessage = nil
        }
        .onChange(of: customURLDraft) { _, _ in
            serverHealth = nil
            statusMessage = nil
            errorMessage = nil
        }
    }

    @MainActor
    private func verifyAndSave() async {
        let candidates = selectedServerURLs
        guard !isVerifying, !candidates.isEmpty else { return }
        isVerifying = true
        serverHealth = nil
        statusMessage = nil
        errorMessage = nil
        defer { isVerifying = false }

        var lastError: (any Error)?
        for serverURL in candidates {
            let existingRecord = await AnisetteRecordVault.load(serverURL: serverURL, vault: container.vault)
            do {
                let result = try await probe(
                    serverURL: serverURL,
                    existingRecord: existingRecord,
                    timeout: timeoutSeconds
                )
                try await AnisetteRecordVault.save(result.record, serverURL: serverURL, vault: container.vault)
                savedMode = selectedMode
                if selectedMode == "preset" {
                    savedPresetIndex = selectedPresetIndex
                    savedCustomURL = serverURL.absoluteString
                } else if selectedMode == "custom" {
                    savedCustomURL = serverURL.absoluteString
                }
                serverHealth = result.health
                statusMessage = "The endpoint responded and its machine headers are reusable for sign-in."
                return
            } catch {
                lastError = error
            }
        }
        errorMessage = lastError?.localizedDescription
    }

    @MainActor
    private func probe(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?,
        timeout: Int
    ) async throws -> SettingsAnisetteProbeResult {
        let signer = container.appleIDSigner
        return try await withThrowingTaskGroup(of: SettingsAnisetteProbeResult.self) { group in
            group.addTask {
                let result = try await signer.checkAnisetteServer(
                    serverURL: serverURL,
                    existingRecord: existingRecord,
                    requestTimeout: TimeInterval(timeout)
                )
                return SettingsAnisetteProbeResult(health: result.health, record: result.updatedRecord)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(Int64(timeout)))
                throw URLError(.timedOut)
            }
            guard let result = try await group.next() else { throw URLError(.unknown) }
            group.cancelAll()
            return result
        }
    }

    @MainActor
    private func loadSavedPreferences() {
        if savedMode == "selfHosted" {
            savedMode = "custom"
        }
        selectedMode = ["default", "preset", "custom"].contains(savedMode) ? savedMode : "default"
        timeoutSeconds = min(max(timeoutSeconds, 10), 60)
        selectedPresetIndex = AnisetteServerCatalog.serverURLStrings.indices.contains(savedPresetIndex)
            ? savedPresetIndex
            : 0
        customURLDraft = savedCustomURL
    }

    @MainActor
    private func resetPreferences() {
        savedMode = "default"
        savedPresetIndex = 0
        savedCustomURL = ""
        timeoutSeconds = 30
        selectedMode = "default"
        selectedPresetIndex = 0
        customURLDraft = ""
        serverHealth = nil
        statusMessage = "Anisette preferences reset to Automatic. Saved Keychain session records are retained."
        errorMessage = nil
    }

    private static func presetTitle(at index: Int) -> String {
        switch index {
        case 0: "Primary Server (Default)"
        case 1: "Secondary Server (macOS)"
        case 2: "Tertiary Server"
        default: "Server \(index + 1)"
        }
    }

    private static func validatedHTTPSURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        return url
    }
}
