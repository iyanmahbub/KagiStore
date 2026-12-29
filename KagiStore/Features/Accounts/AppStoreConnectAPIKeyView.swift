//
//  AppStoreConnectAPIKeyView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// Configures the user's own App Store Connect Team API key. The private key
/// is accepted from Apple's one-time .p8 download and persisted only in the
/// device Keychain after a real, authorized API request succeeds.
struct AppStoreConnectAPIKeyView: View {
    let vault: CredentialVault
    @EnvironmentObject private var signingStore: SigningStore

    @State private var issuerID = ""
    @State private var keyID = ""
    @State private var privateKeyPEM = ""
    @State private var hasSavedKey = false
    @State private var savedIssuerID: String?
    @State private var savedKeyID: String?
    @State private var isImporting = false
    @State private var isChecking = false
    @State private var bundleIdentifier = ""
    @State private var bundleDisplayName = ""
    @State private var registeredBundleResourceID: String?
    @State private var isRegisteringBundleID = false
    @State private var isEnablingAppGroups = false
    @State private var appGroupsEnabled = false
    @State private var identifierStatus: String?
    @State private var distributionStatus: String?
    @State private var status: String?
    @State private var showingRemoveConfirmation = false
    @State private var showingDiscardDistributionRequest = false

    var body: some View {
        Form {
            Section {
                TextField("Issuer ID", text: $issuerID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Key ID", text: $keyID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Choose App Store Connect .p8 key") { isImporting = true }
                if !privateKeyPEM.isEmpty {
                    Label("A new .p8 key is loaded in memory", systemImage: "key.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if hasSavedKey {
                    Label("A key is stored in this device's Keychain", systemImage: "checkmark.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Team API key")
            } footer: {
                Text("Create a Team API key in App Store Connect → Users and Access → Integrations with Certificates, Identifiers & Profiles access. The .p8 file is private and will be stored in this device's Keychain only after verification. It is separate from Apple ID sign-in.")
            }

            Section {
                Button {
                    Task { await verifyAndSave() }
                } label: {
                    if isChecking { ProgressView("Verifying…") }
                    else { Text(hasSavedKey && privateKeyPEM.isEmpty ? "Verify saved API key" : "Verify and save key") }
                }
                .disabled(isChecking || issuerID.isEmpty || keyID.isEmpty
                    || (!hasSavedKey && privateKeyPEM.isEmpty))

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(status.hasPrefix("Connected") ? Theme.success : Theme.warning)
                }
                if hasSavedKey {
                    Button("Remove saved API key", role: .destructive) {
                        showingRemoveConfirmation = true
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Verification performs GET /v1/devices?limit=1 over HTTPS using a short-lived ES256 JWT. Apple ID GrandSlam credentials are not used.")
            }

            Section {
                TextField("Bundle identifier (com.example.app)", text: $bundleIdentifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("App ID display name", text: $bundleDisplayName)
                Button {
                    Task { await registerBundleID() }
                } label: {
                    if isRegisteringBundleID { ProgressView("Registering App ID…") }
                    else { Text("Register or find App ID") }
                }
                .disabled(!canUseSavedAPIKey || isRegisteringBundleID || bundleIdentifier.isEmpty || bundleDisplayName.isEmpty)

                if let registeredBundleResourceID {
                    Label("App ID resource: \(registeredBundleResourceID)", systemImage: "checkmark.seal")
                        .font(.footnote)
                        .textSelection(.enabled)
                    Button {
                        Task { await enableAppGroups() }
                    } label: {
                        if isEnablingAppGroups { ProgressView("Enabling…") }
                        else { Text(appGroupsEnabled ? "App Groups capability enabled" : "Enable App Groups capability") }
                    }
                    .disabled(!canUseSavedAPIKey || isEnablingAppGroups || appGroupsEnabled)
                }
                if let identifierStatus {
                    Text(identifierStatus)
                        .font(.footnote)
                        .foregroundStyle(identifierStatus.hasPrefix("Ready") ? Theme.success : Theme.warning)
                }
            } header: {
                Text("App ID and capability")
            } footer: {
                Text("App ID registration and enabling the App Groups capability use Apple's documented API. The public API does not create or assign individual App Group identifiers; complete that separate step in Certificates, Identifiers & Profiles. This action does not create a provisioning profile or authorize an entitlement by itself.")
            }
            Section {
                if let session = signingStore.nativeAppleSession,
                    let team = signingStore.nativeAppleTeamIdentifier(for: session) {
                    Text("Selected Developer Program team: \(team)")
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    Button {
                        Task {
                            let issued = await signingStore.issueDistributionCertificateWithAppStoreConnect()
                            distributionStatus = issued
                                ? "Ready: Apple issued and KagiStore imported the distribution certificate."
                                : (signingStore.lastError ?? "The distribution certificate could not be issued.")
                        }
                    } label: {
                        if signingStore.isIssuingDistributionCertificate {
                            ProgressView("Issuing distribution certificate…")
                        } else {
                            Text(signingStore.pendingDistributionCertificateRequest?.submissionAttempted == true
                                ? "Check distribution certificate status"
                                : "Issue Apple Distribution certificate")
                        }
                    }
                    .disabled(!canUseSavedAPIKey || signingStore.isIssuingDistributionCertificate)
                    if let pending = signingStore.pendingDistributionCertificateRequest {
                        Text(pending.submissionAttempted
                            ? "The CSR may already have reached Apple. Retry checks certificate inventory only; it will not submit a duplicate request."
                            : "A distribution CSR is saved locally.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Discard pending distribution request", role: .destructive) {
                            showingDiscardDistributionRequest = true
                        }
                    }
                } else {
                    Text("Sign in with an Apple Account and verify a Developer Program team before creating a distribution certificate.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let distributionStatus {
                    Text(distributionStatus)
                        .font(.footnote)
                        .foregroundStyle(distributionStatus.hasPrefix("Ready") ? Theme.success : Theme.warning)
                }
            } header: {
                Text("Distribution certificate")
            } footer: {
                Text("Uses a device-only RSA private key and Apple's App Store Connect certificate endpoint. A free Personal Team cannot issue an Apple Distribution certificate. Ambiguous submissions are reconciled from Apple's certificate inventory without duplicate CSR submission.")
            }
        }
        .navigationTitle("App Store Connect API")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadSavedKey)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): importKey(from: url)
            case .failure(let error): status = "The .p8 file could not be imported: \(error.localizedDescription)"
            }
        }
        .confirmationDialog(
            "Discard the pending distribution certificate request?",
            isPresented: $showingDiscardDistributionRequest,
            titleVisibility: .visible
        ) {
            Button("Discard request and private key", role: .destructive) {
                signingStore.discardPendingDistributionCertificateRequest()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The pending CSR metadata and its device-only Keychain private key will be deleted. Do this only after confirming Apple did not issue a certificate for it.")
        }
        .confirmationDialog(
            "Remove the App Store Connect API key from this device?",
            isPresented: $showingRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove API key", role: .destructive) { removeSavedKey() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local Keychain credential. It does not revoke the key at Apple.")
        }
    }

    private var canUseSavedAPIKey: Bool {
        hasSavedKey && privateKeyPEM.isEmpty
            && savedIssuerID == issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
            && savedKeyID == keyID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadSavedKey() {
        guard let saved = try? AppStoreConnectAPIKeyVault(vault: vault).load() else { return }
        issuerID = saved.issuerID
        keyID = saved.keyID
        savedIssuerID = saved.issuerID
        savedKeyID = saved.keyID
        hasSavedKey = true
    }

    private func importKey(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                url.pathExtension.lowercased() == "p8",
                let size = values.fileSize, size <= 32 * 1_024
            else { throw AppStoreConnectAPIError.invalidCredentials }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 32 * 1_024,
                let pem = String(data: data, encoding: .utf8)
            else { throw AppStoreConnectAPIError.invalidCredentials }
            privateKeyPEM = pem
            status = nil
        } catch {
            privateKeyPEM = ""
            status = "The selected file is not a readable App Store Connect .p8 key: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func verifyAndSave() async {
        isChecking = true
        defer { isChecking = false }
        do {
            let store = AppStoreConnectAPIKeyVault(vault: vault)
            let key: AppStoreConnectAPIKey
            if privateKeyPEM.isEmpty {
                let saved = try store.load()
                guard saved.issuerID == issuerID, saved.keyID == keyID else {
                    throw AppStoreConnectAPIError.invalidCredentials
                }
                key = saved
            } else {
                key = try AppStoreConnectAPIKey(
                    issuerID: issuerID, keyID: keyID, privateKeyPEM: privateKeyPEM)
            }
            try await AppStoreConnectAPI(apiKey: key).validateCredentials()
            if !privateKeyPEM.isEmpty { try store.save(key) }
            hasSavedKey = true
            savedIssuerID = key.issuerID
            savedKeyID = key.keyID
            privateKeyPEM = ""
            status = "Connected to Apple's App Store Connect API."
        } catch {
            status = error.localizedDescription
        }
    }

    @MainActor
    private func registerBundleID() async {
        isRegisteringBundleID = true
        defer { isRegisteringBundleID = false }
        do {
            let apiKey = try configuredSavedAPIKey()
            let bundle = try await AppStoreConnectAPI(apiKey: apiKey).registerBundleIdentifier(
                identifier: bundleIdentifier, name: bundleDisplayName)
            bundleIdentifier = bundle.identifier
            bundleDisplayName = bundle.name
            registeredBundleResourceID = bundle.resourceID
            appGroupsEnabled = false
            identifierStatus = "Ready: \(bundle.identifier) is registered with Apple."
        } catch {
            identifierStatus = error.localizedDescription
        }
    }

    @MainActor
    private func enableAppGroups() async {
        guard let registeredBundleResourceID else { return }
        isEnablingAppGroups = true
        defer { isEnablingAppGroups = false }
        do {
            let apiKey = try configuredSavedAPIKey()
            _ = try await AppStoreConnectAPI(apiKey: apiKey).enableAppGroupsCapability(
                bundleIDResourceID: registeredBundleResourceID)
            appGroupsEnabled = true
            identifierStatus = "Ready: Apple's App Groups capability is enabled for this App ID."
        } catch {
            identifierStatus = error.localizedDescription
        }
    }

    private func configuredSavedAPIKey() throws -> AppStoreConnectAPIKey {
        guard privateKeyPEM.isEmpty else { throw AppStoreConnectAPIError.invalidCredentials }
        let key = try AppStoreConnectAPIKeyVault(vault: vault).load()
        guard key.issuerID == issuerID.trimmingCharacters(in: .whitespacesAndNewlines),
            key.keyID == keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw AppStoreConnectAPIError.invalidCredentials }
        return key
    }

    private func removeSavedKey() {
        do {
            try AppStoreConnectAPIKeyVault(vault: vault).remove()
            hasSavedKey = false
            savedIssuerID = nil
            savedKeyID = nil
            privateKeyPEM = ""
            registeredBundleResourceID = nil
            appGroupsEnabled = false
            identifierStatus = nil
            status = "The API key was removed from this device."
        } catch {
            status = "The saved API key could not be removed: \(error.localizedDescription)"
        }
    }
}
