//
//  ProfileOnlyRefreshCompatibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Fail-closed checks for replacing an installed app's embedded profile without
/// re-signing its executable. A profile-only renewal must preserve the app's
/// existing authorization exactly; a broader or different grant requires a
/// full signing pass so the signature and profile remain consistent.
public enum ProfileOnlyRefreshCompatibility {
    /// Returns a concise reason when the renewed profile cannot safely replace the current one.
    /// A device UDID is required for device-bound development/ad-hoc profiles.
    public static func incompatibility(
        current: ProvisioningProfile,
        renewed: ProvisioningProfile,
        deviceUDID: String?,
        now: Date = Date()
    ) -> String? {
        guard let currentAppID = current.applicationIdentifier,
            let renewedAppID = renewed.applicationIdentifier,
            !currentAppID.hasSuffix(".*"),
            !renewedAppID.hasSuffix(".*"),
            currentAppID == renewedAppID
        else {
            return "the renewed profile is for a different or wildcard App ID"
        }

        guard renewed.expirationDate > now,
            renewed.expirationDate > current.expirationDate
        else {
            return "the renewed profile does not extend the current validity period"
        }

        guard !current.developerCertificates.isEmpty,
            current.developerCertificates.allSatisfy({ renewed.developerCertificates.contains($0) })
        else {
            return "the renewed profile does not authorize every current signing certificate"
        }

        let currentEntitlements = NSDictionary(dictionary: current.entitlements)
        let renewedEntitlements = NSDictionary(dictionary: renewed.entitlements)
        guard currentEntitlements.isEqual(renewedEntitlements) else {
            return "the renewed profile changes the app's entitlement grants; a full re-sign is required"
        }

        if current.provisionsAllDevices {
            guard renewed.provisionsAllDevices else {
                return "the renewed profile no longer authorizes all devices"
            }
        } else {
            guard let deviceUDID,
                current.isEligible(forDeviceUDID: deviceUDID),
                renewed.isEligible(forDeviceUDID: deviceUDID)
            else {
                return "the renewed profile cannot be verified for the target device"
            }
        }

        return nil
    }
}
