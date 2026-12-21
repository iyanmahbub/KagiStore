//
//  CMSSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(Security)
    import Security
#endif

/// Produces the CMS `SignedData` block embedded beside a code directory.
///
/// The CMS covers the code directory bytes: a detached `SignedData` whose
/// signed attributes carry the content type and the message digest, signed
/// with the identity's private key through the platform security
/// framework. The DER structure is assembled here so the layout stays
/// readable and testable; only the signature computation is platform work.
public enum CMSSigner {
    public enum CMSSignerError: Error, Equatable {
        case platformUnavailable
        case keyUnavailable
        case unsupportedKeyType
        case signingFailed(String)
    }

    /// Signs `content` (the code directory blob) and returns the complete
    /// `ContentInfo` bytes for the signature slot.
    public static func sign(content: Data, identity: PKCS12Identity) throws -> Data {
        #if canImport(Security)
            let digest = SHA256.hash(content)

            // Signed attributes: contentType and messageDigest. The signature
            // covers the attributes re-encoded as a SET OF (RFC 5652 §5.4).
            let attributes = try signedAttributes(digest: digest, content: content)
            let setBytes = DERBuilder.wrapped(tag: 0x31, content: attributes)

            guard let privateKey = identity.privateKey else {
                throw CMSSignerError.keyUnavailable
            }

            let attributesData = setBytes as CFData
            var signatureError: Unmanaged<CFError>?
            let signature: Data
            let algorithmOID: String
            let includeNullParameters: Bool

            let keyType = (SecKeyCopyAttributes(privateKey) as? [String: Any])?[kSecAttrKeyType as String] as? String
            if keyType == kSecAttrKeyTypeRSA as String {
                guard
                    let raw = SecKeyCreateSignature(
                        privateKey, .rsaSignatureMessagePKCS1v15SHA256,
                        attributesData, &signatureError)
                else {
                    throw CMSSignerError.signingFailed(describe(signatureError))
                }
                signature = raw as Data
                algorithmOID = "1.2.840.113549.1.1.1"  // rsaEncryption
                includeNullParameters = true
            } else if keyType == kSecAttrKeyTypeECSECPrimeRandom as String {
                guard
                    let raw = SecKeyCreateSignature(
                        privateKey, .ecdsaSignatureMessageX962SHA256,
                        attributesData, &signatureError)
                else {
                    throw CMSSignerError.signingFailed(describe(signatureError))
                }
                signature = raw as Data
                algorithmOID = "1.2.840.10045.4.3.2"  // ecdsa-with-SHA256
                includeNullParameters = false
            } else {
                throw CMSSignerError.unsupportedKeyType
            }

            let signerInfo = buildSignerInfo(
                issuerDER: identity.issuerDER,
                serialNumber: identity.serialNumber,
                signatureAlgorithmOID: algorithmOID,
                includeNullParameters: includeNullParameters,
                signedAttributes: attributes,
                signature: signature
            )

            return buildContentInfo(
                digestAlgorithmContent: sha256AlgorithmIdentifier(),
                certificates: identity.certificateChain,
                signerInfo: signerInfo)
        #else
            _ = content
            _ = identity
            throw CMSSignerError.platformUnavailable
        #endif
    }

    // MARK: - Attribute and structure assembly

    /// The signed attributes, encoded as raw `Attribute` SEQUENCEs in the
    /// DER-sorted order a SET OF requires: content type, message digest,
    /// signing time, and Apple's `cdhashes` pair.
    private static func signedAttributes(digest: Data, content: Data) throws -> Data {
        var builder = DERBuilder()

        // contentType = id-data
        var contentType = DERBuilder()
        contentType.appendOID("1.2.840.113549.1.9.3")
        var contentTypeValue = DERBuilder()
        contentTypeValue.appendOID("1.2.840.113549.1.7.1")
        contentType.appendTLV(tag: 0x31, content: contentTypeValue.data)  // SET
        builder.appendTLV(tag: 0x30, content: contentType.data)

        // messageDigest = SHA-256(content)
        var digestAttribute = DERBuilder()
        digestAttribute.appendOID("1.2.840.113549.1.9.4")
        var digestValue = DERBuilder()
        digestValue.appendTLV(tag: 0x04, content: digest)
        digestAttribute.appendTLV(tag: 0x31, content: digestValue.data)
        builder.appendTLV(tag: 0x30, content: digestAttribute.data)

        // signingTime = now (UTCTime)
        var timeAttribute = DERBuilder()
        timeAttribute.appendOID("1.2.840.113549.1.9.5")
        var timeValue = DERBuilder()
        timeValue.appendTLV(tag: 0x17, content: utcTimestamp())
        timeAttribute.appendTLV(tag: 0x31, content: timeValue.data)
        builder.appendTLV(tag: 0x30, content: timeAttribute.data)

        // cdhashes (Apple extension): the CodeDirectory's own hashes —
        // an XML plist carrying the SHA-1, then a sequence pairing the
        // SHA-256 OID with the full digest.
        let cdSHA1 = Data(Insecure.SHA1.hash(data: content))
            .map { String(format: "%02X", $0) }.joined()

        var cdhashesXML = DERBuilder()
        cdhashesXML.appendOID("1.2.840.113635.100.9.1")
        var xmlValue = DERBuilder()
        xmlValue.appendTLV(tag: 0x04, content: cdhashPlist(cdHash: cdSHA1))
        cdhashesXML.appendTLV(tag: 0x31, content: xmlValue.data)
        builder.appendTLV(tag: 0x30, content: cdhashesXML.data)

        var cdhashesDigest = DERBuilder()
        cdhashesDigest.appendOID("1.2.840.113635.100.9.2")
        var sequence = DERBuilder()
        sequence.appendOID("2.16.840.1.101.3.4.2.1")
        sequence.appendTLV(tag: 0x04, content: digest)
        var sequenceValue = DERBuilder()
        sequenceValue.appendTLV(tag: 0x30, content: sequence.data)
        cdhashesDigest.appendTLV(tag: 0x31, content: sequenceValue.data)
        builder.appendTLV(tag: 0x30, content: cdhashesDigest.data)

        return builder.data
    }

