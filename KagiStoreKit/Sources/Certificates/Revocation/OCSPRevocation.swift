//
//  OCSPRevocation.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Security)
    import Security
#endif
#if canImport(CryptoKit)
    import CryptoKit
#endif

/// Certificate revocation status from an OCSP responder (RFC 6960).
public struct RevocationStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        /// The responder vouches for the certificate.
        case valid
        /// The certificate is revoked; `revokedAt` and `reason` say when and why.
        case revoked
        /// The responder answered but did not recognise the certificate.
        case unknown
        /// The check could not be completed; `detail` says why.
        case couldntCheck
    }

    public let state: State
    public let revokedAt: Date?
    public let reason: Int?
    public let checkedAt: Date
    public let producedAt: Date?
    /// SHA-256 certificate binding for this response; nil means unauthenticated.
    public let certificateFingerprint: Data?
    /// The responder's signature chained to a trusted Apple root.
    public let signatureVerified: Bool
    public let responderURL: String?
    public let detail: String?

    /// Creates an unverified status for display or diagnostics. Only the
    /// in-module OCSP verifier can construct authenticated evidence.
    public init(
        state: State, revokedAt: Date? = nil, reason: Int? = nil,
        checkedAt: Date = Date(), producedAt: Date? = nil,
        responderURL: String? = nil, detail: String? = nil
    ) {
        self.init(
            state: state, revokedAt: revokedAt, reason: reason,
            checkedAt: checkedAt, producedAt: producedAt,
            certificateFingerprint: nil,
            signatureVerified: false, responderURL: responderURL,
            detail: detail)
    }

    init(
        state: State, revokedAt: Date? = nil, reason: Int? = nil,
        checkedAt: Date = Date(), producedAt: Date? = nil,
        certificateFingerprint: Data? = nil,
        signatureVerified: Bool, responderURL: String? = nil,
        detail: String? = nil
    ) {
        self.state = state
        self.revokedAt = revokedAt
        self.reason = reason
        self.checkedAt = checkedAt
        self.producedAt = producedAt
        self.certificateFingerprint = certificateFingerprint
        self.signatureVerified = signatureVerified
        self.responderURL = responderURL
        self.detail = detail
    }

    public static func couldntCheck(_ detail: String, url: String? = nil) -> RevocationStatus {
        RevocationStatus(state: .couldntCheck, responderURL: url, detail: detail)
    }

    /// Whether this status is recent, cryptographically verified, and good.
    public func isFreshVerifiedGood(
        for certificateDER: Data,
        now: Date = Date()
    ) -> Bool {
        #if canImport(CryptoKit)
            let expectedFingerprint = Data(CryptoKit.SHA256.hash(data: certificateDER))
            guard state == .valid, signatureVerified,
                certificateFingerprint == expectedFingerprint,
                let producedAt,
                producedAt <= now.addingTimeInterval(5 * 60),
                now.timeIntervalSince(producedAt) <= 4 * 24 * 60 * 60,
                now.timeIntervalSince(checkedAt) >= -5 * 60,
                now.timeIntervalSince(checkedAt) <= 15 * 60
            else { return false }
            return true
        #else
            return false
        #endif
    }

    /// Whether a recent authenticated OCSP response proves this exact
    /// certificate was revoked. Unverified or stale observations never
    /// become lifecycle claims.
    public func isFreshVerifiedRevoked(
        for certificateDER: Data,
        now: Date = Date()
    ) -> Bool {
        #if canImport(CryptoKit)
            let expectedFingerprint = Data(CryptoKit.SHA256.hash(data: certificateDER))
            guard state == .revoked, signatureVerified,
                certificateFingerprint == expectedFingerprint,
                let producedAt,
                producedAt <= now.addingTimeInterval(5 * 60),
                now.timeIntervalSince(producedAt) <= 4 * 24 * 60 * 60,
                now.timeIntervalSince(checkedAt) >= -5 * 60,
                now.timeIntervalSince(checkedAt) <= 15 * 60,
                revokedAt.map({ $0 <= now.addingTimeInterval(5 * 60) }) ?? true
            else { return false }
            return true
        #else
            return false
        #endif
    }

    /// RFC 5280 CRLReason names for the reason code an OCSP answer carried.
    public static func reasonName(_ reason: Int?) -> String? {
        guard let reason else { return nil }
        switch reason {
        case 0: return "Unspecified"
        case 1: return "Key compromise"
        case 2: return "CA compromise"
        case 3: return "Affiliation changed"
        case 4: return "Superseded"
        case 5: return "Cessation of operation"
        case 6: return "Certificate hold"
        case 8: return "Remove from CRL"
        case 9: return "Privilege withdrawn"
        case 10: return "AA compromise"
        default: return "Reason \(reason)"
        }
    }

    public static func responseStatusName(_ status: Int) -> String {
        switch status {
        case 1: return "Malformed request"
        case 2: return "Internal error"
        case 3: return "Try later"
        case 5: return "Signature required"
        case 6: return "Unauthorized"
        default: return "Error \(status)"
        }
    }
}

