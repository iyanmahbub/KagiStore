// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Signing
import Storage

/// Compares installed library versions against cached repository feeds while honoring
/// per-app update policy (skip a version, hold the app entirely).
public struct AppUpdateTracker: Sendable {
    /// Persisted per-app update policy.
    public struct Policy: Codable, Equatable, Sendable {
        /// Version the user chose to skip; nil means no skip.
        public var skippedVersion: String?
        public var isHeld: Bool
        public var updatedAt: Date

        public init(skippedVersion: String? = nil, isHeld: Bool = false, updatedAt: Date = .now) {
            self.skippedVersion = skippedVersion
            self.isHeld = isHeld
            self.updatedAt = updatedAt
        }

        public static let none = Policy()
    }

    /// One installed app paired with the newest feed listing and its decision.
    public struct Entry: Identifiable, Sendable, Equatable {
        public var id: UUID { installed.id }
        public let installed: StoredLibraryApp
        public let available: AppPackage?
        public let sourceName: String?
        public let policy: Policy
        public let decision: Decision
        /// When the matching feed row was last refreshed, for staleness hints.
        public let latestRelease: Date?
    }

    /// Why an update is or is not offered.
    public enum Decision: String, Sendable, Equatable {
        case upToDate
        case updateAvailable
        case skipped
        case held
    }

    /// Roll-up shown by the Updates screen and the app icon badge.
    public struct Summary: Sendable, Equatable {
        public var entries: [Entry]

        public var actionable: [Entry] { entries.filter { $0.decision == .updateAvailable } }
        public var held: [Entry] { entries.filter { $0.decision == .held } }
        public var skipped: [Entry] { entries.filter { $0.decision == .skipped } }
        public var badgeCount: Int { actionable.count }

        /// Newest notes for the "What's New" section, newest first.
        public func releaseNotes(limit: Int = 6) -> [AppUpdateTracker.Entry] {
            Array(actionable.prefix(max(0, limit)))
        }

        public init(entries: [Entry] = []) {
            self.entries = entries
        }
    }

    private let defaults: UserDefaults
    private let policyPrefix = "app-update-policy."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Builds the full update roll-up from persisted library apps and cached feed rows.
    public func summary(
        installed: [StoredLibraryApp],
        catalog: [StoredDiscoverApp],
        sources: [StoredRepoSource]
    ) -> Summary {
        let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        let entries = installed.map { app -> Entry in
            let baseBundleID = Self.baseBundleIdentifier(for: app)
            let candidates = catalog.filter { $0.bundleIdentifier == baseBundleID }
            let newest = candidates.max { lhs, rhs in
                PreSignValidator.compareVersions(lhs.version, isLessThan: rhs.version)
            }
            let policy = self.policy(for: app.id)
            let availablePackage = newest.map {
                AppPackage(id: $0.id,
                           name: $0.name,
                           bundleIdentifier: $0.bundleIdentifier,
                           version: $0.version,
                           downloadURL: $0.downloadURL,
                           sourceID: $0.sourceID)
            }
            let decision = self.decision(installedVersion: app.version, available: availablePackage, policy: policy)
            return Entry(
                installed: app,
                available: availablePackage,
                sourceName: availablePackage?.sourceID.flatMap { sourceNames[$0] },
                policy: policy,
                decision: decision,
                latestRelease: newest?.updatedAt
            )
        }
        return Summary(entries: entries.sorted { lhs, rhs in
            if lhs.decision == rhs.decision {
                return lhs.installed.name.localizedStandardCompare(rhs.installed.name) == .orderedAscending
            }
            return lhs.decision == .updateAvailable
        })
    }

    /// Reads the stored policy for one library app.
    public func policy(for appID: UUID) -> Policy {
        guard let data = defaults.data(forKey: policyPrefix + appID.uuidString),
              let decoded = try? JSONDecoder().decode(Policy.self, from: data) else {
            return .none
        }
        return decoded
    }

    /// Skips a specific version while keeping the app eligible for later releases.
    public func skipVersion(_ version: String, for appID: UUID) {
        var current = policy(for: appID)
        current.skippedVersion = version
        current.updatedAt = .now
        save(current, for: appID)
    }

    /// Holds all updates for an app until the hold is released.
    public func setHeld(_ held: Bool, for appID: UUID) {
        var current = policy(for: appID)
        current.isHeld = held
        current.updatedAt = .now
        save(current, for: appID)
    }

    /// Clears skip and hold flags after an update is installed.
    public func clearPolicy(for appID: UUID) {
        defaults.removeObject(forKey: policyPrefix + appID.uuidString)
    }

    /// Applies "Update All" to every actionable entry, returning the download URLs to enqueue.
    public func updatesToEnqueue(from summary: Summary) -> [AppPackage] {
        summary.actionable.compactMap { entry in
            guard let available = entry.available, available.downloadURL != nil else { return nil }
            return available
        }
    }

    /// Decision table shared with unit tests.
    public func decision(installedVersion: String, available: AppPackage?, policy: Policy) -> Decision {
        guard let available else { return .upToDate }
        let isNewer = PreSignValidator.compareVersions(installedVersion, isLessThan: available.version)
        guard isNewer else { return .upToDate }
        if policy.isHeld { return .held }
        if policy.skippedVersion == available.version { return .skipped }
        return .updateAvailable
    }

    /// Clone suffixes (`com.example.app.clone.work`) still match their origin feed entry.
    public static func baseBundleIdentifier(for app: StoredLibraryApp) -> String {
        app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
    }

    private func save(_ policy: Policy, for appID: UUID) {
        guard let data = try? JSONEncoder().encode(policy) else { return }
        defaults.set(data, forKey: policyPrefix + appID.uuidString)
    }
}
