//
//  DeviceRegistryReconciliation.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

extension DeviceRegistry {

    /// What changed when the registry was brought back in line with the vault.
    ///
    /// Returned rather than logged, because the caller usually wants to say something:
    /// a device that just lost its last credential is a sentence in the UI, not a
    /// silent state change.
    public struct Reconciliation: Equatable, Sendable {
        /// Devices the registry learned about for the first time.
        public let addedDevices: [String]
        /// Credentials attached to devices the registry already knew.
        public let addedCredentials: Int
        /// Devices that now hold no credential but are still shown.
        public let devicesWithoutCredentials: [String]
        /// Record identifiers dropped because the vault no longer has them.
        public let droppedCredentials: [String]

        public var isEmpty: Bool {
            addedDevices.isEmpty && addedCredentials == 0
                && devicesWithoutCredentials.isEmpty && droppedCredentials.isEmpty
        }

        public init(
            addedDevices: [String] = [], addedCredentials: Int = 0,
            devicesWithoutCredentials: [String] = [], droppedCredentials: [String] = []
        ) {
            self.addedDevices = addedDevices
            self.addedCredentials = addedCredentials
            self.devicesWithoutCredentials = devicesWithoutCredentials
            self.droppedCredentials = droppedCredentials
        }
    }

    /// Brings the registry in line with the credentials that actually exist.
    ///
    /// The vault is the truth about what is held; the registry is the truth about what
    /// is known. Running this after any import or delete means the two cannot drift —
    /// which matters because a device shown as connectable with no credential behind it
    /// is exactly the false confidence this pair of types exists to prevent.
    ///
    /// It is idempotent: a second run on unchanged inputs reports nothing.
    @discardableResult
    public mutating func synchronize(with vault: PairingVault) -> Reconciliation {
        let previouslyHeld = Set(devices.flatMap(\.pairingRecordIDs))
        let knownBefore = Set(devices.map(\.id))
        var addedDevices: [String] = []
        var addedCredentials = 0

        for record in vault.records {
            let transport: Transport = record.format == .lockdown ? .lockdown : .remotePairing
            let id = Device.stableID(transport: transport, identifier: record.deviceUDID)
            let existed = knownBefore.contains(id)
            let held =
                devices.first { $0.id == id }?
                .pairingRecordIDs.contains(record.id) ?? false
            // `learn` merges on the stable identity and never resets what a session earned.
            learn(record: record)
            if !existed {
                addedDevices.append(id)
            } else if !held {
                addedCredentials += 1
            }
        }

        let held = Set(vault.records.map(\.id))
        let dropped = previouslyHeld.subtracting(held).sorted()
        for recordID in dropped {
            // Uses the registry's own rule: a device keeps its entry when its last
            // credential goes, and says so rather than vanishing.
            forget(pairingRecordID: recordID)
        }

        let withoutCredentials =
            devices
            .filter { $0.credentialState == .credentialMissing }
            .map(\.id)
            .sorted()

        return Reconciliation(
            addedDevices: addedDevices,
            addedCredentials: addedCredentials,
            devicesWithoutCredentials: withoutCredentials,
            droppedCredentials: dropped)
    }
}