/// The parts of an X.509 certificate that a revocation check needs.
public struct X509Certificate: Sendable {
    public let der: Data
    public let serial: Data
    /// Issuer `Name` element including its tag, hashed for the CertID.
    public let issuerNameDER: Data
    /// Subject `Name` element including its tag.
    public let subjectNameDER: Data
    /// Raw subject public key bits, without the unused-bits prefix byte.
    public let publicKeyBits: Data
    public let notBefore: Date?
    public let notAfter: Date?
    public let commonName: String?
    public let ocspURLs: [URL]
    public let caIssuerURLs: [URL]
    public let authorityKeyID: Data?
    public let subjectKeyID: Data?

    /// SHA-1 of the subject name — the OCSP issuerNameHash when this
    /// certificate is the issuer.
    public var subjectNameHash: Data {
        #if canImport(CryptoKit)
            Data(Insecure.SHA1.hash(data: subjectNameDER))
        #else
            Data()
        #endif
    }

    /// SHA-1 of the public key — the OCSP issuerKeyHash when this
    /// certificate is the issuer.
    public var keyHash: Data {
        #if canImport(CryptoKit)
            Data(Insecure.SHA1.hash(data: publicKeyBits))
        #else
            Data()
        #endif
    }

    /// SHA-1 of the issuer name, half of this certificate's own CertID.
    public var issuerNameHash: Data {
        #if canImport(CryptoKit)
            Data(Insecure.SHA1.hash(data: issuerNameDER))
        #else
            Data()
        #endif
    }

