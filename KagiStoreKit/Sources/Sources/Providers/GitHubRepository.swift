//
//  GitHubRepository.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A GitHub repository referenced by owner and name, recognized from a
/// pasted link or an `owner/name` shorthand.
///
/// Maintainers who publish IPAs as release assets rather than through a
/// feed point KagiStore at their repository; this type validates the
/// reference and derives the releases endpoint the fetcher calls.
public struct GitHubRepository: Equatable, Hashable, Sendable {
    public enum RepositoryError: LocalizedError, Equatable {
        case invalidRepository

        public var errorDescription: String? {
            switch self {
            case .invalidRepository:
                return "Enter a GitHub repository like owner/name, or paste its link."
            }
        }
    }

    public let owner: String
    public let name: String

    public var slug: String { "\(owner)/\(name)" }
    public var webURL: URL { URL(string: "https://github.com/\(slug)")! }
    /// The JSON release list the fetcher reads for this repository.
    public var releasesAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(slug)/releases")!
    }

    /// Parses `owner/name`, a `https://github.com/owner/name` link, or
    /// the matching API endpoint.
    public init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String
        if text.contains("://") {
            guard let url = URL(string: text) else {
                throw RepositoryError.invalidRepository
            }
            normalized = url.path
        } else {
            normalized = "/" + text
        }

        let parts = normalized.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { throw RepositoryError.invalidRepository }

        // The API form is /repos/owner/name/releases — drop the prefix
        // and any trailing segments.
        var components = parts
        if components.first == "api.github.com" || components.first == "github.com" {
            components.removeFirst()
        }
        if components.first == "repos" { components.removeFirst() }
        guard components.count >= 2 else { throw RepositoryError.invalidRepository }
        let owner = components[0]
        var repo = components[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }

        let allowed = CharacterSet(
            charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard !owner.isEmpty, !repo.isEmpty, owner != ".", owner != "..",
            repo != ".", repo != "..",
            owner.unicodeScalars.allSatisfy(allowed.contains),
            repo.unicodeScalars.allSatisfy(allowed.contains)
        else {
            throw RepositoryError.invalidRepository
        }
        self.owner = owner
        self.name = repo
    }

    /// Recognizes a repository reference inside a source address — a
    /// plain `github.com` page link or the releases API endpoint.
    public static func parse(sourceURL: URL) -> GitHubRepository? {
        guard let host = sourceURL.host?.lowercased(),
            host == "github.com" || host == "api.github.com"
        else { return nil }
        return try? GitHubRepository(sourceURL.absoluteString)
    }

    /// The bundle identifier a repository-backed source uses until the
    /// installed package reveals its real one.
    public var placeholderBundleIdentifier: String {
        let sanitizedName = name.lowercased()
        let sanitizedOwner = owner.lowercased()
        return "github.\(sanitizedOwner).\(sanitizedName)"
    }
}
