//
//  SubnetSweep.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Planning a unicast DNS-SD sweep of one IPv4 subnet.
///
/// Bonjour browsing is multicast: it only finds devices that answer on the
/// local link, and iOS does not carry multicast between a phone on a hotspot
/// and a host on the Wi-Fi network it shares. A sweep asks each address in
/// range directly over unicast `5353`, which does cross that boundary — and
/// which is also why the range has to be bounded, ordered and explained before
/// anything is sent.
///
/// This type is the plan, not the socket: it answers "which addresses, in what
/// order, and what did we leave out", so the transport can send the queries and
/// the screen can say how long it will take. Nothing here opens a connection,
/// and a plan that cannot be swept is refused with a reason instead of being
/// quietly reduced.
public enum SubnetSweep {
    /// One address to ask, in host byte order like everything else here.
    public struct Target: Sendable, Equatable, Hashable, Comparable {
        /// The address, big-endian octets packed into a host-order integer.
        public let address: UInt32

        public init(address: UInt32) {
            self.address = address
        }

        /// `192.168.1.20`, without touching the network stack.
        public var dotted: String {
            Self.dotted(address)
        }

        public static func dotted(_ value: UInt32) -> String {
            let octets: [String] = [24, 16, 8, 0].map { shift in
                String((value >> UInt32(shift)) & 0xFF)
            }
            return octets.joined(separator: ".")
        }

        /// Parses a dotted quad. Rejects anything else, including octal-looking
        /// and short forms, because a sweep must not guess an address.
        public static func parse(_ text: String) -> UInt32? {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            var value: UInt32 = 0
            for part in parts {
                guard !part.isEmpty, part.count <= 3 else { return nil }
                guard part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                guard let octet = UInt32(part), octet <= 255 else { return nil }
                value = (value << 8) | octet
            }
            return value
        }

        public static func < (lhs: Target, rhs: Target) -> Bool {
            lhs.address < rhs.address
        }
    }

    /// An IPv4 subnet, as a network address and a prefix length.
    public struct Subnet: Sendable, Equatable, Hashable {
        /// Network address: the address with the host bits cleared.
        public let network: UInt32
        /// Prefix length in bits, `0...32`.
        public let prefixLength: Int

        public init(network: UInt32, prefixLength: Int) {
            self.prefixLength = min(32, max(0, prefixLength))
            self.network = Self.mask(for: self.prefixLength) & network
        }

        /// The subnet an address belongs to.
        public static func around(address: UInt32, prefixLength: Int) -> Subnet {
            Subnet(network: address, prefixLength: prefixLength)
        }

        /// `1.2.3.4` for a `/32`.
        public var dotted: String {
            Target.dotted(network) + "/" + String(prefixLength)
        }

        public var mask: UInt32 {
            Self.mask(for: prefixLength)
        }

        /// The last address in the subnet; for a `/31` and `/32` this is the
        /// network address itself, because there is no broadcast there.
        public var broadcast: UInt32 {
            network | ~mask
        }

        /// How many addresses the subnet covers, network and broadcast included.
        public var addressCount: Int {
            1 << (32 - prefixLength)
        }

        /// Addresses that can hold a host. `/31` and `/32` have none to sweep:
        /// RFC 3021 point-to-point links are not a device network.
        public var hostCount: Int {
            max(0, addressCount - 2)
        }

        private static func mask(for prefixLength: Int) -> UInt32 {
            if prefixLength <= 0 { return 0 }
            if prefixLength >= 32 { return UInt32.max }
            return UInt32.max << UInt32(32 - prefixLength)
        }
    }

