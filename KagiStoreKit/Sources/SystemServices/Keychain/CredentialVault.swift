//
//  CredentialVault.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Errors raised while reading or writing the credential vault.
public enum VaultError: Error, Equatable, Sendable {
    case notFound
    case accessDenied
    case unexpectedData
    case platformUnavailable
}

/// A place where short-lived secrets live between prompt and use.
///
/// KagiStore stores three kinds of secret: the passphrase of an imported
/// `.p12`, the password of an Apple ID account session, and the PIN shown
/// during pairing. All of them belong in the platform keychain, never in
/// plain files, and never in the log.
public protocol CredentialVault: Sendable {
    func store(_ secret: Data, forKey key: String) throws
    func read(forKey key: String) throws -> Data
    func delete(forKey key: String) throws
    func contains(_ key: String) -> Bool
}

public extension CredentialVault {
    /// Stores a UTF-8 string secret.
    func store(string: String, forKey key: String) throws {
        try store(Data(string.utf8), forKey: key)
    }

    /// Reads a UTF-8 string secret.
    func readString(forKey key: String) throws -> String {
        guard let string = String(data: try read(forKey: key), encoding: .utf8) else {
            throw VaultError.unexpectedData
        }
        return string
    }
}

/// Keychain-backed vault using generic password items scoped to this device.
///
/// The item class is `kSecClassGenericPassword` with
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, so secrets never leave the
/// device through backups or migrations.
public final class KeychainVault: CredentialVault, @unchecked Sendable {
    private let service: String
    private let accessGroup: String?
    private let queue = DispatchQueue(label: "kagistore.vault")

    public init(service: String? = nil, accessGroup: String? = nil) {
        let bundleIdentifier =
            BrandingConfiguration.bundleIdentifier
            ?? Bundle.main.bundleIdentifier
            ?? "application"
        self.service =
            service
            ?? BrandingConfiguration.credentialServiceIdentifier
            ?? "\(bundleIdentifier).credentials"
        self.accessGroup = accessGroup
    }

    public func store(_ secret: Data, forKey key: String) throws {
        try queue.sync {
            #if canImport(Security)
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: key,
                ]
                if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
                var update = [String: Any]()
                update[kSecValueData as String] = secret
                let updateStatus = SecItemUpdate(
                    query as CFDictionary,
                    update as CFDictionary)
                if updateStatus == errSecItemNotFound {
                    var add = query
                    add[kSecValueData as String] = secret
                    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                    let addStatus = SecItemAdd(add as CFDictionary, nil)
                    guard addStatus == errSecSuccess else {
                        throw VaultError.accessDenied
                    }
                } else if updateStatus != errSecSuccess {
                    throw VaultError.accessDenied
                }
            #else
                throw VaultError.platformUnavailable
            #endif
        }
    }

    public func read(forKey key: String) throws -> Data {
        try queue.sync {
            #if canImport(Security)
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: key,
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]
                if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                if status == errSecItemNotFound {
                    throw VaultError.notFound
                }
                guard status == errSecSuccess, let data = result as? Data else {
                    throw VaultError.accessDenied
                }
                return data
            #else
                throw VaultError.platformUnavailable
            #endif
        }
    }

    public func delete(forKey key: String) throws {
        try queue.sync {
            #if canImport(Security)
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: key,
                ]
                if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw VaultError.accessDenied
                }
            #else
                throw VaultError.platformUnavailable
            #endif
        }
    }

    public func contains(_ key: String) -> Bool {
        (try? read(forKey: key)) != nil
    }
}

/// A vault backed by a dictionary, for tests and for platforms without the
/// Security framework.
public final class InMemoryCredentialVault: CredentialVault, @unchecked Sendable {
    private let queue = DispatchQueue(label: "kagistore.vault.memory")
    private var storage: [String: Data] = [:]

    public init() {}

    public func store(_ secret: Data, forKey key: String) throws {
        queue.sync { storage[key] = secret }
    }

    public func read(forKey key: String) throws -> Data {
        try queue.sync {
            guard let value = storage[key] else { throw VaultError.notFound }
            return value
        }
    }

    public func delete(forKey key: String) throws {
        queue.sync { storage[key] = nil }
    }

    public func contains(_ key: String) -> Bool {
        queue.sync { storage[key] != nil }
    }
}
