// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage

private enum AppUpdatePolicyCodingKeys: String, CodingKey {
    case skippedVersion, isHeld, isIgnored, pinnedSourceIDs, includesBetaVersions, updatedAt

    static let codingType: Self.Type = Self.self
}

/// Compares installed library versions against cached repository feeds while honoring
/// per-app update policy (skip a version, hold the app entirely).
public struct AppUpdateTracker {
    /// Persisted per-app update policy.
    public struct Policy: Codable, Equatable, Sendable {
        /// Version the user chose to skip; nil means no skip.
        public var skippedVersion: String?
        public var isHeld: Bool
        public var isIgnored: Bool
        public var pinnedSourceIDs: Set<UUID>
        public var includesBetaVersions: Bool
        public var updatedAt: Date

        public init(
            skippedVersion: String? = nil,
            isHeld: Bool = false,
            isIgnored: Bool = false,
            pinnedSourceIDs: Set<UUID> = [],
            includesBetaVersions: Bool = true,
            updatedAt: Date = .now
        ) {
            self.skippedVersion = skippedVersion
            self.isHeld = isHeld
            self.isIgnored = isIgnored
            self.pinnedSourceIDs = pinnedSourceIDs
            self.includesBetaVersions = includesBetaVersions
            self.updatedAt = updatedAt
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: AppUpdatePolicyCodingKeys.codingType)
            skippedVersion = try values.decodeIfPresent(String.self, forKey: .skippedVersion)
            isHeld = try values.decodeIfPresent(Bool.self, forKey: .isHeld) ?? false
            isIgnored = try values.decodeIfPresent(Bool.self, forKey: .isIgnored) ?? false
            pinnedSourceIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .pinnedSourceIDs) ?? []
            includesBetaVersions = try values.decodeIfPresent(Bool.self, forKey: .includesBetaVersions) ?? true
            updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        }

        public static let none = Policy()
    }

    /// One installed app paired with the newest feed listing and its decision.
    public struct Entry: Identifiable, Equatable {
        public var id: UUID { installed.id }
        public let installed: StoredLibraryApp
        public let available: AppPackage?
        public let sourceName: String?
        public let policy: Policy
        public let decision: Decision
        /// Other matching repositories, useful when a preferred source is pinned.
        public let alternativeSources: [String]
        /// When the matching feed row was last refreshed, for staleness hints.
        public let latestRelease: Date?
    }

    /// Why an update is or is not offered.
    public enum Decision: String, Sendable, Equatable {
        case upToDate
        case updateAvailable
        case skipped
        case held
        case ignored
    }

    /// Roll-up shown by the Updates screen and the app icon badge.
    public struct Summary: Equatable {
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
            let baseBundleID = Self.baseBundleIdentifier(for: app).lowercased()
            let policy = self.policy(for: app.id)
            let candidates = catalog.filter { item in
                item.bundleIdentifier.lowercased() == baseBundleID
                    && (policy.includesBetaVersions || !Self.isPrereleaseVersion(item.version))
            }
            let rankedCandidates = policy.pinnedSourceIDs.isEmpty
                ? candidates
                : candidates.filter { policy.pinnedSourceIDs.contains($0.sourceID) }
            let newest = rankedCandidates.max { lhs, rhs in
                if PreSignValidator.compareVersions(lhs.version, isLessThan: rhs.version) { return true }
                if PreSignValidator.compareVersions(rhs.version, isLessThan: lhs.version) { return false }
                return Self.buildNumberIsLess(lhs.buildNumber, rhs.buildNumber)
            }
            let candidateSourceNames = Array(Set(candidates.compactMap { sourceNames[$0.sourceID] }))
                .sorted()
            let remotePackage = newest.map {
                AppPackage(id: $0.id,
                           name: $0.name,
                           bundleIdentifier: $0.bundleIdentifier,
                           version: $0.version,
                           buildNumber: $0.buildNumber,
                           updateIdentifier: $0.updateIdentifier,
                           downloadURL: $0.downloadURL,
                           iconURL: $0.iconURL,
                           sourceID: $0.sourceID,
                           subtitle: $0.subtitle,
                           developerName: $0.developerName,
                           appDescription: $0.appDescription,
                           releaseNotes: $0.releaseNotes,
                           releaseDate: $0.releaseDate,
                           minimumOSVersion: $0.minimumOSVersion,
                           fileSizeBytes: $0.fileSizeBytes,
                           sha256: $0.sha256,
                           patreonURL: $0.patreonURL,
                           requiresPatreon: $0.requiresPatreon,
                           isTweaked: $0.isTweaked,
                           isFreeAccountCompatible: $0.isFreeAccountCompatible)
            }
            let localPendingPackage: AppPackage? = {
                guard app.hasPendingUpdate,
                      let archiveURL = app.pendingUpdateArchiveURL,
                      let version = app.pendingUpdateVersion else { return nil }
                return AppPackage(
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    version: version,
                    buildNumber: app.pendingUpdateBuildNumber,
                    updateIdentifier: app.pendingUpdateIdentifier,
                    downloadURL: archiveURL,
                    sourceID: app.sourceID
                )
            }()
            let availablePackage = localPendingPackage ?? remotePackage
            let decision = localPendingPackage == nil
                ? self.decision(
                    installedVersion: app.version,
                    installedBuildNumber: app.buildNumber,
                    installedUpdateIdentifier: app.githubInstalledBuildIdentifier,
                    available: availablePackage,
                    policy: policy
                )
                : (policy.isHeld ? Decision.held : Decision.updateAvailable)
            return Entry(
                installed: app,
                available: availablePackage,
                sourceName: localPendingPackage == nil
                    ? availablePackage?.sourceID.flatMap { sourceNames[$0] }
                    : "Imported IPA",
                policy: policy,
                decision: policy.isIgnored && decision == .updateAvailable ? .ignored : decision,
                alternativeSources: candidateSourceNames,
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

    /// Selects whether prerelease releases are eligible when comparing a source catalog.
    public func setBetaTrackEnabled(_ enabled: Bool, for appID: UUID) {
        var current = policy(for: appID)
        current.includesBetaVersions = enabled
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

    /// Marks an app ignored in the update center without removing its installed record.
    public func setIgnored(_ ignored: Bool, for appID: UUID) {
        var current = policy(for: appID)
        current.isIgnored = ignored
        current.updatedAt = .now
        save(current, for: appID)
    }

    /// Pins updates to a set of repositories. An empty set restores automatic selection.
    public func setPinnedSources(_ sourceIDs: Set<UUID>, for appID: UUID) {
        var current = policy(for: appID)
        current.pinnedSourceIDs = sourceIDs
        current.updatedAt = .now
        save(current, for: appID)
    }

    /// Clears skip, hold, ignore, and source preferences for an app.
    public func clearPolicy(for appID: UUID) {
        defaults.removeObject(forKey: policyPrefix + appID.uuidString)
    }

    /// Applies "Update All" to every actionable entry, returning the download URLs to enqueue.
    public func updatesToEnqueue(from summary: Summary) -> [AppPackage] {
        summary.actionable.compactMap { entry in
            guard let available = entry.available,
                  let url = available.downloadURL,
                  !url.isFileURL else { return nil }
            return available
        }
    }

    /// Decision table shared with unit tests.
    public func decision(
        installedVersion: String,
        installedBuildNumber: String? = nil,
        installedUpdateIdentifier: String? = nil,
        available: AppPackage?,
        policy: Policy
    ) -> Decision {
        guard let available else { return .upToDate }
        let versionIsNewer = PreSignValidator.compareVersions(installedVersion, isLessThan: available.version)
        let versionsMatch = !versionIsNewer
            && !PreSignValidator.compareVersions(available.version, isLessThan: installedVersion)
        let buildIsNewer: Bool
        if versionsMatch, let candidateIdentifier = available.updateIdentifier {
            buildIsNewer = GitHubBuildBaseline.isCandidateNewer(
                installedVersion: installedVersion,
                installedIdentifier: installedUpdateIdentifier,
                candidateVersion: available.version,
                candidateIdentifier: candidateIdentifier
            )
        } else {
            buildIsNewer = versionsMatch && Self.buildNumberIsLess(installedBuildNumber, available.buildNumber)
        }
        guard versionIsNewer || buildIsNewer else { return .upToDate }
        if policy.isHeld { return .held }
        if policy.skippedVersion == available.updateIdentity { return .skipped }
        return .updateAvailable
    }

    private static func buildNumberIsLess(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = lhs?.trimmingCharacters(in: .whitespacesAndNewlines), !lhs.isEmpty,
              let rhs = rhs?.trimmingCharacters(in: .whitespacesAndNewlines), !rhs.isEmpty else {
            return false
        }
        if let left = Int(lhs), let right = Int(rhs) { return left < right }
        return PreSignValidator.compareVersions(lhs, isLessThan: rhs)
    }

    /// Clone suffixes (`com.example.app.clone.work`) still match their origin feed entry.
    public static func baseBundleIdentifier(for app: StoredLibraryApp) -> String {
        app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
    }

    private static func isPrereleaseVersion(_ version: String) -> Bool {
        let normalized = version.lowercased()
        return ["beta", "alpha", "rc", "nightly", "dev"].contains { marker in
            normalized.contains(marker)
        }
    }

    private func save(_ policy: Policy, for appID: UUID) {
        guard let data = try? JSONEncoder().encode(policy) else { return }
        defaults.set(data, forKey: policyPrefix + appID.uuidString)
    }
}
