// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Build configuration resolved from the app bundle.
public struct AppConfiguration {
    public let displayName: String
    public let version: String
    public let environmentName: String
    public let bundleIdentifier: String
    public let sslCertificateBaseURL: URL?
    public let anisetteServerURL: URL?

    public init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        displayName = info["CFBundleDisplayName"] as? String ?? "KagiStore"
        version = info["CFBundleShortVersionString"] as? String ?? "1.0.0"
        environmentName = info["AppEnvironment"] as? String ?? "Release"
        bundleIdentifier = info["CFBundleIdentifier"] as? String ?? Bundle.main.bundleIdentifier ?? "com.kagistore.app"
        sslCertificateBaseURL = (info["SSLCertBaseURL"] as? String).flatMap { URL(string: $0) }
        anisetteServerURL = (info["AnisetteServerURL"] as? String).flatMap { URL(string: $0) }
    }
}
