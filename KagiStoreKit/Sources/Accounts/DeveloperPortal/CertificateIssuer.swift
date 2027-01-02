//
//  CertificateIssuer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Security)
    import Security
#endif

/// Creates a certificate signing request from a freshly generated key.
///
/// The flow mirrors what a development portal expects: generate a key
/// pair, build a PKCS#10 request naming the account and team, hand the
/// request to the issuer, and receive a certificate back. KagiStore keeps
/// the private key inside the keychain from creation to signing.
public enum CertificateIssuer {
    public enum IssuerError: Error, Equatable {
        case platformUnavailable
        case keyGenerationFailed(String)
        case requestEncodingFailed
        case issuerFailed(String)
        case badResponse
        case portalContractUnavailable
    }

    /// A generated key pair plus the request that names it.
    public struct PendingRequest: Sendable {
        /// PKCS#10 bytes ready to upload.
        public let csrDER: Data
        /// Human label for the certificate that will come back.
        public let commonName: String
        public let teamIdentifier: String
        /// Opaque Keychain lookup tag for the generated private key. This is
        /// not secret key material and is unique per request.
        public let keychainApplicationTag: Data
        /// The portal request ID, persisted after Apple accepts the CSR.
        public let portalRequestID: String?
        /// True once submission may have reached Apple. If the response was
        /// lost, retries inspect inventory instead of creating a duplicate CSR.
        public let submissionAttempted: Bool
        /// Reconstructs a pending request from its non-secret metadata after
        /// relaunch. The private key remains in Keychain under this tag.
        public init(
            csrDER: Data,
            commonName: String,
            teamIdentifier: String,
            keychainApplicationTag: Data,
            portalRequestID: String? = nil,
            submissionAttempted: Bool = false
        ) {
            self.csrDER = csrDER
            self.commonName = commonName
            self.teamIdentifier = teamIdentifier
            self.keychainApplicationTag = keychainApplicationTag
            self.portalRequestID = portalRequestID
            self.submissionAttempted = submissionAttempted
        }

        public func withPortalSubmission(
            requestID: String?,
            attempted: Bool
        ) -> PendingRequest {
            PendingRequest(
                csrDER: csrDER,
                commonName: commonName,
                teamIdentifier: teamIdentifier,
                keychainApplicationTag: keychainApplicationTag,
                portalRequestID: requestID,
                submissionAttempted: attempted)
        }
    }

    /// The issuer's reply: the certificate chain for the pending request.
    public struct IssuedCertificate: Sendable {
        public let certificateDER: Data
        public let chainDER: [Data]

        public init(certificateDER: Data, chainDER: [Data] = []) {
            self.certificateDER = certificateDER
            self.chainDER = chainDER
        }
    }

