//
//  CertificateVaultKeys.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Keychain storage keys for imported certificate material.
///
/// Every secret and credential blob the app persists is addressed through
/// these constants so no call site invents its own key string.
public enum CertificateVaultKeys {
    public static func p12(_ id: UUID) -> String { "certificate.p12.\(id.uuidString)" }
    public static func password(_ id: UUID) -> String { "certificate.password.\(id.uuidString)" }
    public static func provision(_ id: UUID) -> String { "certificate.provision.\(id.uuidString)" }
    public static func appleNativeSession(_ accountIdentifier: String) -> String {
        "appleid.native-session.\(accountIdentifier)"
    }
    public static func appleIDCredentials(_ id: UUID) -> String { "appleid.credentials.\(id.uuidString)" }
    public static func appleIDProvision(_ id: UUID, bundleIdentifier: String) -> String {
        "appleid.provision.\(id.uuidString).\(bundleIdentifier.lowercased())"
    }
    public static let deviceUDID = "device.udid"
    public static let pairingRecords = "device.pairing-records.v1"
    public static func legacyAnisetteRecord(_ serverURL: URL) -> String {
        "anisette.record.\(serverURL.host?.lowercased() ?? "default")"
    }
    public static func anisetteRecord(_ serverURL: URL) -> String {
        let scheme = serverURL.scheme?.lowercased() ?? "https"
        let host = serverURL.host?.lowercased() ?? "default"
        let port = serverURL.port.map { ":\($0)" } ?? ""
        let path = serverURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let identifier = [scheme, host + port, path].joined(separator: ":")
        return "anisette.record.\(identifier)"
    }
}
