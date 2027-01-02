//
//  KagiVaultArchive.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// The `.kagivault` file: one portable, password-sealed copy of everything that
/// is not in the app bundle.
///
/// A backup used to be a zip. This is the same content with two changes that
/// matter. First, it is sealed: the payload is AES-256-GCM under a key derived
/// from the passphrase with PBKDF2-HMAC-SHA256 and an independent 16-byte salt
/// per export, so two exports of the same device share no key material and a
/// captured file reveals nothing without the passphrase. Second, it is a
/// container: a magic string, a format version and a creation date sit outside
/// the ciphertext, so a future version can be detected and refused cleanly
/// instead of being misread as corruption.
///
/// The payload itself is the existing `BackupBundle` — sources, settings and the
/// Keychain-sealed certificates with their provisioning profiles — plus the
/// pairing records and the appearance preferences, which the bundle never
/// carried. The payload also carries the content-addressed per-app tweak vault,
/// including its payload bytes and assignment/enablement state. Nothing here
/// holds a plaintext secret at rest: the certificate block inside the payload
/// keeps its own Keychain-sealed form, and the passphrase is never written anywhere.
///
/// The format is deliberately boring: JSON around a base64 ciphertext. A vault
/// can be inspected with a text editor enough to tell its version and date, and
/// no part of the file depends on optional ZIP features.
public enum KagiVaultArchive {
    /// The extension the file carries everywhere it is shown.
    public static let fileExtension = "kagivault"
    /// First bytes of every vault, so a wrong file is refused by inspection.
    public static let magic = "KAGIVAULT"
    /// Format of the container around the ciphertext.
    public static let currentVersion = 1
    /// The same ceiling the in-app importer applies: a vault is not a drive.
    public static let maximumBytes = 512 * 1024 * 1024
    public static let maximumBackupBundleBytes = 256 * 1024 * 1024
    public static let maximumPairingRecords = 64
    public static let maximumPairingRecordBytes = 8 * 1024 * 1024
    public static let maximumPairingBytes = 64 * 1024 * 1024
    public static let maximumConfigurationBytes = 4 * 1024 * 1024
    public static let maximumTweakVaultArchiveBytes = 256 * 1024 * 1024

    public enum VaultError: Error, Equatable, LocalizedError {
        /// The bytes are not a vault: wrong magic, or not JSON at all.
        case notAVault
        /// A vault from a newer format than this build understands.
        case unsupportedVersion(Int)
        /// The passphrase did not open the envelope, or the ciphertext was
        /// altered. The two are indistinguishable by design.
        case wrongPassword
        /// A vault with no backup bundle, no pairing record and no preferences.
        case emptyVault
        /// Larger than `maximumBytes`.
        case tooLarge
        case invalidPayload

        public var errorDescription: String? {
            switch self {
            case .notAVault:
                return "That file is not a KagiStore vault."
            case .unsupportedVersion(let version):
                return "This vault uses format \(version), which this build does not read."
            case .wrongPassword:
                return "The passphrase did not open this vault, or the file has been altered."
            case .emptyVault:
                return "This vault is empty: it holds no sources, certificates, pairing records, settings or tweak payloads."
            case .tooLarge:
                return "This vault is larger than the supported size."
            case .invalidPayload:
                return "This vault contains invalid or oversized backup data."
            }
        }
    }

    /// One pairing file, kept as the bytes that were imported.
    public struct PairingEntry: Codable, Sendable, Equatable, Identifiable {
        /// The file name the record was imported under.
        public let label: String
        /// `PairingStore.exportData(_:)` output: the record as it arrived.
        public let data: Data

        public var id: String { label }

        public init(label: String, data: Data) {
            self.label = label
            self.data = data
        }
    }

    /// The preferences a restore can put back.
    ///
    /// These are plain values rather than a blob so a future version can add one
    /// without invalidating every vault already written: absent keys decode as
    /// `nil` and leave the current setting alone.
    public struct Preferences: Codable, Sendable, Equatable {
        public var visualTheme: String?
        public var fontFamily: String?
        public var fontScale: Double?
        public var animationsEnabled: Bool?
        public var userTintHex: String?
        /// `StoreConfiguration` as JSON, kept opaque here so this file does not
        /// depend on the settings type's shape.
        public var configurationJSON: Data?

        public init(
            visualTheme: String? = nil,
            fontFamily: String? = nil,
            fontScale: Double? = nil,
            animationsEnabled: Bool? = nil,
            userTintHex: String? = nil,
            configurationJSON: Data? = nil
        ) {
            self.visualTheme = visualTheme
            self.fontFamily = fontFamily
            self.fontScale = fontScale
            self.animationsEnabled = animationsEnabled
            self.userTintHex = userTintHex
            self.configurationJSON = configurationJSON
        }

        /// True when there is nothing worth restoring.
        public var isEmpty: Bool {
            visualTheme == nil && fontFamily == nil && fontScale == nil
                && animationsEnabled == nil && userTintHex == nil
                && configurationJSON == nil
        }
    }

    /// Everything a vault carries.
    public struct Payload: Sendable, Equatable {
        /// `BackupBundle.encode(_:)` output: sources, settings, certificates.
        public let backupBundle: Data
        public let pairingRecords: [PairingEntry]
        public let preferences: Preferences
        /// Portable per-app tweak payloads and their target/enablement assignments.
        /// This remains opaque to KagiStoreKit and is validated by the app vault.
        public let tweakVaultArchive: Data?

