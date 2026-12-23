//
//  AppleIDSessionVault.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Persists only native Apple sessions in the device Keychain. The storage key
/// is domain-separated from provider/relay credentials, and the serialized
/// model has no `AccountSession.sessionToken` field or conversion.
public struct AppleIDSessionVault: Sendable {
    private let vault: CredentialVault

    public init(vault: CredentialVault) {
        self.vault = vault
    }

    public func save(_ session: AppleIDNativeSession) throws {
        let identifier = session.grandSlamCredentials.accountIdentifier
        let key = Self.key(for: identifier)
        let data = try JSONEncoder().encode(session)
        try vault.store(data, forKey: key)
        do {
            var identifiers =
                (try? vault.readString(forKey: Self.indexKey))
                .map { $0.split(separator: "\n").map(String.init) } ?? []
            if !identifiers.contains(identifier.adsid) { identifiers.append(identifier.adsid) }
            try vault.store(string: identifiers.joined(separator: "\n"), forKey: Self.indexKey)
        } catch {
            try? vault.delete(forKey: key)
            throw error
        }
    }

    public func loadAll() -> [AppleIDNativeSession] {
        guard let encoded = try? vault.readString(forKey: Self.indexKey),
            encoded.utf8.count <= 16_384
        else { return [] }
        let identifiers = encoded.split(separator: "\n")
        guard identifiers.count <= 64 else { return [] }
        return identifiers.compactMap { rawIdentifier in
            guard let identifier = try? AppleIDAccountIdentifier(adsid: String(rawIdentifier)) else { return nil }
            return try? load(for: identifier)
        }
    }

    public func load(for identifier: AppleIDAccountIdentifier) throws -> AppleIDNativeSession {
        let data = try vault.read(forKey: Self.key(for: identifier))
        guard data.count <= 256 * 1024 else { throw VaultError.unexpectedData }
        return try JSONDecoder().decode(AppleIDNativeSession.self, from: data)
    }

    public func remove(for identifier: AppleIDAccountIdentifier) throws {
        try vault.delete(forKey: Self.key(for: identifier))
        let identifiers =
            (try? vault.readString(forKey: Self.indexKey))
            .map { $0.split(separator: "\n").map(String.init) } ?? []
        let remaining = identifiers.filter { $0 != identifier.adsid }
        if remaining.isEmpty {
            try? vault.delete(forKey: Self.indexKey)
        } else {
            try? vault.store(string: remaining.joined(separator: "\n"), forKey: Self.indexKey)
        }
    }

    private static let indexKey = "appleid.native-session.index.v1"

    private static func key(for identifier: AppleIDAccountIdentifier) -> String {
        let digest = CryptoKit.SHA256.hash(data: Data(identifier.adsid.utf8))
        let suffix = digest.map { String(format: "%02x", $0) }.joined()
        return CertificateVaultKeys.appleNativeSession(suffix)
    }
}