    public init(der: Data) throws {
        self.der = der
        var root = DERReader(data: der)
        let opening = try root.next()
        guard let certificate = opening, certificate.isSequence else {
            throw DERError.unexpectedTag(expected: 0x30, found: opening?.tag ?? 0)
        }
        var certReader = root.nested(certificate)
        let certElements = try certReader.all()
        guard let tbs = certElements.first, tbs.isSequence else {
            throw DERError.notFound("tbsCertificate")
        }

        var tbsReader = certReader.nested(tbs)
        var fields = try tbsReader.all()
        if let first = fields.first, first.isContextSpecific {
            fields.removeFirst()  // version
        }
        guard fields.count >= 6 else { throw DERError.truncated }

        let serialElement = fields[0]
        guard serialElement.isInteger else {
            throw DERError.unexpectedTag(expected: 0x02, found: serialElement.tag)
        }
        serial = Self.normalizedInteger(serialElement.content(in: der))

        func rawElement(_ element: DERElement) -> Data {
            let start = element.contentRange.lowerBound - element.headerSize
            return Data(der[start..<element.end])
        }

        issuerNameDER = rawElement(fields[2])
        subjectNameDER = rawElement(fields[4])

        var validityReader = tbsReader.nested(fields[3])
        let validityParts = (try? validityReader.all()) ?? []
        if let notBeforePart = validityParts.first {
            notBefore = Self.parseTime(notBeforePart.content(in: der))
        } else {
            notBefore = nil
        }
        if validityParts.count > 1 {
            notAfter = Self.parseTime(validityParts[1].content(in: der))
        } else {
            notAfter = nil
        }

        // SubjectPublicKeyInfo ::= SEQUENCE { algorithm, subjectPublicKey BIT STRING }
        var spkiReader = tbsReader.nested(fields[5])
        let spkiParts = (try? spkiReader.all()) ?? []
        if spkiParts.count > 1, spkiParts[1].tag == 0x03 {
            let bits = spkiParts[1].content(in: der)
            publicKeyBits = bits.count > 1 ? Data(bits.dropFirst()) : Data()
        } else {
            publicKeyBits = Data()
        }

        var commonName: String?
        var subjectReader = DERReader(data: der).nested(fields[4])
        for rdn in (try? subjectReader.all()) ?? [] where rdn.isSet {
            var setReader = DERReader(data: der).nested(rdn)
            for attribute in (try? setReader.all()) ?? [] where attribute.isSequence {
                var pairReader = DERReader(data: der).nested(attribute)
                let parts = (try? pairReader.all()) ?? []
                guard parts.count >= 2, parts[0].isOID else { continue }
                if DERReader.oidString(parts[0], in: der) == "2.5.4.3", commonName == nil {
                    let value = parts[1].content(in: der)
                    commonName =
                        String(data: value, encoding: .utf8)
                        ?? String(data: value, encoding: .isoLatin1)
                }
            }
        }

        // Extensions live in a [3] wrapper at the end of the TBSCertificate.
        var ocsp: [URL] = []
        var caIssuers: [URL] = []
        var authorityKeyID: Data?
        var subjectKeyID: Data?
        if let wrapper = fields.first(where: { $0.tag == 0xA3 }) {
            var wrapperReader = tbsReader.nested(wrapper)
            if let extensionList = (try? wrapperReader.all())?.first {
                var listReader = tbsReader.nested(extensionList)
                for ext in (try? listReader.all()) ?? [] where ext.isSequence {
                    var extReader = tbsReader.nested(ext)
                    let parts = (try? extReader.all()) ?? []
                    guard let oidElement = parts.first, oidElement.isOID,
                        let valueElement = parts.last, valueElement.isOctetString
                    else { continue }
                    let oid = DERReader.oidString(oidElement, in: der)
                    let innerData = valueElement.content(in: der)
                    var innerReader = DERReader(data: innerData)
                    let inner = (try? innerReader.all()) ?? []

                    switch oid {
                    case "1.3.6.1.5.5.7.1.1":  // authorityInfoAccess
                        for access in inner where access.isSequence {
                            var accessReader = DERReader(data: innerData).nested(access)
                            let accessParts = (try? accessReader.all()) ?? []
                            guard accessParts.count == 2, accessParts[0].isOID,
                                accessParts[1].tag == 0x86
                            else { continue }
                            let method = DERReader.oidString(accessParts[0], in: innerData)
                            let text = String(
                                data: accessParts[1].content(in: innerData),
                                encoding: .ascii)
                            guard let text, let url = URL(string: text) else { continue }
                            if method == "1.3.6.1.5.5.7.48.1" { ocsp.append(url) }
                            if method == "1.3.6.1.5.5.7.48.2" { caIssuers.append(url) }
                        }
                    case "2.5.29.35":  // authorityKeyIdentifier
                        for node in inner where node.tag == 0x80 {
                            authorityKeyID = node.content(in: innerData)
                        }
                    case "2.5.29.14":  // subjectKeyIdentifier
                        if let first = inner.first, first.isOctetString {
                            subjectKeyID = first.content(in: innerData)
                        }
                    default:
                        break
                    }
                }
            }
        }

        self.commonName = commonName
        self.ocspURLs = ocsp
        self.caIssuerURLs = caIssuers
        self.authorityKeyID = authorityKeyID
        self.subjectKeyID = subjectKeyID
    }

