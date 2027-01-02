//
//  UpdateDiscovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Source-backed releases newer than a package's known version. Discovery is
/// deliberately non-selecting: publishers and duplicate release records remain
/// visible so the caller can require an explicit choice when provenance differs.
public enum UpdateDiscovery {
    public struct Candidate: Sendable, Identifiable {
        public let version: AppVersion
        public let source: AppSource
        public let app: StoreApp
        public let link: AppDownloadLink?
        public let publication: SourceCatalog.Publication?
        public let recordDiscriminator: String
        public var id: String {
            "\(source.id.absoluteString)|\(app.bundleIdentifier)|\(version.versionString)|\(version.channel ?? "stable")|\(publication?.linkID ?? "no-device-link")|\(recordDiscriminator)"
        }
        public var channelLabel: String {
            let published = version.channel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let channel =
                published.flatMap { $0.isEmpty ? nil : $0 }
                ?? (version.parsedVersion.isPreRelease ? "prerelease" : "stable")
            return version.parsedVersion.isPreRelease && channel.caseInsensitiveCompare("stable") == .orderedSame
                ? "stable · prerelease" : channel
        }
        public var channelKey: String { channelLabel.lowercased() }
        public var recordLabel: String {
            let parts = recordDiscriminator.split(separator: ".")
            guard parts.count >= 3,
                let appIndex = Int(parts[1]), let releaseIndex = Int(parts[2])
            else { return "publisher metadata" }
            let linkLabel: String
            if parts.count >= 4, let linkIndex = Int(parts[3]) {
                linkLabel = " · link \(linkIndex + 1)"
            } else {
                linkLabel = ""
            }
            return "app record \(appIndex + 1) · release record \(releaseIndex + 1)\(linkLabel)"
        }
    }

    /// Keeps every publisher/link record for the highest available release on
    /// each track, while dropping older entries on that same track.
    public static func latestCandidatesByChannel(
        _ candidates: [Candidate]
    ) -> [Candidate] {
        Dictionary(grouping: candidates, by: \.channelKey)
            .values
            .flatMap { releases -> [Candidate] in
                guard let highest = releases.map(\.version.parsedVersion).max() else { return [] }
                return releases.filter { $0.version.parsedVersion == highest }
            }
            .sorted { lhs, rhs in
                if lhs.version.parsedVersion != rhs.version.parsedVersion {
                    return lhs.version.parsedVersion > rhs.version.parsedVersion
                }
                if lhs.channelLabel != rhs.channelLabel {
                    return lhs.channelLabel < rhs.channelLabel
                }
                return lhs.id < rhs.id
            }
    }

    /// Ranks a user's preferred publisher first without changing release precedence.
    /// The preference is a presentation hint only; callers still require an explicit
    /// publication choice before downloading or installing a package.
    public static func prioritizingPreferredSource(
        _ candidates: [Candidate], preferredSourceURL: URL?
    ) -> [Candidate] {
        guard let preferredSourceURL,
            let preferred = LibraryEntry.stableFeedIdentity(for: preferredSourceURL)
        else { return candidates }

        return candidates.sorted { lhs, rhs in
            if lhs.version.parsedVersion != rhs.version.parsedVersion {
                return lhs.version.parsedVersion > rhs.version.parsedVersion
            }
            if lhs.channelKey != rhs.channelKey {
                return lhs.channelKey < rhs.channelKey
            }
            let lhsPreferred = LibraryEntry.stableFeedIdentity(for: lhs.source.id) == preferred
            let rhsPreferred = LibraryEntry.stableFeedIdentity(for: rhs.source.id) == preferred
            if lhsPreferred != rhsPreferred { return lhsPreferred }
            return lhs.id < rhs.id
        }
    }

    public struct Result: Sendable {
        public let candidates: [Candidate]
        public let hasDuplicateBundleRecords: Bool
        public let invalidVersionCount: Int
        public let currentVersion: VersionNumber

        public var hasAmbiguity: Bool {
            hasDuplicateBundleRecords || candidates.count > 1
        }
    }

    /// Finds package releases by exact bundle identifier and semantic version.
    /// No installed state is inferred from Library membership. Stable and
    /// prerelease metadata are included by default; callers may restrict results
    /// to stable versions or one exact named channel.
    public static func candidates(
        bundleIdentifier: String,
        currentVersion: String,
        catalog: SourceCatalog,
        includePrereleases: Bool = true,
        channel: String? = nil
    ) -> Result {
        let current = VersionNumber(currentVersion)
        var candidates: [Candidate] = []
        var duplicateBundleRecords = false
        var invalidVersions = 0

        for (sourceIndex, source) in catalog.sources.enumerated() {
            let matchingApps = source.apps.enumerated().filter {
                $0.element.bundleIdentifier == bundleIdentifier
            }
            if matchingApps.count > 1 { duplicateBundleRecords = true }
            for (appIndex, app) in matchingApps {
                for (versionIndex, version) in app.versions.enumerated() {
                    guard version.parsedVersion.isValid else {
                        invalidVersions += 1
                        continue
                    }
                    guard current.isValid, version.parsedVersion > current else { continue }
                    let publishedChannel = version.channel?.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    let normalizedChannel =
                        publishedChannel.flatMap {
                            $0.isEmpty ? nil : $0.lowercased()
                        } ?? (version.parsedVersion.isPreRelease ? "prerelease" : "stable")
                    if let channel {
                        let requestedChannel = channel.lowercased()
                        guard normalizedChannel == requestedChannel,
                            requestedChannel != "stable" || !version.parsedVersion.isPreRelease
                        else { continue }
                    } else if !includePrereleases,
                        normalizedChannel != "stable" || version.parsedVersion.isPreRelease
                    {
                        continue
                    }
                    let packageLinks = version.links.enumerated().filter { pair in
                        let link = pair.element
                        return link.platform == .device
                            && link.url.scheme?.lowercased() == "https"
                            && link.url.host != nil
                            && link.url.user == nil
                            && link.url.password == nil
                    }
                    if packageLinks.isEmpty {
                        candidates.append(
                            Candidate(
                                version: version, source: source, app: app, link: nil,
                                publication: nil,
                                recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).metadata"))
                    } else {
                        candidates.append(
                            contentsOf: packageLinks.map { pair in
                                let (linkIndex, link) = pair
                                return Candidate(
                                    version: version, source: source, app: app, link: link,
                                    publication: .init(
                                        source: source, app: app, version: version, link: link,
                                        recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).\(linkIndex)"),
                                    recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).\(linkIndex)")
                            })
                    }
                }
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.version.parsedVersion != rhs.version.parsedVersion {
                return lhs.version.parsedVersion > rhs.version.parsedVersion
            }
            if lhs.version.channel != rhs.version.channel {
                return (lhs.version.channel ?? "") < (rhs.version.channel ?? "")
            }
            if lhs.source.id != rhs.source.id {
                return lhs.source.id.absoluteString < rhs.source.id.absoluteString
            }
            return lhs.id < rhs.id
        }
        return Result(
            candidates: candidates,
            hasDuplicateBundleRecords: duplicateBundleRecords,
            invalidVersionCount: invalidVersions,
            currentVersion: current)
    }
}
