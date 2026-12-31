//
//  AppStoreDownloaderService.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// An App Store search hit, from the iTunes Search API.
public struct AppStoreSearchResult: Sendable, Equatable, Identifiable {
    public let trackID: Int
    public let bundleIdentifier: String
    public let name: String
    public let sellerName: String?
    public let version: String
    public let minimumOSVersion: String?
    public let fileSizeBytes: Int?
    public let artworkURL: URL?
    public let price: Double?
    public let formattedPrice: String?

    public var id: Int { trackID }

    public init(
        trackID: Int, bundleIdentifier: String, name: String, sellerName: String? = nil,
        version: String, minimumOSVersion: String? = nil, fileSizeBytes: Int? = nil,
        artworkURL: URL? = nil, price: Double? = nil, formattedPrice: String? = nil
    ) {
        self.trackID = trackID
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.sellerName = sellerName
        self.version = version
        self.minimumOSVersion = minimumOSVersion
        self.fileSizeBytes = fileSizeBytes
        self.artworkURL = artworkURL
        self.price = price
        self.formattedPrice = formattedPrice
    }
}

/// The storefront an App Store request speaks for.
///
/// Apple's search API is country-scoped and the store endpoints additionally
/// need a storefront identifier; sending the wrong pair is how a request
/// succeeds with prices for the wrong country. The values are validated here so
/// a bad storefront is refused before a request is made.
public struct AppStoreStorefront: Sendable, Equatable, Hashable {
    /// ISO 3166-1 alpha-2, uppercase.
    public let countryCode: String
    /// Apple's numeric storefront id (143441 for the United States).
    public let storefrontID: String

    public init?(countryCode: String, storefrontID: String) {
        let country = countryCode.trimmingCharacters(in: .whitespaces).uppercased()
        guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return nil
        }
        guard !storefrontID.isEmpty, storefrontID.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        self.countryCode = country
        self.storefrontID = storefrontID
    }

    /// Headers the store endpoints expect for this storefront.
    public var headers: [String: String] {
        [
            "X-Apple-Store-Front": "\(storefrontID)-1,32",
            "Accept-Language": "en-\(countryCode)",
        ]
    }
}

/// A request the downloader builds, as a value that can be shown before it is sent.
public struct AppStoreRequest: Sendable, Equatable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data?

    /// The iTunes Search API call for a term.
    public static func search(
        term: String, storefront: AppStoreStorefront, limit: Int = 25
    ) -> AppStoreRequest? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256 else { return nil }
        return request(
            path: "/search",
            query: [
                ("term", trimmed), ("country", storefront.countryCode),
                ("entity", "software"), ("limit", String(min(max(limit, 1), 200))),
            ])
    }

    /// The lookup call for one bundle identifier.
    public static func lookup(
        bundleIdentifier: String, storefront: AppStoreStorefront
    ) -> AppStoreRequest? {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard BundleIdentifierPolicy.isValid(trimmed) else { return nil }
        return request(
            path: "/lookup",
            query: [
                ("bundleId", trimmed), ("country", storefront.countryCode), ("entity", "software"),
            ])
    }

    private static func request(path: String, query: [(String, String)]) -> AppStoreRequest? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { return nil }
        return AppStoreRequest(
            method: "GET", url: url,
            headers: ["Accept": "application/json"], body: nil)
    }
}

/// What a licence acquisition returned.
public enum AppStoreLicenseOutcome: Sendable, Equatable {
    /// The account already owns the app; the download URLs are ready.
    case acquired(downloadURLs: [URL])
    /// The store asked for something first (sign-in, password, terms).
    case actionRequired(AppStoreAction)
    /// The store refused, with its own failure type.
    case refused(failureType: String, message: String?)

    /// Something the user has to do before a download can start.
    public enum AppStoreAction: String, Sendable, Equatable, CaseIterable {
        case signIn
        case password
        case termsAndConditions
        case payment
        case unknown

        public var title: String {
            switch self {
            case .signIn: return "Sign in to the App Store"
            case .password: return "The App Store asked for the password again"
            case .termsAndConditions: return "Accept the App Store terms"
            case .payment: return "This app needs a purchase"
            case .unknown: return "The App Store asked for an action"
            }
        }
    }
}

/// Reads the App Store's licence documents.
///
/// The document shape is the store's, not ours: a `songList` of downloads when
/// the licence was granted, a `failureType` when it was not, and a `dialog` for
/// the actions that come before either. Anything else is refused as
/// unrecognised — guessing at an unfamiliar document is how a download starts
/// against a licence that was never granted.
public enum AppStoreLicenseParser {
    public enum Failure: Error, LocalizedError, Equatable {
        case notJSON(String)
        case unrecognised(keys: [String])
        case emptyDocument

