// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Metadata used to build an over-the-air installation manifest.
public struct LocalInstallManifestMetadata: Sendable, Equatable {
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String

    public init(bundleIdentifier: String, displayName: String, version: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
    }
}

/// Builds the property list consumed by the iOS `itms-services` installer.
public enum LocalInstallManifest {
    public enum ManifestError: LocalizedError, Equatable {
        case invalidMetadata
        case invalidURL
        case invalidPropertyList

        public var errorDescription: String? {
            switch self {
            case .invalidMetadata:
                "The installation manifest requires a bundle identifier, app name, and version."
            case .invalidURL:
                "Manifest, IPA, and icon URLs must use HTTPS and must not include embedded credentials."
            case .invalidPropertyList:
                "The installation manifest could not be encoded as a property list."
            }
        }
    }

    public static func propertyList(
        metadata: LocalInstallManifestMetadata,
        ipaURL: URL,
        iconURL: URL? = nil
    ) throws -> [String: Any] {
        guard !metadata.bundleIdentifier.isEmpty,
              !metadata.displayName.isEmpty,
              !metadata.version.isEmpty else {
            throw ManifestError.invalidMetadata
        }
        guard isHTTPS(ipaURL), iconURL.map(isHTTPS) ?? true else {
            throw ManifestError.invalidURL
        }

        var assets: [[String: String]] = [[
            "kind": "software-package",
            "url": ipaURL.absoluteString
        ]]
        if let iconURL {
            assets.append(["kind": "display-image", "url": iconURL.absoluteString])
            assets.append(["kind": "full-size-image", "url": iconURL.absoluteString])
        }

        return [
            "items": [[
                "assets": assets,
                "metadata": [
                    "bundle-identifier": metadata.bundleIdentifier,
                    "bundle-version": metadata.version,
                    "kind": "software",
                    "title": metadata.displayName
                ]
            ]]
        ]
    }

    public static func data(
        metadata: LocalInstallManifestMetadata,
        ipaURL: URL,
        iconURL: URL? = nil
    ) throws -> Data {
        let plist = try propertyList(metadata: metadata, ipaURL: ipaURL, iconURL: iconURL)
        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        } catch {
            throw ManifestError.invalidPropertyList
        }
    }

    public static func installationURL(for manifestURL: URL) throws -> URL {
        guard isHTTPS(manifestURL) else { throw ManifestError.invalidURL }
        guard var components = URLComponents(string: "itms-services://") else {
            throw ManifestError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "action", value: "download-manifest"),
            URLQueryItem(name: "url", value: manifestURL.absoluteString)
        ]
        guard let url = components.url else { throw ManifestError.invalidURL }
        return url
    }

    public static func externalSession(for manifestURL: URL) throws -> LocalInstallationSession {
        let installationURL = try installationURL(for: manifestURL)
        return LocalInstallationSession(
            serverURL: nil,
            manifestURL: manifestURL,
            installationURL: installationURL
        )
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https"
            && components.host?.isEmpty == false
            && components.user == nil
            && components.password == nil
    }
}

/// Observable progress for an iOS over-the-air installation handoff.
public enum LocalInstallationState: Sendable, Equatable {
    case idle
    case preparing
    case serving(manifestURL: URL, installationURL: URL)
    case externalManifest(manifestURL: URL, installationURL: URL)
    case manifestRequested
    case ipaRequested
    case ipaServed
    case stopped
    case failed(String)
}

/// A prepared local installation session. `serverURL` is nil for an external-manifest fallback.
public struct LocalInstallationSession: Sendable, Equatable {
    public let serverURL: URL?
    public let manifestURL: URL
    public let installationURL: URL

    public init(serverURL: URL?, manifestURL: URL, installationURL: URL) {
        self.serverURL = serverURL
        self.manifestURL = manifestURL
        self.installationURL = installationURL
    }
}
