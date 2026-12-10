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

    public func save(_ data: Data, for key: String) async throws {
        let query = baseQuery(key)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                await logKeychain("save", status: addStatus, severity: .error)
                throw VaultError.keychain(addStatus)
            }
        } else if status != errSecSuccess {
            await logKeychain("save", status: status, severity: .error)
            throw VaultError.keychain(status)
        }
        await logKeychain("save", status: errSecSuccess, severity: .info)
    }

    public func data(for key: String) async throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            await logKeychain("read", status: status, severity: .info)
            return nil
        }
        guard status == errSecSuccess else {
            await logKeychain("read", status: status, severity: .error)
            throw VaultError.keychain(status)
        }
        guard let data = result as? Data else {
            await logKeychain("read", status: status, severity: .error)
            throw VaultError.invalidData
        }
        await logKeychain("read", status: status, severity: .info)
        return data
    }

    public func delete(_ key: String) async throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            await logKeychain("delete", status: status, severity: .error)
            throw VaultError.keychain(status)
        }
        await logKeychain("delete", status: status, severity: .info)
    }

    /// Deletes only generic-password entries owned by this vault service.
    public func deleteAll() async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            await logKeychain("delete-all", status: status, severity: .error)
            throw VaultError.keychain(status)
        }
        await logKeychain("delete-all", status: status, severity: .info)
    }

    private func logKeychain(_ operation: String, status: OSStatus, severity: DiagnosticSeverity) async {
        await DiagnosticLogger.shared.record(
            domain: .keychain,
            operation: operation,
            stage: status == errSecSuccess || status == errSecItemNotFound ? "completed" : "failed",
            severity: severity,
            errorCode: status == errSecSuccess ? nil : String(status),
            humanSummary: "Keychain \(operation) \(severity == .error ? "failed" : "completed").",
            state: ["status": String(status)],
            file: #fileID,
            function: #function,
            line: #line
        )
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key]
    }
}
