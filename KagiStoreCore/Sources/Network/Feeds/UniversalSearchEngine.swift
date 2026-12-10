// Copyright (c) KagiStore. All rights reserved.

import Foundation

public enum UniversalSearchDomain: String, Sendable, Hashable {
    case catalog
    case library
    case tweak
    case news
}

public enum UniversalSearchScope: String, Sendable, Hashable {
    case all
    case catalog
    case library
    case tweaks
    case news
}

public enum UniversalSearchSort: String, CaseIterable, Sendable, Hashable {
    case relevance
    case recentlyUpdated
    case smallestSize
    case highestVersion

    public var title: String {
        switch self {
        case .relevance: "Relevance"
        case .recentlyUpdated: "Recently Updated"
        case .smallestSize: "Smallest Size"
        case .highestVersion: "Highest Version"
        }
    }
}

public struct UniversalSearchFilters: Sendable, Hashable {
    public var sourceID: UUID?
    public var pinnedSourcesOnly: Bool
    public var freeAccountReady: Bool
    public var officialStockOnly: Bool
    public var tweakedOnly: Bool
    public var stockOnly: Bool
    public var under100MB: Bool
    public var compatibleWithIOS17: Bool
    public var scope: UniversalSearchScope
    public var sort: UniversalSearchSort

    public init(
        sourceID: UUID? = nil,
        pinnedSourcesOnly: Bool = false,
        freeAccountReady: Bool = false,
        officialStockOnly: Bool = false,
        tweakedOnly: Bool = false,
        stockOnly: Bool = false,
        under100MB: Bool = false,
        compatibleWithIOS17: Bool = false,
        scope: UniversalSearchScope = .all,
        sort: UniversalSearchSort = .relevance
    ) {
        self.sourceID = sourceID
        self.pinnedSourcesOnly = pinnedSourcesOnly
        self.freeAccountReady = freeAccountReady
        self.officialStockOnly = officialStockOnly
        self.tweakedOnly = tweakedOnly
        self.stockOnly = stockOnly
        self.under100MB = under100MB
        self.compatibleWithIOS17 = compatibleWithIOS17
        self.scope = scope
        self.sort = sort
    }
}

/// Immutable search input projected from persistence models on their owning actor.
public struct UniversalSearchDocument: Identifiable, Hashable, Sendable {
    public let id: String
    public let domain: UniversalSearchDomain
    public let title: String
    public let bundleIdentifier: String?
    public let developerName: String?
    public let subtitle: String?
    public let details: String?
    public let version: String?
    public let updatedAt: Date?
    public let fileSizeBytes: Int64?
    public let minimumOSVersion: String?
    public let isFreeAccountCompatible: Bool?
    public let isOfficialSource: Bool
    public let isPinnedSource: Bool
    public let isTweaked: Bool?
    public let sourceID: UUID?
    public let sourceName: String?
    public let downloadURL: URL?
    public let iconURL: URL?
    public let appStoreID: String?
    public let appStoreURL: URL?
    public let category: String?

    public init(
        id: String,
        domain: UniversalSearchDomain,
        title: String,
        bundleIdentifier: String? = nil,
        developerName: String? = nil,
        subtitle: String? = nil,
        details: String? = nil,
        version: String? = nil,
        updatedAt: Date? = nil,
        fileSizeBytes: Int64? = nil,
        minimumOSVersion: String? = nil,
        isFreeAccountCompatible: Bool? = nil,
        isOfficialSource: Bool = false,
        isPinnedSource: Bool = false,
        isTweaked: Bool? = nil,
        sourceID: UUID? = nil,
        sourceName: String? = nil,
        downloadURL: URL? = nil,
        iconURL: URL? = nil,
        appStoreID: String? = nil,
        appStoreURL: URL? = nil,
        category: String? = nil
    ) {
        self.id = id
        self.domain = domain
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.subtitle = subtitle
        self.details = details
        self.version = version
        self.updatedAt = updatedAt
        self.fileSizeBytes = fileSizeBytes
        self.minimumOSVersion = minimumOSVersion
        self.isFreeAccountCompatible = isFreeAccountCompatible
        self.isOfficialSource = isOfficialSource
        self.isPinnedSource = isPinnedSource
        self.isTweaked = isTweaked
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.appStoreID = appStoreID
        self.appStoreURL = appStoreURL
        self.category = category
    }

    public var isCompatibleWithIOS17: Bool {
        guard let minimumOSVersion else { return true }
        guard let required = SemanticVersion(minimumOSVersion),
              let baseline = SemanticVersion("17.0") else { return false }
        return required <= baseline
    }