        public var errorDescription: String? {
            switch self {
            case .notJSON(let detail):
                return "The store's licence response is not JSON: \(detail)"
            case .unrecognised(let keys):
                return "The store returned a licence document this build cannot read "
                    + "(keys: \(keys.joined(separator: ", ")))."
            case .emptyDocument:
                return "The store returned an empty licence document."
            }
        }
    }

    public static func parse(_ data: Data) throws -> AppStoreLicenseOutcome {
        guard !data.isEmpty else { throw Failure.emptyDocument }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Failure.notJSON(error.localizedDescription)
        }
        guard let root = object as? [String: Any] else {
            throw Failure.unrecognised(keys: [])
        }
        if let failureType = root["failureType"] as? String, !failureType.isEmpty {
            if let action = action(forFailureType: failureType) {
                return .actionRequired(action)
            }
            return .refused(
                failureType: failureType, message: root["customerMessage"] as? String)
        }
        if let songList = root["songList"] as? [Any] {
            let urls = songList.compactMap { item -> URL? in
                guard let dictionary = item as? [String: Any] else { return nil }
                let text =
                    (dictionary["URL"] ?? dictionary["url"] ?? dictionary["downloadURL"])
                    as? String
                guard let text, let url = URL(string: text), url.scheme?.hasPrefix("http") == true
                else { return nil }
                return url
            }
            guard !urls.isEmpty else { throw Failure.unrecognised(keys: root.keys.sorted()) }
            return .acquired(downloadURLs: urls)
        }
        if let dialog = root["dialog"] as? [String: Any] {
            let kind = (dialog["kind"] ?? dialog["m"] ?? "") as? String ?? ""
            return .actionRequired(action(forDialogKind: kind))
        }
        throw Failure.unrecognised(keys: root.keys.sorted())
    }

    static func action(forFailureType type: String) -> AppStoreLicenseOutcome.AppStoreAction? {
        switch type.lowercased() {
        case "signin", "sign-in", "authenticate", "passwordtokenfailure":
            return .signIn
        case "password", "badpassword", "invalidpassword":
            return .password
        case "terms", "termsandconditions", "mustacceptterms":
            return .termsAndConditions
        case "payment", "purchase", "insufficientfunds":
            return .payment
        default:
            return nil
        }
    }

    static func action(forDialogKind kind: String) -> AppStoreLicenseOutcome.AppStoreAction {
        switch kind.lowercased() {
        case "authenticate", "authorize": return .signIn
        case "password": return .password
        case "terms": return .termsAndConditions
        case "payment": return .payment
        default: return .unknown
        }
    }
}

/// How a licence download is fetched, and what has to happen before the file is
/// considered usable.
public struct AppStoreDownloadPlan: Sendable, Equatable {
    /// Ordered sources; the first that answers is used.
    public let downloadURLs: [URL]
    /// Expected size, for the progress bar and the disk check.
    public let expectedBytes: Int?
    /// Whether the store's `sinf` metadata has to be injected into the archive
    /// before it can be installed. The store's own downloads carry it; a
    /// re-download from a different host may not.
    public let requiresSinfInjection: Bool
    /// The hash this download must match before it is cached or signed.
    public let expectedHash: VerifiedArchiveHash?

    public init(
        downloadURLs: [URL], expectedBytes: Int? = nil,
        requiresSinfInjection: Bool = true, expectedHash: VerifiedArchiveHash? = nil
    ) {
        self.downloadURLs = downloadURLs
        self.expectedBytes = expectedBytes
        self.requiresSinfInjection = requiresSinfInjection
        self.expectedHash = expectedHash
    }

    public enum FinalizeFailure: Error, LocalizedError, Equatable {
        case noSource
        case hashNotDeclared
        case hashRejected(String)
        case sizeMismatch(expected: Int, actual: Int)

        public var errorDescription: String? {
            switch self {
            case .noSource: return "The store returned no download URL."
            case .hashNotDeclared:
                return "No SHA-256 was declared for this download, so it was not imported."
            case .hashRejected(let detail): return detail
            case .sizeMismatch(let expected, let actual):
                return "The download is \(actual) bytes; \(expected) were expected."
            }
        }
    }

