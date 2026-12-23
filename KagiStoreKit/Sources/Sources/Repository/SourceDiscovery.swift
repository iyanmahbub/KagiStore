//
//  SourceDiscovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Canonical identity and conservative URL checks for source discovery.
/// URL paths and query ordering remain significant; fragments are removed
/// because they are never sent in HTTP requests.
public enum SourceURLIdentity {
    public enum ValidationError: LocalizedError, Equatable {
        case invalidURL
        case httpsRequired
        case credentialsNotAllowed
        case localOrLiteralAddressNotAllowed
        case credentialQueryNotAllowed

        public var errorDescription: String? {
            switch self {
            case .invalidURL:
                "Enter a complete source URL with a public host."
            case .httpsRequired:
                "Source discovery requires an HTTPS URL."
            case .credentialsNotAllowed:
                "Source URLs cannot contain embedded usernames or passwords."
            case .localOrLiteralAddressNotAllowed:
                "Local-network, single-label, and IP-literal hosts are not allowed for remote sources."
            case .credentialQueryNotAllowed:
                "Remove authentication parameters from the source URL and use a public feed URL."
            }
        }
    }

    /// Validates and normalizes an HTTP(S) endpoint. HTTP is accepted only
    /// for legacy management paths when `requireHTTPS` is false.
    public static func normalizedURL(_ input: URL, requireHTTPS: Bool = true) throws -> URL {
        guard input.isFileURL == false,
            let components = URLComponents(url: input, resolvingAgainstBaseURL: false),
            let rawScheme = components.scheme?.lowercased(),
            rawScheme == "https" || (!requireHTTPS && rawScheme == "http"),
            let rawHost = components.host?.lowercased(), !rawHost.isEmpty,
            rawHost.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }),
            input.absoluteString.utf8.count <= 2_048,
            !input.absoluteString.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else {
            if requireHTTPS, input.scheme?.lowercased() != "https" {
                throw ValidationError.httpsRequired
            }
            throw ValidationError.invalidURL
        }
        guard components.user == nil, components.password == nil else {
            throw ValidationError.credentialsNotAllowed
        }

        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !host.isEmpty,
            host.contains("."), host.utf8.count <= 253,
            !host.contains(":"),
            !Self.looksLikeAddressLiteral(host),
            labels.allSatisfy({ label in
                !label.isEmpty && label.utf8.count <= 63
                    && label.first != "-" && label.last != "-"
                    && label.unicodeScalars.allSatisfy {
                        CharacterSet.alphanumerics.contains($0) || $0.value == 45
                    }
            }),
            !host.hasSuffix(".localhost"), host != "localhost",
            !host.hasSuffix(".local"), !host.hasSuffix(".lan"),
            !host.hasSuffix(".internal"), !host.hasSuffix(".home.arpa")
        else {
            throw ValidationError.localOrLiteralAddressNotAllowed
        }
        let sensitiveQueryNames: Set<String> = [
            "access_token", "api_key", "apikey", "auth", "authorization", "key",
            "password", "secret", "token",
        ]
        if components.queryItems?.contains(where: {
            sensitiveQueryNames.contains($0.name.lowercased())
        }) == true {
            throw ValidationError.credentialQueryNotAllowed
        }

        var canonical = components
        canonical.scheme = rawScheme
        canonical.host = host
        if (rawScheme == "https" && canonical.port == 443)
            || (rawScheme == "http" && canonical.port == 80)
        {
            canonical.port = nil
        }
        canonical.fragment = nil
        guard let result = canonical.url else { throw ValidationError.invalidURL }
        return result
    }

    private static func looksLikeAddressLiteral(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty, !labels.contains(where: { $0.isEmpty }) else { return true }
        return labels.allSatisfy { label in
            let value = label.lowercased()
            if !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) { return true }
            guard value.hasPrefix("0x"), value.count > 2 else { return false }
            return UInt64(value.dropFirst(2), radix: 16) != nil
        }
    }

    /// Gives GitHub repository links and API references one source identity;
    /// normal feed paths otherwise retain their path and query semantics.
    public static func canonicalFeedURL(_ input: URL, requireHTTPS: Bool = true) throws -> URL {
        let url = try normalizedURL(input, requireHTTPS: requireHTTPS)
        guard let host = url.host?.lowercased(),
            host == "github.com" || host == "api.github.com"
        else { return url }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let pathParts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        let expectedPath: Bool
        if host == "github.com" {
            expectedPath = pathParts.count == 2
        } else {
            expectedPath = pathParts.count == 4
                && pathParts[0].lowercased() == "repos"
                && pathParts[3].lowercased() == "releases"
        }
        guard expectedPath, components?.query == nil,
            let repository = try? GitHubRepository(url.absoluteString)
        else {
            throw ValidationError.invalidURL
        }
        return repository.releasesAPIURL
    }

    public static func identity(for input: URL, requireHTTPS: Bool = true) throws -> String {
        let canonical = try canonicalFeedURL(input, requireHTTPS: requireHTTPS)
        if let repository = GitHubRepository.parse(sourceURL: canonical) {
            return "github:\(repository.slug.lowercased())"
        }
        return canonical.absoluteString
    }
}

