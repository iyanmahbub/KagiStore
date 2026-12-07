// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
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
            && app.archiveURL != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Installed App") {
                    LabeledContent("App", value: app.name)
                    LabeledContent("Bundle ID", value: app.bundleIdentifier)
                    if let expirationDate = app.expirationDate {
                        LabeledContent(
                            "Current expiry",
                            value: expirationDate.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                }

                Section("Apple Developer Account") {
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
                }

                Section("Trusted Device") {
                    if pairingFiles.isEmpty {
                        Text(
                            "Import a classic Lockdown pairing record in the Games tab. "
                                + "Remote Pairing records are not supported by this profile-renewal transport."
                        )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Pairing record", selection: $selectedPairingFileURL) {
                            ForEach(pairingFiles, id: \.absoluteString) { url in
                                Text(url.lastPathComponent).tag(Optional(url))
                            }
                        }
                    }
                    TextField("Device UDID (must match pairing)", text: $deviceUDID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Text("The target UDID is taken from the selected pairing record; an entered UDID must match it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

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
            var lockdownFiles: [URL] = []
            for url in storedFiles {
                guard let record = try? await container.pairingFileStore.readRecord(from: url),
                      record.format == .lockdown else { continue }
                lockdownFiles.append(url)
            }
            pairingFiles = lockdownFiles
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

    @MainActor
    private func renewProfiles() async {
        guard !isRenewing,
              let account = selectedAccount,
              let selectedPairingFileURL,
              let archiveURL = app.archiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "Choose a local signed IPA, Apple ID account, and trusted pairing record."
            return
        }
        isRenewing = true
        statusMessage = nil
        defer { isRenewing = false }

        do {
            guard let credentialData = try await container.vault.data(
                for: CertificateVaultKeys.appleIDCredentials(account.id)
            ) else {
                throw KagiError.unavailable("The selected Apple ID session is missing from Keychain.")
            }
            let credentials = try JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credentialData)
            let pairing = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            guard let resolvedUDID = UDIDMatcher.normalizeUDID(pairing.deviceIdentifier),
                  !resolvedUDID.isEmpty else {
                throw KagiError.invalidInput(
                    "Choose a classic Lockdown pairing record that includes the target device UDID."
                )
            }
            if let enteredUDID = UDIDMatcher.normalizeUDID(deviceUDID),
               enteredUDID != resolvedUDID {
                throw KagiError.invalidInput("The entered UDID does not match the selected pairing record's device.")
            }
            guard let certificate = OCSPRevocationChecker.extractCertificatesFromPKCS12(
                data: credentials.p12Data,
                password: credentials.p12Password
            )?.leaf else {
                throw KagiError.invalidInput("The Apple ID session does not contain a readable signing certificate.")
            }

            let embeddedProfiles = try EmbeddedProvisioningProfileReader.read(from: archiveURL)
            var anisetteRecord = await AnisetteRecordVault.load(
                serverURL: account.anisetteServerURL,
                vault: container.vault
            )
            var replacementByAppID: [String: Data] = [:]
            var tunnelProfiles: [AFCTunnelProfileRenewal] = []
            var renewedExpirationDates: [Date] = []

            for embedded in embeddedProfiles {
                let portalAppID = Self.portalAppIdentifier(
                    in: embedded.profileData,
                    teamIdentifier: credentials.summary.teamIdentifier,
                    fallback: app.bundleIdentifier
                )
                let replacement: Data
                if let cached = replacementByAppID[portalAppID] {
                    replacement = cached
                } else {
                    let downloaded = try await container.appleIDSigner.downloadExistingDevelopmentProfile(
                        bundleIdentifier: portalAppID,
                        deviceUDID: resolvedUDID,
                        credentials: credentials,
                        existingAnisetteRecord: anisetteRecord
                    )
                    replacement = downloaded.profileData
                    anisetteRecord = downloaded.anisetteRecord
                    try await AnisetteRecordVault.save(
                        downloaded.anisetteRecord,
                        serverURL: account.anisetteServerURL,
                        vault: container.vault
                    )
                    replacementByAppID[portalAppID] = replacement
                }
                try ProfileRenewalValidator.validate(
                    currentProfileData: embedded.profileData,
                    replacementProfileData: replacement,
                    bundleIdentifier: embedded.bundleIdentifier,
                    deviceUDID: resolvedUDID,
                    signingCertificate: certificate
                )
                let replacementProfile = try MobileProvisionParser.propertyList(from: replacement)
                if let expiration = replacementProfile["ExpirationDate"] as? Date {
                    renewedExpirationDates.append(expiration)
                }
                tunnelProfiles.append(AFCTunnelProfileRenewal(
                    bundleIdentifier: embedded.bundleIdentifier,
                    profileData: replacement
                ))
            }

            let tunnel = AFCTunnelInstaller(transport: AFCDeviceTransport())
            try await tunnel.renewProfiles(tunnelProfiles, pairingData: pairing.data)
            guard let renewedExpiry = renewedExpirationDates.min() else {
                throw KagiError.unavailable("Apple returned no profile expiration date.")
            }
            app.expirationDate = renewedExpiry
            app.signedAt = .now
            try modelContext.save()
            statusMessage = "Renewed \(tunnelProfiles.count) provisioning profile(s) in place. "
                + "The existing app and its data were not reinstalled."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private static func portalAppIdentifier(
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