        public init(
            backupBundle: Data = Data(),
            pairingRecords: [PairingEntry] = [],
            preferences: Preferences = Preferences(),
            tweakVaultArchive: Data? = nil
        ) {
            self.backupBundle = backupBundle
            self.pairingRecords = pairingRecords
            self.preferences = preferences
            self.tweakVaultArchive = tweakVaultArchive
        }

        public var isEmpty: Bool {
            backupBundle.isEmpty && pairingRecords.isEmpty && preferences.isEmpty
                && (tweakVaultArchive?.isEmpty ?? true)
        }
    }

    // MARK: - Container

    private struct Container: Codable {
        let magic: String
        let version: Int
        let created: String
        let envelope: BackupEnvelope
    }

    private struct Inner: Codable {
        let bundle: Data
        let pairings: [PairingEntry]
        let preferences: Preferences
        let tweakVault: Data?
    }

    /// True when these bytes begin with the vault magic. Cheap enough to run on
    /// every opened file, and it never decrypts anything.
    public static func isVault(_ data: Data) -> Bool {
        guard data.count <= maximumBytes,
            let container = try? JSONDecoder().decode(Container.self, from: data)
        else { return false }
        return container.magic == magic
    }

    /// Seals a payload into vault bytes.
    ///
    /// Encoding happens inside this function so no caller can accidentally keep
    /// a JSON copy of the secrets around, and the ciphertext is produced by
    /// `BackupEnvelope` — one implementation of AES-256-GCM and PBKDF2 for
    /// backups, not two.
    public static func seal(_ payload: Payload, password: String) throws -> Data {
        guard !payload.isEmpty else { throw VaultError.emptyVault }
        try validate(payload)
        guard !password.isEmpty else { throw BackupEnvelope.EnvelopeError.invalidPassword }
        let inner = Inner(
            bundle: payload.backupBundle,
            pairings: payload.pairingRecords,
            preferences: payload.preferences,
            tweakVault: payload.tweakVaultArchive)
        let encoded = try JSONEncoder().encode(inner)
        let envelope = try BackupEnvelope.seal(encoded, password: password)
        let container = Container(
            magic: magic,
            version: currentVersion,
            created: ISO8601DateFormatter().string(from: Date()),
            envelope: envelope)
        let data = try JSONEncoder().encode(container)
        guard data.count <= maximumBytes else { throw VaultError.tooLarge }
        return data
    }

    /// Opens vault bytes. A wrong passphrase and a modified file are reported as
    /// the same error, because distinguishing them would tell an attacker which
    /// guess was closer.
    public static func open(_ data: Data, password: String) throws -> Payload {
        guard data.count <= maximumBytes else { throw VaultError.tooLarge }
        guard let container = try? JSONDecoder().decode(Container.self, from: data),
            container.magic == magic
        else {
            throw VaultError.notAVault
        }
        guard container.version == currentVersion else {
            throw VaultError.unsupportedVersion(container.version)
        }
        let plaintext: Data
        do {
            plaintext = try container.envelope.open(password: password)
        } catch {
            throw VaultError.wrongPassword
        }
        guard let inner = try? JSONDecoder().decode(Inner.self, from: plaintext) else {
            // The envelope authenticated, so this is a payload we wrote and
            // cannot read: refuse rather than restore half of it.
            throw VaultError.notAVault
        }
        let payload = Payload(
            backupBundle: inner.bundle,
            pairingRecords: inner.pairings,
            preferences: inner.preferences,
            tweakVaultArchive: inner.tweakVault)
        guard !payload.isEmpty else { throw VaultError.emptyVault }
        try validate(payload)
        return payload
    }

    /// Validates payload sizes and portable pairing labels before encryption and
    /// again after authentication. This prevents a validly sealed but unusable
    /// vault from exhausting memory or creating ambiguous Keychain restore rows.
    private static func validate(_ payload: Payload) throws {
        guard payload.backupBundle.count <= maximumBackupBundleBytes,
            payload.pairingRecords.count <= maximumPairingRecords,
            (payload.preferences.configurationJSON?.count ?? 0) <= maximumConfigurationBytes,
            (payload.tweakVaultArchive?.count ?? 0) <= maximumTweakVaultArchiveBytes,
            (payload.preferences.visualTheme?.utf8.count ?? 0) <= 64,
            (payload.preferences.fontFamily?.utf8.count ?? 0) <= 64,
            (payload.preferences.userTintHex?.utf8.count ?? 0) <= 16,
            payload.preferences.fontScale.map({ $0.isFinite && (0.5...3.0).contains($0) }) ?? true
        else { throw VaultError.invalidPayload }

        var labels = Set<String>()
        var totalPairingBytes = 0
        for record in payload.pairingRecords {
            let label = record.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, label.utf8.count <= 128,
                labels.insert(label.lowercased()).inserted,
                !record.data.isEmpty, record.data.count <= maximumPairingRecordBytes
            else { throw VaultError.invalidPayload }
            let (next, overflow) = totalPairingBytes.addingReportingOverflow(record.data.count)
            guard !overflow, next <= maximumPairingBytes else {
                throw VaultError.invalidPayload
            }
            totalPairingBytes = next
        }
    }

    /// The file name a new export should carry, with the date it was taken.
    public static func suggestedFileName(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return "KagiStore-\(formatter.string(from: date)).\(fileExtension)"
    }
}
