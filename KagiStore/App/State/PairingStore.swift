//
//  PairingStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import CryptoKit

private struct StoredPairingVault: Codable, Sendable {
    let records: [PairingRecord]
    let preferredUDID: String?
}

/// A stored record and the reasons it cannot be used, for the screen that lists it.
struct PairingRecordAttention: Identifiable, Sendable {
    let record: PairingRecord
    let issues: [PairingKeySetAudit.Issue]
    var id: String { record.id }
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

    /// The next step for the current message, when one can be named.
    ///
    /// Computed rather than stored: `errorMessage` is written from a dozen
    /// places, and a second piece of state that could drift away from it would
    /// be worse than none at all.
    var errorRemedy: String? {
        errorMessage.flatMap(AccountFailureRemedy.guidance(for:))
    }
    @Published private(set) var pendingReplacement: PairingRecord?
    /// What KagiStore knows about devices, derived from the credentials it holds.
    ///
    /// Not persisted on purpose: it is rebuilt from the vault whenever the records
    /// change, so the two cannot end up telling different stories about which devices
    /// exist. Connection evidence lives only as long as the app's memory, which is
    /// honest — no session has ever confirmed anything, so there is nothing to keep.
    @Published private(set) var deviceRegistry = DeviceRegistry()
    /// What the last reconciliation changed, for callers that want to say so.
    @Published private(set) var deviceChanges: DeviceRegistry.Reconciliation?
    /// Devices still listed although their last pairing credential is gone.
    @Published private(set) var deviceNotice: String?
    /// What the key-set audit said about each record it examined, keyed by record.
    ///
    /// Only records whose original bytes were available are audited, which in practice
    /// means the ones imported in this session: a restored record's stored payload is a
    /// re-encoding, and reporting a re-encoding's shape as the device's would be a
    /// diagnosis of the wrong bytes. An unaudited record is unknown, not bad.
    @Published private(set) var recordAudits: [String: PairingKeySetAudit.Report] = [:]
    private var replacementTargetID: String?
    /// Present only when an explicit re-pairing operation produced a new
    /// M5-authenticated peer pin for the same stable local record identity.
    private var pendingReplacementTrustPin: RemotePairingPeerTrustPin?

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
        reconcileDevices()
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

    /// Loads the stable self-pairing host identity from the device-only Keychain,
    /// creating it exactly once when no identity has been stored. Losing this
    /// identity would invalidate every peer's Pair-Verify pin and Bonjour authTag.
    /// Creates a fresh host signing identity for each new Settings Pair-Setup.
    /// Reusing the prior identifier/key makes iOS treat this as an already-known
    /// host and may request Pair-Verify instead of showing a new setup code.
    /// The install-scoped altIRK remains stable, while every run gets a fresh
    /// identifier, Ed25519 key, and virtual host metadata.
    func makeSelfPairingHostIdentity(
        name: String,
        model: String
    ) async throws -> RemotePairingPairSetupHostIdentity {
        if !didLoad { await reload() }
        guard didLoad else { throw VaultError.platformUnavailable }

        let altIRKKey = "pairing.self-host-alt-irk.v1"
        let legacyIdentityKey = "pairing.self-host-identity.v1"
        var retainedAltIRK: Data?

        func readOptional(_ key: String) throws -> Data? {
            do {
                return try vault.read(forKey: key)
            } catch VaultError.notFound {
                return nil
            } catch {
                throw VaultError.platformUnavailable
            }
        }

        if let stored = try readOptional(altIRKKey), stored.count == 16 {
            retainedAltIRK = stored
        }

        // Migrate only the advertisement IRK from older persisted host
        // identities. Never reuse their signing key or account identifier for
        // a new Pair-Setup run. A Keychain access failure is not treated as a
        // missing key, because silently rotating the IRK would orphan peers.
        if retainedAltIRK == nil,
            let stored = try readOptional(legacyIdentityKey),
            let previous = try? RemotePairingPairSetupHostIdentity(
                persistentRepresentation: stored)
        {
            retainedAltIRK = previous.altIRK
        }

        // Earlier builds stored the host IRK only in the last self-pairing
        // record. Reuse that non-signing advertisement key during migration.
        if retainedAltIRK == nil,
            let previousRecord =
                records
                .filter({
                    $0.format == .remotePairing
                        && $0.identityKind == .deviceIdentifier
                        && $0.originDescription == "Computer-free RemotePairing Pair-Setup"
                })
                .max(by: { $0.createdAt < $1.createdAt }),
            let plist = try? PropertyListSerialization.propertyList(
                from: previousRecord.payload, options: [], format: nil),
            let values = plist as? [String: Any],
            let previousAltIRK = values["alt_irk"] as? Data,
            previousAltIRK.count == 16
        {
            retainedAltIRK = previousAltIRK
        }

        let altIRK: Data
        if let retainedAltIRK {
            altIRK = retainedAltIRK
        } else {
            var generator = SystemRandomNumberGenerator()
            altIRK = Data(
                (0..<16).map {
                    _ in UInt8.random(in: .min ... .max, using: &generator)
                })
        }

        do {
            try vault.store(altIRK, forKey: altIRKKey)
            try? vault.delete(forKey: legacyIdentityKey)
        } catch {
            throw VaultError.platformUnavailable
        }
        return try RemotePairingPairSetupHostIdentity(
            name: name,
            model: model,
            altIRK: altIRK)
    }

