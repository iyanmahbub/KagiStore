// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Collapses repeated announcements across feeds while preserving the newest cached copy.
enum RepoNewsDeduplicator {
    static func unique(_ items: [StoredRepoNews]) -> [StoredRepoNews] {
        let ordered = items.sorted { left, right in
            if left.date != right.date { return (left.date ?? .distantPast) > (right.date ?? .distantPast) }
            return left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
        var seenURLs = Set<String>()
        var seenTitleDates = Set<String>()
        return ordered.filter { item in
            let normalizedTitle = item.title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            let day = item.date.map { String(Int($0.timeIntervalSince1970 / 86_400)) } ?? "undated"
            let titleDateKey = "\(normalizedTitle)|\(day)"
            let urlKey = item.url.flatMap(canonicalURL)
            guard !seenTitleDates.contains(titleDateKey) else { return false }
            if let urlKey, seenURLs.contains(urlKey) { return false }
            seenTitleDates.insert(titleDateKey)
            if let urlKey { seenURLs.insert(urlKey) }
            return true
        }
    }

    private static func canonicalURL(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        while components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url?.absoluteString
    }
}