    /// The `cdhashes` XML payload: a plist with the CodeDirectory hash.
    private static func cdhashPlist(cdHash: String) -> Data {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            <key>cdhash</key>
            <string>\(cdHash)</string>
            </dict>
            </plist>

            """
        return Data(xml.utf8)
    }

    /// Current time as a DER UTCTime ("YYMMDDHHMMSSZ").
    private static func utcTimestamp() -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date())
        let stamp = String(
            format: "%02d%02d%02d%02d%02d%02dZ",
            (parts.year ?? 1970) % 100, parts.month ?? 1, parts.day ?? 1,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return Data(stamp.utf8)
    }

    /// `AlgorithmIdentifier` for SHA-256 without parameters (RFC 5754).
    private static func sha256AlgorithmIdentifier() -> Data {
        var builder = DERBuilder()
        builder.appendOID("2.16.840.1.101.3.4.2.1")
        return builder.data
    }

    private static func buildSignerInfo(
        issuerDER: Data, serialNumber: Data,
        signatureAlgorithmOID: String,
        includeNullParameters: Bool,
        signedAttributes: Data,
        signature: Data
    ) -> Data {
        var issuerAndSerial = Data()
        issuerAndSerial.append(issuerDER)
        var serialBuilder = DERBuilder()
        serialBuilder.appendInteger(serialNumber)
        issuerAndSerial.append(serialBuilder.data)

        var digestAlgorithm = DERBuilder()
        digestAlgorithm.appendOID("2.16.840.1.101.3.4.2.1")

        var signatureAlgorithm = DERBuilder()
        signatureAlgorithm.appendOID(signatureAlgorithmOID)
        if includeNullParameters {
            signatureAlgorithm.appendTLV(tag: 0x05, content: Data())
        }

        var body = DERBuilder()
        body.appendInteger(UInt64(1))  // version
        body.appendTLV(tag: 0x30, content: issuerAndSerial)
        body.appendTLV(tag: 0x30, content: digestAlgorithm.data)
        // [0] IMPLICIT SET OF attributes: same content, context tag.
        body.appendTLV(tag: 0xA0, content: signedAttributes)
        body.appendTLV(tag: 0x30, content: signatureAlgorithm.data)
        body.appendTLV(tag: 0x04, content: signature)

        var wrapped = DERBuilder()
        wrapped.appendTLV(tag: 0x30, content: body.data)
        return wrapped.data
    }

    private static func buildContentInfo(
        digestAlgorithmContent: Data,
        certificates: [Data],
        signerInfo: Data
    ) -> Data {
        var digestAlgorithm = DERBuilder()
        digestAlgorithm.appendTLV(tag: 0x30, content: digestAlgorithmContent)

        var digestAlgorithms = DERBuilder()
        digestAlgorithms.appendTLV(tag: 0x31, content: digestAlgorithm.data)

        var encapContent = DERBuilder()
        encapContent.appendOID("1.2.840.113549.1.7.1")  // id-data, detached

        var signedData = DERBuilder()
        signedData.appendInteger(UInt64(1))  // version
        signedData.appendTLV(tag: 0x31, content: digestAlgorithms.data)
        signedData.appendTLV(tag: 0x30, content: encapContent.data)

        // certificates [0] IMPLICIT: raw concatenation of Certificate DERs.
        var chain = Data()
        for certificate in certificates {
            chain.append(certificate)
        }
        if !chain.isEmpty {
            signedData.appendTLV(tag: 0xA0, content: chain)
        }

        var signerInfos = DERBuilder()
        signerInfos.appendTLV(tag: 0x31, content: signerInfo)
        signedData.appendTLV(tag: 0x31, content: signerInfos.data)

        // ContentInfo: contentType id-signedData, content [0] EXPLICIT.
        var contentInfo = DERBuilder()
        contentInfo.appendOID("1.2.840.113549.7.2")
        var explicit = DERBuilder()
        explicit.appendTLV(tag: 0x30, content: signedData.data)
        contentInfo.appendTLV(tag: 0xA0, content: explicit.data)

        var wrapper = DERBuilder()
        wrapper.appendTLV(tag: 0x30, content: contentInfo.data)
        return wrapper.data
    }

    #if canImport(Security)
        private static func describe(_ error: Unmanaged<CFError>?) -> String {
            guard let error else { return "unknown" }
            let nsError = error.takeRetainedValue() as Error as NSError
            return nsError.localizedDescription
        }
    #endif
}