    /// Strips a leading sign byte so serials compare byte-for-byte.
    static func normalizedInteger(_ raw: Data) -> Data {
        var bytes = raw
        while bytes.count > 1 && bytes[0] == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return bytes
    }

    static func parseTime(_ raw: Data) -> Date? {
        let text = String(data: raw, encoding: .ascii) ?? ""
        return CertificateFields.parseASN1Time(text)
    }
}

/// Builds OCSP requests and reads OCSP responses.
///
/// Pure DER code with no networking, so every step is unit-testable
/// away from a responder.
public enum OCSPCore {
    public static let sha1OID = "1.3.14.3.2.26"
    public static let basicResponseOID = "1.3.6.1.5.5.7.48.1.1"

    public enum Status: Equatable, Sendable {
        case good
        case revoked(date: Date?, reason: Int?)
        case unknown
    }

    public struct ParsedResponse: Equatable, Sendable {
        public let responseStatus: Int
        public let certStatus: Status?
        public let producedAt: Date?
        public let thisUpdate: Date?
        public let nextUpdate: Date?
        /// DER of `tbsResponseData`, the bytes the responder signed.
        public let tbsResponseData: Data?
        public let signatureAlgorithmOID: String?
        public let signature: Data?
        public let certificates: [Data]
    }

    /// CertID ::= SEQUENCE { hashAlgorithm, issuerNameHash, issuerKeyHash, serialNumber }
    public static func certID(issuerNameHash: Data, issuerKeyHash: Data, serial: Data) -> Data {
        var serialBytes = [UInt8](serial)
        if let first = serialBytes.first, first & 0x80 != 0 {
            serialBytes.insert(0, at: 0)  // keep the integer positive
        }
        var hashAlgorithm = DERBuilder()
        hashAlgorithm.appendOID(sha1OID)
        hashAlgorithm.appendTLV(tag: 0x05, content: Data())
        return DERBuilder.wrapped(
            tag: 0x30,
            content:
                DERBuilder.wrapped(tag: 0x30, content: hashAlgorithm.data)
                + DERBuilder.wrapped(tag: 0x04, content: issuerNameHash)
                + DERBuilder.wrapped(tag: 0x04, content: issuerKeyHash)
                + DERBuilder.wrapped(tag: 0x02, content: Data(serialBytes)))
    }

    /// OCSPRequest ::= SEQUENCE { tbsRequest SEQUENCE { requestList SEQUENCE OF Request } }
    public static func request(certID: Data) -> Data {
        let single = DERBuilder.wrapped(tag: 0x30, content: certID)
        let list = DERBuilder.wrapped(tag: 0x30, content: single)
        let tbs = DERBuilder.wrapped(tag: 0x30, content: list)
        return DERBuilder.wrapped(tag: 0x30, content: tbs)
    }

