import Foundation
import KagiStoreKit

/// Reads and writes the pairing vault on disk, publishing the list.
@MainActor
final class PairingStore: ObservableObject {
    @Published private(set) var records: [PairingRecord] = []

    private let vault: PairingVault

    init(vault: PairingVault = PairingVault()) {
        self.vault = vault
        reload()
    }

    func reload() {
        records = vault.list().sorted { $0.displayName < $1.displayName }
    }

    func importFrom(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            _ = try vault.importFrom(data)
            reload()
        } catch {
            StoreLog.shared.error("pairing", "Import failed: \(error.localizedDescription)")
        }
    }

    func export(_ record: PairingRecord) -> PairingPayload? {
        try? vault.export(record)
    }

    func remove(at index: Int) {
        guard records.indices.contains(index) else { return }
        vault.delete(recordID: records[index].id)
        reload()
    }

    /// Whether the record is ready to open a link.
    var connectedCount: Int {
        records.filter(\.isPaired).count
    }
}

/// Environment object the pairing detail sheet observes for a live link.
@MainActor
final class PairingEnvironment: ObservableObject {
    @Published var activeConnection: DeviceConnection?
}
