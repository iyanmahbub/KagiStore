// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation

/// Resolves and validates the host names used by local HTTPS listeners.
///
/// Generated identities can cover localhost, IP literals, and DNS names because their private CA is
/// installed explicitly by the user. Imported identities still need a trusted chain and matching SAN.
public enum LoopbackHTTPSHost {
    /// Wildcard zone used by existing externally provisioned certificates.
    public static let backloopZone = "backloop.dev"
    /// On-device name that resolves without an external DNS service.
    public static let localHost = "localhost"

    /// Builds a unique host in the existing wildcard zone, e.g. `kagi-3f9a1c.backloop.dev`.
    public static func backloopHost(salt: String) -> String {
        let slug = sanitizedLabel(salt)
        let suffix = slug.isEmpty ? "device" : slug
        return "kagi-\(suffix).\(backloopZone)"
    }

    /// Rejects malformed host names. Localhost, IPv4/IPv6 literals, and DNS hosts are accepted
    /// for generated identities.
    public static func validationIssue(for host: String) -> String? {
        guard normalizedHost(host) != nil else {
            return "Enter localhost, an IPv4 or IPv6 address, or a fully qualified DNS host name "
                + "covered by the TLS identity."
        }
        return nil
    }

    /// True when `host` is within the wildcard `backloop.dev` zone.
    public static func usesBackloopCertificate(_ host: String) -> Bool {
        guard let normalized = normalizedHost(host) else { return false }
        let suffix = ".\(backloopZone)"
        guard normalized.hasSuffix(suffix) else { return false }
        return !normalized.dropLast(suffix.count).contains(".")
    }

    /// SANs needed for localhost and loopback clients; DNS/IP SANs are encoded as distinct GeneralNames.
    public static func certificateSubjectAlternativeNames(for host: String) -> [String] {
        guard let normalized = normalizedHost(host) else { return [] }
        var names = [normalized]
        if normalized == localHost { names.append("127.0.0.1") }
        if normalized == "127.0.0.1" || normalized == "::1" { names.append(localHost) }
        return names
    }

    static func ipAddressBytes(for host: String) -> Data? {
        var ipv4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return withUnsafeBytes(of: &ipv4) { Data($0) }
        }
        var ipv6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            return withUnsafeBytes(of: &ipv6) { Data($0) }
        }
        return nil
    }

    /// Service identifier used by the existing imported-certificate bundle integration.
    public static let certificateBundleName = "backloop.dev"

    static func normalizedHost(_ host: String) -> String? {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, value.utf8.count <= 253 else { return nil }
        if value == localHost || ipAddressBytes(for: value) != nil { return value }
        if value.contains(":") { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 4, labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return nil }
        guard labels.count >= 2, labels.allSatisfy({ label in
            label.count <= 63
                && !label.isEmpty
                && label.first != "-"
                && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }) else {
            return nil
        }
        return value
    }

    private static func sanitizedLabel(_ salt: String) -> String {
        let allowed = salt.lowercased().map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber) ? character : "-"
        }
        var label = ""
        var lastWasDash = false
        for character in allowed {
            if character == "-" {
                if !lastWasDash && !label.isEmpty { label.append("-") }
                lastWasDash = true
            } else {
                label.append(character)
                lastWasDash = false
            }
        }
        while label.hasSuffix("-") { label.removeLast() }
        let shortened = String(label.prefix(24))
        return shortened.isEmpty ? "" : shortened
    }
}
