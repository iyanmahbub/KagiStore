//
//  LocalInstallCA.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Security

/// On-device certificate authority for the local install server.
///
/// The system only accepts `itms-services` manifests over HTTPS, so the
/// loopback server needs a certificate the device will trust. This type
/// issues one: a keypair and self-signed CA live in the keychain, the CA
/// signs a leaf for `127.0.0.1`, and the exported trust profile makes
/// that CA trusted — a one-time step with no public hosting involved.
public enum LocalInstallCA {
    public enum CAError: Error, Equatable {
        case keyGenerationFailed
        case certificateCreationFailed
        case identityUnavailable
        case keychainFailed(String)
    }

    private static let caKeyTag = "com.kagistore.localinstall.ca.key"
    private static let caCertTag = "com.kagistore.localinstall.ca.cert"
    private static let leafKeyTag = "com.kagistore.localinstall.leaf.key"
    private static let leafCertTag = "com.kagistore.localinstall.leaf.cert"
    private static let caCommonName = "KagiStore Local Install CA"
    private static let leafCommonName = "KagiStore Local Installer"

    /// The leaf certificate and identity the TLS listener presents.
    public struct ServerIdentity: @unchecked Sendable {
        public let certificateDER: Data
        public let identity: SecIdentity
    }

    /// Loads (or creates on first use) the CA and leaf, returning the
    /// identity the server binds to.
    public static func serverIdentity() throws -> ServerIdentity {
        let caKey = try loadOrMakeKey(tag: caKeyTag)
        let caCertDER = try loadOrMakeCertificate(tag: caCertTag) {
            try makeCACertificate(key: caKey)
        }
        let leafKey = try loadOrMakeKey(tag: leafKeyTag)
        let leafCertDER = try loadOrMakeCertificate(tag: leafCertTag) {
            try makeLeafCertificate(key: leafKey, caKey: caKey, caCertDER: caCertDER)
        }
        let identity = try findIdentity(certificateDER: leafCertDER)
        return ServerIdentity(certificateDER: leafCertDER, identity: identity)
    }

    /// Issues or retrieves a leaf identity whose SAN matches a local-network
    /// address. This avoids presenting the loopback-only certificate to a
    /// remote WebDAV client, which would correctly reject the hostname.
    public static func serverIdentity(forHost host: String) throws -> ServerIdentity {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanHost.isEmpty, cleanHost.utf8.count <= 253,
            cleanHost.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { throw CAError.certificateCreationFailed }
        let suffix = cleanHost.utf8.map { String(format: "%02x", $0) }.joined()
        let hostKeyTag = leafKeyTag + "." + suffix
        let hostCertTag = leafCertTag + "." + suffix
        let caKey = try loadOrMakeKey(tag: caKeyTag)
        let caCertDER = try loadOrMakeCertificate(tag: caCertTag) {
            try makeCACertificate(key: caKey)
        }
        let leafKey = try loadOrMakeKey(tag: hostKeyTag)
        let leafCertDER = try loadOrMakeCertificate(tag: hostCertTag) {
            try makeLeafCertificate(
                key: leafKey, caKey: caKey, caCertDER: caCertDER,
                subjectAlternativeName: cleanHost)
        }
        let identity = try findIdentity(certificateDER: leafCertDER)
        return ServerIdentity(certificateDER: leafCertDER, identity: identity)
    }

    /// The CA certificate, for the trust profile.
    public static func caCertificateDER() throws -> Data {
        if let existing = certificateData(tag: caCertTag) { return existing }
        let caKey = try loadOrMakeKey(tag: caKeyTag)
        let der = try makeCACertificate(key: caKey)
        try storeCertificate(tag: caCertTag, der: der)
        return der
    }

