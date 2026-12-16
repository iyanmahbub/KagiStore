// Copyright (c) KagiStore. All rights reserved.

import Foundation
import LocalAuthentication
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Passphrase-encrypted export and restore of every keychain secret.
struct VaultBackupSection: View {
    let container: AppContainer

    @State private var passphrase = ""
    @State private var confirmingPassphrase = ""
    @State private var exportURL: URL?
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showingImporter = false
    @State private var showingRestorePassphraseAlert = false
    @State private var pendingRestoreURL: URL?
    @State private var restorePassphrase = ""
    @State private var includeRepositories = true
    @State private var includePresets = true
    @State private var includeTweakMetadata = true
    @State private var includePreferences = true
    @State private var decodedBackup: VaultBackupDecodedContents?
    @State private var showingRestoreOptions = false
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredRepoSource.name) private var repositories: [StoredRepoSource]
    @Query(sort: \StoredSigningPreset.name) private var presets: [StoredSigningPreset]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]

    private var isPassphraseValid: Bool {
        passphrase.count >= 12 && passphrase == confirmingPassphrase
    }

    var body: some View {
        Section {
            Toggle("Include repository sources", isOn: $includeRepositories)
            Toggle("Include signing presets", isOn: $includePresets)
            Toggle("Include tweak metadata", isOn: $includeTweakMetadata)
            Toggle("Include app preferences", isOn: $includePreferences)
            SecureField("New backup passphrase (12+ characters)", text: $passphrase)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Confirm passphrase", text: $confirmingPassphrase)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                Task { await exportBackup() }
            } label: {
                Label("Create encrypted backup", systemImage: "lock.doc")
            }
            .disabled(!isPassphraseValid || isWorking)

            if let exportURL {
                ShareLink(item: exportURL) {
                    Label("Share .kgbackup", systemImage: "square.and.arrow.up")
                }
            }

            Button {
                showingImporter = true
            } label: {
                Label("Restore from backup", systemImage: "arrow.counterclockwise")
            }
            .disabled(isWorking)
            .alert("Enter Backup Passphrase", isPresented: $showingRestorePassphraseAlert) {
                SecureField("Passphrase", text: $restorePassphrase)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {
                    clearPendingRestore()
                }
                Button("Restore") {
                    Task { await restorePendingBackup() }
                }
                .disabled(restorePassphrase.isEmpty || isWorking)
            } message: {
                Text("Enter the passphrase used to create this backup.")
            }

            Text(
                "Backups use PBKDF2-SHA256 (210,000 rounds) and AES-GCM. "
                    + "The passphrase is never stored; losing it makes the backup unrecoverable."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Vault Backup") }
        .id("backup.vault")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "kagibackup") ?? .data,
                UTType(filenameExtension: "kgbackup") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            importBackup(result)
        }
        .sheet(isPresented: $showingRestoreOptions) {
            if let decodedBackup {
                BackupRestoreSheet(contents: decodedBackup) { selection in
                    Task { await applyRestore(selection) }
                }
            }
        }
        .alert("Vault Backup", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    @MainActor
    private func exportBackup() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await authenticateVaultAction()
            let knownKeys = Self.knownVaultKeys()
            let service = VaultBackupService(vault: container.vault, knownKeys: { knownKeys })
            let metadata = try SettingsBackupSnapshot.capture(
                repositories: repositories,
                presets: presets,
                tweaks: tweaks,
                selection: SettingsBackupSelection(
                    repositories: includeRepositories,
                    presets: includePresets,
                    tweaks: includeTweakMetadata,
                    preferences: includePreferences
                )
            )
            let metadataData = try JSONEncoder().encode(metadata)
            let data = try await service.export(
                passphrase: passphrase,
                appVersion: container.configuration.version,
                additionalEntries: ["settings.snapshot.v1": metadataData]
            )
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-\(UUID().uuidString.prefix(8)).kgbackup")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            exportURL = url
            passphrase = ""
            confirmingPassphrase = ""
            let secretCount = try VaultBackupService.previewKeys(data)
                .filter { !$0.purposes.contains("app-metadata") }
                .count
            statusMessage = "Encrypted backup created with \(secretCount) Keychain entries and app metadata."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func importBackup(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        guard let url = urls.first else {
            statusMessage = "No backup file was selected."
            return
        }
        restorePassphrase = ""
        pendingRestoreURL = url
        showingRestorePassphraseAlert = true
    }

    @MainActor
    private func restorePendingBackup() async {
        guard let url = pendingRestoreURL, !restorePassphrase.isEmpty else {
            clearPendingRestore()
            return
        }
        let passphrase = restorePassphrase
        clearPendingRestore()
        isWorking = true
        defer { isWorking = false }

        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try BoundedFileReader.read(from: url, maximumSize: 64 * 1_024 * 1_024)
            let knownKeys = Self.knownVaultKeys()
            let service = VaultBackupService(vault: container.vault, knownKeys: { knownKeys })
            decodedBackup = try await service.decodeArchive(data, passphrase: passphrase)
            showingRestoreOptions = true
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func applyRestore(_ selection: BackupRestoreSelection) async {
        guard let decodedBackup else { return }
        isWorking = true
        defer {
            isWorking = false
            self.decodedBackup = nil
            showingRestoreOptions = false
        }
        do {
            try await authenticateVaultAction()
            let restoredSecrets = try await restoreSecrets(from: decodedBackup, selected: selection.vaultSecrets)
            let restoredData = try await restoreSettingsMetadata(from: decodedBackup, selection: selection)
            statusMessage = "Restored \(restoredSecrets) secrets, \(restoredData.repositories) sources, "
                + "\(restoredData.presets) presets, \(restoredData.tweaks) tweak records, and "
                + "\(restoredData.preferences) preferences."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func restoreSecrets(
        from contents: VaultBackupDecodedContents,
        selected: Bool
    ) async throws -> Int {
        guard selected else { return 0 }
        for (key, value) in contents.secrets {
            try await container.vault.save(value, for: key)
        }
        return contents.secrets.count
    }

    @MainActor
    private func restoreSettingsMetadata(
        from contents: VaultBackupDecodedContents,
        selection: BackupRestoreSelection
    ) async throws -> SettingsBackupRestoreCounts {
        guard let data = contents.additionalEntries["settings.snapshot.v1"] else {
            return SettingsBackupRestoreCounts(repositories: 0, presets: 0, tweaks: 0, preferences: 0)
        }
        let snapshot = try JSONDecoder().decode(SettingsBackupSnapshot.self, from: data)
        let restored = try snapshot.apply(
            selection: SettingsBackupSelection(
                repositories: selection.repositories,
                presets: selection.signingPresets,
                tweaks: selection.tweakMetadata,
                preferences: selection.preferences
            ),
            context: modelContext,
            tweakDirectory: container.tweakVaultDirectory
        )
        if selection.preferences {
            await applyRestoredPreferences()
        }
        return restored
    }

    @MainActor
    private func applyRestoredPreferences() async {
        let defaults = UserDefaults.standard
        container.clipboardWatcher.setEnabled(
            defaults.object(forKey: "clipboardWatcherEnabled") as? Bool ?? false
        )
        container.downloads.setLiveActivitiesEnabled(
            defaults.object(forKey: "liveActivitiesEnabled") as? Bool ?? true
        )
        container.autoRefreshScheduler.updateSchedulingState()
        let presetRawValue = defaults.string(forKey: AppTheme.presetStorageKey) ?? ""
        let preset = AppTheme.Preset(rawValue: presetRawValue) ?? .storeBlue
        AppTheme.synchronizeAlternateIcon(for: preset)
        await container.scheduleExpiryReminders()
        await container.indexLibraryForSpotlight()
        let logCapacity = defaults.object(forKey: "diagnosticsLogRetention") as? Int ?? 200
        await container.logger.setCapacity(logCapacity)
    }

    @MainActor
    private func authenticateVaultAction() async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if let error { throw error }
            throw URLError(.userAuthenticationRequired)
        }
        let authorized = try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Authorize access to the encrypted signing vault."
        )
        guard authorized else { throw URLError(.userAuthenticationRequired) }
    }

    private func clearPendingRestore() {
        restorePassphrase = ""
        pendingRestoreURL = nil
        showingRestorePassphraseAlert = false
    }

    /// Keys the app writes into the vault; extend as new secret categories are added.
    private static func knownVaultKeys() -> [String] {
        let preferences = UserDefaults.standard
        guard let list = preferences.stringArray(forKey: "vaultKnownKeys") else { return [] }
        return list
    }
}
