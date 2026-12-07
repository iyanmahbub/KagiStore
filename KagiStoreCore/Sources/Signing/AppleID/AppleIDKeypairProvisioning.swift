// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreDomain
import Security
import Signing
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
        guard let pkeyCtx = EVP_PKEY_CTX_new_id(kind == .rsa2048 ? EVP_PKEY_RSA : EVP_PKEY_EC, nil) else {
            throw KagiError.unavailable("Failed to initialize cryptographic key generator.")
        }
        defer { EVP_PKEY_CTX_free(pkeyCtx) }

        guard EVP_PKEY_keygen_init(pkeyCtx) > 0 else {
            throw KagiError.unavailable("Failed to start cryptographic key generation.")
        }

        if kind == .rsa2048 {
            guard EVP_PKEY_CTX_set_rsa_keygen_bits(pkeyCtx, 2048) > 0 else {
                throw KagiError.unavailable("Failed to configure 2048-bit RSA modulus.")
            }
        } else {
            guard EVP_PKEY_CTX_set_ec_paramgen_curve_nid(pkeyCtx, NID_X9_62_prime256v1) > 0 else {
                throw KagiError.unavailable("Failed to configure P-256 elliptic curve.")
            }
        }

        var rawPKey: OpaquePointer?
        guard EVP_PKEY_keygen(pkeyCtx, &rawPKey) > 0, let pkey = rawPKey else {
            throw KagiError.unavailable("Failed to generate local development keypair.")
        }
        defer { EVP_PKEY_free(pkey) }

        // Export Private Key PEM
        guard let privBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for private key.")
        }
        defer { BIO_free(privBio) }
        guard PEM_write_bio_PrivateKey(privBio, pkey, nil, nil, 0, nil, nil) > 0 else {
            throw KagiError.unavailable("Failed to serialize generated private key.")
        }
        let privateKeyPEM = Self.readBIOData(privBio)

        // Export SubjectPublicKeyInfo DER
        guard let pubBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for public key.")
        }
        defer { BIO_free(pubBio) }
        guard i2d_PUBKEY_bio(pubBio, pkey) > 0 else {
            throw KagiError.unavailable("Failed to serialize public key DER.")
        }
        let publicKeyDER = Self.readBIOData(pubBio)

        // Build and sign X509_REQ (PKCS#10 CSR)
        guard let req = X509_REQ_new() else {
            throw KagiError.unavailable("Failed to allocate X.509 CSR structure.")
        }
        defer { X509_REQ_free(req) }

        _ = X509_REQ_set_version(req, 0)
        if let subj = X509_REQ_get_subject_name(req) {
            _ = emailAddress.withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "emailAddress", MBSTRING_UTF8, ptr, -1, -1, 0)
            }
            _ = commonName.withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "CN", MBSTRING_UTF8, ptr, -1, -1, 0)
            }
            _ = "US".withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "C", MBSTRING_ASC, ptr, -1, -1, 0)
            }
        }
        guard X509_REQ_set_pubkey(req, pkey) > 0,
              X509_REQ_sign(req, pkey, EVP_sha256()) > 0 else {
            throw KagiError.unavailable("Failed to sign PKCS#10 Certificate Signing Request.")
        }

        guard let csrBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate CSR buffer.")
        }
        defer { BIO_free(csrBio) }
        guard PEM_write_bio_X509_REQ(csrBio, req) > 0,
              let csrString = String(data: Self.readBIOData(csrBio), encoding: .utf8) else {
            throw KagiError.unavailable("Failed to encode CSR as PEM.")
        }

        return LocalDevelopmentKeyMaterial(
            privateKeyPEM: privateKeyPEM,
            csrPEM: csrString,
            publicKeyDER: publicKeyDER
        )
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
                    NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                    NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                    2048,
                    2048,
                    0
                )
            }
        }
        guard let p12 = p12Ptr else {
            throw KagiError.unavailable("Failed to assemble PKCS#12 identity container.")
        }
        defer { PKCS12_free(p12) }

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