    public static func parse(response data: Data, serial: Data) throws -> ParsedResponse {
        var root = DERReader(data: data)
        let topNode = try root.next()
        guard let top = topNode, top.isSequence else {
            throw DERError.unexpectedTag(expected: 0x30, found: topNode?.tag ?? 0)
        }
        var topReader = root.nested(top)
        let topParts = try topReader.all()
        guard let statusNode = topParts.first, statusNode.tag == 0x0A else {
            throw DERError.notFound("responseStatus")
        }
        let status = Int(statusNode.content(in: data).first ?? 0xFF)
        let empty = ParsedResponse(
            responseStatus: status, certStatus: nil,
            producedAt: nil, thisUpdate: nil, nextUpdate: nil,
            tbsResponseData: nil, signatureAlgorithmOID: nil,
            signature: nil, certificates: [])
        guard status == 0 else { return empty }

        // responseBytes [0] EXPLICIT SEQUENCE { responseType OID, response OCTET STRING }
        guard let wrapper = topParts.first(where: { $0.tag == 0xA0 }) else {
            throw DERError.notFound("responseBytes")
        }
        var wrapperReader = topReader.nested(wrapper)
        guard let responseBytes = (try wrapperReader.all()).first,
            responseBytes.isSequence
        else { throw DERError.notFound("responseBytes") }
        var bytesReader = topReader.nested(responseBytes)
        let bytesParts = try bytesReader.all()
        guard bytesParts.count == 2,
            DERReader.oidString(bytesParts[0], in: data) == basicResponseOID,
            bytesParts[1].isOctetString
        else { throw DERError.unexpectedTag(expected: 0x04, found: bytesParts.last?.tag ?? 0) }

        let basicData = bytesParts[1].content(in: data)
        var basicReader = DERReader(data: basicData)
        let basicNode = try basicReader.next()
        guard let basic = basicNode, basic.isSequence else {
            throw DERError.unexpectedTag(expected: 0x30, found: basicNode?.tag ?? 0)
        }
        var basicNested = basicReader.nested(basic)
        let basicParts = try basicNested.all()
        guard basicParts.count >= 3 else { throw DERError.truncated }

        let tbs = basicParts[0]
        let signatureAlgorithm = basicParts[1]
        let signatureElement = basicParts[2]
        var sigAlgReader = DERReader(data: basicData).nested(signatureAlgorithm)
        let sigAlgParts = (try? sigAlgReader.all()) ?? []
        let signatureAlgorithmOID = sigAlgParts.first.map {
            DERReader.oidString($0, in: basicData)
        }
        var signature: Data?
        if signatureElement.tag == 0x03 {
            let bits = signatureElement.content(in: basicData)
            signature = bits.count > 1 ? Data(bits.dropFirst()) : Data()
        }
        var certificates: [Data] = []
        if let certsWrapper = basicParts.first(where: { $0.tag == 0xA0 }) {
            var certsReader = DERReader(data: basicData).nested(certsWrapper)
            if let list = (try? certsReader.all())?.first {
                var listReader = DERReader(data: basicData).nested(list)
                for cert in (try? listReader.all()) ?? [] {
                    let start = cert.contentRange.lowerBound - cert.headerSize
                    certificates.append(Data(basicData[start..<cert.end]))
                }
            }
        }

        // ResponseData ::= SEQUENCE { version [0] OPTIONAL, responderID, producedAt, responses, ... }
        // `tbs` is the ResponseData SEQUENCE itself; its content holds the
        // fields directly, so they are read without another unwrap.
        guard tbs.isSequence else {
            throw DERError.unexpectedTag(expected: 0x30, found: tbs.tag)
        }
        let tbsData = tbs.content(in: basicData)
        var tbsReader = DERReader(data: tbsData)
        var tbsParts = try tbsReader.all()
        // Only the [0] version wrapper may be skipped; a [1] responderID
        // must stay in place.
        if let first = tbsParts.first, first.tag == 0xA0 {
            tbsParts.removeFirst()
        }
        guard tbsParts.count >= 3 else { throw DERError.truncated }
        let producedAt = Self.date(tbsParts[1], in: tbsData)
        var responsesReader = DERReader(data: tbsData).nested(tbsParts[2])
        let responses = (try? responsesReader.all()) ?? []

        let wantedSerial = X509Certificate.normalizedInteger(serial)
        var certStatus: Status?
        var thisUpdate: Date?
        var nextUpdate: Date?

        for single in responses where single.isSequence {
            var singleReader = DERReader(data: tbsData).nested(single)
            let parts = (try? singleReader.all()) ?? []
            guard parts.count >= 3 else { continue }
            var idReader = DERReader(data: tbsData).nested(parts[0])
            let idParts = (try? idReader.all()) ?? []
            guard idParts.count == 4,
                X509Certificate.normalizedInteger(idParts[3].content(in: tbsData)) == wantedSerial
            else { continue }

            let statusNode = parts[1]
            switch statusNode.tag {
            case 0x80:
                certStatus = .good
            case 0xA1:
                var infoReader = DERReader(data: tbsData).nested(statusNode)
                let info = (try? infoReader.all()) ?? []
                let date = info.first.flatMap { Self.date($0, in: tbsData) }
                var reason: Int?
                if let reasonWrapper = info.first(where: { $0.tag == 0xA0 }) {
                    var reasonReader = DERReader(data: tbsData).nested(reasonWrapper)
                    if let enumNode = (try? reasonReader.all())?.first, enumNode.tag == 0x0A {
                        reason = Int(enumNode.content(in: tbsData).first ?? 0)
                    }
                }
                certStatus = .revoked(date: date, reason: reason)
            default:
                certStatus = .unknown
            }

            thisUpdate = Self.date(parts[2], in: tbsData)
            if let nextWrapper = parts.dropFirst(3).first(where: { $0.tag == 0xA0 }) {
                var nextReader = DERReader(data: tbsData).nested(nextWrapper)
                nextUpdate = (try? nextReader.all())?.first.flatMap { Self.date($0, in: tbsData) }
            }
            break
        }

        return ParsedResponse(
            responseStatus: 0, certStatus: certStatus,
            producedAt: producedAt, thisUpdate: thisUpdate,
            nextUpdate: nextUpdate,
            tbsResponseData: tbsData,
            signatureAlgorithmOID: signatureAlgorithmOID,
            signature: signature, certificates: certificates)
    }

