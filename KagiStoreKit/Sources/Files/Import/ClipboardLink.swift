//
//  ClipboardLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a piece of clipboard text is, from the store's point of view.
///
/// The clipboard can hold three useful things, and each one leads somewhere
/// different: a package to download and sign, a repository to add as a feed, or
/// one of the app's own deep links. Classification is pure — it reads a string
/// the caller already has, never the pasteboard — so it is safe to run on a
/// value that was typed into a field as well as one that was pasted.
public enum ClipboardLink: Equatable, Sendable {
    /// `https://…/Something.ipa` or `….tipa`, with signed query parameters kept.
    case package(URL)
    /// A source feed: a `github.com/owner/name` repository, its API form, or a
    /// published `…/app-repo.json` feed.
    case repository(URL)
    /// A `kagistore://` deep link the app can route.
    case deepLink(URL)

    /// The URL the caller should act on.
    public var url: URL {
        switch self {
        case .package(let url), .repository(let url), .deepLink(let url):
            return url
        }
    }

    /// A stable key for repeat suppression, ignoring transient query and fragment.
    public var deduplicationKey: String {
        switch self {
        case .package(let url):
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            return "package:" + (components?.string ?? url.absoluteString)
        case .repository(let url):
            return "repository:" + url.absoluteString.lowercased()
        case .deepLink(let url):
            return "deeplink:" + url.absoluteString.lowercased()
        }
    }

    /// Classifies clipboard text. `nil` means "not something we can act on",
    /// which is the common case and must never produce a prompt.
    public static func classify(_ rawValue: String) -> ClipboardLink? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < 2_048 else { return nil }

        if trimmed.lowercased().hasPrefix("kagistore://") {
            guard let url = URL(string: trimmed) else { return nil }
            return .deepLink(url)
        }

        if let match = ClipboardIPAURLMatcher.match(trimmed) {
            return .package(match.url)
        }

        guard let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "https",
            let host = url.host?.lowercased()
        else {
            return nil
        }

        // A published feed: the store's own `app-repo.json` shape, or any JSON
        // document under a GitHub host, which is where sources live.
        let path = url.path.lowercased()
        if path.hasSuffix(".json") {
            let isFeedHost =
                host == "github.com" || host.hasSuffix(".github.io")
                || host == "raw.githubusercontent.com"
            if isFeedHost, path.contains("repo") || path.contains("source") || path.contains("feed") {
                return .repository(url)
            }
            return nil
        }

        // A repository page: exactly owner/name under github.com.
        if host == "github.com" || host == "www.github.com" {
            let parts = url.path.split(separator: "/").filter { !$0.isEmpty }
            if parts.count == 2, (try? GitHubRepository(url.absoluteString)) != nil {
                return .repository(url)
            }
        }

        return nil
    }
}
