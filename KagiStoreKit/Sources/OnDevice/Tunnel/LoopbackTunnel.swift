//
//  LoopbackTunnel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(CryptoKit)
    import CryptoKit
#endif

/// The loopback VPN configuration KagiStore asks a VPN client to run.
///
/// On-device installers reach the iPhone's own developer services through a
/// tunnel that hands packets addressed to `10.7.0.1` back to the device
/// itself — without it, an app cannot connect to its own lockdown services
/// because iOS delivers such connections over loopback. KagiStore generates
/// the tunnel configuration for whatever loopback client the user runs and
/// probes whether the address is live before a tunnel install starts.
public struct LoopbackTunnel: Sendable {
    /// Interface address the local end of the tunnel uses.
    public static let interfaceAddress = "10.7.0.10"
    /// The address that must route back to this device.
    public static let targetAddress = "10.7.0.1"
    /// Port the tunnel forwards for RemotePairing-style services.
    public static let servicePort: UInt16 = 49152

    public let targetAddress: String
    public let interfaceAddress: String
    public let servicePort: UInt16
    /// Base64 public key of the tunnel's other end (the responder).
    public let responderPublicKey: String
    /// Endpoint the client connects to; loopback by design.
    public let endpoint: String

    public init(
        targetAddress: String = LoopbackTunnel.targetAddress,
        interfaceAddress: String = LoopbackTunnel.interfaceAddress,
        servicePort: UInt16 = LoopbackTunnel.servicePort,
        responderPublicKey: String,
        endpoint: String = "127.0.0.1:51820"
    ) {
        self.targetAddress = targetAddress
        self.interfaceAddress = interfaceAddress
        self.servicePort = servicePort
        self.responderPublicKey = responderPublicKey
        self.endpoint = endpoint
    }

    /// Renders a WireGuard configuration the user can import into a VPN
    /// client. The tunnel carries only the loopback target — regular
    /// traffic and DNS never touch it.
    public func wireGuardConfiguration(interfaceName: String = "KagiStore") -> String {
        """
        [Interface]
        Address = \(interfaceAddress)/32
        ListenPort = 51820
        DNS = 1.1.1.1

        [Peer]
        PublicKey = \(responderPublicKey)
        AllowedIPs = \(targetAddress)/32
        Endpoint = \(endpoint)
        PersistentKeepalive = 25
        """
    }

    /// Generates a fresh X25519 key pair for the responder side.
    ///
    /// The private half stays with the app; the public half is what the
    /// configuration file publishes. Returns base64 (URL-safe not needed —
    /// standard base64 as WireGuard expects).
    public static func generateKeyPair() -> (privateKey: String, publicKey: String)? {
        #if canImport(CryptoKit)
            let privateKey = Curve25519.KeyAgreement.PrivateKey()
            let publicKey = privateKey.publicKey
            return (
                privateKey.rawRepresentation.base64EncodedString(),
                publicKey.rawRepresentation.base64EncodedString()
            )
        #else
            return nil
        #endif
    }

    /// Whether the loopback address currently answers on this device.
    ///
    /// Scans the interface list for a `utun` (or similar) interface that
    /// carries the tunnel's target address — the same check the install
    /// pipeline runs before opening a tunnel connection.
    public static func isActive(targetAddress: String = LoopbackTunnel.targetAddress) -> Bool {
        #if canImport(Darwin)
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
            defer { freeifaddrs(ifaddr) }

            var current: UnsafeMutablePointer<ifaddrs>? = first
            while let interface = current {
                defer { current = interface.pointee.ifa_next }
                guard let addrPointer = interface.pointee.ifa_addr else { continue }
                let flags = Int32(interface.pointee.ifa_flags)
                guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING) else {
                    continue
                }
                let family = addrPointer.pointee.sa_family
                guard family == UInt8(AF_INET) else { continue }

                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addrPointer,
                    socklen_t(addrPointer.pointee.sa_len),
                    &hostname, socklen_t(hostname.count),
                    nil, 0, NI_NUMERICHOST)
                guard result == 0 else { continue }
                let address = String(cString: hostname)
                if address == targetAddress {
                    let name = String(cString: interface.pointee.ifa_name)
                    if name.hasPrefix("utun") || name.hasPrefix("tun") {
                        return true
                    }
                }
            }
            return false
        #else
            _ = targetAddress
            return false
        #endif
    }

    /// Human-readable state for the settings screen.
    public enum Status: Equatable, Sendable {
        case active
        case inactive
        case unsupported

        public var message: String {
            switch self {
            case .active: return "Loopback tunnel is up."
            case .inactive: return "Loopback tunnel is not active."
            case .unsupported: return "Loopback probing is unavailable here."
            }
        }
    }

    public static func status(targetAddress: String = LoopbackTunnel.targetAddress) -> Status {
        #if canImport(Darwin)
            return isActive(targetAddress: targetAddress) ? .active : .inactive
        #else
            _ = targetAddress
            return .unsupported
        #endif
    }
}