    static func date(_ element: DERElement, in buffer: Data) -> Date? {
        CertificateFields.parseASN1Time(
            String(
                data: element.content(in: buffer),
                encoding: .ascii) ?? "")
    }
}

/// Checks whether a signing certificate has been revoked, by asking the
/// OCSP responder named in the certificate.
///
/// The check runs in both directions: a certificate that previously failed
/// can come back valid, and a valid one can be revoked at any time.
#if canImport(Security) && canImport(CryptoKit)
    private actor OCSPIssuerCertificateCache {
        private let storage = NSCache<NSData, NSData>()

        func value(for key: Data) -> Data? {
            storage.object(forKey: key as NSData) as Data?
        }

        func insert(_ value: Data, for key: Data) {
            storage.setObject(value as NSData, forKey: key as NSData)
        }
    }
#endif

public enum CertificateRevocationChecker {
    #if canImport(Security) && canImport(CryptoKit)
        private static let issuerCache = OCSPIssuerCertificateCache()

        /// Runs a full revocation check against the certificate's responder.
        public static func check(
            certificateDER: Data,
            transport: (URLRequest) async throws -> (Data, URLResponse) = {
                try await URLSession.shared.data(for: $0)
            }
        ) async -> RevocationStatus {
            let leaf: X509Certificate
            do {
                leaf = try X509Certificate(der: certificateDER)
            } catch {
                return .couldntCheck("The certificate could not be read.")
            }

            let issuer = await issuer(for: leaf)
            guard let issuerKeyHash = issuer?.keyHash ?? leaf.authorityKeyID else {
                return .couldntCheck("The issuing certificate was not found.")
            }

            let certID = OCSPCore.certID(
                issuerNameHash: leaf.issuerNameHash,
                issuerKeyHash: issuerKeyHash,
                serial: leaf.serial)
            let requestBody = OCSPCore.request(certID: certID)
            let certificateFingerprint = Data(CryptoKit.SHA256.hash(data: certificateDER))

            var lastError = "No OCSP responder is listed in the certificate."
            for url in responderURLs(for: leaf) {
                do {
                    var request = URLRequest(
                        url: url,
                        cachePolicy: .reloadIgnoringLocalCacheData,
                        timeoutInterval: 15)
                    request.httpMethod = "POST"
                    request.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
                    request.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")
                    request.httpBody = requestBody

                    let (data, response) = try await transport(request)
                    guard let http = response as? HTTPURLResponse,
                        (200..<300).contains(http.statusCode)
                    else {
                        lastError = "The OCSP responder returned an error."
                        continue
                    }

                    let parsed = try OCSPCore.parse(response: data, serial: leaf.serial)
                    guard parsed.responseStatus == 0 else {
                        lastError = RevocationStatus.responseStatusName(parsed.responseStatus)
                        continue
                    }
                    let now = Date()
                    let clockSkew: TimeInterval = 5 * 60
                    let maximumResponseAge: TimeInterval = 4 * 24 * 60 * 60
                    guard let thisUpdate = parsed.thisUpdate,
                        let producedAt = parsed.producedAt,
                        thisUpdate <= now.addingTimeInterval(clockSkew),
                        now.timeIntervalSince(thisUpdate) <= maximumResponseAge,
                        producedAt >= thisUpdate.addingTimeInterval(-clockSkew),
                        producedAt <= now.addingTimeInterval(clockSkew),
                        parsed.nextUpdate.map({
                            $0 >= thisUpdate && $0 >= now.addingTimeInterval(-clockSkew)
                        }) ?? true
                    else {
                        lastError = "The OCSP response is stale, not yet valid, or has no production timestamp."
                        continue
                    }

                    let verification = verifySignature(parsed, issuer: issuer)
                    guard verification == .verified else {
                        lastError =
                            verification == .invalid
                            ? "The OCSP response signature is not valid."
                            : "The OCSP response signature or trusted responder chain could not be verified."
                        continue
                    }

                    var status = RevocationStatus(
                        state: .unknown,
                        producedAt: parsed.producedAt,
                        certificateFingerprint: certificateFingerprint,
                        signatureVerified: true,
                        responderURL: url.absoluteString)
                    switch parsed.certStatus {
                    case .some(.good):
                        status = RevocationStatus(
                            state: .valid, producedAt: parsed.producedAt,
                            certificateFingerprint: certificateFingerprint,
                            signatureVerified: true,
                            responderURL: url.absoluteString)
                    case .some(.revoked(let date, let reason)):
                        status = RevocationStatus(
                            state: .revoked, revokedAt: date, reason: reason,
                            producedAt: parsed.producedAt,
                            certificateFingerprint: certificateFingerprint,
                            signatureVerified: true,
                            responderURL: url.absoluteString)
                    case .some(.unknown):
                        status = RevocationStatus(
                            state: .unknown, producedAt: parsed.producedAt,
                            certificateFingerprint: certificateFingerprint,
                            signatureVerified: true,
                            responderURL: url.absoluteString,
                            detail: "The responder doesn't know this certificate.")
                    case .none:
                        status = RevocationStatus(
                            state: .unknown, producedAt: parsed.producedAt,
                            certificateFingerprint: certificateFingerprint,
                            signatureVerified: true,
                            responderURL: url.absoluteString,
                            detail: "The certificate wasn't in the responder's answer.")
                    }
                    return status
                } catch {
                    lastError = error.localizedDescription
                }
            }
            return .couldntCheck(lastError)
        }

