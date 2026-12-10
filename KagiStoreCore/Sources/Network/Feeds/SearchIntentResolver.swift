// Copyright (c) KagiStore. All rights reserved.

import Foundation

public enum SearchIntent: Sendable, Equatable {
    case package(URL, fileExtension: String)
    case repositoryFeed(URL)
    case appStore(URL, appID: String?, slug: String?)
    case release(owner: String, repository: String)
    case text(String)
}

/// Classifies pasted inputs without performing network or persistence side effects.
public struct SearchIntentResolver: Sendable {
    public init() {}

    public func resolve(_ input: String) -> SearchIntent {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .text("") }
        if let release = releaseCoordinates(in: value) { return release }
        guard let url = URL(string: value),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else {
            return .text(value)
        }
        let fileExtension = url.pathExtension.lowercased()
        if ["ipa", "deb", "dylib", "framework"].contains(fileExtension),
           ["http", "https"].contains(scheme),
           components.host?.isEmpty == false {
            return .package(url, fileExtension: fileExtension)
        }
        if isAppStoreHost(components.host), scheme == "https" {
            return .appStore(url, appID: appStoreID(in: components), slug: appStoreSlug(in: components))
        }
        if scheme == "https",
           components.host?.lowercased() == "github.com",
           let release = releaseCoordinates(in: value) {
            return release
        }
        if !["http", "https", "file"].contains(scheme),
           let feedURL = sourceURL(in: components) {
            return .repositoryFeed(feedURL)
        }
        if ["http", "https"].contains(scheme),
           components.host?.isEmpty == false,
           fileExtension == "json" {
            return .repositoryFeed(url)
        }
        return .text(value)
    }

    public func appStoreID(in url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return appStoreID(in: components)
    }

    public func canonicalAppStoreURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.scheme = "https"
        components.host = components.host?.lowercased()
        components.queryItems = components.queryItems?
            .filter { $0.name.lowercased() == "id" }
            .sorted { $0.name < $1.name }
        components.fragment = nil
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = path.isEmpty ? "/" : "/\(path)"
        return components.string?.lowercased() ?? url.absoluteString.lowercased()
    }

    private func releaseCoordinates(in value: String) -> SearchIntent? {
        let candidate: String
        if let url = URL(string: value),
           url.host?.lowercased() == "github.com",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            candidate = components.path
        } else {
            candidate = value
        }
        let pieces = candidate.split(separator: "/").map(String.init)
        let isRepositoryURL = URL(string: value)?.host?.lowercased() == "github.com"
        guard pieces.count >= 2, (pieces.count == 2 || isRepositoryURL),
              Self.isCoordinate(pieces[0]), Self.isCoordinate(pieces[1]),
              !["releases", "issues", "pulls", "actions", "settings"].contains(pieces[0].lowercased()),
              !["releases", "issues", "pulls", "actions", "settings"].contains(pieces[1].lowercased()) else {
            return nil
        }
        return .release(owner: pieces[0], repository: pieces[1].hasSuffix(".git")
            ? String(pieces[1].dropLast(4)) : pieces[1])
    }

    private func sourceURL(in components: URLComponents) -> URL? {
        if let queryURL = components.queryItems?.first(where: { $0.name.lowercased() == "url" })?.value,
           let url = URL(string: queryURL),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           url.host?.isEmpty == false {
            return url
        }
        guard components.host?.isEmpty == false,
              components.path.lowercased().hasSuffix(".json"),
              let host = components.host else { return nil }
        var target = URLComponents()
        target.scheme = "https"
        target.host = host
        target.path = components.path
        target.queryItems = components.queryItems
        return target.url
    }

    private func appStoreID(in components: URLComponents) -> String? {
        if let queryID = components.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value,
           Self.isNumericID(queryID) {
            return queryID
        }
        return components.path.split(separator: "/")
            .first(where: { $0.lowercased().hasPrefix("id") })
            .map(String.init)
            .map { String($0.dropFirst(2)) }
            .flatMap { Self.isNumericID($0) ? $0 : nil }
    }

    private func appStoreSlug(in components: URLComponents) -> String? {
        let pieces = components.path.split(separator: "/").map(String.init)
        if let appIndex = pieces.firstIndex(where: { $0.lowercased() == "app" }),
           pieces.indices.contains(appIndex + 1) {
            return pieces[appIndex + 1]
        }
        return pieces.first(where: { !$0.lowercased().hasPrefix("id") && !$0.isEmpty })
    }

    private func isAppStoreHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
    }

    private static func isNumericID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isCoordinate(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90)
                || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 46 || $0 == 95
        }
    }
}
