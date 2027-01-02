//
//  BackupBundle.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A portable archive of the store's configuration: sources, settings,
/// and signing identities.
///
/// This ZIP is an internal plaintext payload. Portable backup files must
/// wrap it in `BackupEnvelope` before they leave the app because identity
/// entries contain private keys and their import passwords. Identities go
/// in as the `.p12` bytes that were imported, so restore re-imports them
/// through the same validated signing-identity path.
public enum BackupBundle {
    public enum BackupError: Error, Equatable {
        case emptyBundle
        case missingEntry(String)
        case undecodable(String)
        case unsupportedFormat(Int)
        case archiveLimitExceeded
        case duplicateArchiveEntry(String)
        case unexpectedArchiveEntry(String)
    }

    /// Format 2 uses explicit archive paths in the certificate index.
    /// Format 1 remains readable through the built-in migration below.
    public static let currentFormat = 2

    /// One signing identity inside the bundle.
    public struct SavedCertificate: Sendable {
        public let label: String
        public let p12: Data
        public let password: String
        public let profile: Data?

        public init(
            label: String, p12: Data, password: String,
            profile: Data? = nil
        ) {
            self.label = label
            self.p12 = p12
            self.password = password
            self.profile = profile
        }
    }

    /// Everything a restore needs to put the store back.
    public struct Contents: Sendable {
        public let sourcesJSON: Data
        public let settingsJSON: Data
        public let certificates: [SavedCertificate]

        public init(
            sourcesJSON: Data, settingsJSON: Data,
            certificates: [SavedCertificate]
        ) {
            self.sourcesJSON = sourcesJSON
            self.settingsJSON = settingsJSON
            self.certificates = certificates
        }
    }

    private struct Manifest: Codable {
        let created: String
        let format: Int
    }

    private struct CertificateIndex: Codable {
        struct Item: Codable {
            let label: String
            let password: String
            let packagePath: String
            let profilePath: String?
        }
        let items: [Item]
    }

    /// Format 1 stored a boolean and inferred all certificate paths from
    /// array order. Kept private so legacy secrets are only converted into
    /// the current in-memory representation after the archive is validated.
    private struct LegacyV1CertificateIndex: Decodable {
        struct Item: Decodable {
            let label: String
            let password: String
            let hasProfile: Bool
        }
        let items: [Item]
    }

    private static let manifestName = "manifest.json"
    private static let sourcesName = "sources.json"
    private static let settingsName = "settings.json"
    private static let certificatesPrefix = "certificates/"
    private static let maximumArchiveEntries = 128
    private static let maximumExpandedArchiveBytes: Int64 = 64 * 1_048_576
    private static let maximumManifestBytes: Int64 = 64 * 1_024
    private static let maximumIndexBytes: Int64 = 1 * 1_048_576

