//
//  BackupView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// Passphrase-protected backup and restore for portable KagiStore data.
/// Private-key archives only leave the app inside the authenticated envelope.
struct BackupView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var signingStore: SigningStore

    @State private var passwordMode: PasswordPrompt.Mode = .export
    @State private var showingPasswordPrompt = false
    @State private var showingImporter = false
    @State private var showingLegacyWarning = false
    @State private var showingRestoreConfirmation = false
    @State private var pendingContents: BackupBundle.Contents?
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var shareItems: [Any]?

    private static let maximumBackupSize: Int64 = 512 * 1024 * 1024

    var body: some View {
        Form {
            Section {
                LabeledContent("Sources", value: "\(sourceStore.records.count)")
                LabeledContent("Signing identities", value: "\(signingStore.identities.count)")
                LabeledContent("Profiles", value: "\(signingStore.profiles.count)")
            } header: {
                Text("This device")
            }

            Section {
                Button {
                    passwordMode = .export
                    showingPasswordPrompt = true
                } label: {
                    Label("Create encrypted backup", systemImage: "lock.doc")
                }
                .disabled(isWorking)

                Button {
                    showingImporter = true
                } label: {
                    Label("Restore backup…", systemImage: "arrow.down.doc")
                }
                .disabled(isWorking)

                if isWorking {
                    LabeledContent("Working") { ProgressView() }
                }
            } header: {
                Text("Backup & Restore")
            } footer: {
                Text(
                    "The backup includes sources, settings, provisioning profiles, and signing identities. It is encrypted with AES-GCM and a passphrase-derived key. KagiStore never stores that passphrase. Keep it somewhere safe; a forgotten passphrase cannot be recovered."
                )
            }

            Section {
                Label("Encrypted backups can be saved in Files or shared with another device.", systemImage: "checkmark.shield")
                Label(
                    "Restore validates the archive and verifies every included provisioning profile before changing local state.",
                    systemImage: "checkmark.shield")
            } header: {
                Text("Security")
            }
        }
        .navigationTitle("Backup & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data]
        ) { result in
            guard case .success(let url) = result else { return }
            Task { await readBackup(from: url) }
        }
        .sheet(isPresented: $showingPasswordPrompt) {
            PasswordPrompt(mode: passwordMode) { password in
                showingPasswordPrompt = false
                switch passwordMode {
                case .export:
                    Task { await createBackup(password: password) }
                case .restore:
                    Task { await decryptBackup(password: password) }
                }
            }
            .presentationDetents([.medium])
        }
        .sheet(
            isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )
        ) {
            if let shareItems {
                ShareSheet(items: shareItems)
            }
        }
        .confirmationDialog("This backup is not encrypted", isPresented: $showingLegacyWarning) {
            Button("Restore unencrypted backup", role: .destructive) {
                showingLegacyWarning = false
                restorePendingContents()
            }
            Button("Cancel", role: .cancel) { pendingContents = nil }
        } message: {
            Text(
                "Older KagiStore backups may contain signing private keys and their passwords in readable form. Continue only if you trust the selected file and its source."
            )
        }
        .confirmationDialog("Restore this backup?", isPresented: $showingRestoreConfirmation) {
            Button("Restore", role: .destructive) {
                restorePendingContents()
            }
            Button("Cancel", role: .cancel) { pendingContents = nil }
        } message: {
            Text(restoreDescription)
        }
        .alert(
            "Backup",
            isPresented: Binding(
                get: { statusMessage != nil },
                set: { if !$0 { statusMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var restoreDescription: String {
        guard let pendingContents else { return "No backup is ready to restore." }
        var changes: [String] = []
        if !pendingContents.sourcesJSON.isEmpty { changes.append("replace the source list") }
        if !pendingContents.settingsJSON.isEmpty { changes.append("replace preferences") }
        if !pendingContents.certificates.isEmpty {
            changes.append("add \(pendingContents.certificates.count) signing identity record(s)")
        }
        return changes.isEmpty
            ? "The backup has no restorable data."
            : "This will \(changes.joined(separator: " and ")). Existing certificates are not deleted."
    }

    private func createBackup(password: String) async {
        guard password.count >= 12 else {
            statusMessage = "Choose a passphrase with at least 12 characters."
            return
        }
        isWorking = true
        defer { isWorking = false }

        do {
            let contents = BackupBundle.Contents(
                sourcesJSON: try sourceStore.backupRecordsJSON(),
                settingsJSON: try JSONEncoder().encode(settingsStore.configuration),
                certificates: signingStore.exportableCertificates())
            let data = try await Task.detached(priority: .userInitiated) {
                let archive = try BackupBundle.encode(contents)
                let envelope = try BackupEnvelope.seal(archive, password: password)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return try encoder.encode(envelope)
            }.value
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "")
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-backup-\(stamp).kagistorebackup")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            shareItems = [url]
            statusMessage = "Encrypted backup created. Store it with your passphrase; KagiStore cannot recover a forgotten passphrase."
        } catch {
            statusMessage = "The encrypted backup could not be created: \(error.localizedDescription)"
        }
    }

    private func readBackup(from url: URL) async {
        let hasScope = url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                let size = values.fileSize,
                size > 0,
                Int64(size) <= Self.maximumBackupSize
            else {
                throw BackupBundle.BackupError.undecodable("file is empty, too large, or not a regular file")
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if let envelope = try? JSONDecoder().decode(BackupEnvelope.self, from: data),
                envelope.version == BackupEnvelope.passwordVersion
            {
                pendingEnvelopeData = data
                passwordMode = .restore
                showingPasswordPrompt = true
                return
            }
            let contents = try BackupBundle.decode(data)
            try validate(contents)
            pendingContents = contents
            showingLegacyWarning = true
        } catch {
            statusMessage = "That backup could not be opened: \(error.localizedDescription)"
        }
    }

    @State private var pendingEnvelopeData: Data?

    private func decryptBackup(password: String) async {
        guard let data = pendingEnvelopeData else {
            statusMessage = "The selected backup is no longer available. Select it again."
            return
        }
        isWorking = true
        defer {
            isWorking = false
            pendingEnvelopeData = nil
        }
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                let envelope = try JSONDecoder().decode(BackupEnvelope.self, from: data)
                let plaintext = try envelope.open(password: password)
                return try BackupBundle.decode(plaintext)
            }.value
            try validate(contents)
            pendingContents = contents
            showingRestoreConfirmation = true
        } catch {
            statusMessage = "The passphrase was incorrect or the backup is damaged: \(error.localizedDescription)"
        }
    }

    /// Validate every non-secret component and require authenticated
    /// provisioning profiles before any existing store is changed.
    private func validate(_ contents: BackupBundle.Contents) throws {
        if !contents.sourcesJSON.isEmpty {
            _ = try JSONDecoder().decode([SourceRecord].self, from: contents.sourcesJSON)
        }
        if !contents.settingsJSON.isEmpty {
            _ = try JSONDecoder().decode(StoreConfiguration.self, from: contents.settingsJSON)
        }
        for certificate in contents.certificates {
            let identity = try PKCS12Identity.importFrom(
                certificate.p12,
                password: certificate.password)
            if let profileData = certificate.profile {
                let profile = try ProvisioningProfile.parse(profileData)
                guard profile.signatureVerified else {
                    throw ProvisioningProfile.ProfileError.invalidSignature
                }
                guard
                    try DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER, in: profileData)
                else {
                    throw StoreError.profileUnavailable(
                        "a backed-up profile does not authorize its signing certificate")
                }
                guard let team = identity.teamIdentifier,
                    profile.teamIdentifiers.contains(team),
                    profile.applicationSeed == team
                else {
                    throw StoreError.profileUnavailable(
                        "a backed-up profile and signing certificate have different teams")
                }
            }
        }
    }

    private func restorePendingContents() {
        guard let contents = pendingContents else { return }
        pendingContents = nil
        do {
            let previousSources = try sourceStore.backupRecordsJSON()
            let previousConfiguration = settingsStore.configuration
            var sourcesApplied = false
            var imported = 0
            do {
                if !contents.sourcesJSON.isEmpty {
                    try sourceStore.restoreRecords(from: contents.sourcesJSON)
                    sourcesApplied = true
                }
                if !contents.settingsJSON.isEmpty {
                    let configuration = try JSONDecoder().decode(
                        StoreConfiguration.self, from: contents.settingsJSON)
                    try settingsStore.restoreConfiguration(configuration)
                }
                imported = try signingStore.restoreCertificates(contents.certificates)
            } catch {
                var rollbackErrors: [String] = []
                if sourcesApplied {
                    do { try sourceStore.restoreRecords(from: previousSources) } catch {
                        rollbackErrors.append("sources: \(error.localizedDescription)")
                    }
                }
                if settingsStore.configuration != previousConfiguration {
                    do { try settingsStore.restoreConfiguration(previousConfiguration) } catch {
                        rollbackErrors.append("settings: \(error.localizedDescription)")
                    }
                }
                let rollbackDetail =
                    rollbackErrors.isEmpty
                    ? " Previous source and settings state was restored."
                    : " Rollback also failed for \(rollbackErrors.joined(separator: ", "))."
                statusMessage =
                    "Restore was rolled back because local data could not be saved: \(error.localizedDescription).\(rollbackDetail)"
                return
            }

            let restoredParts = [
                contents.sourcesJSON.isEmpty ? nil : "sources",
                contents.settingsJSON.isEmpty ? nil : "settings",
                contents.certificates.isEmpty ? nil : "\(imported)/\(contents.certificates.count) identities",
            ].compactMap { $0 }
            statusMessage = "Restored \(restoredParts.joined(separator: ", ")). Existing certificate records were retained."
        } catch {
            statusMessage = "Restore stopped before completion: \(error.localizedDescription)"
        }
    }
}

private struct PasswordPrompt: View {
    enum Mode: Equatable {
        case export
        case restore
    }

    let mode: Mode
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""

    private var valid: Bool {
        switch mode {
        case .export:
            password.count >= 12 && password == confirmation
        case .restore:
            !password.isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $password)
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if mode == .export {
                        SecureField("Confirm passphrase", text: $confirmation)
                            .textContentType(.newPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("Use at least 12 characters. A longer, unique passphrase is safer.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(
                        mode == .export
                            ? "KagiStore does not save the passphrase. You need it to restore this file."
                            : "The passphrase is used only to decrypt this backup on this device.")
                }
            }
            .navigationTitle(mode == .export ? "Encrypt backup" : "Unlock backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .export ? "Encrypt" : "Unlock") {
                        onSubmit(password)
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}
