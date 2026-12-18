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
    }

    /// A generated key pair plus the request that names it.
    public struct PendingRequest: Sendable {
        /// PKCS#10 bytes ready to upload.
        public let csrDER: Data
        /// Human label for the certificate that will come back.
        public let commonName: String
        public let teamIdentifier: String
        #if canImport(Security)
        /// The keypair the certificate will bind to; stays in the keychain.
        let privateKey: SecKey
        let publicKeyDER: Data
        #endif
    }

    /// The issuer's reply: the certificate chain for the pending request.
    public struct IssuedCertificate: Sendable {
        public let certificateDER: Data
        public let chainDER: [Data]
    }

    /// Generates a key pair and builds the CSR for `commonName`.
    public static func makeRequest(commonName: String,
                                   teamIdentifier: String) throws -> PendingRequest {
        #if canImport(Security)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Data("kagistore.csr.\(teamIdentifier)".utf8),
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let message = (error?.takeRetainedValue() as Error?)?
                .localizedDescription ?? "unknown"
            throw IssuerError.keyGenerationFailed(message)
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw IssuerError.keyGenerationFailed("public key unavailable")
        }
        guard let publicKeyDER = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw IssuerError.requestEncodingFailed
        }

        let info = certificationRequestInfo(publicKeyDER: publicKeyDER,
                                            commonName: commonName,
                                            teamIdentifier: teamIdentifier)
        var signatureError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey, .ecdsaSignatureMessageX962SHA256,
            info as CFData, &signatureError) else {
            throw IssuerError.requestEncodingFailed
        }
        let csr = assembleCSR(info: info, signature: signature as Data)
        return PendingRequest(csrDER: csr, commonName: commonName,
                              teamIdentifier: teamIdentifier,
                              privateKey: privateKey, publicKeyDER: publicKeyDER)
        #else
        throw IssuerError.platformUnavailable
        #endif
    }

    /// Uploads a CSR to the configured issuer and returns the certificate.
    public static func issue(_ request: PendingRequest,
                             session: AccountSession,
                             issuerURL: URL,
                             http: HTTPClient = URLSessionHTTPClient()) async throws -> IssuedCertificate {
        var urlRequest = URLRequest(url: issuerURL.appendingPathComponent("certificates"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(session.sessionToken)",
                            forHTTPHeaderField: "Authorization")
        let payload: [String: Any] = [
            "csr": request.csrDER.base64EncodedString(),
            "commonName": request.commonName,
            "teamIdentifier": request.teamIdentifier,
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await http.data(for: urlRequest)
        guard (200..<300).contains(response.statusCode) else {
            throw IssuerError.issuerFailed("HTTP \(response.statusCode)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let certificate = object["certificate"] as? String,
              let certData = Data(base64Encoded: certificate) else {
            throw IssuerError.badResponse
        }
        var chain: [Data] = []
        if let rawChain = object["chain"] as? [String] {
            chain = rawChain.compactMap { Data(base64Encoded: $0) }
        }
        return IssuedCertificate(certificateDER: certData, chainDER: chain)
    }

    // MARK: - PKCS#10

    /// Builds the `certificationRequestInfo` SEQUENCE: version, subject
    /// (CN + OU), subject public key, and an empty attribute set — the
    /// structure every portal accepts in a signing request.
    static func certificationRequestInfo(publicKeyDER: Data, commonName: String,
                                         teamIdentifier: String) -> Data {
        // Subject: CN=<commonName>, OU=<teamIdentifier>.
        var subjectName = Data()
        var cn = DERBuilder()
        cn.appendOID("2.5.4.3")
        var cnValue = DERBuilder()
        cnValue.appendTLV(tag: 0x0C, content: Data(commonName.utf8)) // UTF8String
        cn.appendTLV(tag: 0x31, content: cnValue.data)               // SET
        subjectName.append(cn.data)

        var ou = DERBuilder()
        ou.appendOID("2.5.4.11")
        var ouValue = DERBuilder()
        ouValue.appendTLV(tag: 0x0C, content: Data(teamIdentifier.utf8))
        ou.appendTLV(tag: 0x31, content: ouValue.data)
        subjectName.append(ou.data)

        var subject = DERBuilder()
        subject.appendTLV(tag: 0x30, content: subjectName)

        var info = DERBuilder()
        info.appendInteger(UInt64(0))                        // version v1
        info.appendTLV(tag: 0x30, content: subject.data)
        info.append(publicKeyDER)                            // already SPKI DER
        info.appendTLV(tag: 0x31, content: Data())           // attributes: empty

        var infoWrapped = DERBuilder()
        infoWrapped.appendTLV(tag: 0x30, content: info.data)
        return infoWrapped.data
    }

    /// Wraps the signed request body into a full `CertificationRequest`.
    static func assembleCSR(info: Data, signature: Data) -> Data {
        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.10045.4.3.2")           // ecdsa-with-SHA256

        var request = DERBuilder()
        request.appendTLV(tag: 0x30, content: info)
        request.appendTLV(tag: 0x30, content: algorithm.data)
        request.appendTLV(tag: 0x04, content: signature)
        return request.data
    }
}