    /// Builds the zip archive.
    public static func encode(_ contents: Contents) throws -> Data {
        guard
            !contents.sourcesJSON.isEmpty || !contents.certificates.isEmpty
                || !contents.settingsJSON.isEmpty
        else {
            throw BackupError.emptyBundle
        }
        guard contents.certificates.count <= 64 else {
            throw BackupError.archiveLimitExceeded
        }

        let manifest = Manifest(
            created: ISO8601DateFormatter().string(from: Date()),
            format: currentFormat)
        let manifestData = try JSONEncoder().encode(manifest)
        guard Int64(manifestData.count) <= maximumManifestBytes else {
            throw BackupError.archiveLimitExceeded
        }

        var index: [CertificateIndex.Item] = []
        var profileCount = 0
        for (position, certificate) in contents.certificates.enumerated() {
            try validateCertificateMetadata(
                label: certificate.label, password: certificate.password)
            guard !certificate.p12.isEmpty,
                certificate.p12.count <= PKCS12Identity.maximumImportSize
            else {
                throw BackupError.undecodable("invalid PKCS#12 certificate payload")
            }
            if let profile = certificate.profile {
                guard !profile.isEmpty,
                    profile.count <= ProvisioningProfile.maximumImportSize
                else {
                    throw BackupError.undecodable("invalid provisioning profile payload")
                }
                profileCount += 1
            }
            let stem = certificatesPrefix + String(format: "%02d", position)
            index.append(
                .init(
                    label: certificate.label,
                    password: certificate.password,
                    packagePath: stem + ".p12",
                    profilePath: certificate.profile == nil
                        ? nil : stem + ".mobileprovision"))
        }

        let archiveEntryCount =
            1
            + (contents.sourcesJSON.isEmpty ? 0 : 1)
            + (contents.settingsJSON.isEmpty ? 0 : 1)
            + (index.isEmpty ? 0 : 1)
            + contents.certificates.count + profileCount
        guard archiveEntryCount <= maximumArchiveEntries else {
            throw BackupError.archiveLimitExceeded
        }

        let indexData =
            index.isEmpty
            ? nil : try JSONEncoder().encode(CertificateIndex(items: index))
        if let indexData, Int64(indexData.count) > maximumIndexBytes {
            throw BackupError.archiveLimitExceeded
        }

        var expandedBytes = Int64(manifestData.count)
        func accountForExpandedBytes(_ count: Int) throws {
            guard let value = Int64(exactly: count), value >= 0 else {
                throw BackupError.archiveLimitExceeded
            }
            let (next, overflow) = expandedBytes.addingReportingOverflow(value)
            guard !overflow, next <= maximumExpandedArchiveBytes else {
                throw BackupError.archiveLimitExceeded
            }
            expandedBytes = next
        }
        try accountForExpandedBytes(contents.sourcesJSON.count)
        try accountForExpandedBytes(contents.settingsJSON.count)
        if let indexData { try accountForExpandedBytes(indexData.count) }
        for certificate in contents.certificates {
            try accountForExpandedBytes(certificate.p12.count)
            if let profile = certificate.profile {
                try accountForExpandedBytes(profile.count)
            }
        }

        var writer = ZipArchiveWriter()
        try writer.addFile(path: manifestName, data: manifestData)
        if !contents.sourcesJSON.isEmpty {
            try writer.addFile(path: sourcesName, data: contents.sourcesJSON)
        }
        if !contents.settingsJSON.isEmpty {
            try writer.addFile(path: settingsName, data: contents.settingsJSON)
        }
        for (position, certificate) in contents.certificates.enumerated() {
            let stem = certificatesPrefix + String(format: "%02d", position)
            try writer.addFile(path: stem + ".p12", data: certificate.p12)
            if let profile = certificate.profile {
                try writer.addFile(path: stem + ".mobileprovision", data: profile)
            }
        }
        if let indexData {
            try writer.addFile(
                path: certificatesPrefix + "index.json",
                data: indexData)
        }
        return try writer.serialized()
    }

    /// Reads a bundle produced by `encode`.
    public static func decode(_ data: Data) throws -> Contents {
        let reader = try ZipArchiveReader(data: data)
        try validateArchiveDirectory(reader)
        guard let manifestEntry = reader.entry(named: manifestName) else {
            throw BackupError.missingEntry(manifestName)
        }
        let manifestData = try reader.extract(
            manifestEntry, maximumUncompressedBytes: maximumManifestBytes)
        guard
            let manifest = try? JSONDecoder().decode(
                Manifest.self,
                from: manifestData)
        else {
            throw BackupError.undecodable("manifest")
        }
        guard manifest.format == 1 || manifest.format == currentFormat else {
            throw BackupError.unsupportedFormat(manifest.format)
        }

        var sourcesJSON = Data()
        var settingsJSON = Data()
        if reader.entry(named: sourcesName) != nil {
            sourcesJSON = try reader.extract(name: sourcesName)
        }
        if reader.entry(named: settingsName) != nil {
            settingsJSON = try reader.extract(name: settingsName)
        }
        var certificates: [SavedCertificate] = []
        if reader.entry(named: certificatesPrefix + "index.json") != nil {
            guard let indexEntry = reader.entry(named: certificatesPrefix + "index.json") else {
                throw BackupError.missingEntry(certificatesPrefix + "index.json")
            }
            let indexData = try reader.extract(
                indexEntry, maximumUncompressedBytes: maximumIndexBytes)
            switch manifest.format {
            case 1:
                let legacy: LegacyV1CertificateIndex
                do {
                    legacy = try JSONDecoder().decode(
                        LegacyV1CertificateIndex.self,
                        from: indexData)
                } catch {
                    throw BackupError.undecodable("format 1 certificate index")
                }
                guard legacy.items.count <= 64 else { throw BackupError.archiveLimitExceeded }
                for (position, item) in legacy.items.enumerated() {
                    try validateCertificateMetadata(label: item.label, password: item.password)
                    let stem = certificatesPrefix + String(format: "%02d", position)
                    certificates.append(
                        try decodeCertificate(
                            reader: reader, label: item.label, password: item.password,
                            packagePath: stem + ".p12",
                            profilePath: item.hasProfile ? stem + ".mobileprovision" : nil))
                }
            case _ where manifest.format == currentFormat:
                let index: CertificateIndex
                do {
                    index = try JSONDecoder().decode(
                        CertificateIndex.self,
                        from: indexData)
                } catch {
                    throw BackupError.undecodable("certificate index")
                }
                guard index.items.count <= 64 else { throw BackupError.archiveLimitExceeded }
                for (position, item) in index.items.enumerated() {
                    try validateCertificateMetadata(label: item.label, password: item.password)
                    let stem = certificatesPrefix + String(format: "%02d", position)
                    let expectedPackage = stem + ".p12"
                    let expectedProfile = stem + ".mobileprovision"
                    guard item.packagePath == expectedPackage,
                        item.profilePath == nil || item.profilePath == expectedProfile
                    else {
                        throw BackupError.undecodable("unsafe certificate archive path")
                    }
                    certificates.append(
                        try decodeCertificate(
                            reader: reader, label: item.label, password: item.password,
                            packagePath: item.packagePath,
                            profilePath: item.profilePath))
                }
            default:
                throw BackupError.unsupportedFormat(manifest.format)
            }
        }
        guard
            !sourcesJSON.isEmpty || !settingsJSON.isEmpty
                || !certificates.isEmpty
        else {
            throw BackupError.emptyBundle
        }
        var expectedNames: Set<String> = [manifestName]
        if reader.entry(named: sourcesName) != nil { expectedNames.insert(sourcesName) }
        if reader.entry(named: settingsName) != nil { expectedNames.insert(settingsName) }
        if reader.entry(named: certificatesPrefix + "index.json") != nil {
            expectedNames.insert(certificatesPrefix + "index.json")
        }
        for position in certificates.indices {
            let stem = certificatesPrefix + String(format: "%02d", position)
            expectedNames.insert(stem + ".p12")
            if certificates[position].profile != nil {
                expectedNames.insert(stem + ".mobileprovision")
            }
        }
        for entry in reader.allEntries where !expectedNames.contains(entry.name) {
            throw BackupError.unexpectedArchiveEntry(entry.name)
        }
        return Contents(
            sourcesJSON: sourcesJSON, settingsJSON: settingsJSON,
            certificates: certificates)
    }

