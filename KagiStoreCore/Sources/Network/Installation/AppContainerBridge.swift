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

    /// Creates a one-time, protected local certificate handoff. The URL contains only an opaque token.
    public static func certificateHandoffURL(data: Data, password: String, applicationScheme: String) throws -> URL {
        guard !data.isEmpty, !password.isEmpty,
              Int64(data.count) <= Int64(URLSchemeRouter.maximumCertificateFileSize),
              !applicationScheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError.invalidPayload
        }
        let token = try CertificateHandoffRegistry.shared.store(data: data, password: password)
        return try makeURL(
            scheme: applicationScheme,
            host: "certificate",
            queryItems: [URLQueryItem(name: "handoff", value: token)]
        )
    }

    /// Consumes a handoff token exactly once; secrets never travel in URL query items.
    public static func consumeCertificateHandoff(token: String) -> (data: Data, password: String)? {
        CertificateHandoffRegistry.shared.consume(token: token)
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

/// Synchronized one-shot secret handoff storage. The protected file is removed when consumed or expired.
private final class CertificateHandoffRegistry: @unchecked Sendable {
    private struct Entry: Sendable {
        let fileURL: URL
        let password: String
        let createdAt: Date
    }

    static let shared = CertificateHandoffRegistry()
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let lifetime: TimeInterval = 5 * 60

    func store(data: Data, password: String) throws -> String {
        let token = UUID().uuidString.lowercased()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Certificate-Handoffs", isDirectory: true)
        let fileURL = directory.appendingPathComponent("\(token).p12")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])

        lock.lock()
        let cutoff = Date().addingTimeInterval(-lifetime)
        let expired = entries.filter { $0.value.createdAt < cutoff }.map(\.value.fileURL)
        entries = entries.filter { $0.value.createdAt >= cutoff }
        entries[token] = Entry(fileURL: fileURL, password: password, createdAt: .now)
        lock.unlock()
        for url in expired { try? FileManager.default.removeItem(at: url) }
        return token
    }

    func consume(token: String) -> (data: Data, password: String)? {
        lock.lock()
        let entry = entries.removeValue(forKey: token)
        lock.unlock()
        guard let entry, Date.now.timeIntervalSince(entry.createdAt) <= lifetime else {
            if let entry { try? FileManager.default.removeItem(at: entry.fileURL) }
            return nil
        }
        defer { try? FileManager.default.removeItem(at: entry.fileURL) }
        guard let data = try? Data(contentsOf: entry.fileURL), !data.isEmpty else { return nil }
        return (data, entry.password)
    }
}
