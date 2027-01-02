//
//  DeviceInstallVerification.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Independent evidence that an InstallationProxy operation produced the
/// requested app on the same authenticated device. A successful transport
/// receipt alone is not sufficient to claim installation success.
public enum DeviceInstallVerification {
    public enum VerificationError: Error, LocalizedError, Equatable, Sendable {
        case invalidBundleIdentifier
        case listingUnavailable(DeviceListingUnavailability)
        case incompleteListing
        case wrongDevice
        case applicationNotFound(String)
        case versionUnavailable
        case versionMismatch(expected: String, actual: String)
        case buildVersionUnavailable
        case buildVersionMismatch(expected: String, actual: String)

        public var errorDescription: String? {
            switch self {
            case .invalidBundleIdentifier:
                return "The package bundle identifier is invalid."
            case .listingUnavailable(let reason):
                return "The device app listing is unavailable: \(reason.title)."
            case .incompleteListing:
                return "The device returned an incomplete app listing."
            case .wrongDevice:
                return "The app listing belongs to a different device."
            case .applicationNotFound(let identifier):
                return "The device listing does not contain \(identifier)."
            case .versionUnavailable:
                return "The installed app version could not be read from the device."
            case .versionMismatch(let expected, let actual):
                return "The installed app version is \(actual), not the requested version \(expected)."
            case .buildVersionUnavailable:
                return "The installed app build number could not be read from the device."
            case .buildVersionMismatch(let expected, let actual):
                return "The installed app build is \(actual), not the requested build \(expected)."
            }
        }
    }

    /// Returns the exact installed record only when a complete listing
    /// belongs to the expected device and contains the requested app.
    /// Version comparison is exact when an expected version is supplied.
    public static func verify(
        listing: DeviceAppListing,
        deviceUDID: String,
        bundleIdentifier: String,
        expectedVersion: String? = nil,
        expectedBuildVersion: String? = nil
    ) throws -> DeviceAppRecord {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, identifier == bundleIdentifier,
            identifier.utf8.count <= 512, !identifier.contains("\0")
        else { throw VerificationError.invalidBundleIdentifier }

        guard case .listed(let page) = listing else {
            throw VerificationError.listingUnavailable(
                listing.unavailability ?? .deviceRejected)
        }
        guard page.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame else {
            throw VerificationError.wrongDevice
        }
        guard page.isComplete else { throw VerificationError.incompleteListing }
        guard
            let installed = page.apps.first(where: {
                $0.bundleIdentifier == identifier
            })
        else {
            throw VerificationError.applicationNotFound(identifier)
        }

        if let expectedVersion, !expectedVersion.isEmpty {
            guard !installed.versionString.isEmpty else {
                throw VerificationError.versionUnavailable
            }
            guard installed.versionString == expectedVersion else {
                throw VerificationError.versionMismatch(
                    expected: expectedVersion, actual: installed.versionString)
            }
        }
        if let expectedBuildVersion, !expectedBuildVersion.isEmpty {
            guard let actual = installed.buildVersion, !actual.isEmpty else {
                throw VerificationError.buildVersionUnavailable
            }
            guard actual == expectedBuildVersion else {
                throw VerificationError.buildVersionMismatch(
                    expected: expectedBuildVersion, actual: actual)
            }
        }
        return installed
    }
}
