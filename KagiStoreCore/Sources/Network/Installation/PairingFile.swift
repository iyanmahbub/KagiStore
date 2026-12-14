// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Storage

/// Pairing format detected in a trusted-device pairing export.
public enum PairingFileFormat: String, Codable, Sendable {
    case lockdown
    case remotePairing
}

/// Device identity fields that may be embedded alongside a pairing record.
public struct PairingDeviceMetadata: Sendable, Equatable {
    public let udid: String?
    public let name: String?
    public let model: String?
    public let operatingSystemVersion: String?

    public init(udid: String?, name: String?, model: String?, operatingSystemVersion: String?) {
        self.udid = udid
        self.name = name
        self.model = model
        self.operatingSystemVersion = operatingSystemVersion
    }
}

/// A validated pairing file. The payload contains private pairing material and must be handled as a secret.
public struct PairingFileRecord: Sendable, Equatable {
    public let format: PairingFileFormat
    public let data: Data
    public let deviceIdentifier: String?
    public let deviceMetadata: PairingDeviceMetadata?

    public init(
        format: PairingFileFormat,
        data: Data,
        deviceIdentifier: String?,
        deviceMetadata: PairingDeviceMetadata? = nil
    ) {
        self.format = format
        self.data = data
        self.deviceIdentifier = deviceIdentifier
        self.deviceMetadata = deviceMetadata
    }
}

/// Validated Ed25519 credentials and identity fields from a Remote Pairing record.
/// Treat `privateKey` and `altIRK` as secret pairing material.
public struct RemotePairingIdentity: Sendable, Equatable {
    public let identifier: String
    public let publicKey: Data
    public let privateKey: Data
    public let altIRK: Data?
    public let peerUDID: String?
    public let servicePort: UInt16?

    public init(
        identifier: String,
        publicKey: Data,
        privateKey: Data,
        altIRK: Data?,
        peerUDID: String?,
        servicePort: UInt16? = nil
    ) {
        self.identifier = identifier
        self.publicKey = publicKey
        self.privateKey = privateKey
        self.altIRK = altIRK
        self.peerUDID = peerUDID
        self.servicePort = servicePort
    }
}

/// Validates classic Lockdown pairing records and iOS Remote Pairing (`RPPairing`) property lists.
public enum PairingFileValidator {
    public static let maximumFileSize = 16 * 1_024 * 1_024

    public enum ValidationError: LocalizedError, Equatable {
        case invalidPropertyList
        case unsupportedFormat
        case missingRequiredFields

        public var errorDescription: String? {
            switch self {
            case .invalidPropertyList:
                "The pairing file is not a valid property list."
            case .unsupportedFormat:
                "The file is not a supported Lockdown or Remote Pairing record."
            case .missingRequiredFields:
                "The pairing record is missing required identity or key material."
            }
        }
    }

    public static func validate(_ data: Data) throws -> PairingFileRecord {
        guard !data.isEmpty,
              data.count <= maximumFileSize,
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = root as? [String: Any] else {
            throw ValidationError.invalidPropertyList
        }

        if let lockdown = lockdownDictionary(in: dictionary) {
            guard hasNonEmptyValue(for: "HostID", in: lockdown),
                  hasNonEmptyValue(for: "SystemBUID", in: lockdown),
                  hasNonEmptyValue(for: "HostCertificate", in: lockdown),
                  hasNonEmptyValue(for: "HostPrivateKey", in: lockdown) else {
                throw ValidationError.missingRequiredFields
            }
            let metadata = deviceMetadata(in: lockdown)
            return PairingFileRecord(
                format: .lockdown,
                data: data,
                deviceIdentifier: metadata?.udid,
                deviceMetadata: metadata
            )
        }

        if let remotePairing = remotePairingDictionary(in: dictionary) {
            guard let identity = parseRemotePairingIdentity(in: remotePairing) else {
                throw ValidationError.missingRequiredFields
            }
            let metadata = deviceMetadata(in: remotePairing, fallbackUDID: identity.peerUDID)
            return PairingFileRecord(
                format: .remotePairing,
                data: data,
                deviceIdentifier: identity.peerUDID,
                deviceMetadata: metadata
            )
        }

        throw ValidationError.unsupportedFormat
    }

    /// Returns the validated Remote Pairing key material without exposing it in logs or descriptions.
    public static func remotePairingIdentity(from record: PairingFileRecord) throws -> RemotePairingIdentity {
        guard record.format == .remotePairing else { throw ValidationError.unsupportedFormat }
        _ = try validate(record.data)
        guard let root = try? PropertyListSerialization.propertyList(from: record.data, options: [], format: nil),
              let dictionary = root as? [String: Any],
              let remotePairing = remotePairingDictionary(in: dictionary),
              let identity = parseRemotePairingIdentity(in: remotePairing) else {
            throw ValidationError.missingRequiredFields
        }
        return identity
    }

    private static func deviceMetadata(
        in dictionary: [String: Any],
        fallbackUDID: String? = nil
    ) -> PairingDeviceMetadata? {
        let metadata = PairingDeviceMetadata(
            udid: stringValue(for: ["UniqueDeviceID", "UDID", "DeviceID", "peer_udid"], in: dictionary)
                ?? fallbackUDID,
            name: stringValue(for: ["DeviceName", "Name", "device_name"], in: dictionary),
            model: stringValue(for: ["ProductType", "Model", "DeviceModel", "device_model"], in: dictionary),
            operatingSystemVersion: stringValue(
                for: ["ProductVersion", "iOSVersion", "OSVersion", "os_version", "peer_os_version", "targetOSVersion", "SystemVersion"],
                in: dictionary
            )
        )
        guard metadata.udid != nil || metadata.name != nil || metadata.model != nil
            || metadata.operatingSystemVersion != nil else { return nil }
        return metadata
    }