        // MARK: Responder discovery

        /// The responder URLs to try: the certificate's own AIA entries first,
        /// then Apple's well-known responder paths.
        static func responderURLs(for leaf: X509Certificate) -> [URL] {
            var urls = leaf.ocspURLs
            if urls.isEmpty {
                let summary = leaf.commonName ?? ""
                let path: String
                if summary.contains("G6") {
                    path = "ocsp03-wwdrg6"
                } else if summary.contains("G3") {
                    path = "ocsp03-wwdrg3"
                } else if summary.contains("G2") {
                    path = "ocsp03-wwdrg2"
                } else if summary.contains("G4") {
                    path = "ocsp03-wwdrg4"
                } else if summary.contains("G5") {
                    path = "ocsp03-wwdrg5"
                } else {
                    path = "ocsp03-wwdr01"
                }
                if let url = URL(string: "http://ocsp.apple.com/\(path)") {
                    urls.append(url)
                }
            }
            return urls
        }

        // MARK: Issuer resolution

        /// Finds the issuing certificate: fetched from the certificate's
        /// caIssuers URL when one is listed, cached across checks.
        static func issuer(for leaf: X509Certificate) async -> X509Certificate? {
            for url in leaf.caIssuerURLs {
                let key = Data(url.absoluteString.utf8)
                if let cached = await issuerCache.value(for: key) {
                    if let cert = try? X509Certificate(der: cached as Data),
                        cert.subjectNameDER == leaf.issuerNameDER
                    {
                        return cert
                    }
                }
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                    let cert = try? X509Certificate(der: data),
                    cert.subjectNameDER == leaf.issuerNameDER
                else { continue }
                await issuerCache.insert(data, for: key)
                return cert
            }
            return nil
        }

