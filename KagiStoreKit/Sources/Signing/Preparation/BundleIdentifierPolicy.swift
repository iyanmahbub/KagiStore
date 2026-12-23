//
//  BundleIdentifierPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

public enum BundleIdentifierPolicy {
    /// Apple bundle identifiers are reverse-DNS labels with no empty labels
    /// or wildcard characters. Provisioning wildcards belong to profiles,
    /// never to the bundle's actual identifier.
    public static func isValid(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.utf8.count <= 255 else { return false }
        let labels = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            guard let first = label.utf8.first, let last = label.utf8.last,
                isAlphaNumeric(first), isAlphaNumeric(last)
            else { return false }
            return label.utf8.allSatisfy {
                isAlphaNumeric($0) || $0 == 45
            }
        }
    }

    /// The CodeDirectory identifier must agree with the bundle metadata and
    /// the identifier authorized by the provisioning profile. An arbitrary
    /// override creates a signed package whose identity is internally
    /// inconsistent, so accept only an identical, syntactically valid value.
    static func validateCodeDirectoryOverride(
        _ override: String?,
        bundleIdentifier: String
    ) throws {
        guard let override else { return }
        guard isValid(override), override == bundleIdentifier else {
            throw StoreError.signingFailed(
                "The requested code-signature identifier must exactly match the signed bundle identifier.")
        }
    }

    private static func isAlphaNumeric(_ byte: UInt8) -> Bool {
        ($byte >= 48 && $byte <= 57) || ($byte >= 65 && $byte <= 90)
            || ($byte >= 97 && $byte <= 122)
    }
}
