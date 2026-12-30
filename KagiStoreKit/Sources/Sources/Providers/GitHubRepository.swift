//
//  GitHubRepository.swift
//  KagiStore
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

    /// Parses `owner/name`, a canonical GitHub repository URL, or the
    /// corresponding GitHub releases API URL. Arbitrary hosts and URL
    /// decorations are rejected rather than silently reinterpreted as GitHub.
    public init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 2_048 else {
            throw RepositoryError.invalidRepository
        }

        let pathParts: [String]
        if text.contains("://") {
            guard
                let components = URLComponents(string: text),
                components.scheme?.lowercased() == "https",
                let host = components.host?.lowercased(),
                host == "github.com" || host == "api.github.com",
                components.user == nil,
                components.password == nil,
                components.port == nil,
                components.query == nil,
                components.fragment == nil,
                !components.percentEncodedPath.contains("%")
            else {
                throw RepositoryError.invalidRepository
            }

            let parts = components.path.split(separator: "/").map(String.init)
            if host == "api.github.com" {
                guard parts.count == 3 || parts.count == 4,
                    parts[0] == "repos",
                    parts.count == 3 || parts[3] == "releases"
                else {
                    throw RepositoryError.invalidRepository
                }
                pathParts = Array(parts.dropFirst())
            } else {
                guard parts.count == 2 || parts.count == 3,
                    parts.count == 2 || parts[2] == "releases"
                else {
                    throw RepositoryError.invalidRepository
                }
                pathParts = parts
            }
        } else {
            // Also accept the unambiguous host-prefixed form copied from a
            // browser address bar without its scheme.
            let parts = text.split(separator: "/").map(String.init)
            if parts.first == "github.com" {
                pathParts = Array(parts.dropFirst())
                guard pathParts.count == 2 || (pathParts.count == 3 && pathParts[2] == "releases") else {
                    throw RepositoryError.invalidRepository
                }
            } else if parts.first == "api.github.com" {
                guard parts.count == 4,
                    parts[1] == "repos",
                    parts[3] == "releases"
                else {
                    throw RepositoryError.invalidRepository
                }
                pathParts = [parts[2], parts[3 - 0]]
                // The API shorthand is intentionally handled below using its
                // explicit owner/repository positions.
                pathParts.removeAll()
                pathParts.append(parts[2])
                pathParts.append(parts[3 - 0])
            } else {
                pathParts = parts
            }
        }

        guard pathParts.count == 2 else {
            throw RepositoryError.invalidRepository
        }
        let owner = pathParts[0]
        var repo = pathParts[1]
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
