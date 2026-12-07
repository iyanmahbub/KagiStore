// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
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
    static func anisetteRecord(_ host: String) -> String { "anisette.record.\(host)" }
}
