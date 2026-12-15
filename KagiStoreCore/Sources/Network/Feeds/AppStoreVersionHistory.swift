// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Two-letter App Store country code. The value is normalized for URL construction.
public struct AppStoreStorefront: Sendable, Hashable, Codable {
    public let countryCode: String

    public init(countryCode: String) throws {
        let normalized = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.utf8.count == 2, normalized.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw AppStoreLookupError.invalidStorefront
        }
        self.countryCode = normalized
    }

    public static let unitedStates = AppStoreStorefront(validatedCountryCode: "US")

    private init(validatedCountryCode: String) {
        countryCode = validatedCountryCode
    }
}

public enum AppStoreLookupQuery: Sendable, Equatable {
    case name(String)
    case bundleIdentifier(String)
    case storeLink(URL)
}

public enum AppStoreLookupError: LocalizedError, Equatable, Sendable {
    case invalidStorefront
    case emptyQuery
    case invalidStoreLink
    case invalidAppID
    case invalidVersionID
    case invalidHistoryEndpoint
    case invalidResponse
    case versionNotFound(String)
    case unusableDownloadURL

    public var errorDescription: String? {
        switch self {
        case .invalidStorefront: "Enter a valid two-letter App Store country code."
        case .emptyQuery: "Enter an app name, bundle identifier, or App Store link."
        case .invalidStoreLink: "Use a valid apps.apple.com or itunes.apple.com listing link."
        case .invalidAppID: "The App Store application ID must be numeric."
        case .invalidVersionID: "Enter the exact external Version ID for the historical build."
        case .invalidHistoryEndpoint: "The version-history service must use HTTPS."
        case .invalidResponse: "The App Store service returned an unsupported response."
        case .versionNotFound(let id): "The selected external Version ID \(id) was not returned by the history service."
        case .unusableDownloadURL: "The historical version does not include a safe HTTPS IPA URL."
        }
    }
}

/// URL construction for storefront lookup and external version-history providers.
public enum AppStoreRequestBuilder {
    public static var catalogBaseURL: URL {
        URL(string: "https://itunes.apple.com") ?? URL(fileURLWithPath: "/")
    }

    public static func lookupURL(
        for query: AppStoreLookupQuery,
        storefront: AppStoreStorefront
    ) throws -> URL {
        switch query {
        case .name(let value):
            let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { throw AppStoreLookupError.emptyQuery }
            return try makeURL(path: "/search", endpoint: catalogBaseURL, items: [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "entity", value: "software"),
                URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
            ])
        case .bundleIdentifier(let value):
            let bundle = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundle.isEmpty else { throw AppStoreLookupError.emptyQuery }
            return try makeURL(path: "/lookup", endpoint: catalogBaseURL, items: [
                URLQueryItem(name: "bundleId", value: bundle),
                URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
            ])
        case .storeLink(let link):
            guard let appID = appID(from: link) else { throw AppStoreLookupError.invalidStoreLink }
            return try lookupURL(appID: appID, storefront: storefront)
        }
    }

    public static func lookupURL(appID: String, storefront: AppStoreStorefront) throws -> URL {
        let normalized = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw AppStoreLookupError.invalidAppID
        }
        return try makeURL(path: "/lookup", endpoint: catalogBaseURL, items: [
            URLQueryItem(name: "id", value: normalized),
            URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
        ])
    }

    /// Builds a request to an explicitly configured external version-history service.
    /// The exact external Version ID is sent unchanged; it is never inferred from a version label.
    public static func versionHistoryRequest(
        endpoint: URL,
        appID: String,
        storefront: AppStoreStorefront,
        versionID: String? = nil
    ) throws -> URLRequest {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil else {
            throw AppStoreLookupError.invalidHistoryEndpoint
        }
        let normalizedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedAppID.isEmpty, normalizedAppID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw AppStoreLookupError.invalidAppID
        }
        var items = [
            URLQueryItem(name: "appId", value: normalizedAppID),
            URLQueryItem(name: "storefront", value: storefront.countryCode.lowercased())
        ]
        if let versionID {
            let normalized = versionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { throw AppStoreLookupError.invalidVersionID }
            items.append(URLQueryItem(name: "versionId", value: normalized))
        }
        var request = URLRequest(url: try makeURL(path: nil, endpoint: endpoint, items: items))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func appID(from storeLink: URL) -> String? {
        guard let host = storeLink.host?.lowercased(),
              host == "apps.apple.com" || host == "itunes.apple.com" else { return nil }
        if let id = URLComponents(url: storeLink, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name.caseInsensitiveCompare("id") == .orderedSame })?.value,
           !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) {
            return id
        }
        for component in storeLink.path.split(separator: "/") {
            guard component.lowercased().hasPrefix("id") else { continue }
            let id = component.dropFirst(2)
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return String(id)
        }
        return nil
    }

    private static func makeURL(path: String?, endpoint: URL, items: [URLQueryItem]) throws -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if let path { components?.path = path }
        components?.queryItems = (components?.queryItems ?? []) + items
        guard let url = components?.url else { throw AppStoreLookupError.invalidResponse }
        return url
    }
}

