//
//  RepositoryBrowseModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// The Discover and Search rows, built from every enabled source at once.
///
/// Four feed dialects are normalised into `RepositoryApp`, then grouped by
/// bundle identifier so one app is one row. The model never decides what is
/// safe to install: it shows the offer the merger preferred, how many sources
/// carry it, and whether that offer's archive can be verified — the download
/// path still refuses to cache a package whose hash does not match.
@MainActor
final class RepositoryBrowseModel: ObservableObject {
    /// One row of the catalog.
    struct Row: Identifiable, Equatable {
        let bundleIdentifier: String
        let name: String
        /// `Available from 3 sources`.
        let availability: String
        let version: String
        /// Whether the preferred offer declares a SHA-256 the download will be
        /// checked against.
        let isVerifiable: Bool
        let sourceNames: [String]
        let iconURL: URL?
        let screenshots: [URL]
        let permissionKeys: [String]

        var id: String { bundleIdentifier }

        /// The badge text: verified is a claim about the bytes, not about the feed.
        var hashBadge: String {
            isVerifiable ? "SHA-256 declared" : "No hash declared"
        }
    }

    /// What the last refresh produced.
    enum Status: Equatable {
        case idle
        case loading
        case loaded(appCount: Int)
        case failed(String)
    }

    @Published private(set) var rows: [Row] = []
    /// The merged entries the rows were built from, offers included.
    @Published private(set) var catalog: [MergedApp] = []
    @Published private(set) var status: Status = .idle
    /// Source urls that failed to load, with the reason the normaliser gave.
    @Published private(set) var sourceFailures: [String: String] = [:]
    @Published var searchText = ""

    private let normalizer = RepositoryFeedNormalizer()
    private let mergers = DuplicateAppMerger.self

    /// Rebuilds the catalog from already-fetched feed bodies.
    ///
    /// Fetching stays outside the model: the source client owns caching,
    /// conditional requests and credentials, and this type only needs the bytes.
    func rebuild(feeds: [(url: URL, name: String, data: Data?)]) {
        status = .loading
        var apps: [RepositoryApp] = []
        var failures: [String: String] = [:]
        for feed in feeds {
            guard let data = feed.data, !data.isEmpty else {
                failures[feed.name] = "The source returned no body."
                continue
            }
            do {
                let parsed = try normalizer.apps(
                    in: data, feedURL: feed.url, sourceName: feed.name)
                apps.append(contentsOf: parsed.apps)
            } catch {
                failures[feed.name] = Self.describe(error)
            }
        }
        sourceFailures = failures
        catalog = mergers.merge(apps)
        rows = catalog.map(Self.row(from:))
        status = .loaded(appCount: rows.count)
    }

    /// Rows for the current search text, filtered on name, bundle identifier and
    /// the source names that carry them.
    var visibleRows: [Row] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return rows }
        return rows.filter { row in
            row.name.lowercased().contains(query)
                || row.bundleIdentifier.lowercased().contains(query)
                || row.sourceNames.contains { $0.lowercased().contains(query) }
        }
    }

    /// Offers behind one row, best first, for the details sheet's source picker.
    func offers(for bundleIdentifier: String) -> [RepositoryApp] {
        catalog.first { $0.bundleIdentifier == bundleIdentifier }?.offers ?? []
    }

    /// The offer the user picked in the source picker, or the preferred one.
    func offer(for bundleIdentifier: String, from sourceURL: URL?) -> RepositoryApp? {
        guard let merged = catalog.first(where: { $0.bundleIdentifier == bundleIdentifier })
        else { return nil }
        guard let sourceURL else { return merged.preferred }
        return merged.offer(from: sourceURL) ?? merged.preferred
    }

    static func row(from merged: MergedApp) -> Row {
        Row(
            bundleIdentifier: merged.bundleIdentifier,
            name: merged.name,
            availability: merged.availabilityText,
            version: merged.preferred?.version ?? "—",
            isVerifiable: merged.preferred?.declaredSHA256.flatMap(VerifiedArchiveHash.init) != nil,
            sourceNames: merged.offers.map(\.sourceName),
            iconURL: merged.preferred?.iconURL,
            screenshots: merged.screenshotURLs,
            permissionKeys: merged.permissionKeys)
    }

    /// The refusal the download path would produce for an offer, or `nil` when
    /// the archive can be verified.
    ///
    /// Shown before the download starts so "no hash" is never mistaken for
    /// "verified by default".
    static func integrityNote(for offer: RepositoryApp) -> String? {
        guard let declared = offer.declaredSHA256 else {
            return "This source publishes no SHA-256. The download will be refused by the "
                + "integrity guard unless you allow unverified archives for this source."
        }
        guard VerifiedArchiveHash.isWellFormed(declared) else {
            return "\(offer.sourceName) publishes a SHA-256 that is not 64 hex digits; the "
                + "archive cannot be verified."
        }
        return nil
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? RepositoryFeedNormalizer.Failure {
            return failure.errorDescription ?? "\(failure)"
        }
        return error.localizedDescription
    }
}
