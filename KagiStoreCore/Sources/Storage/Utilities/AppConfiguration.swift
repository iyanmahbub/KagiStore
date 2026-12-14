// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Build configuration resolved from the app bundle.
public struct AppConfiguration {
    public let displayName: String
    public let version: String
    public let environmentName: String
    public let buildNumber: String
    public let bundleIdentifier: String
    public let urlScheme: String
    public let appGroupIdentifier: String?
    public let sslCertificateBaseURL: URL?
    public let anisetteServerURL: URL?
    public let repositoryURL: URL?
    public let repositoryFeedURL: URL?

    public init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        displayName = info["CFBundleDisplayName"] as? String ?? "KagiStore"
        version = info["CFBundleShortVersionString"] as? String ?? "1.0.0"
        environmentName = info["AppEnvironment"] as? String ?? "Release"
        buildNumber = info["CFBundleVersion"] as? String ?? "1"
        bundleIdentifier = info["CFBundleIdentifier"] as? String ?? Bundle.main.bundleIdentifier ?? "com.kagistore.app"
        urlScheme = info["AppURLScheme"] as? String ?? "kagistore"
        appGroupIdentifier = (info["AppGroupIdentifier"] as? String).flatMap { value in
            let identifier = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty, !identifier.contains("$(") else { return nil }
            return identifier
        }
        sslCertificateBaseURL = (info["SSLCertBaseURL"] as? String).flatMap { URL(string: $0) }
        anisetteServerURL = (info["AnisetteServerURL"] as? String).flatMap { URL(string: $0) }
        repositoryURL = (info["AppRepositoryURL"] as? String).flatMap { URL(string: $0) }
        repositoryFeedURL = (info["AppRepositoryFeedURL"] as? String).flatMap { URL(string: $0) }
    }
}
