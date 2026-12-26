//
//  DeviceRegistry.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The devices this installation knows about, and what is actually known about each.
///
/// `PairingVault` answers "what credentials do I hold"; this type answers "which
/// devices are those credentials for, and what state is each device in". They are
/// separate because a credential outlives a device session, and because the two
/// mistakes this type exists to prevent are both of the form *treating one as the
/// other*: a saved record is not a connection, and a discovered device is not a
/// trusted one.
///
/// Two deliberate omissions:
///
/// * There is no `.trusted` state. Trust is decided by a live session every time, on
///   the device's side, and cannot be cached here. The strongest thing a registry
///   entry may say is that a credential for it is held.
/// * Capabilities are not inferred from the transport. A lockdown credential does not
///   imply AFC, an install service or JIT; each flag starts false and is set only by
///   something that observed it.
public struct DeviceRegistry: Codable, Equatable, Sendable {

    /// What a saved credential for this device is.
    public enum Transport: String, Codable, Equatable, Sendable, CaseIterable {
        /// A classic lockdown pairing record: the device paired with a host.
        case lockdown
        /// A RemotePairing host identity: the device paired with a host identity.
        case remotePairing
    }

    /// How far the known facts go. Not a trust assertion.
    public enum CredentialState: String, Codable, Equatable, Sendable, CaseIterable {
        /// The device is known from a record, and nothing has authenticated with it.
        case credentialHeld
        /// The only other legal state: no usable credential is held for this device.
        case credentialMissing
    }

    /// What a session has actually been able to do with this device.
    ///
    /// Every flag defaults to false. Setting one is a claim that something observed
    /// the capability — a completed call, not a hopeful reading of a transport type.
    public struct Capabilities: Codable, Equatable, Sendable {
        public var installs: Bool
        public var profileInstall: Bool
        public var fileTransfer: Bool
        public var jit: Bool

        public init(
            installs: Bool = false, profileInstall: Bool = false,
            fileTransfer: Bool = false, jit: Bool = false
        ) {
            self.installs = installs
            self.profileInstall = profileInstall
            self.fileTransfer = fileTransfer
            self.jit = jit
        }

        /// True when nothing has been observed, which is the honest default.
        public var isUnobserved: Bool {
            !installs && !profileInstall && !fileTransfer && !jit
        }
    }

    public struct Device: Codable, Equatable, Sendable, Identifiable {
        /// Stable across imports: the identity the record carries, not its file.
        public let id: String
        /// The device identifier the record names. Never authoritative on its own.
        public let identifier: String
        public let name: String
        public let transport: Transport
        public var credentialState: CredentialState
        /// Pairing-record identifiers this device's credentials are stored under.
        public var pairingRecordIDs: [String]
        public var capabilities: Capabilities
        /// When a session last completed successfully. Nil until one has.
        public var lastSuccessfulConnection: Date?
        /// When an attempt last ran, successful or not.
        public var lastAttempt: Date?

        public init(
            identifier: String, name: String, transport: Transport,
            credentialState: CredentialState = .credentialHeld,
            pairingRecordIDs: [String] = [],
            capabilities: Capabilities = Capabilities(),
            lastSuccessfulConnection: Date? = nil,
            lastAttempt: Date? = nil
        ) {
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            self.identifier = trimmed
            self.id = Self.stableID(transport: transport, identifier: trimmed)
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.transport = transport
            self.credentialState = credentialState
            self.pairingRecordIDs = pairingRecordIDs
            self.capabilities = capabilities
            self.lastSuccessfulConnection = lastSuccessfulConnection
            self.lastAttempt = lastAttempt
        }

        /// The identity on its own does not distinguish a lockdown record from a
        /// RemotePairing identity: the same phone can appear as both, with different
        /// identifiers, and one must not overwrite the other.
        static func stableID(transport: Transport, identifier: String) -> String {
            "\(transport.rawValue.lowercased()):\(identifier)"
        }

        /// Whether a session has ever been observed for this device.
        public var hasEverConnected: Bool { lastSuccessfulConnection != nil }
    }

    public private(set) var devices: [Device]
    /// The device an install would target. Selecting one is not connecting to it.
    public private(set) var activeID: String?

    public init(devices: [Device] = [], activeID: String? = nil) {
        self.devices = devices
        self.activeID = activeID.flatMap { candidate in
            devices.contains { $0.id == candidate } ? candidate : devices.first?.id
        }
    }

    // MARK: - Learning about a device

    /// Records that a credential for this device is held, merging with what is known.
    ///
    /// Merging is on the stable identity, so importing a second record for the same
    /// device adds its record identifier rather than creating a second device — and
    /// it does not reset capabilities or connection history that a session earned.
    public mutating func learn(record: PairingRecord) {
        let transport: Transport = record.format == .lockdown ? .lockdown : .remotePairing
        let identifier = record.deviceUDID
        let id = Device.stableID(transport: transport, identifier: identifier)
        if let index = devices.firstIndex(where: { $0.id == id }) {
            if !devices[index].pairingRecordIDs.contains(record.id) {
                devices[index].pairingRecordIDs.append(record.id)
            }
            devices[index].credentialState = .credentialHeld
            if devices[index].name.isEmpty, !record.deviceName.isEmpty {
                devices[index].name = record.deviceName
            }
        } else {
            devices.append(
                Device(
                    identifier: identifier,
                    name: record.deviceName,
                    transport: transport,
                    pairingRecordIDs: [record.id]))
        }
        if activeID == nil {
            activeID = id
        }
    }

    /// Forgets a device and every credential identifier attached to it.
    public mutating func remove(id: String) {
        devices.removeAll { $0.id == id }
        if activeID == id {
            activeID = devices.first?.id
        }
    }

    /// Drops a record that no longer exists in the vault.
    ///
    /// A device keeps its entry while any credential for it remains; when the last
    /// one goes the device becomes `credentialMissing` rather than disappearing, so
    /// the UI can say what was lost instead of quietly forgetting a device.
    public mutating func forget(pairingRecordID: String) {
        for index in devices.indices {
            devices[index].pairingRecordIDs.removeAll { $0 == pairingRecordID }
            if devices[index].pairingRecordIDs.isEmpty {
                devices[index].credentialState = .credentialMissing
            }
        }
    }

    /// Chooses the install target. Refuses an identifier it does not know.
    @discardableResult
    public mutating func select(id: String) -> Bool {
        guard devices.contains(where: { $0.id == id }) else { return false }
        activeID = id
        return true
    }

    public var active: Device? {
        guard let activeID else { return nil }
        return devices.first { $0.id == activeID }
    }

    public func device(id: String) -> Device? {
        devices.first { $0.id == id }
    }

    /// Devices a transport could be attempted for, in name order.
    public var connectable: [Device] {
        devices.filter { $0.credentialState == .credentialHeld }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Recording what a session found

    /// Notes that an attempt ran, and what it achieved.
    ///
    /// `succeeded` may only be true when an authenticated session completed; the
    /// capabilities set alongside it are what that session observed. A failed attempt
    /// records its time and changes nothing else — it cannot clear a capability that a
    /// real session proved, and it cannot grant one.
    public mutating func record(
        attempt id: String, at date: Date, succeeded: Bool,
        observed capabilities: Capabilities? = nil
    ) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].lastAttempt = date
        if succeeded {
            devices[index].lastSuccessfulConnection = date
            if let capabilities {
                devices[index].capabilities = capabilities
            }
        }
    }

    /// Forgets that a device ever connected, without forgetting the device.
    public mutating func resetConnectionHistory(id: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].lastSuccessfulConnection = nil
        devices[index].capabilities = Capabilities()
    }
}