        // MARK: Response signature

        private enum Verification {
            case verified
            case unverifiable
            case invalid
        }

        private static func verifySignature(
            _ response: OCSPCore.ParsedResponse,
            issuer: X509Certificate?
        ) -> Verification {
            guard
                let tbs = response.tbsResponseData,
                let signature = response.signature,
                let algorithmOID = response.signatureAlgorithmOID,
                let algorithm = secAlgorithm(algorithmOID)
            else {
                return .unverifiable
            }

            var chain: [SecCertificate] = response.certificates.compactMap {
                SecCertificateCreateWithData(nil, $0 as CFData)
            }
            if let issuer, let issuerCert = SecCertificateCreateWithData(nil, issuer.der as CFData) {
                chain.append(issuerCert)
            }
            guard let signer = chain.first, let key = SecCertificateCopyKey(signer) else {
                return .unverifiable
            }

            var error: Unmanaged<CFError>?
            guard SecKeyVerifySignature(key, algorithm, tbs as CFData, signature as CFData, &error) else {
                return .invalid
            }

            // The signer must chain to a trusted root.
            var trust: SecTrust?
            let policy = SecPolicyCreateBasicX509()
            guard SecTrustCreateWithCertificates(chain as CFArray, policy, &trust) == errSecSuccess,
                let trust
            else { return .unverifiable }
            var trustError: CFError?
            guard SecTrustEvaluateWithError(trust, &trustError) else { return .unverifiable }

            // The chain must end at Apple's root, not just any trusted CA.
            guard let chainCerts = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                let root = chainCerts.last
            else { return .unverifiable }
            let rootDER = SecCertificateCopyData(root) as Data
            guard AppleWWDRTrustPolicy.containsPinnedAppleRoot(in: [rootDER]) else {
                return .unverifiable
            }
            return .verified
        }

        private static func secAlgorithm(_ oid: String) -> SecKeyAlgorithm? {
            switch oid {
            case "1.2.840.113549.1.1.5": return .rsaSignatureMessagePKCS1v15SHA1
            case "1.2.840.113549.1.1.11": return .rsaSignatureMessagePKCS1v15SHA256
            case "1.2.840.113549.1.1.12": return .rsaSignatureMessagePKCS1v15SHA384
            case "1.2.840.113549.1.1.13": return .rsaSignatureMessagePKCS1v15SHA512
            case "1.2.840.10045.4.3.2": return .ecdsaSignatureMessageX962SHA256
            case "1.2.840.10045.4.3.3": return .ecdsaSignatureMessageX962SHA384
            case "1.2.840.10045.4.3.4": return .ecdsaSignatureMessageX962SHA512
            default: return nil
            }
        }
    #endif
}
