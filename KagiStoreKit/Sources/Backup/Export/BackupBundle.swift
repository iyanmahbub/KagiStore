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
    }

    public static let currentFormat = 1

    /// One signing identity inside the bundle.
    public struct SavedCertificate: Sendable {
        public let label: String
        public let p12: Data
        public let password: String
        public let profile: Data?

        public init(label: String, p12: Data, password: String,
                    profile: Data? = nil) {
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

        public init(sourcesJSON: Data, settingsJSON: Data,
                    certificates: [SavedCertificate]) {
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
            let hasProfile: Bool
        }
        let items: [Item]
    }

    private static let manifestName = "manifest.json"
    private static let sourcesName = "sources.json"
    private static let settingsName = "settings.json"
    private static let certificatesPrefix = "certificates/"

    /// Builds the zip archive.
    public static func encode(_ contents: Contents) throws -> Data {
        guard !contents.sourcesJSON.isEmpty || !contents.certificates.isEmpty
                || !contents.settingsJSON.isEmpty else {
            throw BackupError.emptyBundle
        }
        var writer = ZipArchiveWriter()
        let manifest = Manifest(
            created: ISO8601DateFormatter().string(from: Date()),
            format: currentFormat)
        try writer.addFile(path: manifestName,
                           data: try JSONEncoder().encode(manifest))
        if !contents.sourcesJSON.isEmpty {
            try writer.addFile(path: sourcesName, data: contents.sourcesJSON)
        }
        if !contents.settingsJSON.isEmpty {
            try writer.addFile(path: settingsName, data: contents.settingsJSON)
        }
        var index: [CertificateIndex.Item] = []
        for (position, certificate) in contents.certificates.enumerated() {
            let stem = certificatesPrefix + String(format: "%02d", position)
            try writer.addFile(path: stem + ".p12", data: certificate.p12)
            if let profile = certificate.profile {
                try writer.addFile(path: stem + ".mobileprovision", data: profile)
            }
            index.append(.init(label: certificate.label,
                              password: certificate.password,
                              hasProfile: certificate.profile != nil))
        }
        if !index.isEmpty {
            let encoded = try JSONEncoder().encode(CertificateIndex(items: index))
            try writer.addFile(path: certificatesPrefix + "index.json",
                               data: encoded)
        }
        return writer.serialized()
    }

    /// Reads a bundle produced by `encode`.
    public static func decode(_ data: Data) throws -> Contents {
        let reader = try ZipArchiveReader(data: data)
        guard let manifestEntry = reader.entry(named: manifestName) else {
            throw BackupError.missingEntry(manifestName)
        }
        let manifestData = try reader.extract(manifestEntry)
        guard let manifest = try? JSONDecoder().decode(Manifest.self,
                                                       from: manifestData) else {
            throw BackupError.undecodable("manifest")
        }
        guard manifest.format == currentFormat else {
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
            let indexData = try reader.extract(name: certificatesPrefix + "index.json")
            guard let index = try? JSONDecoder().decode(CertificateIndex.self,
                                                        from: indexData) else {
                throw BackupError.undecodable("certificate index")
            }
            for (position, item) in index.items.enumerated() {
                let stem = certificatesPrefix + String(format: "%02d", position)
                guard let p12Entry = reader.entry(named: stem + ".p12") else {
                    throw BackupError.missingEntry(stem + ".p12")
                }
                let p12 = try reader.extract(p12Entry)
                var profile: Data?
                if item.hasProfile, let profileEntry = reader.entry(named: stem + ".mobileprovision") {
                    profile = try reader.extract(profileEntry)
                }
                certificates.append(SavedCertificate(label: item.label, p12: p12,
                                                     password: item.password,
                                                     profile: profile))
            }
        }
        guard !sourcesJSON.isEmpty || !settingsJSON.isEmpty
                || !certificates.isEmpty else {
            throw BackupError.emptyBundle
        }
        return Contents(sourcesJSON: sourcesJSON, settingsJSON: settingsJSON,
                        certificates: certificates)
    }
}
