//
//  KeychainPrivateKeyStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(CryptoKit)
    import CryptoKit
#endif
#if canImport(Security)
    import Security
#endif

/// Persists imported RSA private keys and resolves generated EC/RSA CSR keys as
/// permanent, device-only Keychain items. Private-key bytes are never written
/// to an app file or diagnostic log.
public enum KeychainPrivateKeyStore {
    public enum StoreError: Error, Equatable {
        case platformUnavailable
        case invalidKey
        case certificateKeyMismatch
        case keychainStatus(Int32)
    }

    #if canImport(Security) && canImport(CryptoKit)
        public static func storeRSAKey(_ privateKeyDER: Data, certificateDER: Data) throws -> SecKey {
            guard
                let privateKey = SecKeyCreateWithData(
                    privateKeyDER as CFData,
                    [
                        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                    ] as CFDictionary,
                    nil),
                let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
                let certificateKey = SecCertificateCopyKey(certificate),
                let privatePublicKey = SecKeyCopyPublicKey(privateKey),
                let certificatePublicDER = externalRepresentation(certificateKey),
                let privatePublicDER = externalRepresentation(privatePublicKey),
                certificatePublicDER == privatePublicDER
            else {
                throw StoreError.certificateKeyMismatch
            }
            let tag = applicationTag(for: certificateDER)
            if let existing = try existingKey(tag: tag) {
                guard let publicKey = SecKeyCopyPublicKey(existing),
                    externalRepresentation(publicKey) == privatePublicDER
                else {
                    throw StoreError.certificateKeyMismatch
                }
                return existing
            }
            var keyAttributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: tag,
                kSecAttrIsPermanent as String: true,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            if let size = (SecKeyCopyAttributes(privateKey) as? [String: Any])?[kSecAttrKeySizeInBits as String] {
                keyAttributes[kSecAttrKeySizeInBits as String] = size
            }
            var creationError: Unmanaged<CFError>?
            guard
                SecKeyCreateWithData(
                    privateKeyDER as CFData, keyAttributes as CFDictionary, &creationError) != nil
            else {
                throw StoreError.invalidKey
            }
            guard let persisted = try existingKey(tag: tag),
                let persistedPublic = SecKeyCopyPublicKey(persisted),
                let persistedPublicDER = externalRepresentation(persistedPublic),
                persistedPublicDER == privatePublicDER
            else {
                throw StoreError.keychainStatus(errSecItemNotFound)
            }
            return persisted
        }

        /// Returns a generated EC private key only when its public component
        /// matches the leaf certificate returned for the corresponding CSR.
        public static func copyECKey(
            applicationTag: Data,
            certificateDER: Data
        ) throws -> SecKey {
            guard !applicationTag.isEmpty,
                let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
                let certificateKey = SecCertificateCopyKey(certificate),
                let expectedPublicDER = externalRepresentation(certificateKey)
            else {
                throw StoreError.invalidKey
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: applicationTag,
                kSecReturnRef as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let result else {
                throw StoreError.keychainStatus(status)
            }
            guard CFGetTypeID(result) == SecKeyGetTypeID() else {
                throw StoreError.invalidKey
            }
            let privateKey = unsafeBitCast(result, to: SecKey.self)
            guard let publicKey = SecKeyCopyPublicKey(privateKey),
                externalRepresentation(publicKey) == expectedPublicDER
            else {
                throw StoreError.certificateKeyMismatch
            }
            return privateKey
        }

        /// Returns a generated RSA private key only when its public component
        /// matches the leaf certificate returned for the corresponding CSR.
        public static func copyGeneratedRSAKey(
            applicationTag: Data,
            certificateDER: Data
        ) throws -> SecKey {
            guard !applicationTag.isEmpty,
                let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
                let certificateKey = SecCertificateCopyKey(certificate),
                let expectedPublicDER = externalRepresentation(certificateKey)
            else {
                throw StoreError.invalidKey
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: applicationTag,
                kSecReturnRef as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let result else {
                throw StoreError.keychainStatus(status)
            }
            guard CFGetTypeID(result) == SecKeyGetTypeID() else {
                throw StoreError.invalidKey
            }
            let privateKey = unsafeBitCast(result, to: SecKey.self)
            guard let publicKey = SecKeyCopyPublicKey(privateKey),
                externalRepresentation(publicKey) == expectedPublicDER
            else {
                throw StoreError.certificateKeyMismatch
            }
            return privateKey
        }

        /// Deletes one pending RSA CSR key after issuance is rejected or cancelled.
        public static func deleteGeneratedRSAKey(applicationTag: Data) throws {
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: applicationTag,
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError.keychainStatus(status)
            }
        }

        /// Deletes a pending CSR key regardless of whether it was generated
        /// by the legacy EC flow or the current RSA-2048 flow.
        public static func deleteGeneratedKey(applicationTag: Data) throws {
            guard !applicationTag.isEmpty else { throw StoreError.invalidKey }
            for keyType in [kSecAttrKeyTypeRSA, kSecAttrKeyTypeECSECPrimeRandom] {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassKey,
                    kSecAttrKeyType as String: keyType,
                    kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                    kSecAttrApplicationTag as String: applicationTag,
                ]
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw StoreError.keychainStatus(status)
                }
            }
        }

        /// Deletes one pending EC CSR key after issuance is rejected or cancelled.
        public static func deleteGeneratedECKey(applicationTag: Data) throws {
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: applicationTag,
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError.keychainStatus(status)
            }
        }

        public static func containsKey(for certificateDER: Data) -> Bool {
            (try? existingKey(tag: applicationTag(for: certificateDER))) != nil
        }

        /// Deletes only the Keychain item whose tag is derived from this
        /// certificate. This is intended for identity-removal/cleanup flows.
        public static func deleteKey(for certificateDER: Data) throws {
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: applicationTag(for: certificateDER),
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError.keychainStatus(status)
            }
        }

        private static func existingKey(tag: Data) throws -> SecKey? {
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrApplicationTag as String: tag,
                kSecReturnRef as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let result else {
                throw StoreError.keychainStatus(status)
            }
            guard CFGetTypeID(result) == SecKeyGetTypeID() else {
                throw StoreError.invalidKey
            }
            return unsafeBitCast(result, to: SecKey.self)
        }

        private static func applicationTag(for certificateDER: Data) -> Data {
            Data(CryptoKit.SHA256.hash(data: certificateDER))
        }

        private static func externalRepresentation(_ key: SecKey) -> Data? {
            var error: Unmanaged<CFError>?
            return SecKeyCopyExternalRepresentation(key, &error) as Data?
        }
    #else
        public static func storeRSAKey(_ privateKeyDER: Data, certificateDER: Data) throws -> Never {
            throw StoreError.platformUnavailable
        }

        public static func copyECKey(applicationTag: Data, certificateDER: Data) throws -> Never {
            throw StoreError.platformUnavailable
        }
        public static func copyGeneratedRSAKey(applicationTag: Data, certificateDER: Data) throws -> Never {
            throw StoreError.platformUnavailable
        }
        public static func deleteGeneratedRSAKey(applicationTag: Data) throws {
            throw StoreError.platformUnavailable
        }
        public static func deleteGeneratedKey(applicationTag: Data) throws {
            throw StoreError.platformUnavailable
        }
        public static func deleteGeneratedECKey(applicationTag: Data) throws {
            throw StoreError.platformUnavailable
        }
        public static func containsKey(for certificateDER: Data) -> Bool { false }
        public static func deleteKey(for certificateDER: Data) throws {
            throw StoreError.platformUnavailable
        }
    #endif
}
