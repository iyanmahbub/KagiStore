// Copyright (c) KagiStore. All rights reserved.

import CPKCS12Fallback
import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

/// Coalesces simultaneous checks for the same leaf and issuer set into one responder request.
private actor OCSPRequestCoalescer {
    static let shared = OCSPRequestCoalescer()
    private var inFlight: [String: Task<RevocationStatus, Never>] = [:]

    func value(
        for key: String,
        operation: @escaping @Sendable () async -> RevocationStatus
    ) async -> RevocationStatus {
        if let task = inFlight[key] { return await task.value }
        let task = Task.detached { await operation() }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }
}

/// Queries the certificate revocation responder and cryptographically verifies
/// the signed `BasicOCSPResponse`.
public struct OCSPRevocationChecker: Sendable {
    /// Injected responder used by the verification helpers in the companion extension file.
    let transport: any OCSPTransporting

    public init(transport: any OCSPTransporting = URLSessionOCSPTransport()) {
        self.transport = transport
    }

    /// Checks revocation for a PKCS#12 archive and optional `.mobileprovision` fallback certificate list.
    public func checkPKCS12(
        data p12Data: Data,
        password: String,
        mobileProvisionData: Data? = nil
    ) async -> RevocationStatus {
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "ocsp-check",
            stage: "identity-read",
            severity: .trace,
            humanSummary: "Preparing certificate revocation check."
        )
        guard let extracted = Self.extractCertificatesFromPKCS12(data: p12Data, password: password) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "identity-read-failed",
                severity: .warning,
                humanSummary: "Certificate identity could not be opened for revocation checking."
            )
            return .checkFailed
        }
        var additionalCerts = extracted.chain
        if let mobileProvisionData,
           let plist = try? MobileProvisionParser.propertyList(from: mobileProvisionData),
           let devCerts = plist["DeveloperCertificates"] as? [Data] {
            additionalCerts.append(contentsOf: devCerts)
        }
        return await checkCertificate(leafDER: extracted.leaf, additionalIssuerCertificatesDER: additionalCerts)
    }

    /// Checks revocation for a DER-encoded leaf certificate.
    public func checkCertificate(
        leafDER: Data,
        additionalIssuerCertificatesDER: [Data] = []
    ) async -> RevocationStatus {
        let key = Self.coalescingKey(leafDER: leafDER, issuerCandidates: additionalIssuerCertificatesDER)
        return await OCSPRequestCoalescer.shared.value(for: key) { [self] in
            await performCertificateCheck(
                leafDER: leafDER,
                additionalIssuerCertificatesDER: additionalIssuerCertificatesDER
            )
        }
    }

    private func performCertificateCheck(
        leafDER: Data,
        additionalIssuerCertificatesDER: [Data]
    ) async -> RevocationStatus {
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "ocsp-check",
            stage: "certificate-parse",
            severity: .trace,
            humanSummary: "Parsing certificate metadata for revocation check."
        )
        guard let leaf = try? Self.parseCertificate(der: leafDER) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "certificate-parse-failed",
                severity: .warning,
                humanSummary: "Certificate metadata could not be parsed."
            )
            return .checkFailed
        }
        guard let responderURL = leaf.ocspResponderURL ?? Self.appleFallbackResponderURL(for: leaf) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "responder-unavailable",
                severity: .warning,
                humanSummary: "No certificate revocation responder was available."
            )
            return .checkFailed
        }

        let resolvedIssuerDER = await resolveIssuerCertificateDER(
            for: leaf,
            candidates: additionalIssuerCertificatesDER
        )
        guard let issuerDER = resolvedIssuerDER,
              let issuer = try? Self.parseCertificate(der: issuerDER) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "issuer-resolution-failed",
                severity: .warning,
                humanSummary: "The certificate issuer could not be resolved."
            )
            return .checkFailed
        }

        let requestDER = Self.buildOCSPRequestDER(leaf: leaf, issuer: issuer)
        return await sendRequest(
            requestDER,
            to: responderURL,
            leaf: leaf,
            issuerDER: issuerDER,
            issuer: issuer
        )
    }

    private static func coalescingKey(leafDER: Data, issuerCandidates: [Data]) -> String {
        var hasher = SHA256()
        var leafLength = UInt64(leafDER.count).bigEndian
        withUnsafeBytes(of: &leafLength) { hasher.update(bufferPointer: $0) }
        hasher.update(data: leafDER)
        var candidateCount = UInt64(issuerCandidates.count).bigEndian
        withUnsafeBytes(of: &candidateCount) { hasher.update(bufferPointer: $0) }
        for candidate in issuerCandidates {
            var length = UInt64(candidate.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: candidate)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func request(with body: Data, to responderURL: URL) -> URLRequest {
        var request = URLRequest(url: responderURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        request.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")
        return request
    }

    private func sendRequest(
        _ requestDER: Data,
        to responderURL: URL,
        leaf: X509CertificateSummary,
        issuerDER: Data,
        issuer: X509CertificateSummary
    ) async -> RevocationStatus {
        let request = Self.request(with: requestDER, to: responderURL)
        do {
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "ocsp-request",
                stage: "request-started",
                severity: .trace,
                humanSummary: "Sending certificate status request.",
                state: ["host": responderURL.host ?? "unknown", "scheme": responderURL.scheme ?? "unknown"]
            )
            let (responseData, httpResponse) = try await transport.send(request: request)
            guard (200..<300).contains(httpResponse.statusCode), !responseData.isEmpty else {
                await recordInvalidResponse(statusCode: httpResponse.statusCode)
                return .checkFailed
            }
            let verdict = Self.verifyAndParseOCSPResponse(
                responseData,
                leaf: leaf,
                issuerDER: issuerDER,
                issuer: issuer
            )
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "verdict",
                severity: verdict == .checkFailed ? .warning : .info,
                humanSummary: "Certificate revocation check completed.",
                technicalDetail: verdict.displayTitle,
                state: ["httpStatus": String(httpResponse.statusCode)]
            )
            return verdict
        } catch {
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "ocsp-request",
                stage: "transport-failed",
                severity: .warning,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Certificate status request could not be completed."
            )
            return .checkFailed
        }
    }

    private func recordInvalidResponse(statusCode: Int) async {
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "ocsp-request",
            stage: "http-failed",
            severity: .warning,
            errorCode: String(statusCode),
            humanSummary: "Certificate status responder returned an invalid response.",
            state: ["httpStatus": String(statusCode)]
        )
    }

    /// Extracts leaf and chain DER certificates from PKCS#12 data using Security's `SecPKCS12Import`.
    public static func extractCertificatesFromPKCS12(
        data: Data,
        password: String
    ) -> (leaf: Data, chain: [Data])? {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &importedItems)
        if status == errSecSuccess,
           let items = importedItems as? [[String: Any]],
           let firstItem = items.first {
            var leafDER: Data?
            if let identityRef = firstItem[kSecImportItemIdentity as String] {
                let identity = unsafeBitCast(identityRef as AnyObject, to: SecIdentity.self)
                var certRef: SecCertificate?
                if SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let certRef {
                    leafDER = SecCertificateCopyData(certRef) as Data
                }
            }

            var chainDERs: [Data] = []
            if let certArray = firstItem[kSecImportItemCertChain as String] as? [AnyObject] {
                for element in certArray {
                    let cert = unsafeDowncast(element, to: SecCertificate.self)
                    let certData = SecCertificateCopyData(cert) as Data
                    if leafDER == nil {
                        leafDER = certData
                    } else if certData != leafDER {
                        chainDERs.append(certData)
                    }
                }
            }
            if let leafDER { return (leafDER, chainDERs) }
        }
        return extractCertificatesFromPKCS12UsingOpenSSL(data: data, password: password)
    }

    /// OpenSSL 3 fallback for PBES2/AES-256 bundles rejected by Security.framework.
    static func extractCertificatesFromPKCS12UsingOpenSSL(
        data: Data,
        password: String
    ) -> (leaf: Data, chain: [Data])? {
        var parsed: OpaquePointer?
        let status = data.withUnsafeBytes { rawBuffer in
            password.withCString { passwordCString in
                kagi_p12_parse_openssl(
                    rawBuffer.bindMemory(to: UInt8.self).baseAddress,
                    data.count,
                    passwordCString,
                    &parsed
                )
            }
        }
        guard status == 0, let parsed else { return nil }
        defer { kagi_p12_certificates_free(parsed) }
        let certificateCount = kagi_p12_certificate_count(parsed)
        guard certificateCount > 0 else { return nil }

        var certificates: [Data] = []
        certificates.reserveCapacity(Int(certificateCount))
        for index in 0..<certificateCount {
            var length = 0
            guard let bytes = kagi_p12_certificate_der(parsed, index, &length), length > 0 else { return nil }
            certificates.append(Data(bytes: bytes, count: Int(length)))
        }
        guard let leaf = certificates.first else { return nil }
        return (leaf, Array(certificates.dropFirst()))
    }

    /// Parses essential X.509 fields, AIA URLs, subject Name DER, and public key bits from a DER certificate.
    public static func parseCertificate(der: Data) throws -> X509CertificateSummary {
        let root = try ASN1Reader.readNode(from: der)
        guard root.tag == 0x30 else { throw ASN1Error.unexpectedTag }
        let topChildren = try ASN1Reader.readChildren(of: root)
        guard !topChildren.isEmpty, topChildren[0].tag == 0x30 else { throw ASN1Error.unexpectedTag }

        let fields = try certificateFields(in: topChildren[0])
        let serialBytes = Self.normalizedPositiveIntegerPayload(fields.serial.value)
        let serialHex = serialBytes.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()
        let issuerAttributes = try Self.parseDistinguishedName(fields.issuer)
        let subjectAttributes = try Self.parseDistinguishedName(fields.subject)

        let validityChildren = try ASN1Reader.readChildren(of: fields.validity)
        let notBefore = validityChildren.isEmpty ? nil : Self.parseASN1Time(validityChildren[0])
        let notAfter = validityChildren.count > 1 ? Self.parseASN1Time(validityChildren[1]) : nil
        let publicKeyBits = try subjectPublicKeyBits(from: fields.spki)
        let urls = try authorityInformationURLs(from: fields.extensions)

        return X509CertificateSummary(
            commonName: subjectAttributes["2.5.4.3"] ?? "Certificate",
            organization: subjectAttributes["2.5.4.10"],
            organizationalUnit: subjectAttributes["2.5.4.11"],
            issuerCommonName: issuerAttributes["2.5.4.3"] ?? Self.defaultIssuerCommonName,
            issuerOrganizationalUnit: issuerAttributes["2.5.4.11"],
            serialNumberHex: serialHex.isEmpty ? "00" : serialHex,
            notBefore: notBefore,
            notAfter: notAfter,
            ocspResponderURL: urls.ocsp,
            caIssuersURL: urls.caIssuers,
            subjectDER: fields.subject.fullTLV,
            publicKeyBits: publicKeyBits,
            serialNumberDERPayload: fields.serial.value
        )
    }

}