public struct AppStoreCatalogApp: Sendable, Equatable, Identifiable {
    public let appID: String
    public let bundleIdentifier: String
    public let name: String
    public let version: String
    public let storefront: AppStoreStorefront
    public let artworkURL: URL?
    public let storeURL: URL?

    public var id: String { "\(storefront.countryCode):\(appID)" }

    public init(
        appID: String,
        bundleIdentifier: String,
        name: String,
        version: String,
        storefront: AppStoreStorefront,
        artworkURL: URL? = nil,
        storeURL: URL? = nil
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.storefront = storefront
        self.artworkURL = artworkURL
        self.storeURL = storeURL
    }
}

public struct AppStoreHistoricalVersion: Sendable, Equatable, Identifiable {
    public let versionID: String
    public let version: String
    public let releaseDate: Date?
    public let downloadURL: URL?

    public var id: String { versionID }

    public init(versionID: String, version: String, releaseDate: Date?, downloadURL: URL?) {
        self.versionID = versionID
        self.version = version
        self.releaseDate = releaseDate
        self.downloadURL = downloadURL
    }
}

private struct AppStoreCatalogResponse: Decodable {
    let results: [AppStoreCatalogEntry]
}

private struct AppStoreCatalogEntry: Decodable {
    let trackId: FlexibleStoreValue?
    let bundleId: String?
    let trackName: String?
    let version: String?
    let artworkUrl512: String?
    let artworkUrl100: String?
    let trackViewUrl: String?
}

private struct FlexibleStoreValue: Decodable, Sendable {
    let stringValue: String

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            stringValue = value
        } else if let value = try? container.decode(Int.self) {
            stringValue = String(value)
        } else {
            throw DecodingError.typeMismatch(
                String.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected a string or integer identifier.")
            )
        }
    }
}

private struct AppStoreVersionRecord: Decodable, Sendable {
    let versionId: FlexibleStoreValue?
    let versionID: FlexibleStoreValue?
    let id: FlexibleStoreValue?
    let version: String?
    let versionString: String?
    let releaseDate: String?
    let downloadURL: String?
    let downloadUrl: String?

    var normalized: AppStoreHistoricalVersion? {
        guard let identifier = versionId?.stringValue ?? versionID?.stringValue ?? id?.stringValue,
              let version = version ?? versionString else { return nil }
        let date = releaseDate.flatMap { ISO8601DateFormatter().date(from: $0) }
        let url = (downloadURL ?? downloadUrl).flatMap { URL(string: $0) }
        return AppStoreHistoricalVersion(
            versionID: identifier,
            version: version,
            releaseDate: date,
            downloadURL: url
        )
    }
}

private struct AppStoreVersionResponse: Decodable {
    let versions: [AppStoreVersionRecord]?
    let results: [AppStoreVersionRecord]?
    let versionId: FlexibleStoreValue?
    let versionID: FlexibleStoreValue?
    let id: FlexibleStoreValue?
    let version: String?
    let versionString: String?
    let releaseDate: String?
    let downloadURL: String?
    let downloadUrl: String?

    var records: [AppStoreVersionRecord]? {
        if let versions { return versions }
        if let results { return results }
        guard versionId != nil || versionID != nil || id != nil else { return nil }
        return [AppStoreVersionRecord(
            versionId: versionId,
            versionID: versionID,
            id: id,
            version: version,
            versionString: versionString,
            releaseDate: releaseDate,
            downloadURL: downloadURL,
            downloadUrl: downloadUrl
        )]
    }
}