    /// A configuration profile that trusts the CA on this device.
    ///
    /// Install it once from Settings; after that the system accepts the
    /// local server's certificate during over-the-air installs.
    public static func trustProfile() throws -> Data {
        let caDER = try caCertificateDER()
        let base64 = caDER.base64EncodedString(options: [
            .lineLength64Characters,
            .endLineWithLineFeed,
        ])
        // The XML declaration must sit at byte zero; the rest may be
        // indented like the surrounding Swift.
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        let body = """
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \t<key>PayloadContent</key>
            \t<array>
            \t\t<dict>
            \t\t\t<key>PayloadCertificateFileName</key>
            \t\t\t<string>kagistore-local-install-ca.cer</string>
            \t\t\t<key>PayloadCertificateData</key>
            \t\t\t<data>\(base64)</data>
            \t\t\t<key>PayloadIdentifier</key>
            \t\t\t<string>com.kagistore.localinstall.ca.trust</string>
            \t\t\t<key>PayloadType</key>
            \t\t\t<string>com.apple.security.root</string>
            \t\t\t<key>PayloadUUID</key>
            \t\t\t<string>3a1f7a10-4b2c-4d5e-8f90-112233445566</string>
            \t\t\t<key>PayloadVersion</key>
            \t\t\t<integer>1</integer>
            \t\t\t<key>IsRoot</key>
            \t\t\t<true/>
            \t\t</dict>
            \t</array>
            \t<key>PayloadDisplayName</key>
            \t<string>KagiStore Local Install CA</string>
            \t<key>PayloadIdentifier</key>
            \t<string>com.kagistore.localinstall.trust</string>
            \t<key>PayloadName</key>
            \t<string>KagiStore Local Install</string>
            \t<key>PayloadType</key>
            \t<string>Configuration</string>
            \t<key>PayloadUUID</key>
            \t<string>7c9e6679-7425-40de-944b-e07fc1f90ae7</string>
            \t<key>PayloadVersion</key>
            \t<integer>1</integer>
            </dict>
            </plist>
            """
        return Data((head + body).utf8)
    }

    // MARK: - Keys and certificates