    private static func validateArchiveDirectory(_ reader: ZipArchiveReader) throws {
        let entries = reader.allEntries
        guard !entries.isEmpty, entries.count <= maximumArchiveEntries else {
            throw BackupError.archiveLimitExceeded
        }
        var names = Set<String>()
        var expanded: Int64 = 0
        for entry in entries {
            guard names.insert(entry.name).inserted else {
                throw BackupError.duplicateArchiveEntry(entry.name)
            }
            guard !entry.isDirectory, !entry.isSymlink,
                !entry.name.isEmpty, !entry.name.hasPrefix("/"),
                !entry.name.split(separator: "/").contains(".."),
                !entry.name.contains("\\")
            else {
                throw BackupError.unexpectedArchiveEntry(entry.name)
            }
            guard entry.uncompressedSize >= 0,
                entry.uncompressedSize <= maximumExpandedArchiveBytes
            else { throw BackupError.archiveLimitExceeded }
            let (next, overflow) = expanded.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, next <= maximumExpandedArchiveBytes else {
                throw BackupError.archiveLimitExceeded
            }
            expanded = next
        }
    }

    private static func validateCertificateMetadata(label: String, password: String) throws {
        guard !label.isEmpty, label.utf8.count <= 512,
            password.utf8.count <= 4_096
        else {
            throw BackupError.undecodable("invalid certificate metadata")
        }
    }

    private static func decodeCertificate(
        reader: ZipArchiveReader,
        label: String,
        password: String,
        packagePath: String,
        profilePath: String?
    ) throws -> SavedCertificate {
        guard let packageEntry = reader.entry(named: packagePath) else {
            throw BackupError.missingEntry(packagePath)
        }
        let package = try reader.extract(
            packageEntry,
            maximumUncompressedBytes: Int64(PKCS12Identity.maximumImportSize))
        guard !package.isEmpty else {
            throw BackupError.undecodable("empty PKCS#12 certificate")
        }
        let profile: Data?
        if let profilePath {
            guard let profileEntry = reader.entry(named: profilePath) else {
                throw BackupError.missingEntry(profilePath)
            }
            profile = try reader.extract(
                profileEntry,
                maximumUncompressedBytes: Int64(ProvisioningProfile.maximumImportSize))
            guard !(profile?.isEmpty ?? true) else {
                throw BackupError.undecodable("empty provisioning profile")
            }
        } else {
            profile = nil
        }
        return SavedCertificate(
            label: label, p12: package,
            password: password, profile: profile)
    }
}
