//
//  LoopbackTunnel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Darwin)
    import Darwin
#endif

/// Observes the optional loopback interface used by external VPN software.
/// This observer does not start the app's separate local UDP responder, and neither
/// component creates an authenticated RemotePairing/RSD session. Seeing this
/// address is never proof of a connected device.
public enum LoopbackTunnel {
    /// Interface address used by the external loopback setup documented by
    /// the inspected installers.
    public static let interfaceAddress = "10.7.0.10"
    /// Address a configured loopback route would send back to this device.
    public static let targetAddress = "10.7.0.1"
    public static let servicePort: UInt16 = 49152

    /// Whether a running tunnel interface currently owns the target address.
    /// This is diagnostic only and does not authorize a device operation.
    public static func isActive(targetAddress: String = LoopbackTunnel.targetAddress) -> Bool {
        #if canImport(Darwin)
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
            defer { freeifaddrs(ifaddr) }

            var current: UnsafeMutablePointer<ifaddrs>? = first
            while let interface = current {
                defer { current = interface.pointee.ifa_next }
                guard let address = interface.pointee.ifa_addr else { continue }
                let flags = Int32(interface.pointee.ifa_flags)
                guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                    address.pointee.sa_family == UInt8(AF_INET)
                else { continue }

                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    address, socklen_t(address.pointee.sa_len),
                    &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                guard result == 0,
                    String(cString: hostname) == targetAddress
                else { continue }
                let name = String(cString: interface.pointee.ifa_name)
                if name.hasPrefix("utun") || name.hasPrefix("tun") { return true }
            }
            return false
        #else
            _ = targetAddress
            return false
        #endif
    }

    public enum Status: Equatable, Sendable {
        case active
        case inactive
        case unsupported

        public var message: String {
            switch self {
            case .active: "Loopback route observed; device identity is still unverified."
            case .inactive: "Loopback route is not active."
            case .unsupported: "Loopback probing is unavailable on this platform."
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
