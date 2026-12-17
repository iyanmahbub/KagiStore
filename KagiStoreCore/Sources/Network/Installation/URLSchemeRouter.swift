// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing

/// Actions accepted by the app's URL scheme and supported store handoff links.
public enum StoreURLRoute: Sendable, Equatable {
    case installIPA(URL)
    case addSource(URL)
    case importPairingFile(Data)
    case importPairingFileFromURL(URL)
    case importArchiveFromURL(URL)
    case importTweakFromURL(URL)
    case importCertificate(Data)
    case importCertificateHandoff(Data, password: String)
    case importCertificateFromURL(URL)
    case importCertificateBundleFromURL(URL)
    case importProvision(Data)
    case importProvisionFromURL(URL)
    case enableJIT(bundleIdentifier: String)
    case renewApp(bundleIdentifier: String)
    case renewExpiringProfiles
    case captureUDID(String)
}

/// Parses inbound KagiStore, SideStore, and AltStore URL handoffs without performing side effects.
public struct URLSchemeRouter: Sendable {
    public static let maximumCertificateFileSize = 32 * 1_024 * 1_024

    private let applicationScheme: String

    public init(applicationScheme: String) {
        self.applicationScheme = applicationScheme.lowercased()
    }

    public func route(for url: URL) -> StoreURLRoute? {
        if url.isFileURL { return fileRoute(for: url) }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else { return nil }
        let action = (
            components.host
                ?? components.path.split(separator: "/").first.map(String.init)
                ?? ""
        ).lowercased()
        let query = Dictionary(
            components.queryItems?.map { ($0.name.lowercased(), $0.value ?? "") } ?? [],
            uniquingKeysWith: { first, _ in first }
        )

        if scheme == applicationScheme {
            return applicationRoute(action: action, query: query)
        }
        if scheme == "sidestore" || scheme == "altstore" {
            return storeRoute(action: action, query: query)
        }
        return nil
    }

    private func fileRoute(for url: URL) -> StoreURLRoute? {
        switch url.pathExtension.lowercased() {
        case "plist", "rppairing", "mobiledevicepairing": .importPairingFileFromURL(url)
        case "p12", "pfx": .importCertificateFromURL(url)
        case "bscert": .importCertificateBundleFromURL(url)
        case "mobileprovision", "provisionprofile": .importProvisionFromURL(url)
        case "ipa", "tipa": .installIPA(url)
        case "zip": .importArchiveFromURL(url)
        case "deb", "dylib", "framework", "bundle", "appex": .importTweakFromURL(url)
        default: nil
        }
    }

    private func applicationRoute(action: String, query: [String: String]) -> StoreURLRoute? {
        switch action {
        case "install", "archive", "tweak", "source": applicationFileRoute(action: action, query: query)
        case "pairingfile", "pairing": applicationPairingRoute(query: query)
        case "certificatebundle": applicationCertificateBundleRoute(query: query)
        case "certificate": applicationCertificateRoute(query: query)
        case "provision": applicationProvisionRoute(query: query)
        case "renew": renewalRoute(query: query)
        case "jit": jitRoute(query: query)
        case "udid": udidRoute(query: query)
        default: nil
        }
    }

    private func applicationFileRoute(action: String, query: [String: String]) -> StoreURLRoute? {
        switch action {
        case "install":
            if let file = queryFileURL(named: "url", from: query, extensions: ["ipa", "tipa"]) {
                return .installIPA(file)
            }
            return queryURL(named: "url", from: query).map(StoreURLRoute.installIPA)
        case "archive":
            return queryFileURL(named: "url", from: query, extensions: ["zip"])
                .map(StoreURLRoute.importArchiveFromURL)
        case "tweak":
            let extensions: Set<String> = ["deb", "dylib", "framework", "bundle", "appex"]
            return queryFileURL(named: "url", from: query, extensions: extensions)
                .map(StoreURLRoute.importTweakFromURL)
        case "source":
            return queryURL(named: "url", from: query).map(StoreURLRoute.addSource)
        default: return nil
        }
    }

    private func applicationPairingRoute(query: [String: String]) -> StoreURLRoute? {
        let extensions: Set<String> = ["plist", "rppairing", "mobiledevicepairing"]
        if let file = queryFileURL(named: "url", from: query, extensions: extensions) {
            return .importPairingFileFromURL(file)
        }
        return dataRoute(
            data: query["data"],
            remoteURL: queryURL(named: "url", from: query),
            isCertificate: false
        )
    }

