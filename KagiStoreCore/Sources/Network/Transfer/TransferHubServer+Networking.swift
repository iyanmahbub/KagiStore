// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation

extension TransferHubServer {
    public nonisolated static func currentLANIPv4Address() -> String? {
        lanIPv4Address()
    }

    nonisolated static func isPrivateLANIPv4(_ address: String) -> Bool {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        let first = octets[0]
        let second = octets[1]
        return first == 10
            || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168)
            || (first == 100 && (64...127).contains(second))
    }

    nonisolated static func lanIPv4Address() -> String? {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0 else { return nil }
        defer { freeifaddrs(firstAddress) }
        var currentAddress = firstAddress
        while let entry = currentAddress {
            let interface = entry.pointee
            let flags = UInt32(interface.ifa_flags)
            let interfaceIsActive = flags & UInt32(IFF_UP) != 0
                && flags & UInt32(IFF_RUNNING) != 0
                && flags & UInt32(IFF_LOOPBACK) == 0
            if let address = interface.ifa_addr,
               Int32(address.pointee.sa_family) == AF_INET,
               interfaceIsActive,
               interface.ifa_name.map({ String(cString: $0).hasPrefix("en") }) == true {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = buffer.withUnsafeMutableBufferPointer { pointer in
                    guard let baseAddress = pointer.baseAddress else { return EAI_FAIL }
                    return getnameinfo(
                        address,
                        socklen_t(MemoryLayout<sockaddr_in>.size),
                        baseAddress,
                        socklen_t(pointer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                }
                if result == 0 {
                    let host = String(
                        decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
                        as: UTF8.self
                    )
                    if Self.isPrivateLANIPv4(host) {
                        return host
                    }
                }
            }
            currentAddress = interface.ifa_next
        }
        return nil
    }

    static func uploadPortal(accept: [String]) -> String {
        UploadPortalPage.render(accept: accept)
    }
}
