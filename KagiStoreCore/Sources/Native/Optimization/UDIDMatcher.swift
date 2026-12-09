// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Compares a device UDID against a `.mobileprovision` profile's `ProvisionedDevices` and `Entitlements`.
public struct UDIDMatcher: Sendable {
    private struct DeviceEvaluation {
        let distributionKind: ProvisioningDistributionKind
        let provisionsAllDevices: Bool
        let provisionedDevices: [String]
        let matchedDeviceUDID: String?
        let isDeviceIncluded: Bool
    }

    public init() {}

    /// Evaluates `.mobileprovision` raw bytes against an optional device UDID.
    public func evaluate(mobileProvisionData: Data, deviceUDID: String?) throws -> UDIDMatchResult {
        let plist = try MobileProvisionParser.propertyList(from: mobileProvisionData)
        return evaluate(propertyList: plist, deviceUDID: deviceUDID)
    }

    /// Evaluates a decoded provisioning profile dictionary against an optional device UDID.
    public func evaluate(propertyList plist: [String: Any], deviceUDID: String?) -> UDIDMatchResult {
        let entitlements = (plist["Entitlements"] as? [String: Any]) ?? [:]
        let device = evaluateDevice(propertyList: plist, entitlements: entitlements, deviceUDID: deviceUDID)
        let teamIdentifiers = (plist["TeamIdentifier"] as? [String]) ?? []
        let teamIdentifier = teamIdentifiers.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
        let teamName = plist["TeamName"] as? String
        let appIDPattern = entitlements["application-identifier"] as? String
        let appGroups = (entitlements["com.apple.security.application-groups"] as? [String]) ?? []
        let entitlementKeys = entitlements.keys.sorted()
        let expirationDate = plist["ExpirationDate"] as? Date

        return UDIDMatchResult(
            distributionKind: device.distributionKind,
            provisionsAllDevices: device.provisionsAllDevices,
            provisionedDevices: device.provisionedDevices,
            matchedDeviceUDID: device.matchedDeviceUDID,
            isDeviceIncluded: device.isDeviceIncluded,
            teamIdentifier: teamIdentifier,
            teamName: teamName,
            applicationIdentifierPattern: appIDPattern,
            appGroups: appGroups,
            entitlementKeys: entitlementKeys,
            expirationDate: expirationDate
        )
    }

    private func evaluateDevice(
        propertyList plist: [String: Any],
        entitlements: [String: Any],
        deviceUDID: String?
    ) -> DeviceEvaluation {
        let provisionsAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false
        let provisionedDevices = (plist["ProvisionedDevices"] as? [String]) ?? []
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
        let matchedDeviceUDID = normalizedTarget.flatMap { target in
            provisionedDevices.first { Self.normalizeUDID($0) == target }
        }
        let isDeviceIncluded: Bool
        if provisionsAllDevices {
            isDeviceIncluded = true
        } else if normalizedTarget != nil {
            isDeviceIncluded = matchedDeviceUDID != nil
        } else {
            isDeviceIncluded = !provisionedDevices.isEmpty
        }

        return DeviceEvaluation(
            distributionKind: distributionKind,
            provisionsAllDevices: provisionsAllDevices,
            provisionedDevices: provisionedDevices,
            matchedDeviceUDID: matchedDeviceUDID,
            isDeviceIncluded: isDeviceIncluded
        )
    }

    /// Normalizes a device UDID by trimming whitespace and uppercasing its value.
    public static func normalizeUDID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.uppercased()
    }

    /// Accepts legacy 40-digit and modern 24-digit hyphenated hardware UDIDs.
    public static func isSupportedUDID(_ raw: String?) -> Bool {
        guard let normalized = normalizeUDID(raw) else { return false }
        let legacyFormat = normalized.range(of: "^[0-9A-F]{40}$", options: .regularExpression) != nil
        let modernFormat = normalized.range(of: "^[0-9A-F]{8}-[0-9A-F]{16}$", options: .regularExpression) != nil
        return legacyFormat || modernFormat
    }
}