/// Safe metadata from GitHub's public repository search API. The only URL
/// used for feed validation is derived locally from the validated owner/name.
public struct SourceDiscoveryCandidate: Identifiable, Hashable, Sendable {
    public let repository: GitHubRepository
    public let summary: String?
    public let topics: [String]
    public let language: String?
    public let stars: Int
    public let updatedAt: String?
    public let license: String?
    public let isArchived: Bool

    public var id: String { repository.slug.lowercased() }
    public var name: String { repository.name }
    public var provider: String { "GitHub" }
    public var repositoryURL: URL { repository.webURL }
    public var releasesURL: URL { repository.releasesAPIURL }

    public init(
        repository: GitHubRepository, summary: String? = nil,
        topics: [String] = [], language: String? = nil,
        stars: Int = 0, updatedAt: String? = nil,
        license: String? = nil, isArchived: Bool = false
    ) {
        self.repository = repository
        self.summary = Self.bounded(summary, limit: 500)
        self.topics = Array(topics.prefix(30)).map { String($0.prefix(80)) }
        self.language = Self.bounded(language, limit: 80)
        self.stars = max(0, stars)
        self.updatedAt = Self.bounded(updatedAt, limit: 40)
        self.license = Self.bounded(license, limit: 80)
        self.isArchived = isArchived
    }

    /// Local filtering covers fields not indexed by GitHub's current query.
    public func matches(_ rawQuery: String) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard !query.isEmpty else { return true }
        let haystack = ([repository.slug, repository.webURL.absoluteString, provider,
            summary ?? "", language ?? "", license ?? ""] + topics)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return haystack.contains(query)
    }

    private static func bounded(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let cleaned = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : String(result.prefix(limit))
    }
}

/// Errors from the live discovery catalog or feed compatibility check.
public enum SourceDiscoveryError: LocalizedError, Equatable {
    case invalidQuery
    case catalogUnavailable
    case malformedCatalog
    case unsupportedRepository
    case invalidFeedURL
    case incompatibleFeed
    case noInstallablePackages
    case validationInProgress
    case freshValidationRequired

    public var errorDescription: String? {
        switch self {
        case .invalidQuery:
            "Search text is too long or contains unsupported control characters."
        case .catalogUnavailable:
            "GitHub repository discovery is temporarily unavailable or rate limited."
        case .malformedCatalog:
            "GitHub returned repository data KagiStore could not safely read."
        case .unsupportedRepository:
            "This repository does not have a supported GitHub identity."
        case .invalidFeedURL:
            "The source feed URL is not a safe public HTTPS endpoint."
        case .incompatibleFeed:
            "The repository did not return a supported AltStore-compatible feed."
        case .noInstallablePackages:
            "The feed contains no app with a downloadable IPA or TIPA release."
        case .validationInProgress:
            "Another source is still being checked. Wait for it to finish and try again."
        case .freshValidationRequired:
            "A live source response is required; the cached copy was not accepted for validation."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .invalidQuery:
            "Shorten the search and remove control characters."
        case .catalogUnavailable:
            "Check your connection and try again later; no results were invented or cached as current."
        case .malformedCatalog:
            "Retry later or paste a source URL you can verify independently."
        case .unsupportedRepository:
            "Choose a public GitHub owner/repository URL."
        case .invalidFeedURL:
            "Use a public HTTPS feed without embedded credentials or local-network addresses."
        case .incompatibleFeed:
            "Choose a repository that publishes an AltStore-compatible JSON feed or GitHub releases."
        case .noInstallablePackages:
            "Wait for an IPA/TIPA release or add a compatible source feed instead."
        case .validationInProgress:
            "Wait for the current source check to finish."
        case .freshValidationRequired:
            "Reconnect to the network and validate the feed again."
        }
    }
}