    /// Why a subnet cannot be swept. Every case is shown to the user as-is.
    public enum Refusal: Sendable, Equatable {
        /// The text handed in is not a dotted-quad IPv4 address.
        case notAnAddress(String)
        /// The prefix is outside the range a phone may sweep.
        case prefixOutOfRange(Int)
        /// The subnet is larger than the per-sweep cap.
        case tooBroad(hosts: Int, limit: Int)
        /// The subnet has no host addresses (`/31`, `/32`).
        case noHosts(prefixLength: Int)
        /// The page size is outside `1...maximumHosts`.
        case limitOutOfRange(limit: Int, maximum: Int)
        /// The DNS-SD service type is not shaped like `_name._tcp`.
        case malformedServiceType(String)
        /// Every host in range was excluded, so there is nothing to ask.
        case everythingExcluded(count: Int)

        public var title: String {
            switch self {
            case .notAnAddress(let text):
                return "\"\(text)\" is not an IPv4 address"
            case .prefixOutOfRange(let prefix):
                return "/\(prefix) is not a subnet this device can sweep"
            case .tooBroad(let hosts, let limit):
                return "The subnet has \(hosts) hosts, more than the \(limit) allowed"
            case .noHosts(let prefix):
                return "A /\(prefix) has no host addresses to ask"
            case .limitOutOfRange(let limit, let maximum):
                return "\(limit) addresses per sweep is outside 1...\(maximum)"
            case .malformedServiceType(let type):
                return "\"\(type)\" is not a DNS-SD service type"
            case .everythingExcluded(let count):
                return "Every one of the \(count) hosts in range was excluded"
            }
        }

        public var recovery: String {
            switch self {
            case .notAnAddress:
                return "Pick the local address of the Wi-Fi interface, for example 192.168.1.20."
            case .prefixOutOfRange:
                return "Sweep a /16 or narrower network; broader sweeps are refused on purpose."
            case .tooBroad:
                return "Sweep the subnet the device is actually on, not the whole private range."
            case .noHosts:
                return "Use the network the devices share; point-to-point subnets have no peers."
            case .limitOutOfRange:
                return "Ask for at most \(SubnetSweep.maximumHosts) addresses at a time."
            case .malformedServiceType:
                return "Use a registered type such as _remotepairing._tcp."
            case .everythingExcluded:
                return "Stop excluding addresses, or move to the network the device is on."
            }
        }
    }

    /// Which addresses to ask, and what the plan left out.
    public struct Plan: Sendable, Equatable {
        /// The subnet being swept.
        public let subnet: Subnet
        /// The DNS-SD service type each query asks for.
        public let serviceType: String
        /// Addresses to ask, ascending, with the network, broadcast and
        /// exclusions removed.
        public let targets: [Target]
        /// Hosts that were in range but did not fit the per-sweep limit.
        public let omitted: Int
        /// Hosts in range that the caller excluded from this sweep.
        public let excluded: Int
        /// Exclusion entries that could not name a host and were ignored. Kept
        /// so the screen can say so instead of pretending they applied.
        public let ignoredExclusions: [String]

        /// Whether the plan covers every host in the subnet.
        public var isComplete: Bool {
            omitted == 0
        }

        /// The multicast name a DNS-SD query uses.
        public var queryName: String {
            serviceType + ".local"
        }

        /// A page of the plan, for sending a sweep in batches.
        public func page(_ index: Int, size: Int) -> ArraySlice<Target> {
            guard index >= 0, size > 0 else { return targets[0..<0] }
            let start = index * size
            guard start < targets.count else { return targets[0..<0] }
            let end = min(targets.count, start + size)
            return targets[start..<end]
        }

        /// How many pages a given size produces, rounded up.
        public func pageCount(size: Int) -> Int {
            guard size > 0, !targets.isEmpty else { return 0 }
            return (targets.count + size - 1) / size
        }

        /// One line for the screen.
        public var summary: String {
            let asked = "\(targets.count) of \(targets.count + omitted) hosts on \(subnet.dotted)"
            let line: String =
                isComplete
                ? "Asking \(asked) for \(serviceType)."
                : "Asking \(asked) for \(serviceType); the rest wait for the next sweep."
            guard excluded > 0 else { return line }
            return line + " \(excluded) excluded."
        }
    }