    fileprivate var searchFields: [String] {
        [title, bundleIdentifier, developerName, subtitle, details, version, category]
            .compactMap { $0 }
    }
}

public struct UniversalSearchResult: Identifiable, Sendable {
    public let id: String
    public let domain: UniversalSearchDomain
    public let representative: UniversalSearchDocument
    public let sources: [UniversalSearchDocument]
    public let isInLibrary: Bool
    public let score: Int

    public init(
        id: String,
        domain: UniversalSearchDomain,
        representative: UniversalSearchDocument,
        sources: [UniversalSearchDocument],
        isInLibrary: Bool,
        score: Int
    ) {
        self.id = id
        self.domain = domain
        self.representative = representative
        self.sources = sources
        self.isInLibrary = isInLibrary
        self.score = score
    }
}

/// Actor-isolated, value-only offline index for repository catalogs and local search domains.
public actor UniversalSearchEngine {
    private var documents: [UniversalSearchDocument] = []
    private var pinnedSourceIDs: Set<UUID> = []

    public init() {}

    public func replaceIndex(
        with documents: [UniversalSearchDocument],
        pinnedSourceIDs: Set<UUID> = []
    ) {
        self.documents = documents
        self.pinnedSourceIDs = pinnedSourceIDs
    }

    public func search(
        _ query: String,
        filters: UniversalSearchFilters = UniversalSearchFilters()
    ) -> [UniversalSearchResult] {
        let normalizedQuery = Self.normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }
        let libraryIDs = Set(documents.lazy
            .filter { $0.domain == .library }
            .compactMap { Self.normalizedBundleID($0.bundleIdentifier) })
        let candidates = documents.filter { document in
            matchesScope(document, scope: filters.scope)
                && matchesFilters(document, filters: filters)
        }
        var results = catalogResults(from: candidates, query: normalizedQuery, libraryIDs: libraryIDs)
        let catalogBundleIDs = Set(results.map { Self.normalizedBundleID($0.representative.bundleIdentifier) }
            .compactMap { $0 })
        results += candidates.compactMap { document in
            guard document.domain != .catalog else { return nil }
            if document.domain == .library,
               filters.scope != .library,
               let bundleID = Self.normalizedBundleID(document.bundleIdentifier),
               catalogBundleIDs.contains(bundleID) {
                return nil
            }
            guard let score = Self.score(document.searchFields, query: normalizedQuery) else { return nil }
            return UniversalSearchResult(
                id: document.id,
                domain: document.domain,
                representative: document,
                sources: [document],
                isInLibrary: document.domain == .library,
                score: score
            )
        }
        return results.sorted { lhs, rhs in
            compare(lhs, rhs, sort: filters.sort)
        }
    }

    private func catalogResults(
        from candidates: [UniversalSearchDocument],
        query: String,
        libraryIDs: Set<String>
    ) -> [UniversalSearchResult] {
        let catalog = candidates.filter { $0.domain == .catalog }
        return Dictionary(grouping: catalog) { Self.normalizedBundleID($0.bundleIdentifier) ?? $0.id }
            .compactMap { bundleID, matches in
                let scores = matches.compactMap { document -> (UniversalSearchDocument, Int)? in
                    Self.score(document.searchFields, query: query).map { (document, $0) }
                }
                guard !scores.isEmpty else { return nil }
                let ordered = matches.sorted(by: preferredRelease)
                guard let representative = ordered.first,
                      let score = scores.map(\.1).max() else { return nil }
                let sources = uniqueSources(ordered)
                return UniversalSearchResult(
                    id: "catalog-\(bundleID)",
                    domain: .catalog,
                    representative: representative,
                    sources: sources,
                    isInLibrary: libraryIDs.contains(bundleID),
                    score: score
                )
            }
    }

    private func uniqueSources(_ values: [UniversalSearchDocument]) -> [UniversalSearchDocument] {
        var seen = Set<String>()
        return values.filter { value in
            return seen.insert(value.id).inserted
        }
    }

    private func preferredRelease(_ lhs: UniversalSearchDocument, _ rhs: UniversalSearchDocument) -> Bool {
        if lhs.isOfficialSource != rhs.isOfficialSource { return lhs.isOfficialSource }
        if lhs.isPinnedSource != rhs.isPinnedSource { return lhs.isPinnedSource }
        if let left = lhs.version.flatMap(SemanticVersion.init),
           let right = rhs.version.flatMap(SemanticVersion.init) {
            if left < right { return false }
            if right < left { return true }
        }
        if lhs.updatedAt != rhs.updatedAt { return (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast) }
        return (lhs.sourceName ?? "").localizedStandardCompare(rhs.sourceName ?? "") == .orderedAscending
    }

    private func matchesScope(_ document: UniversalSearchDocument, scope: UniversalSearchScope) -> Bool {
        switch scope {
        case .all: true
        case .catalog: document.domain == .catalog
        case .library: document.domain == .library
        case .tweaks: document.domain == .tweak
        case .news: document.domain == .news
        }
    }

    private func matchesFilters(
        _ document: UniversalSearchDocument,
        filters: UniversalSearchFilters
    ) -> Bool {
        if let sourceID = filters.sourceID, document.sourceID != sourceID { return false }
        if filters.pinnedSourcesOnly,
           let sourceID = document.sourceID,
           !pinnedSourceIDs.contains(sourceID) { return false }
        if filters.freeAccountReady && document.isFreeAccountCompatible != true { return false }
        if filters.officialStockOnly && (!document.isOfficialSource || document.isTweaked == true) { return false }
        if filters.tweakedOnly && document.isTweaked != true { return false }
        if filters.stockOnly && document.isTweaked != false { return false }
        if filters.under100MB,
           let size = document.fileSizeBytes,
           size >= 100 * 1_024 * 1_024 { return false }
        if filters.under100MB && document.fileSizeBytes == nil { return false }
        if filters.compatibleWithIOS17 && !document.isCompatibleWithIOS17 { return false }
        return true
    }

    private func compare(
        _ lhs: UniversalSearchResult,
        _ rhs: UniversalSearchResult,
        sort: UniversalSearchSort
    ) -> Bool {
        switch sort {
        case .relevance:
            if lhs.score != rhs.score { return lhs.score > rhs.score }
        case .recentlyUpdated:
            let leftDate = lhs.representative.updatedAt ?? .distantPast
            let rightDate = rhs.representative.updatedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
        case .smallestSize:
            let leftSize = lhs.representative.fileSizeBytes ?? .max
            let rightSize = rhs.representative.fileSizeBytes ?? .max
            if leftSize != rightSize { return leftSize < rightSize }
        case .highestVersion:
            if let left = lhs.representative.version.flatMap(SemanticVersion.init),
               let right = rhs.representative.version.flatMap(SemanticVersion.init) {
                if left < right { return false }
                if right < left { return true }
            }
        }
        return lhs.representative.title.localizedStandardCompare(rhs.representative.title) == .orderedAscending
    }

    private static func normalizedBundleID(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func score(_ fields: [String], query: String) -> Int? {
        let queryWords = query.split(separator: " ").map(String.init)
        guard !queryWords.isEmpty else { return nil }
        let normalizedFields = fields.map(normalize)
        var total = 0
        for word in queryWords {
            let best = normalizedFields.compactMap { fieldScore(field: $0, query: word) }.max()
            guard let best else { return nil }
            total += best
        }
        return total / queryWords.count
    }

    private static func fieldScore(field: String, query: String) -> Int? {
        guard !field.isEmpty else { return nil }
        if field == query { return 120 }
        if field.hasPrefix(query) { return 100 }
        let tokens = field.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if tokens.contains(where: { $0.hasPrefix(query) }) { return 88 }
        if field.localizedCaseInsensitiveContains(query) { return 72 }
        guard query.count >= 3 else { return nil }
        let distance = tokens.map { editDistance(query, $0, limit: 2) }.min() ?? 3
        return switch distance {
        case 0: 68
        case 1: 48
        case 2: 28
        default: nil
        }
    }

    private static func editDistance(_ left: String, _ right: String, limit: Int) -> Int {
        let lhs = Array(left)
        let rhs = Array(right)
        guard abs(lhs.count - rhs.count) <= limit else { return limit + 1 }
        var previous = Array(0...rhs.count)
        for (row, lhsCharacter) in lhs.enumerated() {
            var current = Array(repeating: 0, count: rhs.count + 1)
            current[0] = row + 1
            var rowMinimum = current[0]
            for column in rhs.indices {
                let substitution = previous[column] + (lhsCharacter == rhs[column] ? 0 : 1)
                let insertion = current[column] + 1
                let deletion = previous[column + 1] + 1
                current[column + 1] = min(min(insertion, deletion), substitution)
                rowMinimum = min(rowMinimum, current[column + 1])
            }
            if rowMinimum > limit { return limit + 1 }
            previous = current
        }
        return previous[rhs.count]
    }
}
