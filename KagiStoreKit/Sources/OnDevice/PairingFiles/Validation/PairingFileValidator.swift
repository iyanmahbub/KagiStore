//
//  PairingFileValidator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Structural validation of a parsed pairing record plist. Checks
/// the keys a pairing file must carry before it is trusted for
/// anything else — shape first, cryptography elsewhere.
public enum PairingFileValidator {
    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case missingKeys([String])
        case wrongType(String)

        public var description: String {
            switch self {
            case .missingKeys(let keys):
                return "pairing file is missing: \(keys.joined(separator: ", "))"
            case .wrongType(let key):
                return "pairing file field \(key) has the wrong type"
            }
        }
    }

    /// Keys every pairing record must define.
    public static let requiredKeys = [
        "DeviceID", "HostID", "SystemBundleID", "WiFiMACAddress",
    ]

    /// Validates the plist dictionary shape. String fields must be
    /// non-empty strings.
    public static func validate(_ plist: [String: Any]) throws {
        var missing: [String] = []
        for key in requiredKeys {
            guard let value = plist[key] else {
                missing.append(key)
                continue
            }
            guard let text = value as? String else {
                throw ValidationError.wrongType(key)
            }
            if text.isEmpty {
                missing.append(key)
            }
        }
        if !missing.isEmpty {
            throw ValidationError.missingKeys(missing)
        }
    }
}
