//
//  SourceReadiness.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// How much of a source's catalogue can actually be verified before it is used.
///
/// A feed is a claim, not a guarantee: nothing forces a publisher to ship a
/// SHA-256 with a package, and the queue rightly refuses what it cannot check.
/// The consequence used to surface only when someone tapped Get and a row
/// failed. Counting the digests the feed does carry lets the source list say
/// what will work, per publisher, before anything is downloaded.
///
/// The count is over links, not apps: one app with two architectures on the
/// same release is two packages to verify, and a feed that ships a digest for
/// only one of them is not a feed that can verify everything.
public struct SourceReadiness: Equatable, Sendable {
    /// What the counts mean for this source.
    public enum Verdict: String, Equatable, Sendable {
        /// The source lists no packages at all.
        case empty
        /// Packages exist, none can be verified.
        case unverifiable
        /// Some packages can be verified; the rest cannot.
        case partial
        /// Every listed package carries a usable digest.
        case verifiable
    }

    public let sourceURL: URL
    public let sourceName: String
    /// Apps as the feed lists them, before cross-source merging.
    public let appCount: Int
    /// Downloadable artifacts across every version of every app.
    public let packageCount: Int
    /// Packages whose advertised digest is a usable SHA-256.
    public let digestCount: Int

    public init(
        sourceURL: URL, sourceName: String, appCount: Int, packageCount: Int, digestCount: Int
    ) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.appCount = appCount
        self.packageCount = packageCount
        self.digestCount = min(max(0, digestCount), max(0, packageCount))
    }

    /// Packages the queue will refuse because there is nothing to check them against.
    public var unverifiedCount: Int { packageCount - digestCount }

    public var verdict: Verdict {
        guard packageCount > 0 else { return .empty }
        if digestCount == 0 { return .unverifiable }
        return digestCount == packageCount ? .verifiable : .partial
    }

    /// Whether every package this source lists can be verified before use.
    public var canVerifyEveryPackage: Bool { verdict == .verifiable }

    /// One line for a source row, in the same units the queue uses.
    public var summary: String {
        switch verdict {
        case .empty:
            return "No packages listed"
        case .unverifiable:
            return "No package publishes a SHA-256"
        case .partial:
            return "\(digestCount) of \(packageCount) packages publish a SHA-256"
        case .verifiable:
            return "Every package publishes a SHA-256"
        }
    }

    /// What the user should expect, or `nil` when there is nothing to warn about.
    public var warning: String? {
        switch verdict {
        case .empty, .verifiable:
            return nil
        case .unverifiable:
            return "Nothing from this source can be downloaded, because no package "
                + "carries a digest to verify it against."
        case .partial:
            return "\(unverifiedCount) package\(unverifiedCount == 1 ? "" : "s") in this "
                + "source have no SHA-256 and will not be downloaded."
        }
    }

    /// Counts one source's packages.
    public static func evaluate(_ source: AppSource) -> SourceReadiness {
        var packages = 0
        var digests = 0
        for app in source.apps {
            for version in app.versions {
                for link in version.links {
                    packages += 1
                    if let checksum = link.checksum,
                        DownloadIntegrityPolicy.isSHA256(
                            checksum.trimmingCharacters(in: .whitespacesAndNewlines))
                    {
                        digests += 1
                    }
                }
            }
        }
        return SourceReadiness(
            sourceURL: source.id, sourceName: source.name, appCount: source.apps.count,
            packageCount: packages, digestCount: digests)
    }

    /// Counts every source, keyed by feed URL.
    public static func evaluateAll(_ sources: [AppSource]) -> [URL: SourceReadiness] {
        var result: [URL: SourceReadiness] = [:]
        for source in sources {
            result[source.id] = evaluate(source)
        }
        return result
    }
}

extension SourceCatalog.Entry {
    /// Short row label for a version that cannot be verified before download,
    /// or `nil` when it can. The wording names the missing evidence rather than
    /// calling the app broken: the feed may still carry an older release that
    /// does publish a digest.
    public var verificationBadge: String? {
        newestVersionPublishesDigest ? nil : "No SHA-256"
    }

    /// Whether the newest version this entry offers can be verified at all.
    ///
    /// An app may still be installable from an older, digest-bearing release,
    /// so this answers about the newest version rather than the app.
    public var newestVersionPublishesDigest: Bool {
        guard let links = newestVersion?.links, !links.isEmpty else { return false }
        return links.contains { link in
            guard let checksum = link.checksum else { return false }
            return DownloadIntegrityPolicy.isSHA256(
                checksum.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
