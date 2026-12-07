// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// LiveContainer app instances with their corresponding URL schemes.
public enum LiveContainerVariant: String, CaseIterable, Hashable, Identifiable, Sendable {
    case primary = "LiveContainer"
    case second = "LiveContainer 2"
    case third = "LiveContainer 3"

    public var id: String { rawValue }

    fileprivate var scheme: String {
        switch self {
        case .primary: "livecontainer"
        case .second: "livecontainer2"
        case .third: "livecontainer3"
        }
    }
}

/// External store destinations supported by pairing and certificate export links.
public enum StoreHandoffDestination: Sendable {
    case sideStore
    case altStore

    fileprivate var scheme: String {
        switch self {
        case .sideStore: "sidestore"
        case .altStore: "altstore"
        }
    }
}

/// Creates explicit URL handoffs for app packages, JIT requests, and portable credentials.
public enum LiveContainerBridge {
    public enum BridgeError: Error, Equatable {
        case invalidURL
        case invalidBundleIdentifier
        case invalidPayload
    }

    public static func handoffURL(
        for archiveURL: URL,
        variant: LiveContainerVariant = .primary
    ) throws -> URL {
        guard archiveURL.scheme?.lowercased() == "https" || archiveURL.isFileURL else {
            throw BridgeError.invalidURL
        }
        return try makeURL(
            scheme: variant.scheme,
            host: "install",
            queryItems: [URLQueryItem(name: "url", value: archiveURL.absoluteString)]
        )
    }

    public static func jitLaunchURL(
        bundleIdentifier: String,
        variant: LiveContainerVariant = .primary
    ) throws -> URL {
        guard isValidBundleIdentifier(bundleIdentifier) else {
            throw BridgeError.invalidBundleIdentifier
        }
        return try makeURL(
            scheme: variant.scheme,
            host: "livecontainer-launch",
            queryItems: [
                URLQueryItem(name: "bundle-name", value: bundleIdentifier),
                URLQueryItem(name: "jit", value: "true")
            ]
        )
    }

    public static func pairingURL(data: Data, destination: StoreHandoffDestination) throws -> URL {
        guard !data.isEmpty else { throw BridgeError.invalidPayload }
        let encoded = base64URL(data)
        return try makeURL(
            scheme: destination.scheme,
            host: "pairing",
            queryItems: [URLQueryItem(name: "data", value: encoded)]
        )
    }

    public static func certificateURL(data: Data, destination: StoreHandoffDestination) throws -> URL {
        guard !data.isEmpty else { throw BridgeError.invalidPayload }
        let encoded = base64URL(data)
        return try makeURL(
            scheme: destination.scheme,
            host: "certificate",
            queryItems: [URLQueryItem(name: "data", value: encoded)]
        )
    }

    public static func kagistorePairingURL(data: Data, scheme: String) throws -> URL {
        guard !data.isEmpty, !scheme.isEmpty else { throw BridgeError.invalidPayload }
        return try makeURL(
            scheme: scheme,
            host: "pairingFile",
            queryItems: [URLQueryItem(name: "data", value: base64URL(data))]
        )
    }

    private static func makeURL(scheme: String, host: String, queryItems: [URLQueryItem]) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = queryItems
        guard let url = components.url else { throw BridgeError.invalidURL }
        return url
    }

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            !component.isEmpty && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
