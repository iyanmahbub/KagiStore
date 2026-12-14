// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import OpenSSL
import Security
import Storage

// MARK: - Local Keypair, CSR & PKCS#12

extension AppleIDSigningService {
    public enum KeypairKind: String, Codable, CaseIterable, Sendable {
        case rsa2048
        case ecP256
    }

    public struct LocalDevelopmentKeyMaterial: Sendable {
        public var privateKeyPEM: Data
        public var csrPEM: String
        public var publicKeyDER: Data
    }

    /// Generates a local RSA-2048 or EC P-256 keypair and signed PKCS#10 Certificate Signing Request using OpenSSL.
    public func generateLocalKeypairAndCSR(
        commonName: String = "iOS Development",
        emailAddress: String,
        kind: KeypairKind = .rsa2048
    ) throws -> LocalDevelopmentKeyMaterial {
        let privateKey = try generatePrivateKey(kind: kind)
        defer { EVP_PKEY_free(privateKey) }

        let privateKeyPEM = try exportPrivateKeyPEM(from: privateKey)
        let publicKeyDER = try exportPublicKeyDER(from: privateKey)
        let csrPEM = try createSignedCSR(
            using: privateKey,
            commonName: commonName,
            emailAddress: emailAddress
        )
        return LocalDevelopmentKeyMaterial(
            privateKeyPEM: privateKeyPEM,
            csrPEM: csrPEM,
            publicKeyDER: publicKeyDER
        )
    }

    private func generatePrivateKey(kind: KeypairKind) throws -> OpaquePointer {
        let keyType = kind == .rsa2048 ? EVP_PKEY_RSA : EVP_PKEY_EC
        guard let context = EVP_PKEY_CTX_new_id(keyType, nil) else {
            throw KagiError.unavailable("Failed to initialize cryptographic key generator.")
        }
        defer { EVP_PKEY_CTX_free(context) }
        guard EVP_PKEY_keygen_init(context) > 0 else {
            throw KagiError.unavailable("Failed to start cryptographic key generation.")
        }

        switch kind {
        case .rsa2048:
            guard EVP_PKEY_CTX_set_rsa_keygen_bits(context, 2048) > 0 else {
                throw KagiError.unavailable("Failed to configure 2048-bit RSA modulus.")
            }
        case .ecP256:
            guard EVP_PKEY_CTX_set_ec_paramgen_curve_nid(context, NID_X9_62_prime256v1) > 0 else {
                throw KagiError.unavailable("Failed to configure P-256 elliptic curve.")
            }
        }

        var rawKey: OpaquePointer?
        guard EVP_PKEY_keygen(context, &rawKey) > 0, let privateKey = rawKey else {
            throw KagiError.unavailable("Failed to generate local development keypair.")
        }
        return privateKey
    }

    private func exportPrivateKeyPEM(from privateKey: OpaquePointer) throws -> Data {
        guard let buffer = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for private key.")
        }
        defer { BIO_free(buffer) }
        guard PEM_write_bio_PrivateKey(buffer, privateKey, nil, nil, 0, nil, nil) > 0 else {
            throw KagiError.unavailable("Failed to serialize generated private key.")
        }
        return Self.readBIOData(buffer)
    }

    private func exportPublicKeyDER(from privateKey: OpaquePointer) throws -> Data {
        guard let buffer = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for public key.")
        }
        defer { BIO_free(buffer) }
        guard i2d_PUBKEY_bio(buffer, privateKey) > 0 else {
            throw KagiError.unavailable("Failed to serialize public key DER.")
        }
        return Self.readBIOData(buffer)
    }

    private func createSignedCSR(
        using privateKey: OpaquePointer,
        commonName: String,
        emailAddress: String
    ) throws -> String {
        guard let request = X509_REQ_new() else {
            throw KagiError.unavailable("Failed to allocate X.509 CSR structure.")
        }
        defer { X509_REQ_free(request) }

        _ = X509_REQ_set_version(request, 0)
        if let subject = X509_REQ_get_subject_name(request) {
            _ = emailAddress.withCString { pointer in
                X509_NAME_add_entry_by_txt(subject, "emailAddress", MBSTRING_UTF8, pointer, -1, -1, 0)
            }
            _ = commonName.withCString { pointer in
                X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_UTF8, pointer, -1, -1, 0)
            }
            _ = "US".withCString { pointer in
                X509_NAME_add_entry_by_txt(subject, "C", MBSTRING_ASC, pointer, -1, -1, 0)
            }
        }
        guard X509_REQ_set_pubkey(request, privateKey) > 0,
              X509_REQ_sign(request, privateKey, EVP_sha256()) > 0 else {
            throw KagiError.unavailable("Failed to sign PKCS#10 Certificate Signing Request.")
        }

        guard let buffer = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate CSR buffer.")
        }
        defer { BIO_free(buffer) }
        guard PEM_write_bio_X509_REQ(buffer, request) > 0,
              let csrPEM = String(data: Self.readBIOData(buffer), encoding: .utf8) else {
            throw KagiError.unavailable("Failed to encode CSR as PEM.")
        }
        return csrPEM
    }

    /// Packages a DER X.509 development certificate and PEM private key into a password-protected `.p12` archive.
    public func createPKCS12Archive(
        certificateDER: Data,
        privateKeyPEM: Data,
        password: String,
        friendlyName: String = "Apple ID Development Certificate"
    ) throws -> Data {
        let certPtr: OpaquePointer? = certificateDER.withUnsafeBytes { rawBuf in
            var ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress
            return d2i_X509(nil, &ptr, certificateDER.count)
        }
        guard let x509 = certPtr else {
            throw KagiError.invalidInput("Apple Developer Portal returned an unreadable X.509 certificate.")
        }
        defer { X509_free(x509) }

        guard let keyBio = privateKeyPEM.withUnsafeBytes({ rawBuf -> OpaquePointer? in
            guard let base = rawBuf.baseAddress else { return nil }
            return BIO_new_mem_buf(base, Int32(privateKeyPEM.count))
        }) else {
            throw KagiError.unavailable("Unable to read private key buffer.")
        }
        defer { BIO_free(keyBio) }

        guard let pkey = PEM_read_bio_PrivateKey(keyBio, nil, nil, nil) else {
            throw KagiError.invalidInput("Unable to parse local private key PEM.")
        }
        defer { EVP_PKEY_free(pkey) }

        let p12Ptr: OpaquePointer? = password.withCString { passCStr in
            friendlyName.withCString { nameCStr in
                PKCS12_create(
                    UnsafeMutablePointer(mutating: passCStr),
                    UnsafeMutablePointer(mutating: nameCStr),
                    pkey,
                    x509,
                    nil,
                    NID_aes_256_cbc,
                    NID_aes_256_cbc,
                    100_000,
                    100_000,
                    0
                )
            }
        }
        guard let p12 = p12Ptr else {
            throw KagiError.unavailable("Failed to assemble PKCS#12 identity container.")
        }
        defer { PKCS12_free(p12) }
        let hasStrongMAC = password.withCString { passCStr in
            PKCS12_set_mac(p12, passCStr, -1, nil, 0, 100_000, EVP_sha256()) > 0
        }
        guard hasStrongMAC else {
            throw KagiError.unavailable("Failed to protect the PKCS#12 archive with SHA-256 integrity verification.")
        }

        guard let outBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate PKCS#12 output buffer.")
        }
        defer { BIO_free(outBio) }

        guard i2d_PKCS12_bio(outBio, p12) > 0 else {
            throw KagiError.unavailable("Failed to serialize PKCS#12 identity container.")
        }
        return Self.readBIOData(outBio)
    }
}
