// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

/// Compares a device UDID against a `.mobileprovision` profile's `ProvisionedDevices` and `Entitlements`.
public struct UDIDMatcher: Sendable {
    public init() {}

    /// Evaluates `.mobileprovision` raw bytes against an optional device UDID.
    public func evaluate(mobileProvisionData: Data, deviceUDID: String?) throws -> UDIDMatchResult {
        let plist = try MobileProvisionParser.propertyList(from: mobileProvisionData)
        return evaluate(propertyList: plist, deviceUDID: deviceUDID)
    }

    /// Evaluates a decoded provisioning profile dictionary against an optional device UDID.
    public func evaluate(propertyList plist: [String: Any], deviceUDID: String?) -> UDIDMatchResult {
        let provisionsAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false
        let provisionedDevices = (plist["ProvisionedDevices"] as? [String]) ?? []
        let entitlements = (plist["Entitlements"] as? [String: Any]) ?? [:]
        let getTaskAllow = (entitlements["get-task-allow"] as? Bool) ?? false
        let betaReportsActive = (entitlements["beta-reports-active"] as? Bool) ?? false

        let distributionKind: ProvisioningDistributionKind
        if provisionsAllDevices {
            distributionKind = .enterprise
        } else if !provisionedDevices.isEmpty {
            distributionKind = getTaskAllow ? .development : .adHoc
        } else if betaReportsActive {
            distributionKind = .appStore
        } else {
            distributionKind = .adHoc
        }

        let normalizedTarget = Self.normalizeUDID(deviceUDID)
        var matchedDeviceUDID: String?
        if let normalizedTarget, !normalizedTarget.isEmpty {
            matchedDeviceUDID = provisionedDevices.first { candidate in
                Self.normalizeUDID(candidate) == normalizedTarget
            }
        }

        let isIncluded: Bool
        if provisionsAllDevices {
            isIncluded = true
        } else if let normalizedTarget, !normalizedTarget.isEmpty {
            isIncluded = matchedDeviceUDID != nil
        } else {
            isIncluded = !provisionedDevices.isEmpty
        }

        let teamIdentifiers = (plist["TeamIdentifier"] as? [String]) ?? []
        let teamIdentifier = teamIdentifiers.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
        let teamName = plist["TeamName"] as? String
        let appIDPattern = entitlements["application-identifier"] as? String
        let appGroups = (entitlements["com.apple.security.application-groups"] as? [String]) ?? []
        let entitlementKeys = entitlements.keys.sorted()
        let expirationDate = plist["ExpirationDate"] as? Date

        return UDIDMatchResult(
            distributionKind: distributionKind,
            provisionsAllDevices: provisionsAllDevices,
            provisionedDevices: provisionedDevices,
            matchedDeviceUDID: matchedDeviceUDID,
            isDeviceIncluded: isIncluded,
            teamIdentifier: teamIdentifier,
            teamName: teamName,
            applicationIdentifierPattern: appIDPattern,
            appGroups: appGroups,
            entitlementKeys: entitlementKeys,
            expirationDate: expirationDate
        )
    }

    /// Normalizes a device UDID by trimming whitespace and uppercasing ASCII hex/hyphen characters.
    public static func normalizeUDID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.uppercased()
    }
}
