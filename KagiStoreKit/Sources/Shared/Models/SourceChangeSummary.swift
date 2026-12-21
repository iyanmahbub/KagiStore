//
//  SourceChangeSummary.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What changed in one source between the previous accepted manifest
/// and the newest one — the per-source version delta the Sources list
/// surfaces.
///
/// A refresh that has no previous manifest has no delta to report:
/// the first check establishes the baseline and returns `nil` rather
/// than claiming every app is new.
public struct SourceChangeSummary: Codable, Hashable, Sendable {
    /// Bundle identifiers that appeared since the baseline.
    public let addedApps: Int
    /// Bundle identifiers that disappeared since the baseline.
    public let removedApps: Int
    /// Apps whose newest version string changed since the baseline.
    public let updatedApps: Int

    public init(addedApps: Int, removedApps: Int, updatedApps: Int) {
        self.addedApps = addedApps
        self.removedApps = removedApps
        self.updatedApps = updatedApps
    }

    /// True when the catalog content is byte-for-byte identical at
    /// the level this summary tracks (ids and newest versions).
    public var isNoChange: Bool {
        addedApps == 0 && removedApps == 0 && updatedApps == 0
    }

    /// Compares the previous accepted manifest with the current one.
    /// Returns `nil` when there is no previous baseline — a first
    /// check must not claim a delta it cannot prove.
    ///
    /// Apps are keyed by bundle identifier; a feed that repeats an
    /// identifier keeps its last row, matching how the catalog
    /// resolves lookups.
    public static func diff(
        from previous: AppSource?,
        to current: AppSource
    ) -> SourceChangeSummary? {
        guard let previous else { return nil }
        let before = Self.newestVersions(previous)
        let after = Self.newestVersions(current)
        var added = 0
        var removed = 0
        var updated = 0
        for (bundleIdentifier, version) in after {
            guard let old = before[bundleIdentifier] else {
                added += 1
                continue
            }
            if old != version {
                updated += 1
            }
        }
        for bundleIdentifier in before.keys where after[bundleIdentifier] == nil {
            removed += 1
        }
        return SourceChangeSummary(
            addedApps: added,
            removedApps: removed,
            updatedApps: updated)
    }

    private static func newestVersions(_ source: AppSource) -> [String: String] {
        var map: [String: String] = [:]
        for app in source.apps {
            map[app.bundleIdentifier] = app.latestVersion?.versionString ?? ""
        }
        return map
    }
}
