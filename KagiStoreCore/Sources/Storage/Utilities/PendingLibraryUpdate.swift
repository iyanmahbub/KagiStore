// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A downloaded IPA waiting for an explicit update/install action on its matching library app.
public struct PendingLibraryUpdate: Codable, Equatable, Sendable {
    public let archiveURL: URL
    public let bundleIdentifier: String
    public let version: String
    public let buildNumber: String?
    public let buildIdentifier: String?

    public init(
        archiveURL: URL,
        bundleIdentifier: String,
        version: String,
        buildNumber: String? = nil,
        buildIdentifier: String? = nil
    ) {
        self.archiveURL = archiveURL
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildNumber = buildNumber
        self.buildIdentifier = buildIdentifier
    }

    public func matches(installedBundleIdentifier: String) -> Bool {
        bundleIdentifier.caseInsensitiveCompare(installedBundleIdentifier) == .orderedSame
    }
}

/// Pure state machine for queueing, installing, and removing a local update candidate.
public struct LibraryUpdateQueueState: Codable, Equatable, Sendable {
    public private(set) var installedVersion: String
    public private(set) var installedBuildNumber: String?
    public private(set) var installedBuildIdentifier: String?
    public private(set) var pendingUpdate: PendingLibraryUpdate?

    public init(
        installedVersion: String,
        installedBuildNumber: String? = nil,
        installedBuildIdentifier: String? = nil,
        pendingUpdate: PendingLibraryUpdate? = nil
    ) {
        self.installedVersion = installedVersion
        self.installedBuildNumber = installedBuildNumber
        self.installedBuildIdentifier = installedBuildIdentifier
        self.pendingUpdate = pendingUpdate
    }

    @discardableResult
    public mutating func queue(_ update: PendingLibraryUpdate, installedBundleIdentifier: String) -> Bool {
        guard update.matches(installedBundleIdentifier: installedBundleIdentifier) else { return false }
        pendingUpdate = update
        return true
    }

    /// Commits the upstream identity only after the installer reports success.
    @discardableResult
    public mutating func markInstalled() -> PendingLibraryUpdate? {
        guard let pendingUpdate else { return nil }
        installedVersion = pendingUpdate.version
        installedBuildNumber = pendingUpdate.buildNumber
        installedBuildIdentifier = pendingUpdate.buildIdentifier
        self.pendingUpdate = nil
        return pendingUpdate
    }

    public mutating func removePendingUpdate() {
        pendingUpdate = nil
    }
}
