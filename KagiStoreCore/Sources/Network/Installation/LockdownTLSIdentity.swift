// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Network
import Security

/// Classic Lockdown client credentials copied from a validated pairing plist.
public struct LockdownTLSCredentials: Sendable, Equatable {
    public let hostID: String
    public let systemBUID: String
    public let hostCertificate: Data
    public let hostPrivateKey: Data
    public let rootCertificate: Data?

    public init(
        hostID: String,
        systemBUID: String,
        hostCertificate: Data,
        hostPrivateKey: Data,
        rootCertificate: Data?
    ) {
        self.hostID = hostID
        self.systemBUID = systemBUID
        self.hostCertificate = hostCertificate
        self.hostPrivateKey = hostPrivateKey
        self.rootCertificate = rootCertificate
    }

    public static func validated(from record: PairingFileRecord) throws -> LockdownTLSCredentials {
        guard record.format == .lockdown,
              let plist = try? PropertyListSerialization.propertyList(from: record.data, options: [], format: nil),
              let root = plist as? [String: Any] else {
            throw LockdownCodec.LockdownError.unsupportedPairingFormat
        }
        let fields = (root["PairingRecord"] as? [String: Any])
            ?? (root["LockdownPairing"] as? [String: Any])
            ?? (root["Lockdown"] as? [String: Any])
            ?? (root["Pairing"] as? [String: Any])
            ?? root
        guard let hostID = fields["HostID"] as? String,
              !hostID.isEmpty,
              let systemBUID = fields["SystemBUID"] as? String,
              !systemBUID.isEmpty,
              let hostCertificate = dataValue(fields["HostCertificate"]),
              let hostPrivateKey = dataValue(fields["HostPrivateKey"]),
              !hostCertificate.isEmpty,
              !hostPrivateKey.isEmpty else {
            throw LockdownCodec.LockdownError.notPaired
        }
        return LockdownTLSCredentials(
            hostID: hostID,
            systemBUID: systemBUID,
            hostCertificate: hostCertificate,
            hostPrivateKey: hostPrivateKey,
            rootCertificate: dataValue(fields["RootCertificate"])
        )
    }

    private static func dataValue(_ value: Any?) -> Data? {
        if let data = value as? Data { return data }
        guard let encoded = value as? String else { return nil }
        return Data(base64Encoded: encoded)
    }
}

/// Temporarily imports a pairing identity so Network.framework can present it for service TLS.
final class LockdownTLSIdentity: @unchecked Sendable {
    private let tlsIdentity: sec_identity_t
    private let rootCertificate: SecCertificate
    private let keyTag: Data
    private let certificateLabel: String

    init(credentials: LockdownTLSCredentials) throws {
        guard let rootData = credentials.rootCertificate,
              let hostCertificate = Self.certificate(from: credentials.hostCertificate),
              let rootCertificate = Self.certificate(from: rootData),
              let privateKey = Self.privateKey(from: credentials.hostPrivateKey),
              let certificatePublicKey = SecCertificateCopyKey(hostCertificate),
              let privatePublicKey = SecKeyCopyPublicKey(privateKey),
              Self.publicKeysMatch(certificatePublicKey, privatePublicKey) else {
            throw LockdownCodec.LockdownError.notPaired
        }
        let tag = Data("com.kagistore.lockdown.\(UUID().uuidString)".utf8)
        let label = "KagiStore Lockdown \(UUID().uuidString)"
        try Self.addKey(privateKey, tag: tag)
        do {
            try Self.addCertificate(hostCertificate, label: label)
            let resolvedIdentity = try Self.keychainIdentity(matching: hostCertificate)
            guard let tlsIdentity = sec_identity_create(resolvedIdentity) else {
                throw LockdownCodec.LockdownError.notPaired
            }
            self.tlsIdentity = tlsIdentity
        } catch {
            Self.removeKey(tag: tag)
            throw error
        }
        self.rootCertificate = rootCertificate
        keyTag = tag
        certificateLabel = label
    }

    func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, tlsIdentity)
        let root = rootCertificate
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            let anchorStatus = SecTrustSetAnchorCertificates(secTrust, [root] as CFArray)
            let anchorOnlyStatus = SecTrustSetAnchorCertificatesOnly(secTrust, true)
            guard anchorStatus == errSecSuccess, anchorOnlyStatus == errSecSuccess else {
                complete(false)
                return
            }
            complete(SecTrustEvaluateWithError(secTrust, nil))
        }, DispatchQueue(label: "com.kagistore.lockdown.tls-verify"))
        return NWParameters(tls: tls, tcp: tcp)
    }

    deinit {
        Self.removeKey(tag: keyTag)
        Self.removeCertificate(label: certificateLabel)
    }

    private static func certificate(from data: Data) -> SecCertificate? {
        guard let der = derData(from: data) else { return nil }
        return SecCertificateCreateWithData(nil, der as CFData)
    }

    private static func privateKey(from data: Data) -> SecKey? {
        guard let der = derData(from: data) else { return nil }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        var error: Unmanaged<CFError>?
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error)
    }

    private static func publicKeysMatch(_ lhs: SecKey, _ rhs: SecKey) -> Bool {
        var lhsError: Unmanaged<CFError>?
        var rhsError: Unmanaged<CFError>?
        guard let lhsData = SecKeyCopyExternalRepresentation(lhs, &lhsError) as Data?,
              let rhsData = SecKeyCopyExternalRepresentation(rhs, &rhsError) as Data? else {
            return false
        }
        return lhsData == rhsData
    }

    private static func keychainIdentity(matching certificate: SecCertificate) throws -> SecIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let identities = result as? [SecIdentity] else {
            throw LockdownCodec.LockdownError.notPaired
        }
        let expected = SecCertificateCopyData(certificate) as Data
        for identity in identities {
            var candidate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &candidate) == errSecSuccess,
                  let candidate else { continue }
            if (SecCertificateCopyData(candidate) as Data) == expected { return identity }
        }
        throw LockdownCodec.LockdownError.notPaired
    }

    private static func derData(from data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN") else { return data }
        let body = text
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        return Data(base64Encoded: body)
    }

    private static func addKey(_ key: SecKey, tag: Data) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrApplicationTag: tag,
            kSecAttrIsPermanent: true,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueRef: key
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw LockdownCodec.LockdownError.notPaired }
    }

    private static func addCertificate(_ certificate: SecCertificate, label: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecAttrLabel: label,
            kSecValueRef: certificate
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw LockdownCodec.LockdownError.notPaired }
    }

    private static func removeKey(tag: Data) {
        SecItemDelete([
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: tag
        ] as CFDictionary)
    }

    private static func removeCertificate(label: String) {
        SecItemDelete([
            kSecClass: kSecClassCertificate,
            kSecAttrLabel: label
        ] as CFDictionary)
    }
}
