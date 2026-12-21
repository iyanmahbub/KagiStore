import Foundation
import KagiStoreKit

/// Reads and writes pairing records in the device-only Keychain and publishes
/// their non-secret display metadata. Imported pairing payloads never live in
/// the workspace JSON file; the old file is read once and removed only after a
/// successful Keychain migration.
@MainActor
final class PairingStore: ObservableObject {
    @Published private(set) var records: [PairingRecord] = []
    @Published var errorMessage: String?

    private let vault: CredentialVault
    private let legacyFileURL: URL
    private let vaultKey = CertificateVaultKeys.pairingRecords

    init(fileURL: URL? = nil, vault: CredentialVault) {
        self.vault = vault
        self.legacyFileURL = fileURL ?? AppEnvironment.workspaceDirectory
            .appendingPathComponent("pairing.json")
        reload()
    }

    /// The persisted vault, decoded from the Keychain first.
    private struct StoredVault: Codable {
        var records: [PairingRecord]
        var preferredUDID: String?
    }

    func reload() {
        do {
            let data = try vault.read(forKey: vaultKey)
            guard let stored = decode(data) else {
                errorMessage = "Saved pairing records are unreadable; existing records were left unchanged."
                StoreLog.shared.error("pairing", "Stored pairing records could not be decoded.")
                return
            }
            records = stored.records
            errorMessage = nil
            return
        } catch VaultError.notFound {
            // Only a genuine missing key is eligible for legacy migration.
        } catch {
            errorMessage = "Pairing records could not be read from the device Keychain."
            StoreLog.shared.error("pairing", "Keychain read failed.")
            return
        }

        // Migrate the old plaintext file only when the key is genuinely
        // absent. Keep the file if the Keychain write or cleanup fails.
        let legacyData: Data
        do {
            legacyData = try Data(contentsOf: legacyFileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = []
            errorMessage = nil
            return
        } catch {
            errorMessage = "The legacy pairing file could not be read; it was left untouched."
            StoreLog.shared.error("pairing", "Legacy pairing file could not be read.")
            return
        }
        guard let legacy = decode(legacyData) else {
            errorMessage = "The legacy pairing file is invalid; it was left untouched."
            StoreLog.shared.error("pairing", "Legacy pairing data could not be decoded.")
            return
        }
        records = legacy.records
        guard persist() else { return }
        do {
            try FileManager.default.removeItem(at: legacyFileURL)
        } catch {
            errorMessage = "Pairing records migrated, but the legacy file could not be removed."
            StoreLog.shared.notice("pairing", "Legacy pairing file remains after migration.")
        }
    }

    private func decode(_ data: Data) -> StoredVault? {
        guard data.count <= 1_000_000 else { return nil }
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let stored = try? isoDecoder.decode(StoredVault.self, from: data) { return stored }
        // The legacy workspace JSON used JSONEncoder's numeric Date format.
        return try? JSONDecoder().decode(StoredVault.self, from: data)
    }

    /// Persists opaque pairing payloads in the device-only Keychain.
    @discardableResult
    private func persist() -> Bool {
        let stored = StoredVault(records: records,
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
            return true
        } catch {
            errorMessage = "Pairing data could not be saved to the device Keychain."
            StoreLog.shared.error("pairing", errorMessage ?? "Keychain write failed")
            return false
        }
    }

    /// Imports a pairing plist from Files.
    func importFrom(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), (1...1_000_000).contains(data.count) else {
            errorMessage = "The selected pairing record could not be read or is too large."
            return
        }
        do {
            let record = try PairingRecord.importPlist(data, origin: url.lastPathComponent)
            let previous = records
            if let index = records.firstIndex(where: { $0.id == record.id }) {
                records[index] = record
            } else {
                records.append(record)
            }
            if !persist() {
                records = previous
            }
        } catch {
            errorMessage = "The selected file is not a valid pairing record."
            StoreLog.shared.error("pairing", "Pairing record import was rejected.")
        }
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