    /// Encodes the DER request in the PEM envelope expected by the
    /// Apple Developer Portal's `csrContent` field and certificate upload UI.
    public static func pemEncodedRequest(_ request: PendingRequest) -> Data {
        let base64 = request.csrDER.base64EncodedString(
            options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem =
            "-----BEGIN CERTIFICATE REQUEST-----\n"
            + base64
            + "-----END CERTIFICATE REQUEST-----\n"
        return Data(pem.utf8)
    }

    /// Generates a key pair and builds the CSR for `commonName`.
    public static func makeRequest(
        commonName: String,
        teamIdentifier: String
    ) throws -> PendingRequest {
        let cleanName = commonName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTeam = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanName.isEmpty, cleanName.utf8.count <= 128,
            (10...32).contains(cleanTeam.count),
            cleanTeam.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else {
            throw IssuerError.badResponse
        }
        #if canImport(Security)
            let keychainApplicationTag = Data("kagistore.csr.\(UUID().uuidString)".utf8)
            var retainGeneratedKey = false
            defer {
                if !retainGeneratedKey {
                    try? KeychainPrivateKeyStore.deleteGeneratedRSAKey(
                        applicationTag: keychainApplicationTag)
                }
            }
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 2048,
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keychainApplicationTag,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            var error: Unmanaged<CFError>?
            guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
                let message =
                    (error?.takeRetainedValue() as Error?)?
                    .localizedDescription ?? "unknown"
                throw IssuerError.keyGenerationFailed(message)
            }
            guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
                throw IssuerError.keyGenerationFailed("public key unavailable")
            }
            guard let publicKeyBytes = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
                throw IssuerError.requestEncodingFailed
            }
            let publicKeyDER = subjectPublicKeyInfo(publicKeyBytes: publicKeyBytes)

            let info = certificationRequestInfo(
                publicKeyDER: publicKeyDER,
                commonName: cleanName,
                teamIdentifier: cleanTeam)
            var signatureError: Unmanaged<CFError>?
            guard
                let signature = SecKeyCreateSignature(
                    privateKey, .rsaSignatureMessagePKCS1v15SHA256,
                    info as CFData, &signatureError)
            else {
                throw IssuerError.requestEncodingFailed
            }
            let csr = assembleCSR(info: info, signature: signature as Data)
            retainGeneratedKey = true
            return PendingRequest(
                csrDER: csr, commonName: cleanName,
                teamIdentifier: cleanTeam,
                keychainApplicationTag: keychainApplicationTag)
        #else
            throw IssuerError.platformUnavailable
        #endif
    }

    #if canImport(Security)
        /// Resolves the generated RSA key only after the returned certificate has
        /// been proven to contain the same public key. The private key never leaves
        /// Keychain and a mismatched/foreign certificate is rejected.
        public static func matchingPrivateKey(
            for request: PendingRequest,
            certificateDER: Data
        ) throws -> SecKey {
            if let rsaKey = try? KeychainPrivateKeyStore.copyGeneratedRSAKey(
                applicationTag: request.keychainApplicationTag,
                certificateDER: certificateDER)
            {
                return rsaKey
            }
            // Compatibility for pending requests created by earlier KagiStore
            // builds, which used a device-only EC key before the RSA CSR switch.
            return try KeychainPrivateKeyStore.copyECKey(
                applicationTag: request.keychainApplicationTag,
                certificateDER: certificateDER)
        }

        /// Converts a portal-issued certificate into the signing identity
        /// consumed by the existing signing pipeline. The CSR's private key is
        /// resolved from Keychain and matched against the certificate first.
        public static func makeSigningIdentity(
            for request: PendingRequest,
            issuedCertificate: IssuedCertificate
        ) throws -> PKCS12Identity {
            let privateKey = try matchingPrivateKey(
                for: request,
                certificateDER: issuedCertificate.certificateDER)
            let identity = try PKCS12Identity.fromIssuedCertificate(
                certificateDER: issuedCertificate.certificateDER,
                chainDER: issuedCertificate.chainDER,
                privateKey: privateKey)
            guard identity.teamIdentifier == request.teamIdentifier else {
                throw IssuerError.badResponse
            }
            return identity
        }

    #endif

    /// Legacy relay-account overload. Relay `AccountSession.sessionToken`
    /// values are not Apple Developer Portal credentials and are never sent to
    /// an issuer URL. Use `AppleDeveloperPortalClient.issueDevelopmentCertificate`
    /// with a native Apple session for authenticated portal issuance.
    @available(*, deprecated, message: "Use the native Apple Developer Portal certificate issuance flow.")
    public static func issue(
        _ request: PendingRequest,
        session: AccountSession,
        issuerURL: URL,
        http: HTTPClient = URLSessionHTTPClient()
    ) async throws -> IssuedCertificate {
        _ = request
        _ = session
        _ = issuerURL
        _ = http
        throw IssuerError.portalContractUnavailable
    }

    // MARK: - PKCS#10

    /// Wraps Security.framework's PKCS#1 RSA public key in
    /// the SubjectPublicKeyInfo structure required by PKCS#10.
    static func subjectPublicKeyInfo(publicKeyBytes: Data) -> Data {
        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.113549.1.1.1")  // rsaEncryption
        algorithm.appendTLV(tag: 0x05, content: Data())  // NULL parameters
        var algorithmSequence = DERBuilder()
        algorithmSequence.appendTLV(tag: 0x30, content: algorithm.data)

        var publicKeyBits = Data([0])
        publicKeyBits.append(publicKeyBytes)
        var subjectPublicKeyInfo = DERBuilder()
        subjectPublicKeyInfo.appendTLV(tag: 0x30, content: algorithmSequence.data)
        subjectPublicKeyInfo.appendTLV(tag: 0x03, content: publicKeyBits)

        var wrapped = DERBuilder()
        wrapped.appendTLV(tag: 0x30, content: subjectPublicKeyInfo.data)
        return wrapped.data
    }

    /// Builds the `certificationRequestInfo` SEQUENCE: version, subject
    /// (CN + OU), subject public key, and an empty attribute set — the
    /// structure every portal accepts in a signing request.
    static func certificationRequestInfo(
        publicKeyDER: Data, commonName: String,
        teamIdentifier: String
    ) -> Data {
        // Name ::= SEQUENCE OF SET OF AttributeTypeAndValue.
        // Each AttributeTypeAndValue is its own SEQUENCE (OID + UTF8String).
        var subjectName = Data()
        var commonNameAttribute = DERBuilder()
        commonNameAttribute.appendOID("2.5.4.3")
        commonNameAttribute.appendTLV(tag: 0x0C, content: Data(commonName.utf8))
        var commonNameSequence = DERBuilder()
        commonNameSequence.appendTLV(tag: 0x30, content: commonNameAttribute.data)
        var commonNameSet = DERBuilder()
        commonNameSet.appendTLV(tag: 0x31, content: commonNameSequence.data)
        subjectName.append(commonNameSet.data)

        var teamAttribute = DERBuilder()
        teamAttribute.appendOID("2.5.4.11")
        teamAttribute.appendTLV(tag: 0x0C, content: Data(teamIdentifier.utf8))
        var teamSequence = DERBuilder()
        teamSequence.appendTLV(tag: 0x30, content: teamAttribute.data)
        var teamSet = DERBuilder()
        teamSet.appendTLV(tag: 0x31, content: teamSequence.data)
        subjectName.append(teamSet.data)

        var subject = DERBuilder()
        subject.appendTLV(tag: 0x30, content: subjectName)

        var info = DERBuilder()
        info.appendInteger(UInt64(0))  // version v1
        info.append(subject.data)
        info.append(publicKeyDER)  // SubjectPublicKeyInfo
        info.appendTLV(tag: 0xA0, content: Data())  // attributes: empty [0] IMPLICIT SET OF

        var infoWrapped = DERBuilder()
        infoWrapped.appendTLV(tag: 0x30, content: info.data)
        return infoWrapped.data
    }

    /// Wraps the signed request body into a full `CertificationRequest`.
    static func assembleCSR(info: Data, signature: Data) -> Data {
        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.113549.1.1.11")  // sha256WithRSAEncryption
        algorithm.appendTLV(tag: 0x05, content: Data())  // NULL parameters

        var request = DERBuilder()
        request.appendTLV(tag: 0x30, content: info)
        request.appendTLV(tag: 0x30, content: algorithm.data)
        // PKCS#10 CertificationRequest.signatureAlgorithm is followed by a
        // BIT STRING, whose first content octet is the unused-bit count.
        var signatureBits = Data([0])
        signatureBits.append(signature)
        request.appendTLV(tag: 0x03, content: signatureBits)
        return request.data
    }
}
