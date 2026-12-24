//
//  DeveloperCertificateAuthorizer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Checks a signing certificate against the developer certificates a
/// provisioning profile carries.
public enum DeveloperCertificateAuthorizer {
    /// True when the profile's `DeveloperCertificates` list contains the
    /// exact DER certificate.
    ///
    /// A profile that carries no certificate list never authorizes
    /// anything; the caller treats that as a failed pre-import check.
    public static func authorizes(certificateDER: Data, in profileData: Data) throws -> Bool {
        let profile = try ProvisioningProfile.parse(profileData)
        guard profile.signatureVerified else {
            throw ProvisioningProfile.ProfileError.invalidSignature
        }
        return profile.developerCertificates.contains { $0 == certificateDER }
    }

    /// The team identifiers the profile was issued for.
    public static func teamIdentifiers(in profileData: Data) throws -> [String] {
        let profile = try ProvisioningProfile.parse(profileData)
        guard profile.signatureVerified else {
            throw ProvisioningProfile.ProfileError.invalidSignature
        }
        return profile.teamIdentifiers
    }
}
