//
//  AnisetteServerURL.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Validation for user-entered anisette server URLs.
///
/// HTTPS is accepted anywhere; plain HTTP only for explicit local-network
/// hosts (QR-based LAN servers). Credentials, query strings, and fragments
/// are rejected so the stored endpoint is exactly what will be called.
public enum AnisetteServerURL {
    /// Canonicalizes a trimmed URL, or returns nil when it is unusable.
    public static func validatedServerURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(),
            let host = components.host, !host.isEmpty,
            scheme == "https" || (scheme == "http" && isLANHost(host)),
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil
        else { return nil }
        return url
    }

    /// Plain HTTP is accepted only for an explicit local-network host.
    public static func isLANHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if normalized == "localhost" || normalized.hasSuffix(".local") || normalized == "::1" {
            return true
        }
        // RFC 1918 ranges.
        if normalized.hasPrefix("10.")
            || normalized.hasPrefix("192.168.")
            || normalized.hasPrefix("169.254.")
        {
            return true
        }
        if let second = normalized.split(separator: ".").dropFirst().first,
            let octet = Int(second), (16...31).contains(octet),
            normalized.hasPrefix("172.")
        {
            return true
        }
        return false
    }
}
