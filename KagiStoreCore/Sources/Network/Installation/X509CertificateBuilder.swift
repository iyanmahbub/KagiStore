// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Security

/// Minimal DER encoder for the self-signed local CA and its server-authentication leaf certificates.
enum X509CertificateBuilder {
    struct CertificateParameters {
        let subject: String
        let issuer: String
        let publicKey: SecKey
        let authorityPublicKey: SecKey
        let signingKey: SecKey
        let serialNumber: Data
        let notBefore: Date
        let notAfter: Date
        let isCertificateAuthority: Bool
        let subjectAlternativeNames: [String]
    }

    enum CertificateError: LocalizedError {
        case invalidPublicKey
        case signingFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidPublicKey:
                "The local TLS public key could not be encoded."
            case .signingFailed(let reason):
                "The local TLS certificate could not be signed: \(reason)"
            }
        }
    }

    private static let sha256WithRSA = oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])
    private static let rsaEncryption = oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])
    private static let commonName: [UInt8] = [0x55, 0x04, 0x03]
    private static let organizationName: [UInt8] = [0x55, 0x04, 0x0A]
    private static let basicConstraints: [UInt8] = [0x55, 0x1D, 0x13]
    private static let keyUsage: [UInt8] = [0x55, 0x1D, 0x0F]
    private static let subjectAlternativeName: [UInt8] = [0x55, 0x1D, 0x11]
    private static let subjectKeyIdentifier: [UInt8] = [0x55, 0x1D, 0x0E]
    private static let authorityKeyIdentifier: [UInt8] = [0x55, 0x1D, 0x23]
    private static let extendedKeyUsage: [UInt8] = [0x55, 0x1D, 0x25]
    private static let serverAuthentication: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]

    static func create(_ parameters: CertificateParameters) throws -> Data {
        guard let externalPublicKey = SecKeyCopyExternalRepresentation(parameters.publicKey, nil) as Data? else {
            throw CertificateError.invalidPublicKey
        }
        let subjectPublicKeyInfo = sequence(
            sequence(rsaEncryption, null()),
            bitString(externalPublicKey, unusedBits: 0)
        )
        guard let authorityKeyBytes = SecKeyCopyExternalRepresentation(
            parameters.authorityPublicKey,
            nil
        ) as Data? else {
            throw CertificateError.invalidPublicKey
        }
        let keyIdentifier = Data(Insecure.SHA1.hash(data: externalPublicKey))
        let authorityKeyIdentifier = Data(Insecure.SHA1.hash(data: authorityKeyBytes))
        let signatureAlgorithm = sequence(sha256WithRSA, null())
        let extensions = certificateExtensions(
            isCertificateAuthority: parameters.isCertificateAuthority,
            subjectAlternativeNames: parameters.subjectAlternativeNames,
            keyIdentifier: keyIdentifier,
            authorityKeyID: authorityKeyIdentifier
        )
        let tbsCertificate = sequence(
            explicit(tag: 0xA0, integer(Data([0x02]))),
            integer(parameters.serialNumber),
            signatureAlgorithm,
            distinguishedName(parameters.issuer),
            sequence(time(parameters.notBefore), time(parameters.notAfter)),
            distinguishedName(parameters.subject),
            subjectPublicKeyInfo,
            explicit(tag: 0xA3, sequence(extensions))
        )
        var signingError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            parameters.signingKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCertificate as CFData,
            &signingError
        ) as Data? else {
            let reason = signingError?.takeRetainedValue().localizedDescription ?? "unknown Security.framework error"
            throw CertificateError.signingFailed(reason)
        }
        return sequence(tbsCertificate, signatureAlgorithm, bitString(signature, unusedBits: 0))
    }

    private static func certificateExtensions(
        isCertificateAuthority: Bool,
        subjectAlternativeNames: [String],
        keyIdentifier: Data,
        authorityKeyID: Data
    ) -> Data {
        let constraints = isCertificateAuthority ? sequence(boolean(true)) : sequence()
        let usage = isCertificateAuthority
            ? bitString(Data([0x06]), unusedBits: 1)
            : bitString(Data([0xA0]), unusedBits: 3)
        var entries = [
            extensionValue(oid: basicConstraints, critical: true, value: constraints),
            extensionValue(oid: keyUsage, critical: true, value: usage),
            extensionValue(oid: subjectKeyIdentifier, value: octetString(keyIdentifier))
        ]
        if isCertificateAuthority {
            let authority = sequence(tagged(0x80, authorityKeyID))
            entries.append(extensionValue(oid: authorityKeyIdentifier, value: authority))
        } else {
            let names = subjectAlternativeNames.map { name -> Data in
                if let address = LoopbackHTTPSHost.ipAddressBytes(for: name) {
                    return tagged(0x87, address)
                }
                return tagged(0x82, Data(name.utf8))
            }
            entries.append(extensionValue(oid: subjectAlternativeName, value: sequence(names)))
            entries.append(extensionValue(
                oid: extendedKeyUsage,
                value: sequence(oid(serverAuthentication))
            ))
            let authority = sequence(tagged(0x80, authorityKeyID))
            entries.append(extensionValue(oid: authorityKeyIdentifier, value: authority))
        }
        return sequence(entries)
    }

    private static func distinguishedName(_ commonNameValue: String) -> Data {
        let commonNameAttribute = set(sequence(oid(commonName), utf8String(commonNameValue)))
        let organizationAttribute = set(sequence(oid(organizationName), utf8String("KagiStore")))
        return sequence(organizationAttribute, commonNameAttribute)
    }

    private static func extensionValue(oid identifier: [UInt8], critical: Bool = false, value: Data) -> Data {
        var parts = [oid(identifier)]
        if critical { parts.append(boolean(true)) }
        parts.append(octetString(value))
        return sequence(parts)
    }

    private static func time(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tagged(0x17, Data(formatter.string(from: date).utf8))
    }

    private static func explicit(tag: UInt8, _ value: Data) -> Data {
        tagged(tag, value)
    }

    private static func sequence(_ values: [Data]) -> Data {
        tagged(0x30, values.reduce(into: Data()) { $0.append($1) })
    }

    private static func sequence(_ values: Data...) -> Data {
        sequence(values)
    }

    private static func set(_ value: Data) -> Data {
        tagged(0x31, value)
    }

    private static func integer(_ value: Data) -> Data {
        var bytes = value
        while bytes.count > 1 && bytes.first == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return tagged(0x02, bytes)
    }

    private static func boolean(_ value: Bool) -> Data {
        tagged(0x01, Data([value ? 0xFF : 0x00]))
    }

    private static func null() -> Data {
        tagged(0x05, Data())
    }

    private static func oid(_ contents: [UInt8]) -> Data {
        tagged(0x06, Data(contents))
    }

    private static func utf8String(_ value: String) -> Data {
        tagged(0x0C, Data(value.utf8))
    }

    private static func octetString(_ value: Data) -> Data {
        tagged(0x04, value)
    }

    private static func bitString(_ value: Data, unusedBits: UInt8) -> Data {
        var content = Data([unusedBits])
        content.append(value)
        return tagged(0x03, content)
    }

    private static func tagged(_ tag: UInt8, _ content: Data) -> Data {
        var result = Data([tag])
        let count = content.count
        if count < 0x80 {
            result.append(UInt8(count))
        } else {
            var remaining = count
            var encodedLength: [UInt8] = []
            while remaining > 0 {
                encodedLength.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            result.append(0x80 | UInt8(encodedLength.count))
            result.append(contentsOf: encodedLength)
        }
        result.append(content)
        return result
    }
}
