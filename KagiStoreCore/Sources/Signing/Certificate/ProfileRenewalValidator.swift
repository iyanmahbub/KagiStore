// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

/// Ensures an Apple-issued replacement profile can safely refresh an installed signature in place.
public enum ProfileRenewalValidator {
    public enum ValidationError: LocalizedError, Equatable {
        case invalidProfile
        case bundleIdentifierMismatch
        case teamIdentifierMismatch
        case deviceNotProvisioned
        case certificateNotAuthorized
        case entitlementRegression(String)
        case expirationNotExtended

        public var errorDescription: String? {
            switch self {
            case .invalidProfile:
                "The current or replacement provisioning profile is unreadable."
            case .bundleIdentifierMismatch:
                "The replacement profile does not authorize the installed bundle identifier."
            case .teamIdentifierMismatch:
                "The replacement profile belongs to a different developer team."
            case .deviceNotProvisioned:
                "The current or replacement profile does not include this device."
            case .certificateNotAuthorized:
                "The replacement profile does not authorize the certificate already signing this app."
            case .entitlementRegression(let key):
                "The replacement profile removes or narrows the existing '\(key)' entitlement."
            case .expirationNotExtended:
                "The replacement profile does not extend the current expiration date."
            }
        }
    }

    /// Validates identity continuity, certificate coverage, existing entitlements, and expiry.
    public static func validate(
        currentProfileData: Data,
        replacementProfileData: Data,
        bundleIdentifier: String,
        deviceUDID: String,
        signingCertificate: Data,
        evaluationDate: Date = .now
    ) throws {
        guard let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID), !normalizedUDID.isEmpty else {
            throw ValidationError.deviceNotProvisioned
        }
        let current = try MobileProvisionParser.propertyList(from: currentProfileData)
        let replacement = try MobileProvisionParser.propertyList(from: replacementProfileData)
        guard let currentEntitlements = current["Entitlements"] as? [String: Any],
              let replacementEntitlements = replacement["Entitlements"] as? [String: Any],
              let currentExpiry = current["ExpirationDate"] as? Date,
              let replacementExpiry = replacement["ExpirationDate"] as? Date else {
            throw ValidationError.invalidProfile
        }

        let currentTeam = teamIdentifier(in: current, entitlements: currentEntitlements)
        let replacementTeam = teamIdentifier(in: replacement, entitlements: replacementEntitlements)
        guard let currentTeam, let replacementTeam else { throw ValidationError.invalidProfile }
        guard currentTeam == replacementTeam else { throw ValidationError.teamIdentifierMismatch }

        let currentSignedEntitlements: [String: Any]
        let replacementSignedEntitlements: [String: Any]
        do {
            let currentData = try SigningEntitlements.data(
                profileData: currentProfileData,
                bundleIdentifier: bundleIdentifier
            )
            let replacementData = try SigningEntitlements.data(
                profileData: replacementProfileData,
                bundleIdentifier: bundleIdentifier
            )
            try SigningEntitlements.validateProfile(
                replacementProfileData,
                bundleIdentifier: bundleIdentifier,
                deviceUDID: normalizedUDID,
                evaluationDate: evaluationDate
            )
            currentSignedEntitlements = try MobileProvisionParser.propertyList(from: currentData)
            replacementSignedEntitlements = try MobileProvisionParser.propertyList(from: replacementData)
        } catch let error as SigningEntitlements.ValidationError {
            if error == .deviceNotProvisioned { throw ValidationError.deviceNotProvisioned }
            if case .applicationIdentifierMismatch = error { throw ValidationError.bundleIdentifierMismatch }
            throw ValidationError.invalidProfile
        } catch {
            throw ValidationError.invalidProfile
        }

        guard UDIDMatcher().evaluate(propertyList: current, deviceUDID: normalizedUDID).isDeviceIncluded else {
            throw ValidationError.deviceNotProvisioned
        }
        guard currentExpiry < replacementExpiry else { throw ValidationError.expirationNotExtended }

        do {
            try SigningEntitlements.validateCertificate(signingCertificate, against: currentProfileData)
            try SigningEntitlements.validateCertificate(signingCertificate, against: replacementProfileData)
        } catch {
            throw ValidationError.certificateNotAuthorized
        }

        for (key, currentValue) in currentSignedEntitlements {
            guard let replacementValue = replacementSignedEntitlements[key],
                  SigningEntitlements.isAuthorized(currentValue, by: replacementValue) else {
                throw ValidationError.entitlementRegression(key)
            }
        }
    }

    private static func teamIdentifier(
        in profile: [String: Any],
        entitlements: [String: Any]
    ) -> String? {
        (profile["TeamIdentifier"] as? [String])?.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
    }
}
