// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

/// Fast renewal installs replacement profiles over an existing trusted pairing, without uploading an IPA.
struct ProfileRenewalSheet: View {
    let app: StoredLibraryApp
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var selectedAccountID: UUID?
    @State private var pairingFiles: [URL] = []
    @State private var selectedPairingFileURL: URL?
    @State private var isRenewing = false
    @State private var statusMessage: String?

    private var selectedAccount: StoredAppleIDAccount? {
        appleIDAccounts.first { $0.id == selectedAccountID }
    }

    private var canRenew: Bool {
        app.originKind == "signed"
            && app.signedViaAppleID
            && selectedAccountID != nil
            && selectedPairingFileURL != nil
            && app.resolvedArchiveURL != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App", value: app.name)
                    LabeledContent("Bundle ID", value: app.bundleIdentifier)
                    if let expirationDate = app.expirationDate {
                        LabeledContent(
                            "Current expiry",
                            value: expirationDate.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                } header: { Text("Installed App") }

                Section {
                    if appleIDAccounts.isEmpty {
                        Text("Connect the Apple ID that owns this app's existing App ID.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Account", selection: $selectedAccountID) {
                            ForEach(appleIDAccounts) { account in
                                Text("\(account.appleIDEmail) · \(account.teamIdentifier)")
                                    .tag(Optional(account.id))
                            }
                        }
                    }
                } header: { Text("Apple Developer Account") }

                Section {
                    if pairingFiles.isEmpty {
                        Text("Import a trusted pairing record in the Games tab to renew profiles.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Pairing record", selection: $selectedPairingFileURL) {
                            ForEach(pairingFiles, id: \.absoluteString) { url in
                                Text(url.lastPathComponent).tag(Optional(url))
                            }
                        }
                    }
                    Text("Classic Lockdown and Remote Pairing records automatically use the supported device transport for in-place profile renewal.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("Device UDID (must match pairing)", text: $deviceUDID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Text("The target UDID is taken from the selected pairing record; an entered UDID must match it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Trusted Device") }

                Section {
                    Text(
                        "Downloads replacement profiles for existing App IDs and installs them "
                            + "through the trusted device tunnel. "
                            + "No IPA is uploaded or reinstalled, and the installed app container is left untouched. "
                            + "Refresh proceeds only when the same certificate, device, team, and "
                            + "existing entitlements remain authorized."
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if isRenewing { ProgressView("Refreshing provisioning profiles…") }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(statusMessage.hasPrefix("Renewed") ? .green : .red)
                    }
                } header: {
                    Text("Fast In-Place Profile Renewal")
                }
            }
            .navigationTitle("Renew Profiles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await renewProfiles() }
                    } label: {
                        if isRenewing { ProgressView() } else { Text("Renew") }
                    }
                    .disabled(!canRenew || isRenewing)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .task {
                await loadPairingFiles()
                selectAccountForApp()
            }
        }
    }

    @MainActor
    private func loadPairingFiles() async {
        do {
            let storedFiles = try await container.pairingFileStore.records()
            var supportedFiles: [URL] = []
            for url in storedFiles {
                guard let record = try? await container.pairingFileStore.readRecord(from: url),
                      (try? PairingTransportSelector.select(
                        for: record,
                        targetOSVersion: record.deviceMetadata?.operatingSystemVersion
                      )) != nil else { continue }
                supportedFiles.append(url)
            }
            pairingFiles = supportedFiles
            if selectedPairingFileURL == nil {
                selectedPairingFileURL = pairingFiles.first
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func selectAccountForApp() {
        guard selectedAccountID == nil else { return }
        let email = app.signingIdentityName?
            .split(separator: "(")
            .last
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ") ")) }
        let matchingAccounts = appleIDAccounts.filter {
            $0.appleIDEmail.caseInsensitiveCompare(email ?? "") == .orderedSame
        }
        if matchingAccounts.count == 1 {
            selectedAccountID = matchingAccounts[0].id
        } else if appleIDAccounts.count == 1 {
            selectedAccountID = appleIDAccounts[0].id
        }
    }

}

private struct ProfileRenewalInputs {
    let account: StoredAppleIDAccount
    let credentials: AppleIDDeveloperCredentials
    let pairing: PairingFileRecord
    let deviceUDID: String
    let signingCertificate: Data
    let embeddedProfiles: [EmbeddedProvisioningProfile]
    let initialAnisetteRecord: AnisetteProvisioningRecord?
    let fallbackBundleIdentifier: String
}

private struct ReplacementDownload {
    let profileData: Data
    let cachedProfiles: [String: Data]
    let anisetteRecord: AnisetteProvisioningRecord?
}

private struct ProfileRenewalResult {
    let tunnelProfiles: [AFCTunnelProfileRenewal]
    let earliestExpiration: Date
}

private extension ProfileRenewalSheet {
    @MainActor
    func renewProfiles() async {
        guard !isRenewing,
              let account = selectedAccount,
              let selectedPairingFileURL,
              let archiveURL = app.resolvedArchiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "Choose a local signed IPA, Apple ID account, and trusted pairing record."
            return
        }
        isRenewing = true
        statusMessage = nil
        defer { isRenewing = false }