    /// Persists a newly completed, cryptographically authenticated self-pairing
    /// result and its peer trust pin. If the record write fails, the previous
    /// pin is restored so a half-paired credential set is never published.
    @discardableResult
    func storeSelfPairing(_ result: RemotePairingPairSetupSession.Result) -> Bool {
        let record = result.pairingRecord
        guard record.format == .remotePairing,
            record.identityKind == .deviceIdentifier,
            record.deviceUDID == result.peerProof.deviceUDID,
            record.remotePairingPeerIdentifier == result.peerProof.peerIdentifier,
            record.remotePairingPeerPublicKey == result.peerProof.publicKey,
            record.remotePairingPeerAltIRK != nil
        else {
            errorMessage = "The self-pairing result does not contain a matching device identity."
            return false
        }

        do {
            let pin = try RemotePairingPeerTrustPin.confirm(after: result.peerProof)
            let localTrustStore = RemotePairingPeerTrustStore(vault: vault)
            let previousLocalPin = try? localTrustStore.load(deviceUDID: record.deviceUDID)
            let previousRecords = records
            if let existing = records.first(where: { $0.id == record.id }) {
                guard existing.payload != record.payload else {
                    // Repeating the same authenticated Pair-Setup is idempotent.
                    // Re-stage the exact credential/pin so a prior app-group
                    // handoff failure can be repaired without another record row.
                    do {
                        try localTrustStore.save(pin)
                        let shared = try RemotePairingSharedCredentialStore()
                        try shared.stage(pairingRecord: record, trustPin: pin)
                        errorMessage = nil
                        return true
                    } catch RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable {
                        try localTrustStore.save(pin)
                        errorMessage =
                            "Pairing is saved locally, but the shared Keychain entitlement is unavailable. Packet Tunnel connection remains disabled."
                        return true
                    } catch {
                        if let previousLocalPin {
                            try? localTrustStore.save(previousLocalPin)
                        } else {
                            try? localTrustStore.remove(deviceUDID: record.deviceUDID)
                        }
                        throw error
                    }
                }
                // The same host identity has now paired with a changed peer
                // credential. Never replace either secret without an explicit
                // confirmation; carry the M5 proof-derived pin with the candidate.
                pendingReplacement = record
                replacementTargetID = existing.id
                pendingReplacementTrustPin = pin
                errorMessage = nil
                return false
            }

            // The shared Keychain group is needed by the Packet Tunnel extension.
            // Pairing itself can still be retained locally when that optional
            // entitlement is unavailable, but direct transport will remain gated.
            let sharedStore: RemotePairingSharedCredentialStore?
            do {
                sharedStore = try RemotePairingSharedCredentialStore()
            } catch RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable {
                sharedStore = nil
            }
            let previousSharedRecord = try? sharedStore?.loadPairingRecord(deviceUDID: record.deviceUDID)
            let previousSharedPin = try? sharedStore?.loadTrustPin(deviceUDID: record.deviceUDID)

            if let sharedStore {
                try sharedStore.stage(pairingRecord: record, trustPin: pin)
            }
            do {
                try localTrustStore.save(pin)
                records.append(record)
                guard persist() else {
                    records = previousRecords
                    throw VaultError.platformUnavailable
                }
            } catch {
                do {
                    if let sharedStore {
                        if let previousSharedRecord, let previousSharedPin {
                            try sharedStore.stage(
                                pairingRecord: previousSharedRecord,
                                trustPin: previousSharedPin)
                        } else {
                            try sharedStore.remove(deviceUDID: record.deviceUDID)
                        }
                    }
                    if let previousLocalPin {
                        try localTrustStore.save(previousLocalPin)
                    } else {
                        try? localTrustStore.remove(deviceUDID: record.deviceUDID)
                    }
                } catch {
                    errorMessage = "The new pairing credential could not be saved and the previous trust state could not be restored."
                    return false
                }
                throw error
            }
            reconcileDevices()
            if sharedStore == nil {
                errorMessage =
                    "Pairing was saved locally. The shared Keychain entitlement is unavailable, so Packet Tunnel connection is not enabled."
            }
            return true
        } catch {
            errorMessage = "The authenticated self-pairing credential could not be stored securely."
            StoreLog.shared.error("pairing", "Self-pairing credential persistence failed.")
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
            if let report = try? PairingKeySetAudit.audit(data) {
                recordAudits[record.id] = report
            }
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
            } else {
                reconcileDevices()
            }
        } catch {
            errorMessage = "The selected file is not a valid pairing record."
            StoreLog.shared.error("pairing", "Pairing record import was rejected.")
        }
    }

    /// Restores a vault batch as one Keychain transaction. Every payload is parsed
    /// before the published records are changed; conflicting replacements are
    /// rejected rather than silently overwriting a locally stored credential.
    @discardableResult
    func restoreVaultRecords(_ entries: [(label: String, data: Data)]) throws -> Int {
        guard !entries.isEmpty else { return 0 }
        var incoming: [String: PairingRecord] = [:]
        for entry in entries {
            guard (1...PairingRecord.maximumImportSize).contains(entry.data.count) else {
                throw StoreError.preconditionFailed("A vault pairing record is empty or too large.")
            }
            let record = try PairingRecord.importPlist(entry.data, origin: entry.label)
            if let previous = incoming[record.id], previous.payload != record.payload {
                throw StoreError.preconditionFailed("The vault contains conflicting pairing records for the same device identity.")
            }
            incoming[record.id] = record
        }

        var merged = records
        var added = 0
        for record in incoming.values.sorted(by: { $0.id < $1.id }) {
            if let existing = merged.first(where: { $0.id == record.id }) {
                guard existing.payload == record.payload else {
                    throw StoreError.preconditionFailed(
                        "A vault pairing record conflicts with a credential already stored. Resolve that replacement explicitly in Devices before restoring."
                    )
                }
                continue
            }
            merged.append(record)
            added += 1
        }
        guard added > 0 else { return 0 }
        let previous = records
        records = merged
        guard persist() else {
            records = previous
            throw StoreError.preconditionFailed("Pairing records could not be saved to the device Keychain.")
        }
        for record in incoming.values {
            if let report = try? PairingKeySetAudit.audit(record.payload) {
                recordAudits[record.id] = report
            }
        }
        reconcileDevices()
        return added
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

        if let newPin = pendingReplacementTrustPin {
            let localTrustStore = RemotePairingPeerTrustStore(vault: vault)
            let previousPin = try? localTrustStore.load(deviceUDID: candidate.deviceUDID)
            let sharedStore: RemotePairingSharedCredentialStore?
            do {
                sharedStore = try RemotePairingSharedCredentialStore()
            } catch RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable {
                sharedStore = nil
            } catch {
                errorMessage = "The shared pairing credentials could not be opened; the existing record and trust pin were kept."
                return
            }
            let previousSharedRecord = try? sharedStore?.loadPairingRecord(
                deviceUDID: candidate.deviceUDID)
            let previousSharedPin = try? sharedStore?.loadTrustPin(
                deviceUDID: candidate.deviceUDID)
            let previousRecords = records

            do {
                try localTrustStore.save(newPin)
                if let sharedStore {
                    try sharedStore.stage(pairingRecord: candidate, trustPin: newPin)
                }
                records[index] = candidate
                guard persist() else { throw VaultError.platformUnavailable }
                pendingReplacement = nil
                replacementTargetID = nil
                pendingReplacementTrustPin = nil
                reconcileDevices()
                if sharedStore == nil {
                    errorMessage =
                        "The new pairing is saved locally. The shared Keychain entitlement is unavailable, so Packet Tunnel connection remains disabled."
                }
            } catch {
                records = previousRecords
                if let previousPin {
                    try? localTrustStore.save(previousPin)
                } else {
                    try? localTrustStore.remove(deviceUDID: candidate.deviceUDID)
                }
                if let sharedStore {
                    do {
                        if let previousSharedRecord, let previousSharedPin {
                            try sharedStore.stage(
                                pairingRecord: previousSharedRecord,
                                trustPin: previousSharedPin)
                        } else {
                            try sharedStore.remove(deviceUDID: candidate.deviceUDID)
                        }
                    } catch {
                        errorMessage =
                            "Replacement failed and the previous shared trust state could not be restored. Reconcile the pairing state before reconnecting."
                        return
                    }
                }
                errorMessage = "The new pairing could not be saved; the previous pairing and trust state were restored."
            }
            return
        }

        pendingReplacement = nil
        replacementTargetID = nil
        let previous = records
        records[index] = candidate
        if persist() { reconcileDevices() } else { records = previous }
    }

    func cancelReplacement() {
        pendingReplacement = nil
        replacementTargetID = nil
        pendingReplacementTrustPin = nil
    }

    /// Serializes a record for explicit user sharing with another tool.
    func exportData(_ record: PairingRecord) -> Data? {
        try? record.exportPlist()
    }

    /// Deletes a credential and brings the device list in line with what is left.
    func remove(id: String) {
        let previous = records
        let removed = records.first { $0.id == id }
        records.removeAll { $0.id == id }
        if persist() {
            if let removed,
                removed.format == .remotePairing,
                removed.identityKind == .deviceIdentifier
            {
                // A staged extension copy must not outlive deletion of its
                // source pairing credential. Keep the separately confirmed
                // app-side pin; a later connection must explicitly stage again.
                Task {
                    try? await RemotePairingPacketTunnelController().stop()
                    try? RemotePairingSharedCredentialStore().remove(
                        deviceUDID: removed.deviceUDID
                    )
                }
            }
            reconcileDevices()
        } else {
            records = previous
        }
    }

    func setPreferred(_ record: PairingRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        let previous = records
        let match = records.remove(at: index)
        records.insert(match, at: 0)
        if persist() {
            reconcileDevices()
            selectDevice(forRecord: record)
        } else {
            records = previous
        }
    }

    /// A record whose key set cannot support an authenticated session.
    ///
    /// This is a statement about the bytes that were imported, not about the device and
    /// not about whether a session could be opened — KagiStore has no transport here to
    /// open one with. It exists so a record that could never work is not silently kept
    /// looking identical to one that might.
    func isUnusable(_ record: PairingRecord) -> Bool {
        guard let report = recordAudits[record.id] else { return false }
        return !report.isUsable
    }

    /// Records that were examined and found unusable, with the reasons to show.
    var recordsNeedingAttention: [PairingRecordAttention] {
        records.compactMap { record in
            guard let report = recordAudits[record.id], !report.isUsable else { return nil }
            return PairingRecordAttention(record: record, issues: report.issues)
        }
    }

    // MARK: - Device registry

    /// The credentials as a vault, for reconciliation. Derived, never stored twice.
    private var pairingVault: PairingVault {
        PairingVault(records: records, preferredUDID: records.first?.deviceUDID)
    }

    /// Rebuilds the device list from the credentials actually held.
    ///
    /// Called after every change to the records — import, replacement, deletion,
    /// selection — because those are exactly the moments at which a device list can
    /// start describing devices that no longer have a credential behind them.
    func reconcileDevices() {
        let live = Set(records.map(\.id))
        recordAudits = recordAudits.filter { live.contains($0.key) }
        var registry = deviceRegistry
        let changes = registry.synchronize(with: pairingVault)
        let previousActive = deviceRegistry.activeID
        deviceRegistry = registry
        if let previousActive, registry.device(id: previousActive) == nil {
            deviceRegistry.select(id: registry.connectable.first?.id ?? registry.devices.first?.id ?? "")
        }
        deviceChanges = changes
        let lost = changes.devicesWithoutCredentials.compactMap { registry.device(id: $0)?.name }
        deviceNotice =
            lost.isEmpty
            ? nil
            : "No pairing credential is held for \(lost.joined(separator: ", ")). Import a record to use the device again."
    }

    /// Chooses the device an install would target. Keeps the store's single source of
    /// truth: the registry, not the view.
    @discardableResult
    func selectDevice(id: String) -> Bool {
        var registry = deviceRegistry
        guard registry.select(id: id) else { return false }
        deviceRegistry = registry
        return true
    }

    /// The device that holds the credential the store prefers.
    private func selectDevice(forRecord record: PairingRecord) {
        let transport: DeviceRegistry.Transport =
            record.format == .lockdown ? .lockdown : .remotePairing
        let id = "\(transport.rawValue):\(record.deviceUDID)"
        if deviceRegistry.device(id: id) != nil {
            _ = selectDevice(id: id)
        }
    }
}
