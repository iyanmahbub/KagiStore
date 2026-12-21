//
//  PairingRecord.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A pairing record that lets this app talk to a device's developer
/// services.
///
/// Pairing records — sometimes called lockdown or remote-pairing files —
/// are the credential a host tool presents to the device. KagiStore treats
/// them as opaque keyed data plus the metadata the UI needs: which device
/// they belong to, when they were made, and where they came from. They are
/// imported from Files, exported for other tools, and never leave the
/// device except when the user explicitly shares them.
public struct PairingRecord: Codable, Identifiable, Hashable, Sendable {
    public enum Format: String, Codable, Sendable {
        /// A classic lockdown pairing record (plist dictionary).
        case lockdown
        /// A remote-pairing identity record.
        case remotePairing
    }

    /// Stable identifier: the device UDID plus a short record tag.
    public var id: String { "\(deviceUDID)-\(tag)" }
    /// Device unique identifier the record authenticates.
    public let deviceUDID: String
    /// Human label, usually the device name.
    public let deviceName: String
    /// Short tag distinguishing multiple records for one device.
    public let tag: String
    public let format: Format
    public let createdAt: Date
    /// The record payload as imported, kept byte-for-byte.
    public let payload: Data
    /// Where the record came from, for the UI's provenance line.
    public let originDescription: String?

    public init(
        deviceUDID: String, deviceName: String, tag: String = "default",
        format: Format = .lockdown, createdAt: Date = Date(),
        payload: Data, originDescription: String? = nil
    ) {
        self.deviceUDID = deviceUDID
        self.deviceName = deviceName
        self.tag = tag
        self.format = format
        self.createdAt = createdAt
        self.payload = payload
        self.originDescription = originDescription
    }

    public enum PairingError: Error, Equatable {
        case unreadable(String)
        case missingField(String)
        case wrongType(String)
    }

    /// Imports a pairing record from its plist representation.
    ///
    /// Recognizes both the classic lockdown dictionary (with `DeviceID`
    /// and `HostID`) and remote-pairing identity plists (with `Identifier`
    /// and device keys), extracting the UDID and name the list UI shows.
    public static func importPlist(_ data: Data, origin: String? = nil) throws -> PairingRecord {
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
        if let udid = root["DeviceID"] as? String ?? root["UDID"] as? String {
            let name = root["DeviceName"] as? String ?? "iPhone"
            let hostID = root["HostID"] as? String
            return PairingRecord(
                deviceUDID: udid,
                deviceName: name,
                tag: hostID.map { String($0.prefix(8)) } ?? "default",
                format: .lockdown,
                payload: data,
                originDescription: origin
            )
        }

        // Remote-pairing identities carry `Identifier` plus key material.
        if let identifier = root["Identifier"] as? String,
            root["DevicePublicKey"] != nil || root["altIRK"] != nil
        {
            let name = root["DeviceName"] as? String ?? "iPhone"
            return PairingRecord(
                deviceUDID: identifier,
                deviceName: name,
                tag: String(identifier.prefix(8)),
                format: .remotePairing,
                payload: data,
                originDescription: origin
            )
        }

        throw PairingError.missingField("DeviceID or Identifier")
    }

    /// Serializes the record back to a plist for export.
    public func exportPlist() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: payloadAsDictionary(),
            format: .binary, options: 0)
    }

    private func payloadAsDictionary() -> [String: Any] {
        (try? PropertyListSerialization.propertyList(
            from: payload,
            options: [], format: nil))
            as? [String: Any] ?? ["RawPayload": payload]
    }

    /// File name used when exporting: `<device>-<tag>.plist`.
    public var exportFileName: String {
        let safeName = deviceName.replacingOccurrences(of: "/", with: "-")
        return "\(safeName)-\(tag).plist"
    }
}

/// The set of pairing records KagiStore keeps, with lookups the UI needs.
public struct PairingVault: Codable, Sendable {
    public private(set) var records: [PairingRecord]
    /// UDID of the record installs prefer when several exist.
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
