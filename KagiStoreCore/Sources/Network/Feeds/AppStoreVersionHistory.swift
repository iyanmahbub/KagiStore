// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Two-letter App Store country code, normalized for request construction.
public struct AppStoreStorefront: Sendable, Hashable {
    public let countryCode: String

    public init(countryCode: String) throws {
        let value = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.utf8.count == 2, value.utf8.allSatisfy({ $0 >= 65 && $0 <= 90 }) else {
            throw AppStoreLookupError.invalidStorefront
        }
        countryCode = value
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

private func appStoreStringValue(_ value: Any?) -> String? {
    if let string = value as? String { return string }
    if let number = value as? Int { return String(number) }
    return nil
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
        case .invalidStoreLink: "Use a valid App Store listing link."
        case .invalidAppID: "The App Store application ID must be numeric."
        case .invalidVersionID: "Enter an exact external Version ID."
        case .invalidHistoryEndpoint: "The version-history service must use HTTPS."
        case .invalidResponse: "The App Store service returned an unsupported response."
        case .versionNotFound(let id): "Version ID \(id) was not returned by the history service."
        case .unusableDownloadURL: "The historical version does not include a safe HTTPS IPA URL."
        }
    }
}

/// Builds storefront-aware catalog and explicitly targeted history requests.
public enum AppStoreRequestBuilder {
    private static var catalogEndpoint: URL {
        URL(string: "https://itunes.apple.com") ?? URL(fileURLWithPath: "/")
    }

    public static func lookupURL(for query: AppStoreLookupQuery, storefront: AppStoreStorefront) throws -> URL {
        switch query {
        case .name(let raw):
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { throw AppStoreLookupError.emptyQuery }
            return try makeURL(path: "/search", endpoint: catalogEndpoint, queryItems: [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "entity", value: "software"),
                URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
            ])
        case .bundleIdentifier(let raw):
            let bundle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundle.isEmpty else { throw AppStoreLookupError.emptyQuery }
            return try makeURL(path: "/lookup", endpoint: catalogEndpoint, queryItems: [
                URLQueryItem(name: "bundleId", value: bundle),
                URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
            ])
        case .storeLink(let link):
            guard let appID = appID(from: link) else { throw AppStoreLookupError.invalidStoreLink }
            return try lookupURL(appID: appID, storefront: storefront)
        }
    }

    public static func lookupURL(appID: String, storefront: AppStoreStorefront) throws -> URL {
        let value = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNumeric(value) else { throw AppStoreLookupError.invalidAppID }
        return try makeURL(path: "/lookup", endpoint: catalogEndpoint, queryItems: [
            URLQueryItem(name: "id", value: value),
            URLQueryItem(name: "country", value: storefront.countryCode.lowercased())
        ])
    }

    public static func versionHistoryRequest(
        endpoint: URL,
        appID: String,
        storefront: AppStoreStorefront,
        versionID: String? = nil
    ) throws -> URLRequest {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil else {
            throw AppStoreLookupError.invalidHistoryEndpoint
        }
        let value = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNumeric(value) else { throw AppStoreLookupError.invalidAppID }
        var queryItems = [
            URLQueryItem(name: "appId", value: value),
            URLQueryItem(name: "storefront", value: storefront.countryCode.lowercased())
        ]
        if let versionID {
            let selected = versionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else { throw AppStoreLookupError.invalidVersionID }
            queryItems.append(URLQueryItem(name: "versionId", value: selected))
        }
        var request = URLRequest(url: try makeURL(path: nil, endpoint: endpoint, queryItems: queryItems))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func appID(from storeLink: URL) -> String? {
        guard let host = storeLink.host?.lowercased(),
              host == "apps.apple.com" || host == "itunes.apple.com" else { return nil }
        if let queryItems = URLComponents(url: storeLink, resolvingAgainstBaseURL: false)?.queryItems {
            for item in queryItems where item.name.caseInsensitiveCompare("id") == .orderedSame {
                if let value = item.value, isNumeric(value) { return value }
            }
        }
        for component in storeLink.path.split(separator: "/") {
            let value = String(component)
            guard value.lowercased().hasPrefix("id") else { continue }
            let identifier = String(value.dropFirst(2))
            if isNumeric(identifier) { return identifier }
        }
        return nil
    }

    private static func isNumeric(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    private static func makeURL(path: String?, endpoint: URL, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw AppStoreLookupError.invalidResponse
        }
        if let path { components.path = path }
        components.queryItems = (components.queryItems ?? []) + queryItems
        guard let url = components.url else { throw AppStoreLookupError.invalidResponse }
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

/// Decodes external history responses and selects only an exact external Version ID.
public enum AppStoreVersionHistoryParser {
    public static func selectVersion(
        id externalVersionID: String,
        from versions: [AppStoreHistoricalVersion]
    ) throws -> AppStoreHistoricalVersion {
        let requestedID = externalVersionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedID.isEmpty else { throw AppStoreLookupError.invalidVersionID }
        for version in versions where version.versionID == requestedID { return version }
        throw AppStoreLookupError.versionNotFound(requestedID)
    }

    public static func decodeVersions(_ data: Data) throws -> [AppStoreHistoricalVersion] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppStoreLookupError.invalidResponse
        }
        var records: [[String: Any]] = []
        if let versions = object["versions"] as? [[String: Any]] {
            records = versions
        } else if let results = object["results"] as? [[String: Any]] {
            records = results
        } else if object["versionId"] != nil || object["versionID"] != nil || object["id"] != nil {
            records = [object]
        } else {
            throw AppStoreLookupError.invalidResponse
        }
        var output: [AppStoreHistoricalVersion] = []
        for record in records {
            let rawID = record["versionId"] ?? record["versionID"] ?? record["id"]
            guard let identifier = appStoreStringValue(rawID) else { continue }
            let label = (record["version"] as? String) ?? (record["versionString"] as? String)
            guard let label else { continue }
            let dateString = record["releaseDate"] as? String
            let releaseDate = dateString.flatMap { ISO8601DateFormatter().date(from: $0) }
            let linkString = (record["downloadURL"] as? String) ?? (record["downloadUrl"] as? String)
            let downloadURL = linkString.flatMap { URL(string: $0) }
            output.append(AppStoreHistoricalVersion(
                versionID: identifier,
                version: label,
                releaseDate: releaseDate,
                downloadURL: downloadURL
            ))
        }
        output.sort { left, right in
            (left.releaseDate ?? .distantPast) > (right.releaseDate ?? .distantPast)
        }
        return output
    }

}

