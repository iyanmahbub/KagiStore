import Foundation
import KagiStoreKit

/// Reads and writes pairing records on disk, publishing the list.
///
/// Records are opaque payloads plus the metadata the UI shows; the vault
/// file lives beside the rest of the workspace data and is rewritten
/// atomically on every change.
@MainActor
final class PairingStore: ObservableObject {
    @Published private(set) var records: [PairingRecord] = []

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppEnvironment.workspaceDirectory
                .appendingPathComponent("pairing.json")
        }
        reload()
    }

    /// The persisted vault, decoded from disk.
    private struct StoredVault: Codable {
        var records: [PairingRecord]
        var preferredUDID: String?
    }

    func reload() {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(StoredVault.self, from: data) else {
            records = []
            return
        }
        records = stored.records
    }

    private func persist() {
        let stored = StoredVault(records: records,
                                 preferredUDID: records.first?.deviceUDID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(stored) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Imports a pairing plist from Files.
    func importFrom(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            let record = try PairingRecord.importPlist(
                data, origin: url.lastPathComponent)
            if let index = records.firstIndex(where: { $0.id == record.id }) {
                records[index] = record
            } else {
                records.append(record)
            }
            persist()
        } catch {
            StoreLog.shared.error("pairing", "Import failed: \(error.localizedDescription)")
        }
    }

    /// Serializes a record for sharing with other tools.
    func exportData(_ record: PairingRecord) -> Data? {
        try? record.exportPlist()
    }

    func remove(id: String) {
        records.removeAll { $0.id == id }
        persist()
    }

    func setPreferred(_ record: PairingRecord) {
        // Preference is recorded by moving the record to the front; the
        // vault keeps insertion order as its tie-breaker.
        guard let index = records.firstIndex(where: { $0.id == record.id }) else {
            return
        }
        let match = records.remove(at: index)
        records.insert(match, at: 0)
        persist()
    }
}
