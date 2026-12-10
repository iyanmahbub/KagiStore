// Copyright (c) KagiStore. All rights reserved.

import Foundation

public struct RepositoryReleaseAsset: Sendable, Equatable, Identifiable {
    public let name: String
    public let downloadURL: URL
    public let fileSizeBytes: Int64

    public var id: String { downloadURL.absoluteString }
}

public struct RepositoryRelease: Sendable, Equatable, Identifiable {
    public let owner: String
    public let repository: String
    public let tagName: String
    public let title: String
    public let notes: String
    public let publishedAt: Date?
    public let htmlURL: URL?
    public let asset: RepositoryReleaseAsset

    public var id: String { "\(owner)/\(repository)@\(tagName)" }

    public init(
        owner: String,
        repository: String,
        tagName: String,
        title: String,
        notes: String,
        publishedAt: Date?,
        htmlURL: URL?,
        asset: RepositoryReleaseAsset
    ) {
        self.owner = owner
        self.repository = repository
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.publishedAt = publishedAt
        self.htmlURL = htmlURL
        self.asset = asset
    }
}

public enum ReleaseResolutionError: LocalizedError, Equatable {
    case invalidRepository
    case noIPAAsset
    case rateLimited
    case serverRejected
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidRepository: "Enter a valid owner/repository value."
        case .noIPAAsset: "The latest release does not include an IPA asset."
        case .rateLimited: "Release lookup is temporarily rate limited. Try again later."
        case .serverRejected: "The release service returned an unsuccessful response."
        case .invalidResponse: "The release response could not be read."
        }
    }
}

/// Resolves public release metadata and retains recent successes for offline fallback.
public actor RepositoryReleaseResolver {
    private struct ReleasePayload: Decodable, Sendable {
        struct Asset: Decodable, Sendable {
            let name: String
            let browserDownloadURL: URL
            let size: Int64

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let publishedAt: Date?
        let htmlURL: URL?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case publishedAt = "published_at"
            case htmlURL = "html_url"
            case assets
        }
    }

    private let session: URLSession
    private let fallbackLifetime: TimeInterval
    private var cache: [String: (release: RepositoryRelease, cachedAt: Date)] = [:]

    public init(session: URLSession = .shared, fallbackLifetime: TimeInterval = 7 * 24 * 60 * 60) {
        self.session = session
        self.fallbackLifetime = max(0, fallbackLifetime)
    }

    public func latestRelease(owner: String, repository: String) async throws -> RepositoryRelease {
        guard Self.validComponent(owner), Self.validComponent(repository),
              let endpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases/latest") else {
            throw ReleaseResolutionError.invalidRepository
        }
        let key = "\(owner.lowercased())/\(repository.lowercased())"
        do {
            var request = URLRequest(url: endpoint)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("KagiStore", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 12
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ReleaseResolutionError.invalidResponse
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                throw ReleaseResolutionError.rateLimited
            }
            guard (200..<300).contains(http.statusCode) else {
                throw ReleaseResolutionError.serverRejected
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let payload = try decoder.decode(ReleasePayload.self, from: data)
            guard let asset = payload.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }) else {
                throw ReleaseResolutionError.noIPAAsset
            }
            let release = RepositoryRelease(
                owner: owner,
                repository: repository,
                tagName: payload.tagName,
                title: payload.name?.isEmpty == false ? payload.name ?? payload.tagName : payload.tagName,
                notes: payload.body ?? "",
                publishedAt: payload.publishedAt,
                htmlURL: payload.htmlURL,
                asset: RepositoryReleaseAsset(
                    name: asset.name,
                    downloadURL: asset.browserDownloadURL,
                    fileSizeBytes: asset.size
                )
            )
            cache[key] = (release, .now)
            return release
        } catch {
            if let cached = cache[key], Date.now.timeIntervalSince(cached.cachedAt) <= fallbackLifetime {
                return cached.release
            }
            throw error
        }
    }

    private static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".."
            && value.utf8.allSatisfy {
                ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90)
                    || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 46 || $0 == 95
            }
    }
}