    private func applicationCertificateRoute(query: [String: String]) -> StoreURLRoute? {
        if let token = query["handoff"],
           let payload = AppContainerBridge.consumeCertificateHandoff(token: token),
           !payload.data.isEmpty {
            return .importCertificateHandoff(payload.data, password: payload.password)
        }
        if let file = queryFileURL(named: "url", from: query, extensions: ["p12", "pfx"]) {
            return .importCertificateFromURL(file)
        }
        if let encoded = query["data"], let password = query["password"], !password.isEmpty,
           let data = Self.decodeBase64URL(encoded, maximumSize: Self.maximumCertificateFileSize), !data.isEmpty {
            return .importCertificateHandoff(data, password: password)
        }
        return dataRoute(
            data: query["data"],
            remoteURL: queryURL(named: "url", from: query),
            isCertificate: true
        )
    }

    private func applicationCertificateBundleRoute(query: [String: String]) -> StoreURLRoute? {
        if let file = queryFileURL(named: "url", from: query, extensions: ["bscert"]) {
            return .importCertificateBundleFromURL(file)
        }
        guard let url = queryURL(named: "url", from: query),
              url.pathExtension.lowercased() == "bscert" else { return nil }
        return .importCertificateBundleFromURL(url)
    }

    private func applicationProvisionRoute(query: [String: String]) -> StoreURLRoute? {
        if let file = queryFileURL(named: "url", from: query, extensions: ["mobileprovision", "provisionprofile"]) {
            return .importProvisionFromURL(file)
        }
        return queryURL(named: "url", from: query).map(StoreURLRoute.importProvisionFromURL)
    }

    private func renewalRoute(query: [String: String]) -> StoreURLRoute? {
        guard let bundleIdentifier = query["bundleid"] else { return .renewExpiringProfiles }
        guard isValidBundleIdentifier(bundleIdentifier) else { return nil }
        return .renewApp(bundleIdentifier: bundleIdentifier)
    }

    private func jitRoute(query: [String: String]) -> StoreURLRoute? {
        guard let bundleIdentifier = query["bundleid"],
              isValidBundleIdentifier(bundleIdentifier) else { return nil }
        return .enableJIT(bundleIdentifier: bundleIdentifier)
    }

    private func udidRoute(query: [String: String]) -> StoreURLRoute? {
        // The Profile Service emits `udid`; accept existing `value` links for compatibility.
        guard let rawUDID = query["value"] ?? query["udid"],
              let normalized = UDIDMatcher.normalizeUDID(rawUDID),
              UDIDMatcher.isSupportedUDID(normalized) else { return nil }
        return .captureUDID(normalized)
    }

    private func storeRoute(action: String, query: [String: String]) -> StoreURLRoute? {
        switch action {
        case "pairing", "pairingfile":
            return dataRoute(data: query["data"], remoteURL: queryURL(named: "url", from: query), isCertificate: false)
        case "certificate":
            return dataRoute(data: query["data"], remoteURL: queryURL(named: "url", from: query), isCertificate: true)
        case "provision":
            return queryURL(named: "url", from: query).map(StoreURLRoute.importProvisionFromURL)
        case "source":
            return queryURL(named: "url", from: query).map(StoreURLRoute.addSource)
        case "install":
            return queryURL(named: "url", from: query).map(StoreURLRoute.installIPA)
        default:
            return nil
        }
    }

    private func dataRoute(data: String?, remoteURL: URL?, isCertificate: Bool) -> StoreURLRoute? {
        if let data {
            let maximumSize = isCertificate ? Self.maximumCertificateFileSize : PairingFileValidator.maximumFileSize
            guard let decoded = Self.decodeBase64URL(data, maximumSize: maximumSize), !decoded.isEmpty else {
                return nil
            }
            return isCertificate ? .importCertificate(decoded) : .importPairingFile(decoded)
        }
        guard let remoteURL else { return nil }
        return isCertificate ? .importCertificateFromURL(remoteURL) : .importPairingFileFromURL(remoteURL)
    }

    private func queryFileURL(
        named name: String,
        from query: [String: String],
        extensions: Set<String>
    ) -> URL? {
        guard let value = query[name], let url = URL(string: value), url.isFileURL,
              extensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private func queryURL(named name: String, from query: [String: String]) -> URL? {
        guard let value = query[name], let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }

    static func decodeBase64URL(_ value: String, maximumSize: Int) -> Data? {
        guard maximumSize > 0 else { return nil }
        let encodedBlocks = maximumSize / 3 + (maximumSize.isMultiple(of: 3) ? 0 : 1)
        guard encodedBlocks <= Int.max / 4 else { return nil }
        let maximumEncodedLength = encodedBlocks * 4
        guard value.utf8.count <= maximumEncodedLength else { return nil }

        let normalized = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddingCount = (4 - normalized.count % 4) % 4
        let padded = normalized + String(repeating: "=", count: paddingCount)
        guard let decoded = Data(base64Encoded: padded), decoded.count <= maximumSize else { return nil }
        return decoded
    }

    private func isValidBundleIdentifier(_ value: String) -> Bool {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy { segment in
            !segment.isEmpty && segment.allSatisfy { character in
                character.isASCII && (character.isLetter || character.isNumber || character == "-")
            }
        }
    }
}
