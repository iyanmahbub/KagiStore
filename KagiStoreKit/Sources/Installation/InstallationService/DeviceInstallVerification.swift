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
    public enum VerificationError: Error, Equatable, Sendable {
        case invalidBundleIdentifier
        case listingUnavailable(DeviceListingUnavailability)
        case incompleteListing
        case wrongDevice
        case applicationNotFound(String)
        case versionUnavailable
        case versionMismatch(expected: String, actual: String)
    }

    /// Returns the exact installed record only when a complete, fresh-enough
    /// listing belongs to the expected device and contains the requested app.
    /// Version comparison is exact when an expected version is supplied.
    public static func verify(
        listing: DeviceAppListing,
        deviceUDID: String,
        bundleIdentifier: String,
        expectedVersion: String? = nil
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
        guard let installed = page.apps.first(where: {
            $0.bundleIdentifier == identifier
        }) else {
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
        return installed
    }
}
