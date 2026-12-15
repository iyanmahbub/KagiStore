// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Security

/// Stable local tunnel identity shared by the responder and exported client profile.
public struct LoopbackTunnelIdentity: Sendable, Equatable {
    let serverPrivateKey: Data
    let clientPrivateKey: Data

    public init(serverPrivateKey: Data, clientPrivateKey: Data) throws {
        guard serverPrivateKey.count == 32, clientPrivateKey.count == 32 else {
            throw LoopbackTunnelError.invalidKeyMaterial
        }
        self.serverPrivateKey = serverPrivateKey
        self.clientPrivateKey = clientPrivateKey
    }

    var serverPublicKey: Data {
        (try? Curve25519Key.publicKey(from: serverPrivateKey)) ?? Data(repeating: 0, count: 32)
    }

    var clientPublicKey: Data {
        (try? Curve25519Key.publicKey(from: clientPrivateKey)) ?? Data(repeating: 0, count: 32)
    }

    public func exportStandardConfiguration(
        brandName: String,
        to directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        try LoopbackProfileName.export(
            content: standardConfiguration(brandName: brandName),
            brandName: brandName,
            fileExtension: "conf",
            to: directory
        )
    }

    public func standardConfiguration(brandName: String) -> String {
        let safeBrand = LoopbackProfileName.safeComponent(brandName)
        return """
        # \(safeBrand) Loopback tunnel
        [Interface]
        PrivateKey = \(clientPrivateKey.base64EncodedString())
        Address = 10.7.0.10/24

        [Peer]
        PublicKey = \(serverPublicKey.base64EncodedString())
        AllowedIPs = 10.7.1.1/32
        Endpoint = 127.0.0.1:51820
        """ + "\n"
    }
}

/// Securely persists the two static key seeds used by the local tunnel.
public actor LoopbackTunnelIdentityStore {
    private let service: String
    private let serverAccount = "server-private-key"
    private let clientAccount = "client-private-key"

    public init(service: String = "LoopbackTunnel") {
        self.service = service
    }

    public func loadOrCreate() throws -> LoopbackTunnelIdentity {
        let server = try loadOrCreateKey(account: serverAccount)
        let client = try loadOrCreateKey(account: clientAccount)
        return try LoopbackTunnelIdentity(serverPrivateKey: server, clientPrivateKey: client)
    }

    private func loadOrCreateKey(account: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return data }
        guard status == errSecItemNotFound else { throw LoopbackTunnelError.keyStore(status) }

        var bytes = Data(count: 32)
        let randomStatus = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { throw LoopbackTunnelError.keyGenerationFailed }
        var insert = query
        insert.removeValue(forKey: kSecReturnData as String)
        insert.removeValue(forKey: kSecMatchLimit as String)
        insert[kSecValueData as String] = bytes
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let insertStatus = SecItemAdd(insert as CFDictionary, nil)
        if insertStatus == errSecDuplicateItem {
            return try loadExisting(account: account)
        }
        guard insertStatus == errSecSuccess else { throw LoopbackTunnelError.keyStore(insertStatus) }
        return bytes
    }

    private func loadExisting(account: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            throw LoopbackTunnelError.keyStore(status)
        }
        return data
    }
}

/// YAML profile generation for the local tunnel route.
public enum LoopbackYAMLProfile {
    public static func yaml(brandName: String) -> String {
        let safeBrand = LoopbackProfileName.safeComponent(brandName)
        return """
        # \(safeBrand) Loopback tunnel
        mode: rule
        ipv6: false
        proxies:
          - name: Direct
            type: direct
        proxy-groups:
          - name: Egress
            type: select
            proxies:
              - Direct
        rules:
          - MATCH,DIRECT
        tun:
          enable: true
          stack: gvisor
          mtu: 1280
          auto-route: true
          loopback-address:
            - 10.7.1.1
          route-address:
            - 10.7.0.0/16
          inet4-route-address:
            - 10.7.0.0/16
        """ + "\n"
    }

    public static func export(
        brandName: String,
        to directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        try LoopbackProfileName.export(
            content: yaml(brandName: brandName),
            brandName: brandName,
            fileExtension: "yaml",
            to: directory
        )
    }
}

private enum LoopbackProfileName {
    static func safeComponent(_ value: String) -> String {
        var result = ""
        var pendingSeparator = false
        for scalar in value.unicodeScalars {
            guard CharacterSet.alphanumerics.contains(scalar) else {
                pendingSeparator = !result.isEmpty
                continue
            }
            if pendingSeparator { result.append("-") }
            result.unicodeScalars.append(scalar)
            pendingSeparator = false
        }
        return result.isEmpty ? "App" : result
    }

    static func export(content: String, brandName: String, fileExtension: String, to directory: URL) throws -> URL {
        let safeBrand = safeComponent(brandName)
        let folder = directory.appendingPathComponent(safeBrand, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(safeBrand)-Loopback.\(fileExtension)")
        try Data(content.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }
}

public enum LoopbackTunnelError: LocalizedError, Equatable, Sendable {
    case invalidKeyMaterial
    case keyGenerationFailed
    case keyStore(OSStatus)
    case invalidPacket
    case handshakeRejected

    public var errorDescription: String? {
        switch self {
        case .invalidKeyMaterial: "The stored tunnel key material is invalid."
        case .keyGenerationFailed: "Secure random key generation failed."
        case .keyStore(let status): "The tunnel key could not be read from secure storage (\(status))."
        case .invalidPacket: "The tunnel packet or tunneled IPv4 packet is malformed."
        case .handshakeRejected: "The handshake did not match this loopback profile."
        }
    }
}

private enum Curve25519Key {
    static func publicKey(from privateKey: Data) throws -> Data {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
    }
}
