// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Current Developer Portal App ID usage for a Free Apple ID team.
public struct AppleIDAccountUsage: Sendable, Equatable {
    public let registeredAppIDCount: Int
    public let maximumWeeklyAppIDs: Int
    public let appIDs: [AppleIDAppIDRecord]
    public let availableWeeklyAppIDs: Int

    public init(
        registeredAppIDCount: Int,
        maximumWeeklyAppIDs: Int = AppleIDSigningService.maximumWeeklyAppIDs,
        appIDs: [AppleIDAppIDRecord] = [],
        availableWeeklyAppIDs: Int? = nil
    ) {
        self.registeredAppIDCount = registeredAppIDCount
        self.maximumWeeklyAppIDs = maximumWeeklyAppIDs
        self.appIDs = appIDs
        self.availableWeeklyAppIDs = max(0, min(maximumWeeklyAppIDs, availableWeeklyAppIDs ?? (maximumWeeklyAppIDs - registeredAppIDCount)))
    }
}

extension AppleIDSigningService {
    /// Revokes one development certificate for an already authenticated team.
    /// The caller must obtain explicit user confirmation before invoking this destructive operation.
    public func revokeDevelopmentCertificate(
        serialNumber: String,
        credentials: AppleIDDeveloperCredentials,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30
    ) async throws -> AnisetteProvisioningRecord {
        let normalizedSerial = serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedSerial.isEmpty else {
            throw KagiError.invalidInput("Apple did not provide a certificate serial number to revoke.")
        }
        let (anisette, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord,
            requestTimeout: requestTimeout
        )
        _ = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/revokeDevelopmentCert.action",
            body: ["serialNumber": normalizedSerial, "teamId": credentials.summary.teamIdentifier],
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        return updatedRecord
    }

    /// Reads current App ID usage using this account's stored Apple session.
    public func refreshAccountUsage(
        credentials: AppleIDDeveloperCredentials,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30
    ) async throws -> (usage: AppleIDAccountUsage, anisetteRecord: AnisetteProvisioningRecord) {
        let (anisette, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord,
            requestTimeout: requestTimeout
        )
        let response = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": credentials.summary.teamIdentifier],
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        let appIDs = AppleIDAppIDInventory.parsePortalRecords(response["appIds"] as? [[String: Any]] ?? [])
        let remaining = AppleIDAppIDUsageLedger.status(
            teamIdentifier: credentials.summary.teamIdentifier
        ).remaining
        return (
            AppleIDAccountUsage(
                registeredAppIDCount: appIDs.count,
                appIDs: appIDs,
                availableWeeklyAppIDs: remaining
            ),
            updatedRecord
        )
    }

    /// Downloads a new profile for an App ID that already exists; never creates an App ID.
    /// This is the portal half of fast on-device profile renewal and therefore does not
    /// consume the Free Apple ID's weekly App ID quota.
    public func downloadExistingDevelopmentProfile(
        bundleIdentifier: String,
        deviceUDID: String,
        credentials: AppleIDDeveloperCredentials,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30
    ) async throws -> (profileData: Data, anisetteRecord: AnisetteProvisioningRecord) {
        let teamID = credentials.summary.teamIdentifier
        let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID) ?? ""
        guard !normalizedUDID.isEmpty else {
            throw KagiError.invalidInput("Profile renewal needs the device UDID from a trusted pairing record.")
        }
        let (anisette, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord,
            requestTimeout: requestTimeout
        )
        try await ensureDeviceRegistered(
            teamID: teamID,
            deviceUDID: normalizedUDID,
            deviceName: "KagiStore",
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        let listResponse = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": teamID],
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        let appIDs = (listResponse["appIds"] as? [[String: Any]]) ?? []
        guard let appID = appIDs.first(where: { ($0["identifier"] as? String) == bundleIdentifier }),
              let appIDIdentifier = appID["appIdId"] as? String,
              !appIDIdentifier.isEmpty else {
            throw KagiError.unavailable(
                "Fast renewal is unavailable because Apple no longer lists App ID \(bundleIdentifier). "
                    + "A full re-sign may be required."
            )
        }
        let profileResponse = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/downloadTeamProvisioningProfile.action",
            body: ["teamId": teamID, "appIdId": appIDIdentifier],
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        guard let profile = profileResponse["provisioningProfile"] as? [String: Any],
              let profileData = profile["encodedProfile"] as? Data,
              !profileData.isEmpty else {
            throw KagiError.unavailable("Apple did not return a replacement provisioning profile.")
        }
        return (profileData, updatedRecord)
    }
}