    private static func lockdownDictionary(in dictionary: [String: Any]) -> [String: Any]? {
        if hasNonEmptyValue(for: "HostID", in: dictionary),
           hasNonEmptyValue(for: "SystemBUID", in: dictionary) {
            return dictionary
        }
        for key in ["PairingRecord", "LockdownPairing", "Lockdown"] {
            if let nested = dictionary[key] as? [String: Any],
               hasNonEmptyValue(for: "HostID", in: nested),
               hasNonEmptyValue(for: "SystemBUID", in: nested) {
                return nested
            }
        }
        return nil
    }

    private static func remotePairingDictionary(in dictionary: [String: Any]) -> [String: Any]? {
        for key in ["RPPairing", "RemotePairing", "RemotePairingRecord"] {
            if let nested = dictionary[key] as? [String: Any] {
                return nested
            }
        }
        if hasRemotePairingIdentity(in: dictionary)
            || dictionary.keys.contains(where: { $0.localizedCaseInsensitiveContains("RPPairing") }) {
            return dictionary
        }
        return nil
    }

    private static func hasRemotePairingIdentity(in dictionary: [String: Any]) -> Bool {
        ["identifier", "public_key", "private_key"].allSatisfy { dictionary[$0] != nil }
    }

    private static func parseRemotePairingIdentity(in dictionary: [String: Any]) -> RemotePairingIdentity? {
        guard let identifier = stringValue(for: "identifier", in: dictionary),
              let publicKey = dataValue(for: "public_key", in: dictionary),
              let privateKey = dataValue(for: "private_key", in: dictionary),
              publicKey.count == 32,
              privateKey.count == 32 else {
            return nil
        }
        let altIRK: Data?
        if dictionary["alt_irk"] == nil {
            altIRK = nil
        } else {
            guard let value = dataValue(for: "alt_irk", in: dictionary), value.count == 16 else { return nil }
            altIRK = value
        }
        guard let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKey),
              signingKey.publicKey.rawRepresentation == publicKey else {
            return nil
        }
        return RemotePairingIdentity(
            identifier: identifier,
            publicKey: publicKey,
            privateKey: privateKey,
            altIRK: altIRK,
            peerUDID: stringValue(for: ["peer_udid", "UniqueDeviceID", "UDID"], in: dictionary),
            servicePort: portValue(for: ["servicePort", "service_port", "remotePairingPort"], in: dictionary)
        )
    }

    private static func portValue(for keys: [String], in dictionary: [String: Any]) -> UInt16? {
        for key in keys {
            let value = (dictionary[key] as? NSNumber)?.intValue ?? (dictionary[key] as? Int)
            if let value, (1...Int(UInt16.max)).contains(value) { return UInt16(value) }
        }
        return nil
    }

    private static func dataValue(for key: String, in dictionary: [String: Any]) -> Data? {
        if let data = dictionary[key] as? Data { return data }
        if let string = dictionary[key] as? String { return Data(base64Encoded: string) }
        return nil
    }

    private static func hasNonEmptyValue(for key: String, in dictionary: [String: Any]) -> Bool {
        guard let value = dictionary[key] else { return false }
        if let string = value as? String { return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let data = value as? Data { return !data.isEmpty }
        if let array = value as? [Any] { return !array.isEmpty }
        if let nested = value as? [String: Any] { return !nested.isEmpty }
        return false
    }

    private static func stringValue(for key: String, in dictionary: [String: Any]) -> String? {
        stringValue(for: [key], in: dictionary)
    }

    private static func stringValue(for keys: [String], in dictionary: [String: Any]) -> String? {
        for key in keys {
            if let value = dictionary.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value
                as? String,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }
}

/// Owns a local directory for validated pairing records and creates temporary exports for sharing.
public actor PairingFileStore {
    private let directory: URL
    private let fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    @discardableResult
    public func importFile(_ data: Data, suggestedName: String = "Pairing") throws -> URL {
        let record = try PairingFileValidator.validate(data)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeStem = Self.safeStem(suggestedName)
        let suffix = record.format == .remotePairing ? "rppairing" : "plist"
        let destination = directory.appendingPathComponent("\(safeStem)-\(UUID().uuidString.prefix(8)).\(suffix)")
        try data.write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }

    public func readRecord(from fileURL: URL) throws -> PairingFileRecord {
        let data = try BoundedFileReader.read(
            from: fileURL,
            maximumSize: Int64(PairingFileValidator.maximumFileSize)
        )
        return try PairingFileValidator.validate(data)
    }

    public func exportCopy(from fileURL: URL) throws -> URL {
        let record = try readRecord(from: fileURL)
        let data = record.data
        let exportDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("KagiStore-Pairing-Export", isDirectory: true)
        try fileManager.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let destination = exportDirectory.appendingPathComponent(fileURL.lastPathComponent)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try data.write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }

    public func records() throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { ["plist", "rppairing"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public func latestRecord() throws -> PairingFileRecord? {
        let fileURLs = try records()
        let latestURL = fileURLs.max { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return lhsDate < rhsDate
        }
        guard let latestURL else { return nil }
        return try readRecord(from: latestURL)
    }

    private static func safeStem(_ name: String) -> String {
        let stem = name
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return stem.isEmpty ? "Pairing" : stem
    }
}
