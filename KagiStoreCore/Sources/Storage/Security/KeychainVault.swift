// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Security

/// Storage contract for secret material so backup and signing flows can be tested without the Keychain.
public protocol SecretVaulting: Sendable {
    func save(_ data: Data, for key: String) async throws
    func data(for key: String) async throws -> Data?
    func delete(_ key: String) async throws
}

/// Isolates generic-password secrets in the device keychain.
public actor KeychainVault: SecretVaulting {
    public enum VaultError: Error, Equatable {
        case keychain(OSStatus)
        case invalidData
    }

    private let service: String

    public init(service: String = Bundle.main.bundleIdentifier ?? "app.credentials") {
        self.service = service
    }

    public func save(_ data: Data, for key: String) throws {
        let query = baseQuery(key)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw VaultError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw VaultError.keychain(status)
        }
    }

    public func data(for key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = result as? Data else { throw VaultError.invalidData }
        return data
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }

    /// Deletes only generic-password entries owned by this vault service.
    public func deleteAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.keychain(status)
        }
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key]
    }
}