/// Pure decoding and explicit-version selection helpers for history-service responses.
public enum AppStoreVersionHistoryParser {
    public static func selectVersion(
        id externalVersionID: String,
        from versions: [AppStoreHistoricalVersion]
    ) throws -> AppStoreHistoricalVersion {
        let id = externalVersionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw AppStoreLookupError.invalidVersionID }
        guard let selected = versions.first(where: { $0.versionID == id }) else {
            throw AppStoreLookupError.versionNotFound(id)
        }
        return selected
    }

    public static func decodeVersions(_ data: Data) throws -> [AppStoreHistoricalVersion] {
        let response: AppStoreVersionResponse
        do {
            response = try JSONDecoder().decode(AppStoreVersionResponse.self, from: data)
        } catch {
            throw AppStoreLookupError.invalidResponse
        }
        guard let records = response.records else { throw AppStoreLookupError.invalidResponse }
        var versions: [AppStoreHistoricalVersion] = []
        for record in records {
            if let version = record.normalized { versions.append(version) }
        }
        versions.sort { first, second in
            let firstDate = first.releaseDate ?? .distantPast
            let secondDate = second.releaseDate ?? .distantPast
            if firstDate != secondDate { return firstDate > secondDate }
            return first.versionID.localizedStandardCompare(second.versionID) == .orderedDescending
        }
        return versions
    }
}

/// Storefront-aware lookup and explicit external Version ID history/download resolver.
public actor AppStoreVersionHistoryCoordinator {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func lookup(
        _ query: AppStoreLookupQuery,
        storefront: AppStoreStorefront
    ) async throws -> [AppStoreCatalogApp] {
        let url = try AppStoreRequestBuilder.lookupURL(for: query, storefront: storefront)
        let data = try await fetch(url)
        let response: AppStoreCatalogResponse
        do {
            response = try JSONDecoder().decode(AppStoreCatalogResponse.self, from: data)
        } catch {
            throw AppStoreLookupError.invalidResponse
        }
        var apps: [AppStoreCatalogApp] = []
        for entry in response.results {
            guard let trackID = entry.trackId?.stringValue,
                  let bundleID = entry.bundleId,
                  let name = entry.trackName else { continue }
            let artworkURL = entry.artworkUrl512.flatMap { URL(string: $0) }
                ?? entry.artworkUrl100.flatMap { URL(string: $0) }
            let storeURL = entry.trackViewUrl.flatMap { URL(string: $0) }
            apps.append(AppStoreCatalogApp(
                appID: trackID,
                bundleIdentifier: bundleID,
                name: name,
                version: entry.version ?? "Unknown",
                storefront: storefront,
                artworkURL: artworkURL,
                storeURL: storeURL
            ))
        }
        return apps
    }

    public func versions(
        endpoint: URL,
        appID: String,
        storefront: AppStoreStorefront
    ) async throws -> [AppStoreHistoricalVersion] {
        let request = try AppStoreRequestBuilder.versionHistoryRequest(
            endpoint: endpoint,
            appID: appID,
            storefront: storefront
        )
        let data = try await fetch(request)
        return try AppStoreVersionHistoryParser.decodeVersions(data)
    }

    public func resolveVersion(
        externalVersionID: String,
        endpoint: URL,
        appID: String,
        storefront: AppStoreStorefront
    ) async throws -> AppStoreHistoricalVersion {
        let request = try AppStoreRequestBuilder.versionHistoryRequest(
            endpoint: endpoint,
            appID: appID,
            storefront: storefront,
            versionID: externalVersionID
        )
        let data = try await fetch(request)
        let version = try AppStoreVersionHistoryParser.selectVersion(
            id: externalVersionID,
            from: AppStoreVersionHistoryParser.decodeVersions(data)
        )
        guard let downloadURL = version.downloadURL,
              downloadURL.scheme?.lowercased() == "https", downloadURL.host != nil else {
            throw AppStoreLookupError.unusableDownloadURL
        }
        return version
    }

    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        return try await fetch(request)
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            throw AppStoreLookupError.invalidResponse
        }
        return data
    }

}
