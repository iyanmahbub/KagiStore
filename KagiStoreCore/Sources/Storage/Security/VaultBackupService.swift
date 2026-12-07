// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Security

/// Authenticated-encryption envelope produced by ``VaultBackupService``.
public struct VaultBackupManifest: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let key: String
        public let purposes: [String]

        public init(key: String, purposes: [String] = ["application"]) {
            self.key = key
            self.purposes = purposes
        }
    }

    public var createdAt: Date
    public var appVersion: String
    public var algorithm: String
    public var salt: Data
    public var iterations: UInt32
    public var entries: [Entry]

    public init(createdAt: Date = .now,
                appVersion: String,
                algorithm: String = "AES-256-GCM",
                salt: Data,
                iterations: UInt32 = VaultBackupService.manifestIterations,
                entries: [Entry]) {
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.algorithm = algorithm
        self.salt = salt
        self.iterations = iterations
        self.entries = entries
    }
}

/// Encrypted `.kagibackup` export and restore for every Keychain Vault key.
public actor VaultBackupService {
    public enum BackupError: LocalizedError, Equatable {
        case invalidPassphrase
        case unsupportedFormat
        case emptyBackup
        case keychainFailure(String)

        public var errorDescription: String? {
            switch self {
            case .invalidPassphrase: "The passphrase could not decrypt this backup."
            case .unsupportedFormat: "The selected file is not a KagiStore backup."
            case .emptyBackup: "The selected backup does not contain any vault entries."
            case .keychainFailure(let detail): "The Keychain rejected an entry: \(detail)"
            }
        }
    }

    public static let fileExtension = "kagibackup"
    public static let manifestIterations: UInt32 = 210_000
    private static let magic = "KAGIBACKUP1"
    /// Vault entry purposes surfaced in the backup manifest.
    public static let purposeLabels = ["certificate", "provisioning", "apple-id", "anisette", "pairing"]

    private let vault: any SecretVaulting
    private let knownKeys: @Sendable () -> [String]

    public init(vault: any SecretVaulting, knownKeys: @escaping @Sendable () -> [String]) {
        self.vault = vault
        self.knownKeys = knownKeys
    }

    /// Exports all readable vault entries into a `.kagibackup` blob derived from `passphrase`.
    public func export(passphrase: String, appVersion: String) async throws -> Data {
        guard !passphrase.isEmpty else { throw BackupError.invalidPassphrase }
        let keys = knownKeys().filter { !$0.isEmpty }
        var payload: [String: Data] = [:]
        var manifestEntries: [VaultBackupManifest.Entry] = []
        for key in keys {
            guard let data = try await vault.data(for: key) else { continue }
            payload[key] = data
            manifestEntries.append(VaultBackupManifest.Entry(key: key, purposes: ["application"]))
        }
        guard !manifestEntries.isEmpty else { throw BackupError.emptyBackup }
        let salt = try VaultBackupCrypto.randomBytes(count: 16)
        let manifest = VaultBackupManifest(appVersion: appVersion, salt: salt, entries: manifestEntries)
        let encodedPayload = try JSONEncoder().encode(payload)
        let manifestData = try JSONEncoder().encode(manifest)
        let key = try VaultBackupCrypto.deriveKey(passphrase: passphrase, salt: salt, iterations: manifest.iterations)
        let sealed = try VaultBackupCrypto.seal(encodedPayload, key: key, associatedData: manifestData)
        var manifestLength = UInt32(manifestData.count).bigEndian
        var output = Data(Self.magic.utf8)
        withUnsafeBytes(of: &manifestLength) { output.append(contentsOf: $0) }
        output.append(manifestData)
        output.append(sealed)
        return output
    }

    /// Restores entries from `backupData`; entries already in the vault are overwritten.
    public func restore(_ backupData: Data, passphrase: String) async throws -> Int {
        guard !passphrase.isEmpty else { throw BackupError.invalidPassphrase }
        guard let parsed = try VaultBackupCrypto.parse(backupData, expectedMagic: Self.magic) else {
            throw BackupError.unsupportedFormat
        }
        let manifest = try JSONDecoder().decode(VaultBackupManifest.self, from: parsed.manifest)
        guard manifest.algorithm == "AES-256-GCM" else { throw BackupError.unsupportedFormat }
        let key = try VaultBackupCrypto.deriveKey(passphrase: passphrase,
                                                  salt: manifest.salt,
                                                  iterations: manifest.iterations)
        let payloadData: Data
        do {
            payloadData = try VaultBackupCrypto.open(parsed.ciphertext, key: key, associatedData: parsed.manifest)
        } catch {
            throw BackupError.invalidPassphrase
        }
        let payload = try JSONDecoder().decode([String: Data].self, from: payloadData)
        var restored = 0
        for entry in manifest.entries {
            guard let value = payload[entry.key] else { continue }
            do {
                try await vault.save(value, for: entry.key)
                restored += 1
            } catch {
                throw BackupError.keychainFailure(entry.key)
            }
        }
        return restored
    }

    /// Lists entry keys without decrypting, so UI can preview a backup before restore.
    public static func previewKeys(_ backupData: Data) throws -> [VaultBackupManifest.Entry] {
        guard let parsed = try VaultBackupCrypto.parse(backupData, expectedMagic: magic) else {
            throw BackupError.unsupportedFormat
        }
        return try JSONDecoder().decode(VaultBackupManifest.self, from: parsed.manifest).entries
    }
}