    /// The decision for one subnet.
    public enum Decision: Sendable, Equatable {
        case sweep(Plan)
        case refuse(Refusal)

        public var plan: Plan? {
            if case .sweep(let plan) = self { return plan }
            return nil
        }
    }

    /// The most addresses one sweep may ask.
    public static let maximumHosts = 4_096
    /// The broadest prefix a phone may sweep; broader ranges are refused.
    /// The narrow end needs no constant: a `/31` or `/32` has no host to ask
    /// and is refused as `noHosts`, which says more than "out of range".
    public static let broadestPrefix = 16
    /// The default per-sweep limit: a full `/24` minus network and broadcast.
    public static let defaultLimit = 254

    /// Plans the sweep of the subnet `address` belongs to.
    ///
    /// - Parameters:
    ///   - address: the local address of the interface to sweep from.
    ///   - prefixLength: that interface's prefix length.
    ///   - excluding: addresses that must not be asked, such as this device and
    ///     devices already paired. Entries that are not addresses are reported
    ///     in the plan rather than dropped.
    ///   - limit: how many addresses this sweep may ask.
    ///   - serviceType: the DNS-SD type to query, `_remotepairing._tcp` for
    ///     self-pairing.
    public static func decide(
        address: String,
        prefixLength: Int,
        excluding: [String] = [],
        limit: Int = SubnetSweep.defaultLimit,
        serviceType: String = "_remotepairing._tcp"
    ) -> Decision {
        guard let local = Target.parse(address) else {
            return .refuse(.notAnAddress(address))
        }
        guard prefixLength >= broadestPrefix, prefixLength <= 32 else {
            return .refuse(.prefixOutOfRange(prefixLength))
        }
        let subnet = Subnet.around(address: local, prefixLength: prefixLength)
        let hosts = subnet.hostCount
        guard hosts > 0 else {
            return .refuse(.noHosts(prefixLength: prefixLength))
        }
        guard hosts <= maximumHosts else {
            return .refuse(.tooBroad(hosts: hosts, limit: maximumHosts))
        }
        guard limit >= 1, limit <= maximumHosts else {
            return .refuse(.limitOutOfRange(limit: limit, maximum: maximumHosts))
        }
        guard isServiceType(serviceType) else {
            return .refuse(.malformedServiceType(serviceType))
        }

        var excluded: Set<UInt32> = []
        var ignored: [String] = []
        for entry in excluding {
            if let parsed = Target.parse(entry) {
                excluded.insert(parsed)
            } else {
                ignored.append(entry)
            }
        }

        let first = subnet.network + 1
        let last = subnet.broadcast - 1
        var targets: [Target] = []
        targets.reserveCapacity(min(hosts, limit))
        var overLimit = 0
        var excludedCount = 0
        var address = first
        while address <= last {
            if excluded.contains(address) {
                excludedCount += 1
            } else if targets.count < limit {
                targets.append(Target(address: address))
            } else {
                overLimit += 1
            }
            // `last` is at most 2^32 - 2 here, so this cannot wrap.
            if address == UInt32.max { break }
            address += 1
        }

        guard !targets.isEmpty else {
            return .refuse(.everythingExcluded(count: hosts))
        }

        return .sweep(
            Plan(
                subnet: subnet,
                serviceType: serviceType,
                targets: targets,
                omitted: overLimit,
                excluded: excludedCount,
                ignoredExclusions: ignored))
    }

    /// A DNS-SD type is `_name._tcp` or `_name._udp`, lowercase, no dots inside
    /// the name, so the query name is predictable.
    static func isServiceType(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let name = parts.first, let transport = parts.last else {
            return false
        }
        guard name.count > 1, name.hasPrefix("_") else { return false }
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return false }
        return transport == "_tcp" || transport == "_udp"
    }
}