        do {
            let inputs = try await loadRenewalInputs(
                account: account,
                pairingFileURL: selectedPairingFileURL,
                archiveURL: archiveURL
            )
            let result = try await prepareRenewalProfiles(inputs)
            try await installRenewedProfiles(result, pairing: inputs.pairing)
        } catch {
            let mapped = InstallErrorMapper.map(error)
            await container.diagnostics.record(
                domain: .library,
                operation: "profile-renewal",
                stage: "failed",
                severity: .error,
                errorCode: mapped.rawCode,
                humanSummary: mapped.title,
                technicalDetail: "\(mapped.reason) Next step: \(mapped.nextStep)"
            )
            statusMessage = mapped.category == .other
                ? error.localizedDescription
                : "\(mapped.title): \(mapped.reason) Next step: \(mapped.nextStep) Raw code: \(mapped.rawCode)"
        }
    }

    @MainActor
    func loadRenewalInputs(
        account: StoredAppleIDAccount,
        pairingFileURL: URL,
        archiveURL: URL
    ) async throws -> ProfileRenewalInputs {
        guard let credentialData = try await container.vault.data(
            for: CertificateVaultKeys.appleIDCredentials(account.id)
        ) else {
            throw KagiError.unavailable("The selected Apple ID session is missing from Keychain.")
        }
        let credentials = try JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credentialData)
        let pairing = try await container.pairingFileStore.readRecord(from: pairingFileURL)
        guard let resolvedUDID = UDIDMatcher.normalizeUDID(pairing.deviceIdentifier),
              !resolvedUDID.isEmpty else {
            throw KagiError.invalidInput(
                "Choose a trusted pairing record that includes the target device UDID."
            )
        }
        if let enteredUDID = UDIDMatcher.normalizeUDID(deviceUDID), enteredUDID != resolvedUDID {
            throw KagiError.invalidInput("The entered UDID does not match the selected pairing record's device.")
        }
        guard let certificate = OCSPRevocationChecker.extractCertificatesFromPKCS12(
            data: credentials.p12Data,
            password: credentials.p12Password
        )?.leaf else {
            throw KagiError.invalidInput("The Apple ID session does not contain a readable signing certificate.")
        }
        let embeddedProfiles = try EmbeddedProvisioningProfileReader.read(from: archiveURL)
        let anisetteRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        return ProfileRenewalInputs(
            account: account,
            credentials: credentials,
            pairing: pairing,
            deviceUDID: resolvedUDID,
            signingCertificate: certificate,
            embeddedProfiles: embeddedProfiles,
            initialAnisetteRecord: anisetteRecord,
            fallbackBundleIdentifier: app.bundleIdentifier
        )
    }

    @MainActor
    func prepareRenewalProfiles(_ inputs: ProfileRenewalInputs) async throws -> ProfileRenewalResult {
        var cachedProfiles: [String: Data] = [:]
        var anisetteRecord = inputs.initialAnisetteRecord
        var tunnelProfiles: [AFCTunnelProfileRenewal] = []
        var expirationDates: [Date] = []

        for embedded in inputs.embeddedProfiles {
            let downloaded = try await downloadReplacementProfile(
                for: embedded,
                inputs: inputs,
                cachedProfiles: cachedProfiles,
                anisetteRecord: anisetteRecord
            )
            cachedProfiles = downloaded.cachedProfiles
            anisetteRecord = downloaded.anisetteRecord
            if let expiration = try validateReplacement(downloaded.profileData, for: embedded, inputs: inputs) {
                expirationDates.append(expiration)
            }
            tunnelProfiles.append(AFCTunnelProfileRenewal(
                bundleIdentifier: embedded.bundleIdentifier,
                profileData: downloaded.profileData
            ))
        }

        guard let earliestExpiration = expirationDates.min() else {
            throw KagiError.unavailable("Apple returned no profile expiration date.")
        }
        return ProfileRenewalResult(
            tunnelProfiles: tunnelProfiles,
            earliestExpiration: earliestExpiration
        )
    }

    @MainActor
    func downloadReplacementProfile(
        for embedded: EmbeddedProvisioningProfile,
        inputs: ProfileRenewalInputs,
        cachedProfiles: [String: Data],
        anisetteRecord: AnisetteProvisioningRecord?
    ) async throws -> ReplacementDownload {
        let portalAppID = Self.portalAppIdentifier(
            in: embedded.profileData,
            teamIdentifier: inputs.credentials.summary.teamIdentifier,
            fallback: inputs.fallbackBundleIdentifier
        )
        if let cached = cachedProfiles[portalAppID] {
            return ReplacementDownload(
                profileData: cached,
                cachedProfiles: cachedProfiles,
                anisetteRecord: anisetteRecord
            )
        }
        let downloaded = try await container.appleIDSigner.downloadExistingDevelopmentProfile(
            bundleIdentifier: portalAppID,
            deviceUDID: inputs.deviceUDID,
            credentials: inputs.credentials,
            existingAnisetteRecord: anisetteRecord,
            requestTimeout: container.anisetteRequestTimeout
        )
        try await AnisetteRecordVault.save(
            downloaded.anisetteRecord,
            serverURL: inputs.account.anisetteServerURL,
            vault: container.vault
        )
        var updatedCache = cachedProfiles
        updatedCache[portalAppID] = downloaded.profileData
        return ReplacementDownload(
            profileData: downloaded.profileData,
            cachedProfiles: updatedCache,
            anisetteRecord: downloaded.anisetteRecord
        )
    }

    func validateReplacement(
        _ replacement: Data,
        for embedded: EmbeddedProvisioningProfile,
        inputs: ProfileRenewalInputs
    ) throws -> Date? {
        try ProfileRenewalValidator.validate(
            currentProfileData: embedded.profileData,
            replacementProfileData: replacement,
            bundleIdentifier: embedded.bundleIdentifier,
            deviceUDID: inputs.deviceUDID,
            signingCertificate: inputs.signingCertificate
        )
        let replacementProfile = try MobileProvisionParser.propertyList(from: replacement)
        return replacementProfile["ExpirationDate"] as? Date
    }

    @MainActor
    func installRenewedProfiles(
        _ result: ProfileRenewalResult,
        pairing: PairingFileRecord
    ) async throws {
        let tunnel = AFCTunnelInstaller(transport: AFCDeviceTransport())
        try await tunnel.renewProfiles(result.tunnelProfiles, pairingData: pairing.data)
        app.expirationDate = result.earliestExpiration
        app.signedAt = .now
        try modelContext.save()
        statusMessage = "Renewed \(result.tunnelProfiles.count) provisioning profile(s) in place. "
            + "The existing app and its data were not reinstalled."
    }

    static func portalAppIdentifier(
        in profileData: Data,
        teamIdentifier: String,
        fallback: String
    ) -> String {
        guard let profile = try? MobileProvisionParser.propertyList(from: profileData),
              let entitlements = profile["Entitlements"] as? [String: Any],
              let applicationIdentifier = entitlements["application-identifier"] as? String else {
            return fallback
        }
        let prefix = "\(teamIdentifier)."
        guard applicationIdentifier.hasPrefix(prefix) else { return fallback }
        let identifier = String(applicationIdentifier.dropFirst(prefix.count))
        guard !identifier.isEmpty, !identifier.contains("*") else { return fallback }
        return identifier
    }
}
