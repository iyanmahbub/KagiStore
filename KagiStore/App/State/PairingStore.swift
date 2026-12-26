//
//  PairingStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

private struct StoredPairingVault: Codable, Sendable {
    let records: [PairingRecord]
    let preferredUDID: String?
}

private struct PairingStoreLoadResult: Sendable {
    let records: [PairingRecord]
    let errorMessage: String?
}

private enum PairingStoreLoader {
    static func decode(_ data: Data) -> StoredPairingVault? {
        guard data.count <= 1_000_000 else { return nil }
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let stored = try? isoDecoder.decode(StoredPairingVault.self, from: data) {
            return stored
        }
        return try? JSONDecoder().decode(StoredPairingVault.self, from: data)
    }

    static func restore(
        vault: CredentialVault, legacyFileURL: URL,
        vaultKey: String
    ) -> PairingStoreLoadResult {
        do {
            let data = try vault.read(forKey: vaultKey)
            guard let stored = decode(data) else {
                return PairingStoreLoadResult(
                    records: [],
                    errorMessage: "Saved pairing records are unreadable; existing records were left unchanged.")
            }
            return PairingStoreLoadResult(records: stored.records, errorMessage: nil)
        } catch VaultError.notFound {
            // Only a genuine missing key is eligible for legacy migration.
        } catch {
            return PairingStoreLoadResult(
                records: [],
                errorMessage: "Pairing records could not be read from the device Keychain.")
        }

        let legacyData: Data
        do {
            legacyData = try Data(contentsOf: legacyFileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return PairingStoreLoadResult(records: [], errorMessage: nil)
        } catch {
            return PairingStoreLoadResult(
                records: [],
                errorMessage: "The legacy pairing file could not be read; it was left untouched.")
        }
        guard let legacy = decode(legacyData) else {
            return PairingStoreLoadResult(
                records: [],
                errorMessage: "The legacy pairing file is invalid; it was left untouched.")
        }
        do {
            let stored = StoredPairingVault(
                records: legacy.records,
                preferredUDID: legacy.records.first?.deviceUDID)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(stored)
            guard data.count <= 1_000_000 else {
                return PairingStoreLoadResult(
                    records: legacy.records,
                    errorMessage: "Pairing records exceed the Keychain storage limit; the legacy file was left untouched.")
            }
            try vault.store(data, forKey: vaultKey)
            do {
                try FileManager.default.removeItem(at: legacyFileURL)
            } catch {
                return PairingStoreLoadResult(
                    records: legacy.records,
                    errorMessage: "Pairing records migrated, but the legacy file could not be removed.")
            }
            return PairingStoreLoadResult(records: legacy.records, errorMessage: nil)
        } catch {
            return PairingStoreLoadResult(
                records: legacy.records,
                errorMessage: "Pairing records could not be migrated to the device Keychain; the legacy file was left untouched.")
        }
    }
}

/// Reads and writes pairing records in the device-only Keychain and publishes
/// their non-secret display metadata. Imported pairing payloads never live in
/// the workspace JSON file; the old file is read once and removed only after a
/// successful Keychain migration.
@MainActor
final class PairingStore: ObservableObject {
    @Published private(set) var records: [PairingRecord] = []
    @Published var errorMessage: String?
    @Published private(set) var pendingReplacement: PairingRecord?
    private var replacementTargetID: String?

    private let vault: CredentialVault
    private let legacyFileURL: URL
    private let vaultKey = CertificateVaultKeys.pairingRecords
    /// Called after the preferred record changes and has been persisted, so the
    /// single-device identifier older builds used follows the current selection.
    /// It runs only on a successful write; a failed write leaves it untouched.
    private let onSelectionChanged: ((PairingRecord?) -> Void)?
    private var didLoad = false
    private var isLoading = false