    private static func loadOrMakeKey(tag: String) throws -> SecKey {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: Data(tag.utf8),
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecReturnRef: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() {
            return unsafeDowncast(item, to: SecKey.self)
        }
        let privateAttributes: [CFString: Any] = [
            kSecAttrIsPermanent: true,
            kSecAttrApplicationTag: Data(tag.utf8),
            kSecAttrLabel: tag,
        ]
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecAttrLabel: tag,
            kSecPrivateKeyAttrs: privateAttributes as CFDictionary,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw CAError.keyGenerationFailed
        }
        return key
    }

    private static func certificateData(tag: String) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecAttrApplicationTag: Data(tag.utf8),
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else { return nil }
        return data
    }

    private static func storeCertificate(tag: String, der: Data) throws {
        let add: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecAttrApplicationTag: Data(tag.utf8),
            kSecAttrLabel: tag,
            kSecValueData: der,
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw CAError.keychainFailed("certificate store \(status)")
        }
    }

    private static func loadOrMakeCertificate(
        tag: String, make: () throws -> Data
    ) throws -> Data {
        if let existing = certificateData(tag: tag) { return existing }
        let der = try make()
        try storeCertificate(tag: tag, der: der)
        return der
    }

    private static func findIdentity(certificateDER: Data) throws -> SecIdentity {
        let query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let identities = item as? [SecIdentity] else {
            throw CAError.identityUnavailable
        }
        for identity in identities {
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
                let certificate
            else { continue }
            let data = SecCertificateCopyData(certificate) as Data
            if data == certificateDER { return identity }
        }
        throw CAError.identityUnavailable
    }

    // MARK: - Certificate construction

    private static func makeCACertificate(key: SecKey) throws -> Data {
        let spki = try subjectPublicKeyInfo(from: key)
        let notBefore = Date()
        let notAfter =
            Calendar.current.date(
                byAdding: .year, value: 10,
                to: notBefore) ?? notBefore.addingTimeInterval(3650 * 86_400)
        var extensions = DERBuilder()
        extensions.append(
            extensionOID: "2.5.29.19", critical: true,
            value: basicConstraints(ca: true))
        extensions.append(
            extensionOID: "2.5.29.15", critical: true,
            value: keyUsage(keyCertSign: true, cRLSign: true))
        let tbs = tbsCertificate(
            serial: randomSerial(),
            subject: caCommonName,
            issuer: caCommonName,
            notBefore: notBefore,
            notAfter: notAfter,
            spki: spki,
            extensions: extensions.data)
        return try signedCertificate(tbs: tbs, signingKey: key)
    }

    private static func makeLeafCertificate(
        key: SecKey, caKey: SecKey,
        caCertDER: Data, subjectAlternativeName host: String = "localhost"
    ) throws -> Data {
        let spki = try subjectPublicKeyInfo(from: key)
        let issuer = try CertificateFields.parse(caCertDER).commonName ?? caCommonName
        let notBefore = Date()
        let notAfter =
            Calendar.current.date(
                byAdding: .year, value: 1,
                to: notBefore) ?? notBefore.addingTimeInterval(365 * 86_400)
        var extensions = DERBuilder()
        extensions.append(
            extensionOID: "2.5.29.19", critical: true,
            value: basicConstraints(ca: false))
        extensions.append(
            extensionOID: "2.5.29.37", critical: false,
            value: extendedKeyUsageServerAuth())
        extensions.append(
            extensionOID: "2.5.29.17", critical: false,
            value: subjectAltName(host: host))
        let tbs = tbsCertificate(
            serial: randomSerial(),
            subject: leafCommonName,
            issuer: issuer,
            notBefore: notBefore,
            notAfter: notAfter,
            spki: spki,
            extensions: extensions.data)
        return try signedCertificate(tbs: tbs, signingKey: caKey)
    }

    private static func tbsCertificate(
        serial: Data, subject: String,
        issuer: String, notBefore: Date,
        notAfter: Date, spki: Data,
        extensions: Data
    ) -> Data {
        var builder = DERBuilder()
        var version = DERBuilder()
        version.appendInteger(UInt64(2))  // v3
        builder.appendTLV(tag: 0xA0, content: version.data)
        builder.appendInteger(serial)
        builder.append(algorithmIdentifier())
        builder.append(name(commonName: issuer))
        var validity = DERBuilder()
        validity.appendTLV(tag: 0x17, content: utcTime(notBefore))
        validity.appendTLV(tag: 0x17, content: utcTime(notAfter))
        builder.appendTLV(tag: 0x30, content: validity.data)
        builder.append(name(commonName: subject))
        builder.append(spki)
        // [3] EXPLICIT wraps the SEQUENCE OF Extension.
        builder.appendTLV(
            tag: 0xA3,
            content: DERBuilder.wrapped(tag: 0x30, content: extensions))
        return DERBuilder.wrapped(tag: 0x30, content: builder.data)
    }

    private static func signedCertificate(
        tbs: Data,
        signingKey: SecKey
    ) throws -> Data {
        var error: Unmanaged<CFError>?
        guard
            let signature = SecKeyCreateSignature(
                signingKey, .rsaSignatureMessagePKCS1v15SHA256,
                tbs as CFData, &error) as Data?
        else {
            throw CAError.certificateCreationFailed
        }
        var builder = DERBuilder()
        builder.append(tbs)
        builder.append(algorithmIdentifier())
        var bitString = Data([0x00])
        bitString.append(signature)
        builder.appendTLV(tag: 0x03, content: bitString)
        let certificate = DERBuilder.wrapped(tag: 0x30, content: builder.data)
        guard SecCertificateCreateWithData(nil, certificate as CFData) != nil else {
            throw CAError.certificateCreationFailed
        }
        return certificate
    }

    private static func algorithmIdentifier() -> Data {
        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.113549.1.1.11")  // sha256WithRSAEncryption
        algorithm.appendTLV(tag: 0x05, content: Data())
        return DERBuilder.wrapped(tag: 0x30, content: algorithm.data)
    }

    private static func name(commonName: String) -> Data {
        // Name ::= SEQUENCE OF RDN; RDN ::= SET OF AttributeTypeAndValue.
        var attribute = DERBuilder()
        attribute.appendOID("2.5.4.3")
        var value = DERBuilder()
        value.appendTLV(tag: 0x0C, content: Data(commonName.utf8))
        attribute.appendTLV(tag: 0x30, content: value.data)
        var rdn = DERBuilder()
        rdn.appendTLV(tag: 0x31, content: attribute.data)
        var sequence = DERBuilder()
        sequence.append(rdn.data)
        return DERBuilder.wrapped(tag: 0x30, content: sequence.data)
    }

    private static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return Data(formatter.string(from: date).utf8)
    }

    private static func randomSerial() -> Data {
        var serial = Data(count: 16)
        let status = serial.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(
                kSecRandomDefault, buffer.count,
                buffer.baseAddress!)
        }
        guard status == errSecSuccess else {
            return Data([0x01, 0x02, 0x03, 0x04])
        }
        if let first = serial.first, first & 0x80 != 0 {
            serial[serial.startIndex] = first & 0x7F
        }
        return serial
    }

    private static func basicConstraints(ca: Bool) -> Data {
        var sequence = DERBuilder()
        if ca {
            sequence.appendTLV(tag: 0x01, content: Data([0xFF]))
        }
        return DERBuilder.wrapped(tag: 0x30, content: sequence.data)
    }

    private static func keyUsage(keyCertSign: Bool, cRLSign: Bool) -> Data {
        var bits: UInt8 = 0
        if keyCertSign { bits |= 0x04 }  // bit 5
        if cRLSign { bits |= 0x02 }  // bit 6
        // Nine defined bits: two data bytes with seven unused bits.
        return Data([0x03, 0x03, 0x07, bits, 0x00])
    }

    private static func extendedKeyUsageServerAuth() -> Data {
        var usage = DERBuilder()
        usage.appendOID("1.3.6.1.5.5.7.3.1")  // serverAuth
        return DERBuilder.wrapped(tag: 0x30, content: usage.data)
    }

    private static func subjectAltName(host: String) -> Data {
        var names = DERBuilder()
        names.appendTLV(tag: 0x82, content: Data("localhost".utf8))
        names.appendTLV(tag: 0x87, content: Data([127, 0, 0, 1]))
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        if octets.count == 4 {
            names.appendTLV(tag: 0x87, content: Data(octets))
        } else if host != "localhost" {
            names.appendTLV(tag: 0x82, content: Data(host.utf8))
        }
        return DERBuilder.wrapped(tag: 0x30, content: names.data)
    }

    /// Wraps a key's public key in a `SubjectPublicKeyInfo`.
    ///
    /// `SecKeyCopyExternalRepresentation` hands back PKCS#1 for RSA public
    /// keys; the certificate needs the full SPKI, so the algorithm wrapper
    /// is added when it is missing.
    private static func subjectPublicKeyInfo(from key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let raw = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw CAError.keyGenerationFailed
        }
        let bytes = [UInt8](raw)
        // PKCS#1 RSAPublicKey is SEQUENCE { INTEGER n, INTEGER e }; the
        // first inner tag after the header is 0x02. SPKI starts with the
        // algorithm SEQUENCE (0x30) instead.
        if bytes.count > 4 && bytes[4] == 0x02 {
            var algorithm = DERBuilder()
            algorithm.appendOID("1.2.840.113549.1.1.1")  // rsaEncryption
            algorithm.appendTLV(tag: 0x05, content: Data())
            var spki = DERBuilder()
            spki.appendTLV(tag: 0x30, content: algorithm.data)
            var bitString = Data([0x00])
            bitString.append(raw)
            spki.appendTLV(tag: 0x03, content: bitString)
            return DERBuilder.wrapped(tag: 0x30, content: spki.data)
        }
        return raw
    }
}

private extension DERBuilder {
    /// Appends one X.509 `Extension` element.
    mutating func append(
        extensionOID oid: String, critical: Bool,
        value: Data
    ) {
        var extensionBuilder = DERBuilder()
        extensionBuilder.appendOID(oid)
        if critical {
            extensionBuilder.appendTLV(tag: 0x01, content: Data([0xFF]))
        }
        extensionBuilder.appendTLV(tag: 0x04, content: value)
        append(DERBuilder.wrapped(tag: 0x30, content: extensionBuilder.data))
    }
}
