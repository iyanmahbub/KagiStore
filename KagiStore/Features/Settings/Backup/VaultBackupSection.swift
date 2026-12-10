// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Security
import Storage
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

    private var isPassphraseValid: Bool {
        passphrase.count >= 12 && passphrase == confirmingPassphrase
    }

    var body: some View {
        Section("Vault Backup") {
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
                    Label("Share .kagibackup", systemImage: "square.and.arrow.up")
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
        }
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
        .alert("Vault Backup", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func exportBackup() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let service = VaultBackupService(
                vault: container.vault,
                knownKeys: { Self.knownVaultKeys() }
            )
            let data = try await service.export(passphrase: passphrase, appVersion: container.configuration.version)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-\(UUID().uuidString.prefix(8)).kagibackup")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            exportURL = url
            passphrase = ""
            confirmingPassphrase = ""
            statusMessage = "Backup created with \(try VaultBackupService.previewKeys(data).count) secrets."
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
            let service = VaultBackupService(vault: container.vault, knownKeys: { Self.knownVaultKeys() })
            let restored = try await service.restore(data, passphrase: passphrase)
            statusMessage = "Restored \(restored) secrets. Re-open certificate screens to refresh cached metadata."
        } catch {
            statusMessage = error.localizedDescription
        }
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
