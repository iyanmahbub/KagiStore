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

    @State private var issuerID = ""
    @State private var keyID = ""
    @State private var privateKeyPEM = ""
    @State private var hasSavedKey = false
    @State private var isImporting = false
    @State private var isChecking = false
    @State private var status: String?
    @State private var showingRemoveConfirmation = false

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

    private func loadSavedKey() {
        guard let saved = try? AppStoreConnectAPIKeyVault(vault: vault).load() else { return }
        issuerID = saved.issuerID
        keyID = saved.keyID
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
            privateKeyPEM = ""
            status = "Connected to Apple's App Store Connect API."
        } catch {
            status = error.localizedDescription
        }
    }

    private func removeSavedKey() {
        do {
            try AppStoreConnectAPIKeyVault(vault: vault).remove()
            hasSavedKey = false
            privateKeyPEM = ""
            status = "The API key was removed from this device."
        } catch {
            status = "The saved API key could not be removed: \(error.localizedDescription)"
        }
    }
}
