//
//  ExpectedPackageIdentity.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A selected source package identity to check against inspected archive data.
/// Version comparison follows `VersionNumber` semantics (including prerelease
/// ordering, an optional `v` prefix, and build-metadata equivalence). This does
/// not authenticate the feed or its download URL.
public struct ExpectedPackageIdentity: Hashable, Sendable {
    public let bundleIdentifier: String
    public let version: String

    public init(bundleIdentifier: String, version: String) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
    }

    public func matches(bundleIdentifier actualBundleIdentifier: String, version actualVersion: String) -> Bool {
        guard actualBundleIdentifier == bundleIdentifier else { return false }
        let expectedVersion = VersionNumber(version)
        let inspectedVersion = VersionNumber(actualVersion)
        return expectedVersion.isValid && inspectedVersion.isValid
            && expectedVersion == inspectedVersion
    }
}
