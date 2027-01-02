//
//  PairingRecord.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import CryptoKit

/// A locally stored pairing credential that a compatible authenticated
/// device adapter may use. Importing this value does not pair, connect, or
/// prove that a device still trusts the credential.
///
/// Pairing records — sometimes called lockdown or RemotePairing files — are
/// secret material. KagiStore keeps the original plist payload and only
/// extracts display metadata. Records are imported from Files, exported only
/// when the user explicitly shares them, and stored in the device-only
/// Keychain by the app layer.
public struct PairingRecord: Codable, Identifiable, Hashable, Sendable {
    public enum Format: String, Codable, Sendable {
        /// A classic lockdown pairing record (plist dictionary).
        case lockdown
        /// A RemotePairing host identity record.
        case remotePairing
    }

    /// Meaning of `deviceUDID`. RemotePairing records may contain only the
    /// host identity identifier until a peer has authenticated.
    public enum IdentityKind: String, Codable, Hashable, Sendable {
        case deviceIdentifier
        case remotePairingHostIdentifier
    }

    /// Stable local identifier across imports, scoped by identity kind and format.
    /// Length-prefix-free delimiters are avoided by Base64-encoding each field,
    /// so untrusted labels cannot collide by embedding separators.
    public var id: String {
        [identityKind.rawValue, format.rawValue, deviceUDID, tag]
            .map { Data($0.utf8).base64EncodedString() }
            .joined(separator: ".")
    }
    /// Imported device or host identifier; never trusted until session authentication.
    public let deviceUDID: String
    /// Human label, usually the device name.
    public let deviceName: String
    public let identityKind: IdentityKind
    /// Short tag distinguishing multiple records for one device/host identity.
    public let tag: String
    public let format: Format
    public let createdAt: Date
    /// The record payload as imported, kept byte-for-byte.
    public let payload: Data
    /// The paired peer's authenticated discovery key, when the source supplied
    /// it. This is distinct from alt_irk, which belongs to this record's host.
    public var remotePairingPeerAltIRK: Data? {
        guard format == .remotePairing,
            let plist = try? PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil),
            let root = plist as? [String: Any],
            let value = root["peer_alt_irk"] as? Data,
            value.count == 16
        else { return nil }
        return value
    }

    /// The peer's Ed25519 public key authenticated by the Pair-Setup M5
    /// signature. It is retained locally and excluded from portable host exports.
    public var remotePairingPeerPublicKey: Data? {
        guard format == .remotePairing,
            let plist = try? PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil),
            let root = plist as? [String: Any],
            let value = root["peer_public_key"] as? Data,
            value.count == 32,
            (try? Curve25519.Signing.PublicKey(rawRepresentation: value)) != nil
        else { return nil }
        return value
    }

    /// The peer's RemotePairing account identifier. It is not the opaque
    /// identifier published in the peer's Bonjour TXT record.
    public var remotePairingPeerIdentifier: String? {
        guard format == .remotePairing,
            let plist = try? PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil),
            let root = plist as? [String: Any],
            let value = root["peer_identifier"] as? String,
            !value.isEmpty, value.utf8.count <= 160
        else { return nil }
        return value
    }

    /// Maximum accepted serialized pairing plist size, shared with the import UI.
    /// Pairing records contain a small set of credentials; larger files are
    /// rejected before plist parsing to bound memory and parser work.
    public static let maximumImportSize = 1_000_000
    /// Where the record came from, for the UI's provenance line.
    public let originDescription: String?

    public init(
        deviceUDID: String, deviceName: String,
        identityKind: IdentityKind = .deviceIdentifier,
        tag: String = "default", format: Format = .lockdown, createdAt: Date = Date(),
        payload: Data, originDescription: String? = nil
    ) {
        self.deviceUDID = Self.safeLabel(deviceUDID, limit: 160, fallback: "Unknown identity")
        self.deviceName = Self.safeLabel(deviceName, limit: 100, fallback: "Unknown device")
        self.identityKind = identityKind
        self.tag = Self.safeLabel(tag, limit: 32, fallback: "default")
        self.format = format
        self.createdAt = createdAt
        self.payload = payload
        self.originDescription = originDescription.map {
            Self.safeLabel($0, limit: 120, fallback: "Imported file")
        }
    }

    public enum PairingError: Error, LocalizedError, Equatable {
        case unreadable(String)
        case tooLarge
        case missingField(String)
        case wrongType(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let detail): "The pairing record is unreadable: \(detail)."
            case .tooLarge: "The pairing record exceeds the \(PairingRecord.maximumImportSize)-byte import limit."
            case .missingField(let field): "The pairing record is missing \(field)."
            case .wrongType(let field): "The pairing record has an invalid \(field) value."
            }
        }
    }

    /// Imports a pairing record from its plist representation.
    ///
    /// Recognizes both the classic lockdown dictionary (with `DeviceID`
    /// and `HostID`) and remote-pairing identity plists (with `Identifier`
    /// and device keys), extracting the UDID and name the list UI shows.
    public static func importPlist(_ data: Data, origin: String? = nil) throws -> PairingRecord {
        guard data.count <= maximumImportSize else { throw PairingError.tooLarge }
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil),
            let root = plist as? [String: Any]
        else {
            throw PairingError.unreadable("not a property list")
        }

        // Classic lockdown records key the device as `DeviceID` or `UDID`.
        if root["DeviceID"] != nil || root["UDID"] != nil {
            func requiredIdentity(_ key: String) throws -> String? {
                guard let raw = root[key] else { return nil }
                guard let value = raw as? String,
                    !value.isEmpty, value.utf8.count <= 160
                else {
                    throw PairingError.wrongType(key)
                }
                return value
            }
            let deviceID = try requiredIdentity("DeviceID")
            let legacyDeviceID = try requiredIdentity("UDID")
            guard let udid = deviceID ?? legacyDeviceID else {
                throw PairingError.missingField("DeviceID or UDID")
            }
            if let deviceID, let legacyDeviceID, legacyDeviceID != deviceID {
                throw PairingError.wrongType("conflicting DeviceID and UDID values")
            }
            for key in ["HostID", "SystemBUID"] {
                guard let raw = root[key] else { throw PairingError.missingField(key) }
                guard let value = raw as? String,
                    !value.isEmpty, value.utf8.count <= 160
                else {
                    throw PairingError.wrongType(key)
                }
            }
            for key in [
                "DeviceCertificate", "HostCertificate", "HostPrivateKey",
                "RootCertificate", "RootPrivateKey",
            ] {
                guard let value = root[key] as? Data, !value.isEmpty else {
                    throw PairingError.missingField(key)
                }
            }
            let name = root["DeviceName"] as? String ?? "iPhone"
            let hostID = root["HostID"] as? String
            return PairingRecord(
                deviceUDID: udid,
                deviceName: name,
                tag: hostID.map { Self.stableTag(for: $0) } ?? "default",
                format: .lockdown,
                payload: data,
                originDescription: origin
            )
        }

        // RemotePairing host identity files use public_key/private_key/
        // identifier. That identifier names the host, not necessarily the paired device.
        if root["identifier"] != nil || root["Identifier"] != nil {
            func validatedIdentifier(_ key: String) throws -> String? {
                guard let raw = root[key] else { return nil }
                guard let value = raw as? String,
                    !value.isEmpty, value.utf8.count <= 160
                else {
                    throw PairingError.wrongType(key)
                }
                return value
            }
            let lowercaseIdentifier = try validatedIdentifier("identifier")
            let uppercaseIdentifier = try validatedIdentifier("Identifier")
            guard let identifier = lowercaseIdentifier ?? uppercaseIdentifier else {
                throw PairingError.missingField("identifier")
            }
            if let lowercaseIdentifier, let uppercaseIdentifier,
                lowercaseIdentifier != uppercaseIdentifier
            {
                throw PairingError.wrongType("conflicting identifier values")
            }
            guard let publicKey = root["public_key"] as? Data,
                let privateKey = root["private_key"] as? Data,
                publicKey.count == 32, privateKey.count == 32
            else {
                throw PairingError.missingField("32-byte public_key and private_key")
            }
            guard
                let signingKey = try? Curve25519.Signing.PrivateKey(
                    rawRepresentation: privateKey),
                signingKey.publicKey.rawRepresentation == publicKey
            else {
                throw PairingError.wrongType("public_key does not match private_key")
            }
            if let rawIRK = root["alt_irk"] {
                guard let altIRK = rawIRK as? Data, altIRK.count == 16 else {
                    throw PairingError.wrongType("alt_irk must be 16 bytes")
                }
            }
            if let rawPeerIRK = root["peer_alt_irk"] {
                guard let peerIRK = rawPeerIRK as? Data, peerIRK.count == 16 else {
                    throw PairingError.wrongType("peer_alt_irk must be 16 bytes")
                }
            }
            for key in ["peer_identifier", "peer_name", "peer_model"] {
                if let raw = root[key] {
                    guard let value = raw as? String,
                        !value.isEmpty, value.utf8.count <= 160
                    else {
                        throw PairingError.wrongType(key)
                    }
                }
            }

            if let rawPeerPublicKey = root["peer_public_key"] {
                guard let peerPublicKey = rawPeerPublicKey as? Data,
                    peerPublicKey.count == 32,
                    (try? Curve25519.Signing.PublicKey(
                        rawRepresentation: peerPublicKey)) != nil
                else {
                    throw PairingError.wrongType("peer_public_key must be a 32-byte Ed25519 public key")
                }
            }

            var deviceIDs: [String] = []
            for key in ["peer_udid", "DeviceID", "UDID"] {
                guard let raw = root[key] else { continue }
                guard let value = raw as? String,
                    !value.isEmpty, value.utf8.count <= 160
                else {
                    throw PairingError.wrongType(key)
                }
                deviceIDs.append(value)
            }
            guard Set(deviceIDs).count <= 1 else {
                throw PairingError.wrongType("conflicting device identity fields")
            }
            let deviceID = deviceIDs.first
            let identity = deviceID ?? identifier
            let identityKind: IdentityKind =
                deviceID == nil
                ? .remotePairingHostIdentifier : .deviceIdentifier
            let name =
                root["peer_name"] as? String
                ?? root["DeviceName"] as? String
                ?? (deviceID == nil ? "RemotePairing identity" : "iPhone")
            return PairingRecord(
                deviceUDID: identity,
                deviceName: name,
                identityKind: identityKind,
                tag: Self.stableTag(for: identifier),
                format: .remotePairing,
                payload: data,
                originDescription: origin
            )
        }

        throw PairingError.missingField("DeviceID or valid RemotePairing identity")
    }

    private enum CodingKeys: String, CodingKey {
        case deviceUDID, deviceName, identityKind, tag, format, createdAt
        case payload, originDescription
    }

    /// Older Keychain envelopes predate `identityKind`; keep those records
    /// readable while treating their stored device identifier as unverified.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deviceUDID = Self.safeLabel(
            try values.decode(String.self, forKey: .deviceUDID),
            limit: 160, fallback: "Unknown identity")
        deviceName = Self.safeLabel(
            try values.decode(String.self, forKey: .deviceName),
            limit: 100, fallback: "Unknown device")
        format = try values.decode(Format.self, forKey: .format)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        payload = try values.decode(Data.self, forKey: .payload)
        guard payload.count <= Self.maximumImportSize else {
            throw DecodingError.dataCorruptedError(
                forKey: .payload, in: values,
                debugDescription: "Stored pairing payload exceeds the import limit.")
        }
        let decodedOrigin = try values.decodeIfPresent(String.self, forKey: .originDescription)
        originDescription = decodedOrigin.map {
            Self.safeLabel($0, limit: 120, fallback: "Imported file")
        }
        if let storedKind = try values.decodeIfPresent(IdentityKind.self, forKey: .identityKind) {
            identityKind = storedKind
        } else if format == .remotePairing,
            let root = try? PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil) as? [String: Any],
            root["identifier"] != nil || root["Identifier"] != nil,
            root["peer_udid"] == nil, root["DeviceID"] == nil, root["UDID"] == nil
        {
            identityKind = .remotePairingHostIdentifier
        } else {
            identityKind = .deviceIdentifier
        }
        let storedTag = Self.safeLabel(
            try values.decode(String.self, forKey: .tag),
            limit: 32, fallback: "default")
        let root =
            try? PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil) as? [String: Any]
        let sourceIdentity =
            format == .remotePairing
            ? (root?["identifier"] as? String ?? root?["Identifier"] as? String)
            : root?["HostID"] as? String
        if let sourceIdentity, !sourceIdentity.isEmpty, sourceIdentity.utf8.count <= 160 {
            tag = Self.stableTag(for: sourceIdentity)
        } else {
            tag = storedTag
        }
    }

    /// Serializes the record back to a plist for export.
    public func exportPlist() throws -> Data {
        var dictionary = payloadAsDictionary()
        if format == .remotePairing {
            // A portable RemotePairing file is the host credential itself.
            // Peer metadata is local catalogue/trust context and is not part
            // of the four-key host identity file consumed by other clients.
            for key in [
                "peer_udid", "peer_identifier", "peer_name",
                "peer_model", "peer_alt_irk", "peer_public_key",
            ] {
                dictionary.removeValue(forKey: key)
            }
        }
        return try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .binary, options: 0)
    }

    private static func stableTag(for identity: String) -> String {
        SHA256.hash(Data(identity.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func safeLabel(
        _ value: String, limit: Int, fallback: String
    ) -> String {
        let backslash = UnicodeScalar(92)!
        let visible = String(
            String.UnicodeScalarView(
                value.unicodeScalars.filter {
                    !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != backslash
                }.prefix(limit))
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? fallback : visible
    }

    private func payloadAsDictionary() -> [String: Any] {
        (try? PropertyListSerialization.propertyList(
            from: payload,
            options: [], format: nil))
            as? [String: Any] ?? ["RawPayload": payload]
    }

    /// File name used when exporting: `<device>-<tag>.plist`.
    public var exportFileName: String {
        "\(deviceName)-\(tag).plist"
    }
}

/// The set of pairing records KagiStore keeps, with lookups the UI needs.
public struct PairingVault: Codable, Sendable {
    public private(set) var records: [PairingRecord]
    /// Identifier label of the preferred saved credential, not a trust assertion.
    public var preferredUDID: String?

    public init(records: [PairingRecord] = [], preferredUDID: String? = nil) {
        self.records = records
        self.preferredUDID = preferredUDID ?? records.first?.deviceUDID
    }

    /// Adds or replaces a record with the same identity.
    public mutating func upsert(_ record: PairingRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        if preferredUDID == nil {
            preferredUDID = record.deviceUDID
        }
    }

    /// Removes a record by identity.
    public mutating func remove(id: String) {
        records.removeAll { $0.id == id }
        if let preferredUDID, !records.contains(where: { $0.deviceUDID == preferredUDID }) {
            self.preferredUDID = records.first?.deviceUDID
        }
    }

    /// The record installs use by default.
    public var preferred: PairingRecord? {
        if let preferredUDID,
            let match = records.first(where: { $0.deviceUDID == preferredUDID })
        {
            return match
        }
        return records.first
    }

    /// Records for one device, newest first.
    public func records(for deviceUDID: String) -> [PairingRecord] {
        records.filter { $0.deviceUDID == deviceUDID }
            .sorted { $0.createdAt > $1.createdAt }
    }
}
