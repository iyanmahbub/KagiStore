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
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var appearanceStore: AppearanceStore
    @EnvironmentObject private var pairingStore: PairingStore

    @State private var passwordMode: PasswordPrompt.Mode = .export
    @State private var showingPasswordPrompt = false
    @State private var showingImporter = false
    @State private var showingLegacyWarning = false
    @State private var showingRestoreConfirmation = false
    @State private var pendingContents: BackupBundle.Contents?
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var shareItems: [Any]?

    // `.kagivault`: one sealed file with sources, certificates, pairing records
    // and preferences. It is a separate flow from the older backup because the
    // passphrase has to arrive before the file is written, and because a vault
    // is handed to Files rather than shared through the activity sheet.
    @State private var vaultIntent: VaultIntent?
    @State private var showingVaultPrompt = false
    @State private var importIntent: ImportIntent = .backup
    @State private var showingVaultExporter = false
    @State private var vaultDocument: KagiVaultDocument?
    @State private var pendingVaultData: Data?
    @State private var pendingVaultRestore: KagiVaultArchive.Payload?
    @State private var showingVaultRestoreConfirmation = false

    private static let maximumBackupSize: Int64 = 512 * 1024 * 1024

    var body: some View {
        Form {
            Section {
                LabeledContent("Sources", value: "\(sourceStore.records.count)")
                LabeledContent("Signing identities", value: "\(signingStore.identities.count)")
                LabeledContent("Profiles", value: "\(signingStore.profiles.count)")
                LabeledContent("Pairing records", value: "\(pairingStore.records.count)")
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
                    importIntent = .backup
                    showingImporter = true
                } label: {
                    Label("Restore backup…", systemImage: "arrow.down.doc")
                }
                .disabled(isWorking)

                Button {
                    beginVaultExport()
                } label: {
                    Label("Export .kagivault", systemImage: "lock.shield")
                }
                .disabled(isWorking)
                .accessibilityIdentifier("backup.exportVault")

                Button {
                    importIntent = .vault
                    showingImporter = true
                } label: {
                    Label("Import .kagivault…", systemImage: "lock.open.doc")
                }
                .disabled(isWorking)
                .accessibilityIdentifier("backup.importVault")

                if isWorking {
                    LabeledContent("Working") { ProgressView() }
                }
            } header: {
                Text("Backup & Restore")
            } footer: {
                Text(
                    "The encrypted vault includes sources, settings, provisioning profiles, signing identities, pairing records, appearance preferences and persistent per-app tweak payloads with their assignments. It is encrypted with AES-GCM and a passphrase-derived key. KagiStore never stores that passphrase. Keep it somewhere safe; a forgotten passphrase cannot be recovered."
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
        // A vault opened from Files arrives through the environment; this screen
        // asks for its passphrase the moment it is on screen.
        .task {
            guard let data = environment.pendingVaultBytes else { return }
            environment.pendingVaultBytes = nil
            pendingVaultData = data
            vaultIntent = .restore
            showingVaultPrompt = true
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .kagiVaultFile]
        ) { result in
            guard case .success(let url) = result else { return }
            // One picker for both formats: the file's own header decides which
            // reader opens it, so a person never has to know which button is
            // "the right one" for the file they have.
            Task { await handleImportedFile(url) }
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
        .fileExporter(
            isPresented: $showingVaultExporter,
            document: vaultDocument,
            contentType: .kagiVaultFile,
            defaultFilename: KagiVaultArchive.suggestedFileName()
        ) { result in
            vaultDocument = nil
            switch result {
            case .success(let url):
                statusMessage =
                    "Vault written to \(url.lastPathComponent). Keep the passphrase: KagiStore cannot recover it."
            case .failure(let error):
                statusMessage = "The vault could not be written: \(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showingVaultPrompt) {
            PasswordPrompt(mode: vaultIntent == .export ? .export : .restore) { password in
                showingVaultPrompt = false
                switch vaultIntent {
                case .export:
                    Task { await createVault(password: password) }
                case .restore:
                    Task { await decryptVault(password: password) }
                case nil:
                    break
                }
            }
            .presentationDetents([.medium])
        }
        .confirmationDialog(
            "Restore this vault?",
            isPresented: $showingVaultRestoreConfirmation
        ) {
            Button("Restore", role: .destructive) {
                applyPendingVault()
            }
            Button("Cancel", role: .cancel) { pendingVaultRestore = nil }
        } message: {
            Text(vaultRestoreDescription)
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
            if pendingVaultRestore != nil {
                Button("Retry Vault Restore") {
                    statusMessage = nil
                    applyPendingVault()
                }
            } else if pendingContents != nil {
                Button("Retry Restore") {
                    statusMessage = nil
                    showingRestoreConfirmation = true
                }
            }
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

    // MARK: - .kagivault

    /// What a picked file is going to be read as.
    private enum ImportIntent: Equatable {
        case backup
        case vault
    }

    /// What the passphrase prompt is for.
    private enum VaultIntent: Equatable {
        case export
        case restore
    }

    private var vaultRestoreDescription: String {
        guard let payload = pendingVaultRestore else {
            return "No vault is ready to restore."
        }
        var parts: [String] = []
        if !payload.backupBundle.isEmpty {
            if let contents = try? BackupBundle.decode(payload.backupBundle) {
                if !contents.sourcesJSON.isEmpty { parts.append("replace the source list") }
                if !contents.settingsJSON.isEmpty { parts.append("replace preferences") }
                if !contents.certificates.isEmpty {
                    parts.append("add \(contents.certificates.count) signing identity record(s)")
                }
            }
        }
        if !payload.pairingRecords.isEmpty {
            parts.append("add \(payload.pairingRecords.count) pairing record(s)")
        }
        if !payload.preferences.isEmpty { parts.append("apply the saved appearance") }
        if let tweakArchive = payload.tweakVaultArchive, !tweakArchive.isEmpty {
            parts.append("restore persistent per-app tweak payloads and their assignments")
        }
        return parts.isEmpty
            ? "The vault has no restorable data."
            : "This will \(parts.joined(separator: ", ")). Nothing is deleted."
    }

    private func beginVaultExport() {
        vaultIntent = .export
        showingVaultPrompt = true
    }

    /// Builds and seals the vault off the main actor.
    ///
    /// The payload is assembled here because the stores are main-actor bound;
    /// the PBKDF2 derivation and AES-GCM seal then run detached so 210,000
    /// iterations never land on a frame.
    private func createVault(password: String) async {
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
            let pairings = pairingStore.records.compactMap { record -> KagiVaultArchive.PairingEntry? in
                guard let data = pairingStore.exportData(record) else { return nil }
                let label = "\(record.deviceName)-\(record.identityKind.rawValue)"
                return KagiVaultArchive.PairingEntry(label: label, data: data)
            }
            var preferences = KagiVaultArchive.Preferences(
                visualTheme: appearanceStore.visualTheme.rawValue,
                fontFamily: appearanceStore.fontFamily.rawValue,
                fontScale: appearanceStore.fontScale,
                animationsEnabled: appearanceStore.animationsEnabled,
                userTintHex: appearanceStore.userTintHex)
            preferences.configurationJSON = try JSONEncoder().encode(settingsStore.configuration)
            let payload = KagiVaultArchive.Payload(
                backupBundle: try BackupBundle.encode(contents),
                pairingRecords: pairings,
                preferences: preferences,
                tweakVaultArchive: try environment.packageOptionsStore.exportPersistentTweakVaultArchive())
            let sealed = try await Task.detached(priority: .userInitiated) {
                try KagiVaultArchive.seal(payload, password: password)
            }.value
            vaultDocument = KagiVaultDocument(data: sealed)
            showingVaultExporter = true
        } catch {
            statusMessage = "The vault could not be created: \(error.localizedDescription)"
        }
    }

    /// Decides, from the bytes, which reader opens a picked file.
    private func handleImportedFile(_ url: URL) async {
        let hasScope = url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            statusMessage = "That file could not be read."
            return
        }
        if KagiVaultArchive.isVault(data) || importIntent == .vault {
            guard KagiVaultArchive.isVault(data) else {
                statusMessage = "That file is not a KagiStore vault."
                return
            }
            pendingVaultData = data
            vaultIntent = .restore
            showingVaultPrompt = true
            return
        }
        await readBackup(from: url)
    }

    private func decryptVault(password: String) async {
        guard let data = pendingVaultData else {
            statusMessage = "The selected vault is no longer available. Select it again."
            return
        }
        isWorking = true
        defer {
            isWorking = false
            pendingVaultData = nil
        }
        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try KagiVaultArchive.open(data, password: password)
            }.value
            // Validate the bundle exactly as the older path does, before a single
            // store is touched.
            if !payload.backupBundle.isEmpty {
                try validate(BackupBundle.decode(payload.backupBundle))
            }
            if let tweakArchive = payload.tweakVaultArchive {
                try environment.packageOptionsStore.validatePersistentTweakVaultArchive(tweakArchive)
            }
            pendingVaultRestore = payload
            showingVaultRestoreConfirmation = true
        } catch {
            statusMessage = "\(error.localizedDescription)"
        }
    }

    /// Applies the validated bundle first. Pairing credentials are then committed
    /// as a single Keychain batch, and appearance is published only after both
    /// persistence steps succeed. This is not a cross-store transaction: if the
    /// pairing Keychain write fails, the already-restored bundle is reported.
    private func applyPendingVault() {
        guard let payload = pendingVaultRestore else { return }
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        if !payload.backupBundle.isEmpty {
            do {
                pendingContents = try BackupBundle.decode(payload.backupBundle)
            } catch {
                statusMessage = "The vault's backup bundle could not be read: \(error.localizedDescription)"
                return
            }
            guard restorePendingContents(allowExistingWork: true) else { return }
        }
        do {
            try applyVaultConfiguration(payload.preferences)
        } catch {
            statusMessage =
                payload.backupBundle.isEmpty
                ? "Vault configuration could not be saved; pairing records and appearance were not changed: \(error.localizedDescription)"
                : "The backup bundle was restored, but the vault configuration could not be saved; pairing records and appearance were not changed: \(error.localizedDescription)"
            return
        }
        if let tweakArchive = payload.tweakVaultArchive {
            do {
                try environment.packageOptionsStore.restorePersistentTweakVaultArchive(tweakArchive)
            } catch {
                statusMessage =
                    "The backup bundle and configuration were restored, but persistent tweak payloads could not be restored: \(error.localizedDescription)"
                return
            }
        }
        do {
            let restoredPairings = try pairingStore.restoreVaultRecords(
                payload.pairingRecords.map { (label: $0.label, data: $0.data) })
            applyVaultAppearance(payload.preferences)
            pendingVaultRestore = nil
            var restoredParts: [String] = []
            if !payload.backupBundle.isEmpty { restoredParts.append("backup bundle") }
            if !payload.preferences.isEmpty { restoredParts.append("preferences") }
            if restoredPairings > 0 {
                restoredParts.append("\(restoredPairings) pairing record(s)")
            }
            if let tweakArchive = payload.tweakVaultArchive, !tweakArchive.isEmpty {
                restoredParts.append("persistent per-app tweak payloads and assignments")
            }
            statusMessage =
                "Vault restored: \(restoredParts.isEmpty ? "no changes" : restoredParts.joined(separator: ", ")). Existing credentials were retained."
        } catch {
            statusMessage =
                payload.backupBundle.isEmpty
                ? "Vault pairing restore failed; no pairing records or appearance changes were applied: \(error.localizedDescription)"
                : "The backup bundle, configuration and tweak archive were restored, but pairing records and appearance were not applied: \(error.localizedDescription)"
        }
    }

    private func applyVaultConfiguration(_ preferences: KagiVaultArchive.Preferences) throws {
        guard let configurationJSON = preferences.configurationJSON else { return }
        let configuration = try JSONDecoder().decode(
            StoreConfiguration.self, from: configurationJSON)
        try settingsStore.restoreConfiguration(configuration)
    }

    private func applyVaultAppearance(_ preferences: KagiVaultArchive.Preferences) {
        if let raw = preferences.visualTheme, let theme = VisualTheme(rawValue: raw) {
            appearanceStore.setVisualTheme(theme)
        }
        if let raw = preferences.fontFamily, let family = ThemeFontFamily(rawValue: raw) {
            appearanceStore.setFontFamily(family)
        }
        if let scale = preferences.fontScale {
            appearanceStore.setFontScale(scale)
        }
        if let animations = preferences.animationsEnabled {
            appearanceStore.setAnimationsEnabled(animations)
        }
        if let hex = preferences.userTintHex {
            appearanceStore.setUserTint(hex: hex)
        }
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
                    profile.matches(teamIdentifier: team)
                else {
                    throw StoreError.profileUnavailable(
                        "a backed-up profile and signing certificate have different teams")
                }
            }
        }
    }

    @discardableResult
    private func restorePendingContents(allowExistingWork: Bool = false) -> Bool {
        guard let contents = pendingContents else { return false }
        guard !isWorking || allowExistingWork else { return false }
        let ownsWorkState = !isWorking
        if ownsWorkState { isWorking = true }
        defer { if ownsWorkState { isWorking = false } }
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
                return false
            }

            let restoredParts = [
                contents.sourcesJSON.isEmpty ? nil : "sources",
                contents.settingsJSON.isEmpty ? nil : "settings",
                contents.certificates.isEmpty ? nil : "\(imported)/\(contents.certificates.count) identities",
            ].compactMap { $0 }
            pendingContents = nil
            statusMessage = "Restored \(restoredParts.joined(separator: ", ")). Existing certificate records were retained."
            return true
        } catch {
            statusMessage = "Restore stopped before completion: \(error.localizedDescription)"
            return false
        }
    }
}

/// The exported `.kagivault` as a `FileDocument`.
///
/// The bytes are already sealed when this value is built, so the document holds
/// ciphertext and nothing else: writing it can never leak a plaintext secret,
/// and no code path keeps a decrypted copy alive for the exporter.
struct KagiVaultDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.kagiVaultFile] }
    static var writableContentTypes: [UTType] { [.kagiVaultFile] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension UTType {
    /// `.kagivault`, resolved by extension so the format works without an
    /// Info.plist document declaration, with `.data` as the fallback on systems
    /// that refuse an unknown extension lookup.
    static var kagiVaultFile: UTType {
        UTType(filenameExtension: KagiVaultArchive.fileExtension) ?? .data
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
