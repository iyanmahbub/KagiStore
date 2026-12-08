// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Security

/// Imports an explicitly supplied PKCS#12 identity for the local TLS listener.
public enum TLSIdentityImporter {
    public enum ImportError: LocalizedError, Equatable {
        case invalidPKCS12
        case identityUnavailable
        case invalidHost(String)
        case certificateNotTrustedForHost(String)

        public var errorDescription: String? {
            switch self {
            case .invalidPKCS12:
                "The PKCS#12 file or password is invalid."
            case .identityUnavailable:
                "The PKCS#12 file does not contain a usable certificate identity."
            case .invalidHost(let host):
                "The advertised TLS host '\(host)' is not a valid localhost, IP address, or DNS name."
            case .certificateNotTrustedForHost(let host):
                "The TLS certificate is not trusted for \(host). Use a trusted certificate with a matching DNS name."
            }
        }
    }

    /// Imports an identity and, when requested, verifies that its certificate chain covers `host`.
    public static func identity(
        fromPKCS12 data: Data,
        password: String,
        validFor host: String? = nil
    ) throws -> sec_identity_t {
        let options = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &importedItems)
        guard status == errSecSuccess,
              let items = importedItems as? [[String: Any]],
              let first = items.first else {
            throw ImportError.invalidPKCS12
        }
        guard let identityValue = first[kSecImportItemIdentity as String] else {
            throw ImportError.identityUnavailable
        }
        let identityRef = identityValue as CFTypeRef
        guard CFGetTypeID(identityRef) == SecIdentityGetTypeID() else {
            throw ImportError.identityUnavailable
        }
        // Security returns CF objects through `Any`; restore its typed handle after the ID check.
        let identity = unsafeDowncast(identityRef, to: SecIdentity.self)
        guard let tlsIdentity = sec_identity_create(identity) else {
            throw ImportError.identityUnavailable
        }
        if let host {
            guard let normalizedHost = LoopbackHTTPSHost.normalizedHost(host),
                  LoopbackHTTPSHost.validationIssue(for: normalizedHost) == nil else {
                throw ImportError.invalidHost(host)
            }
            try validate(identity: identity, importedItem: first, forHost: normalizedHost)
        }
        return tlsIdentity
    }

    private static func validate(identity: SecIdentity, importedItem: [String: Any], forHost host: String) throws {
        var leaf: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf else {
            throw ImportError.identityUnavailable
        }

        var certificates = [leaf]
        if let chain = importedItem[kSecImportItemCertChain as String] as? [SecCertificate] {
            for certificate in chain {
                let certificateData = SecCertificateCopyData(certificate) as Data
                let alreadyIncluded = certificates.contains {
                    (SecCertificateCopyData($0) as Data) == certificateData
                }
                if !alreadyIncluded { certificates.append(certificate) }
            }
        }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust)
        guard status == errSecSuccess, let trust else {
            throw ImportError.certificateNotTrustedForHost(host)
        }
        var trustError: CFError?
        guard SecTrustEvaluateWithError(trust, &trustError) else {
            throw ImportError.certificateNotTrustedForHost(host)
        }
    }
}
