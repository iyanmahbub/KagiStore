//
//  AnisetteValidator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Shape checks for anisette payloads before they are used: present,
/// not absurdly large, and carrying the fields the exchange needs.
/// Cryptographic proof of freshness belongs to the server round trip.
public enum AnisetteValidator {
    public enum ValidationError: Error, Equatable {
        case empty
        case tooLarge(Int)
        case missingField(String)
    }

    /// Upper bound for a single payload — anything larger is not
    /// anisette data.
    public static let maximumSize = 64 * 1024

    public static let requiredFields = ["nonce", "machine", "serial"]

    public static func validate(
        data: Data,
        fields: [String: String] = [:]
    ) throws {
        guard !data.isEmpty else { throw ValidationError.empty }
        guard data.count <= maximumSize else {
            throw ValidationError.tooLarge(data.count)
        }
        for key in requiredFields where (fields[key] ?? "").isEmpty {
            throw ValidationError.missingField(key)
        }
    }
}
