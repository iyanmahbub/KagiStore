// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Resolves the host name the local HTTPS listener should advertise.
///
/// `installd` refuses to install over a certificate it cannot validate. Because a local
/// listener has no publicly signed certificate, on-device signers use the `backloop.dev`
/// wildcard-DNS trick: a certificate for `*.backloop.dev` (or any other wildcard zone that
/// resolves to `127.0.0.1`) is trusted, and the device resolves the same name back to itself.
/// This helper keeps that convention in one place so call sites cannot advertise a bare
/// `127.0.0.1`, which always fails the TLS check.
public enum LoopbackHTTPSHost {
    /// Wildcard zone whose A record points at `127.0.0.1` for every subdomain.
    public static let backloopZone = "backloop.dev"

    /// The address the listener binds to. Always loopback: the session is device-local.
    public static let bindAddress = "127.0.0.1"

    /// Builds a unique public host for this device, e.g.
    /// `kagi-3f9a1c.backloop.dev`. The label is derived from a stable salt so repeated
    /// installs reuse the same host and stay in the certificate cache.
    public static func backloopHost(salt: String) -> String {
        let slug = sanitizedLabel(salt)
        let suffix = slug.isEmpty ? "device" : slug
        return "kagi-\(suffix).\(backloopZone)"
    }

    /// Rejects hosts that cannot satisfy `installd`'s certificate check, returning a
    /// human-readable reason instead of letting the install fail silently at the device.
    public static func validationIssue(for host: String) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return "Enter the host name covered by the TLS identity." }
        if trimmed == "127.0.0.1" || trimmed == "localhost" {
            return "\(trimmed) can never pass installd's certificate check. Use a wildcard DNS host such as \(backloopHost(salt: "device"))."
        }
        if trimmed.hasSuffix(backloopZone) { return nil }
        if trimmed.contains(".") { return nil }
        return "Use a fully qualified host name, for example \(backloopHost(salt: "device"))."
    }

    /// True when `host` needs the bundled backloop.dev certificate rather than a user import.
    public static func usesBackloopCertificate(_ host: String) -> Bool {
        host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(backloopZone)
    }

    /// Service identifier used to look the cert/key pair up in the app's keychain bundle.
    public static let certificateBundleName = "backloop.dev"

    private static func sanitizedLabel(_ salt: String) -> String {
        let allowed = salt.lowercased().map { character -> Character in
            (character.isASCII && character.isLetter) || character.isNumber ? character : "-"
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