    /// Checks a finished download before anything is cached or signed.
    public func finalize(bytes: Data) throws -> VerifiedArchiveHash {
        guard !downloadURLs.isEmpty else { throw FinalizeFailure.noSource }
        if let expectedBytes, expectedBytes != bytes.count {
            throw FinalizeFailure.sizeMismatch(expected: expectedBytes, actual: bytes.count)
        }
        guard let expectedHash else { throw FinalizeFailure.hashNotDeclared }
        do {
            return try VerifiedArchiveHash.verify(bytes, declared: expectedHash.sha256)
        } catch {
            throw FinalizeFailure.hashRejected(
                (error as? VerifiedArchiveHash.Failure)?.errorDescription
                    ?? error.localizedDescription)
        }
    }
}

/// The transport the service speaks through.
///
/// Separate from `HTTPClient` on purpose: the license document has to be fetched
/// with the account's own cookies, and the download is a stream whose bytes are
/// hashed as they arrive. A build without that session says so instead of
/// pretending a search result is a download.
public protocol AppStoreTransport: Sendable {
    func send(_ request: AppStoreRequest) async throws -> Data
    /// Streams one download into `sink`, returning how many bytes arrived.
    func download(_ url: URL, into sink: @Sendable (Data) -> Void) async throws -> Int
}

/// Fails closed until an App Store session is bound.
public struct NullAppStoreTransport: AppStoreTransport {
    public enum Unavailable: Error, LocalizedError, Equatable {
        case noAppStoreSession

        public var errorDescription: String? {
            "No App Store session is bound to this build, so no store request was made."
        }
    }

    public init() {}

    public func send(_ request: AppStoreRequest) async throws -> Data {
        throw Unavailable.noAppStoreSession
    }

    public func download(_ url: URL, into sink: @Sendable (Data) -> Void) async throws -> Int {
        throw Unavailable.noAppStoreSession
    }
}

/// Search, look up, acquire a licence and plan the download.
public actor AppStoreDownloaderService {
    private let transport: any AppStoreTransport
    private let storefront: AppStoreStorefront

    public init(
        transport: any AppStoreTransport = NullAppStoreTransport(),
        storefront: AppStoreStorefront
    ) {
        self.transport = transport
        self.storefront = storefront
    }

    public var currentStorefront: AppStoreStorefront { storefront }

    /// The parsed results of a search term.
    public func search(_ term: String, limit: Int = 25) async throws -> [AppStoreSearchResult] {
        guard let request = AppStoreRequest.search(term: term, storefront: storefront, limit: limit)
        else {
            throw AppStoreLicenseParser.Failure.unrecognised(keys: [])
        }
        let data = try await transport.send(request)
        return try Self.results(in: data)
    }

    /// The app registered under a bundle identifier, if the store has one.
    public func lookup(bundleIdentifier: String) async throws -> AppStoreSearchResult? {
        guard
            let request = AppStoreRequest.lookup(
                bundleIdentifier: bundleIdentifier, storefront: storefront)
        else { return nil }
        let data = try await transport.send(request)
        return try Self.results(in: data).first
    }

    /// Parses a search/lookup document. Kept static so it is testable without a
    /// transport.
    public static func results(in data: Data) throws -> [AppStoreSearchResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["results"] as? [[String: Any]]
        else { throw AppStoreLicenseParser.Failure.notJSON("no results array") }
        return items.compactMap { item in
            guard
                let trackID = (item["trackId"] as? NSNumber)?.intValue
                    ?? (item["trackId"] as? Int),
                let bundleIdentifier = item["bundleId"] as? String,
                let name = (item["trackName"] ?? item["trackCensoredName"]) as? String,
                let version = item["version"] as? String
            else { return nil }
            return AppStoreSearchResult(
                trackID: trackID,
                bundleIdentifier: bundleIdentifier,
                name: name,
                sellerName: item["sellerName"] as? String,
                version: version,
                minimumOSVersion: item["minimumOsVersion"] as? String,
                fileSizeBytes: (item["fileSizeBytes"] as? NSNumber)?.intValue
                    ?? (item["fileSizeBytes"] as? String).flatMap(Int.init),
                artworkURL: (item["artworkUrl512"] as? String ?? item["artworkUrl100"] as? String)
                    .flatMap(URL.init(string:)),
                price: (item["price"] as? NSNumber)?.doubleValue,
                formattedPrice: item["formattedPrice"] as? String)
        }
    }

    /// Turns an acquired licence into a download plan.
    public static func plan(
        for outcome: AppStoreLicenseOutcome,
        expectedBytes: Int? = nil,
        expectedHash: VerifiedArchiveHash? = nil
    ) -> AppStoreDownloadPlan? {
        guard case .acquired(let urls) = outcome else { return nil }
        return AppStoreDownloadPlan(
            downloadURLs: urls, expectedBytes: expectedBytes, requiresSinfInjection: true,
            expectedHash: expectedHash)
    }
}
