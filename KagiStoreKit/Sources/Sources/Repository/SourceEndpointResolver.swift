//
//  SourceEndpointResolver.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Turns the URL a person actually types into the URLs worth trying.
///
/// A source is a JSON document, but nobody remembers that: they paste
/// `https://repository.apptesters.org`, which is a website. The app used to
/// refuse it and tell them to find the feed themselves. The resolver offers the
/// document at the address given, then the well-known paths repositories use,
/// and — when a page is fetched — the `<link rel="alternate">` a site publishes
/// for exactly this purpose.
public enum SourceEndpointResolver {
    /// The feed names repositories publish under their domain root, in the order
    /// worth trying: the two used by AltStore-family repos first, then the
    /// generic names.
    public static let wellKnownPaths: [String] = [
        "repo.json",
        "apps.json",
        "index.json",
        "altstore.json",
        "esign.json",
        "feed.json",
    ]

    /// The URLs to try for `url`, most specific first.
    ///
    /// A URL that already names a document is returned alone — probing
    /// `https://example.com/feed.json/repo.json` helps nobody — while a site root
    /// yields the root itself (some servers answer JSON there) followed by every
    /// well-known path.
    public static func candidates(for url: URL) -> [URL] {
        guard isSiteRoot(url) else { return [url] }
        var candidates: [URL] = [url]
        let base = url.absoluteString.hasSuffix("/") ? url.absoluteString : url.absoluteString + "/"
        for path in wellKnownPaths {
            guard let candidate = URL(string: base + path) else { continue }
            if !candidates.contains(candidate) { candidates.append(candidate) }
        }
        return candidates
    }

    /// Whether `url` names a site or directory rather than a document.
    ///
    /// The test is the last path component: `…/feed.json` is a document,
    /// `…/repository.apptesters.org` and `…/repo/` are not. A query string means
    /// the user is asking for something specific, so it is left alone.
    public static func isSiteRoot(_ url: URL) -> Bool {
        guard url.query == nil, url.fragment == nil else { return false }
        let last = url.lastPathComponent
        guard !last.isEmpty else { return true }
        return !last.contains(".")
    }

    /// The feed a page advertises, from
    /// `<link rel="alternate" type="application/json" href="…">`.
    ///
    /// Scanned by hand rather than with a regular expression: the attribute
    /// order varies between sites, the tag may span lines, and a feed link is
    /// worth finding without pulling an HTML parser into a signing app.
    public static func alternateFeedURL(inHTML html: String, baseURL: URL) -> URL? {
        let lowered = html.lowercased()
        var searchStart = lowered.startIndex
        while let tagStart = lowered.range(of: "<link", range: searchStart..<lowered.endIndex) {
            guard
                let tagEnd = lowered.range(
                    of: ">", range: tagStart.upperBound..<lowered.endIndex)
            else { return nil }
            let tag = lowered[tagStart.lowerBound..<tagEnd.lowerBound]
            let isAlternate =
                tag.contains("rel=\"alternate\"") || tag.contains("rel='alternate'")
                || tag.contains("rel=alternate")
            let isJSON = tag.contains("application/json") || tag.contains("application/feed+json")
            if isAlternate, isJSON, let href = attribute("href", in: tag) {
                let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL
                // Only the same host: a page should not be able to point the
                // source list at a host the user never chose.
                if let resolved, resolved.host?.lowercased() == baseURL.host?.lowercased() {
                    return resolved
                }
            }
            searchStart = tagEnd.upperBound
        }
        return nil
    }

    /// The value of `name` in a lower-cased tag, quoted with either quote style.
    private static func attribute(_ name: String, in tag: Substring) -> String? {
        guard let keyRange = tag.range(of: name + "=") else { return nil }
        let rest = tag[keyRange.upperBound...]
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        let value = rest.dropFirst()
        guard let end = value.firstIndex(of: quote) else { return nil }
        let text = String(value[value.startIndex..<end])
        return text.isEmpty ? nil : text
    }
}
