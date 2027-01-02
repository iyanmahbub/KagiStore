//
//  RemoteInstallPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A deep-linked installation target, classified before anything is downloaded.
///
/// A `kagistore://install?url=…` link can carry either a package or an OTA
/// manifest. Treating a manifest as a package downloads a property list and then
/// fails inside installation inspection with an unrelated message; treating a
/// package as a manifest reads a package as XML. The link is therefore classified
/// first, and only the two supported shapes are accepted.
public enum RemoteInstallLink: Equatable, Sendable {
    /// A package to download, sign and deliver.
    case package(URL)
    /// A manifest that names the package to download.
    case manifest(URL)

    public static let packageExtensions: Set<String> = ["ipa", "tipa"]
    public static let manifestExtensions: Set<String> = ["plist"]

    /// Classifies `url`, rejecting anything the installer cannot act on.
    public static func classify(_ url: URL) throws -> RemoteInstallLink {
        guard url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty
        else {
            throw RemoteInstallError.notHTTPS
        }
        guard url.user == nil, url.password == nil else {
            throw RemoteInstallError.containsCredentials
        }
        let ext = url.pathExtension.lowercased()
        if packageExtensions.contains(ext) { return .package(url) }
        if manifestExtensions.contains(ext) { return .manifest(url) }
        throw RemoteInstallError.unsupportedFileType(ext)
    }
}

/// Reasons a remote installation target cannot be used.
public enum RemoteInstallError: Error, Equatable {
    /// The link is not credential-free HTTPS.
    case notHTTPS
    /// The link embeds a user name or password.
    case containsCredentials
    /// The link names a file that is neither a package nor a manifest.
    case unsupportedFileType(String)
    /// The manifest could not be fetched.
    case manifestUnavailable(String)
    /// The server answered, but not with the document.
    case manifestStatus(Int)
    /// The manifest exceeded ``OTAManifest/Document/maximumDocumentSize``.
    case manifestTooLarge

    /// Human-readable text for the downloads list.
    public var message: String {
        switch self {
        case .notHTTPS:
            return "That link is not an HTTPS link, so iOS would refuse the installation."
        case .containsCredentials:
            return "That link embeds credentials. Paste the plain HTTPS address instead."
        case .unsupportedFileType(let ext):
            let name = ext.isEmpty ? "that file" : "a .\(ext) file"
            return "That link points at \(name). A KagiStore install link must name an .ipa or a .plist manifest."
        case .manifestUnavailable(let detail):
            return "The installation manifest could not be fetched: \(detail)"
        case .manifestStatus(let status):
            return "The installation manifest request was answered with HTTP \(status)."
        case .manifestTooLarge:
            return "That installation manifest is larger than a manifest can be."
        }
    }
}

/// Fetches a manifest document with a size bound and no ambient credentials.
public struct RemoteManifestLoader: Sendable {
    /// Injected fetcher, so manifest handling is testable without a network.
    public typealias Fetcher = @Sendable (URL) async throws -> (Data, Int?)

    /// Ceiling applied to the response body before parsing.
    public let maximumBytes: Int
    private let fetcher: Fetcher

    public init(
        maximumBytes: Int = OTAManifest.Document.maximumDocumentSize,
        fetcher: @escaping Fetcher = RemoteManifestLoader.systemFetcher
    ) {
        self.maximumBytes = maximumBytes
        self.fetcher = fetcher
    }

    /// Fetches and parses the manifest at `url`.
    public func load(from url: URL) async throws -> OTAManifest.Document {
        let data: Data
        let status: Int?
        do {
            (data, status) = try await fetcher(url)
        } catch let error as RemoteInstallError {
            throw error
        } catch {
            throw RemoteInstallError.manifestUnavailable(error.localizedDescription)
        }
        if let status, !(200..<300).contains(status) {
            throw RemoteInstallError.manifestStatus(status)
        }
        guard data.count <= maximumBytes,
            data.count <= OTAManifest.Document.maximumDocumentSize
        else {
            throw RemoteInstallError.manifestTooLarge
        }
        return try OTAManifest.Document.parse(data)
    }

    /// The production fetcher: HTTPS only, short timeout, no cached copy.
    public static let systemFetcher: Fetcher = { url in
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(
            "application/xml, application/x-plist;q=0.9, application/octet-stream;q=0.5",
            forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        return (data, status)
    }
}

/// Everything needed to queue an install from a deep link.
public struct RemoteInstallPlan: Equatable, Sendable {
    /// The package to download.
    public let packageURL: URL
    /// Identity the downloaded package must have, when the link declared it.
    public let expectedBundleIdentifier: String?
    public let expectedVersion: String?
    /// Display name for the downloads row.
    public let displayName: String
    /// The manifest the link carried, when it carried one.
    public let document: OTAManifest.Document?

    public init(
        packageURL: URL, expectedBundleIdentifier: String?,
        expectedVersion: String?, displayName: String,
        document: OTAManifest.Document? = nil
    ) {
        self.packageURL = packageURL
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedVersion = expectedVersion
        self.displayName = displayName
        self.document = document
    }

    /// Resolves a classified link into a plan, fetching the manifest if needed.
    ///
    /// A package link carries no expectations: nothing declared its identity, so
    /// the pipeline runs its usual inspection and signing checks. A manifest link
    /// carries the identity it declares, and the pipeline refuses a package that
    /// disagrees with it.
    public static func make(
        for link: RemoteInstallLink,
        loader: RemoteManifestLoader = RemoteManifestLoader()
    ) async throws -> RemoteInstallPlan {
        switch link {
        case .package(let url):
            return RemoteInstallPlan(
                packageURL: url,
                expectedBundleIdentifier: nil,
                expectedVersion: nil,
                displayName: url.lastPathComponent)
        case .manifest(let url):
            let document = try await loader.load(from: url)
            return RemoteInstallPlan(
                packageURL: document.packageURL,
                expectedBundleIdentifier: document.bundleIdentifier,
                expectedVersion: document.versionString,
                displayName: document.title,
                document: document)
        }
    }
}
