// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO

/// App-container hosts an installed package can be handed to, each with its registered URL scheme.
///
/// The scheme strings are fixed interop contracts registered in `LSApplicationQueriesSchemes`;
/// they identify the receiving app on the device and must not be renamed with our own types.
public enum AppContainerHost: String, CaseIterable, Hashable, Identifiable, Sendable {
    case primary = "App Containers"
    case second = "App Containers 2"
    case third = "App Containers 3"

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
public enum AppContainerBridge {
    public enum BridgeError: Error, Equatable {
        case invalidURL
        case invalidBundleIdentifier
        case invalidPayload
        case runtimeNotReady
    }

    /// Creates the host handoff from a validated app-container runtime descriptor.
    public static func launchURL(
        for runtime: AppContainerRuntime.LaunchDescriptor,
        requiresJIT: Bool,
        variant: AppContainerHost = .primary
    ) throws -> URL {
        guard runtime.isReady else { throw BridgeError.runtimeNotReady }
        return try launchURL(
            bundleIdentifier: runtime.bundleIdentifier,
            requiresJIT: requiresJIT,
            variant: variant
        )
    }

    public static func handoffURL(
        for archiveURL: URL,
        variant: AppContainerHost = .primary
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
        scriptSource: String? = nil,
        variant: AppContainerHost = .primary
    ) throws -> URL {
        try launchURL(
            bundleIdentifier: bundleIdentifier,
            requiresJIT: true,
            scriptSource: scriptSource,
            variant: variant
        )
    }

    /// Builds a normal-launch URL when JIT is disabled, or an explicit JIT request when enabled.
    public static func launchURL(
        bundleIdentifier: String,
        requiresJIT: Bool,
        scriptSource: String? = nil,
        variant: AppContainerHost = .primary
    ) throws -> URL {
        guard isValidBundleIdentifier(bundleIdentifier) else {
            throw BridgeError.invalidBundleIdentifier
        }
        var queryItems = [URLQueryItem(name: "bundle-name", value: bundleIdentifier)]
        if requiresJIT {
            queryItems.append(URLQueryItem(name: "jit", value: "true"))
            if let scriptSource {
                let scriptData = Data(scriptSource.utf8)
                guard !scriptSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      scriptData.count <= 12 * 1_024 else {
                    throw BridgeError.invalidPayload
                }
                queryItems.append(URLQueryItem(name: "jit-script", value: base64URL(scriptData)))
            }
        }
        return try makeURL(
            scheme: variant.scheme,
            host: "livecontainer-launch",  // external URL contract
            queryItems: queryItems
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

    /// Builds an app-configured, password-bearing certificate route for a direct installation handoff.
    public static func certificateHandoffURL(data: Data, password: String, applicationScheme: String) throws -> URL {
        guard !data.isEmpty, !password.isEmpty,
              !applicationScheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError.invalidPayload
        }
        return try makeURL(
            scheme: applicationScheme,
            host: "certificate",
            queryItems: [
                URLQueryItem(name: "data", value: base64URL(data)),
                URLQueryItem(name: "password", value: password)
            ]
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
