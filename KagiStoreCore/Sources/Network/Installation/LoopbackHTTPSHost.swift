// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Resolves the host name the local HTTPS listener should advertise.
///
/// `installd` refuses an installation over a certificate it cannot validate. A local listener
/// therefore needs a trusted certificate whose DNS name resolves back to the device. This helper
/// validates the advertised host before a listener is started.
public enum LoopbackHTTPSHost {
    /// Wildcard zone whose A record points at `127.0.0.1` for every subdomain.
    public static let backloopZone = "backloop.dev"

    /// Builds a unique public host for this device, e.g. `kagi-3f9a1c.backloop.dev`.
    public static func backloopHost(salt: String) -> String {
        let slug = sanitizedLabel(salt)
        let suffix = slug.isEmpty ? "device" : slug
        return "kagi-\(suffix).\(backloopZone)"
    }

    /// Rejects malformed host names and loopback literals that cannot validate a DNS certificate.
    public static func validationIssue(for host: String) -> String? {
        var candidate = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if candidate.hasSuffix(".") { candidate.removeLast() }
        if candidate == "127.0.0.1" || candidate == "localhost" {
            return "\(candidate) cannot be verified. Use a trusted DNS host such as \(backloopHost(salt: "device"))."
        }
        guard normalizedHost(candidate) != nil else {
            return "Enter a fully qualified DNS host name covered by the TLS identity."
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

    /// Service identifier used to look the certificate/key pair up in the app's keychain bundle.
    public static let certificateBundleName = "backloop.dev"

    static func normalizedHost(_ host: String) -> String? {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, value.utf8.count <= 253 else { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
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
        return String(label.prefix(24))
    }
}