/// Storefront-aware catalog lookup and explicitly targeted historical-version resolver.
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
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else {
            throw AppStoreLookupError.invalidResponse
        }
        var apps: [AppStoreCatalogApp] = []
        for result in results {
            guard let trackID = appStoreStringValue(result["trackId"]),
                  let bundleID = result["bundleId"] as? String,
                  let name = result["trackName"] as? String else { continue }
            let version = result["version"] as? String ?? "Unknown"
            let artwork512 = result["artworkUrl512"] as? String
            let artwork100 = result["artworkUrl100"] as? String
            let artwork = artwork512.flatMap { URL(string: $0) } ?? artwork100.flatMap { URL(string: $0) }
            let storeLink = result["trackViewUrl"] as? String
            apps.append(AppStoreCatalogApp(
                appID: trackID,
                bundleIdentifier: bundleID,
                name: name,
                version: version,
                storefront: storefront,
                artworkURL: artwork,
                storeURL: storeLink.flatMap { URL(string: $0) }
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
        let versions = try AppStoreVersionHistoryParser.decodeVersions(data)
        let selected = try AppStoreVersionHistoryParser.selectVersion(id: externalVersionID, from: versions)
        guard let url = selected.downloadURL, url.scheme?.lowercased() == "https", url.host != nil else {
            throw AppStoreLookupError.unusableDownloadURL
        }
        return selected
    }

    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        return try await fetch(request)
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppStoreLookupError.invalidResponse
        }
        return data
    }

}