    init(
        fileURL: URL? = nil,
        vault: CredentialVault,
        onSelectionChanged: ((PairingRecord?) -> Void)? = nil
    ) {
        self.vault = vault
        self.onSelectionChanged = onSelectionChanged
        self.legacyFileURL =
            fileURL
            ?? AppEnvironment.workspaceDirectory
            .appendingPathComponent("pairing.json")
    }

    /// Restores Keychain state and performs any legacy migration away from
    /// the main actor so a cold launch is not held by synchronous Keychain I/O.
    func reload() async {
        guard !didLoad, !isLoading else { return }
        isLoading = true
        let vault = self.vault
        let legacyFileURL = self.legacyFileURL
        let vaultKey = self.vaultKey
        let result = await Task.detached(priority: .utility) {
            PairingStoreLoader.restore(
                vault: vault,
                legacyFileURL: legacyFileURL,
                vaultKey: vaultKey)
        }.value
        records = result.records
        errorMessage = result.errorMessage
        isLoading = false
        didLoad = result.errorMessage == nil
        if errorMessage != nil {
            StoreLog.shared.notice("pairing", "Saved pairing state could not be fully restored.")
        }
    }

    /// Persists opaque pairing payloads in the device-only Keychain.
    @discardableResult
    private func persist() -> Bool {
        let stored = StoredPairingVault(
            records: records,
            preferredUDID: records.first?.deviceUDID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(stored)
            guard data.count <= 1_000_000 else {
                errorMessage = "Pairing records exceed the Keychain storage limit. Remove an unused record and retry."
                return false
            }
            try vault.store(data, forKey: vaultKey)
            errorMessage = nil
            didLoad = true
            onSelectionChanged?(records.first)
            return true
        } catch {
            errorMessage = "Pairing data could not be saved to the device Keychain."
            StoreLog.shared.error("pairing", errorMessage ?? "Keychain write failed")
            return false
        }
    }

    /// Imports a pairing plist from Files.
    func importFrom(_ url: URL) {
        cancelReplacement()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: PairingRecord.maximumImportSize + 1),
                (1...PairingRecord.maximumImportSize).contains(bytes.count)
            else {
                errorMessage = "The selected pairing record could not be read or is too large."
                return
            }
            data = bytes
        } catch {
            errorMessage = "The selected pairing record could not be read or is too large."
            return
        }
        do {
            let record = try PairingRecord.importPlist(data, origin: url.lastPathComponent)
            errorMessage = nil
            if let existing = records.first(where: { $0.id == record.id }) {
                guard existing.payload != record.payload else {
                    errorMessage = "This exact pairing credential is already stored."
                    return
                }
                // Never replace a stored secret implicitly. The caller must
                // confirm this candidate has the same derived local record identity.
                pendingReplacement = record
                replacementTargetID = existing.id
                return
            }
            let previous = records
            records.append(record)
            if !persist() {
                records = previous
            }
        } catch {
            errorMessage = "The selected file is not a valid pairing record."
            StoreLog.shared.error("pairing", "Pairing record import was rejected.")
        }
    }

    /// Confirms replacement of the matching local credential after an explicit
    /// user decision. Failure restores the existing record unchanged.
    func confirmReplacement() {
        guard let candidate = pendingReplacement,
            let targetID = replacementTargetID,
            let index = records.firstIndex(where: { $0.id == targetID }),
            candidate.id == targetID
        else {
            cancelReplacement()
            return
        }
        pendingReplacement = nil
        replacementTargetID = nil
        let previous = records
        records[index] = candidate
        if !persist() { records = previous }
    }

    func cancelReplacement() {
        pendingReplacement = nil
        replacementTargetID = nil
    }

    /// Serializes a record for explicit user sharing with another tool.
    func exportData(_ record: PairingRecord) -> Data? {
        try? record.exportPlist()
    }

    func remove(id: String) {
        let previous = records
        records.removeAll { $0.id == id }
        if !persist() { records = previous }
    }

    func setPreferred(_ record: PairingRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        let previous = records
        let match = records.remove(at: index)
        records.insert(match, at: 0)
        if !persist() { records = previous }
    }
}
