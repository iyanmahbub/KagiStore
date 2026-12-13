// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Keychain storage keys for imported certificate material.
enum CertificateVaultKeys {
    static func p12(_ id: UUID) -> String { "certificate.p12.\(id.uuidString)" }
    static func password(_ id: UUID) -> String { "certificate.password.\(id.uuidString)" }
    static func provision(_ id: UUID) -> String { "certificate.provision.\(id.uuidString)" }
    static func appleIDCredentials(_ id: UUID) -> String { "appleid.credentials.\(id.uuidString)" }
    static func appleIDProvision(_ id: UUID, bundleIdentifier: String) -> String {
        "appleid.provision.\(id.uuidString).\(bundleIdentifier.lowercased())"
    }
    static let deviceUDID = "device.udid"
    static func legacyAnisetteRecord(_ serverURL: URL) -> String {
        "anisette.record.\(serverURL.host?.lowercased() ?? "default")"
    }
    static func anisetteRecord(_ serverURL: URL) -> String {
        let scheme = serverURL.scheme?.lowercased() ?? "https"
        let host = serverURL.host?.lowercased() ?? "default"
        let port = serverURL.port.map { ":\($0)" } ?? ""
        let path = serverURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let identifier = [scheme, host + port, path].joined(separator: ":")
        return "anisette.record.\(identifier)"
    }
}
