// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public enum AnisetteServerCatalog {
    /// The server selected when a user has not configured a custom endpoint.
    public static let defaultURLString = "https://ani.iloader.app"
    public static let jkcoxsonURLString = "https://mac-ani.jkcoxson.com"
    public static let sideStoreURLString = "https://new.ani.sidestore.io"

    /// Named, user-selectable endpoints. The automatic choice uses this same order for failover.
    public static let serverURLStrings = [
        defaultURLString,
        jkcoxsonURLString,
        sideStoreURLString
    ]

    public static let serverTitles = [
        "iloader",
        "jkcoxson (Mac)",
        "SideStore (new)"
    ]

    public static var defaultURL: URL {
        serverURLs(forSelection: nil).first ?? URL(fileURLWithPath: "/")
    }

    /// Resolves Auto/empty settings to concrete Mac Anisette URLs in failover order.
    public static func serverURLs(forSelection selection: String?) -> [URL] {
        let value = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch value.lowercased() {
        case "", "auto", "default":
            return serverURLStrings.compactMap(validatedServerURL)
        case "iloader":
            return [defaultURLString].compactMap(validatedServerURL)
        case "jkcoxson":
            return [jkcoxsonURLString].compactMap(validatedServerURL)
        case "sidestore":
            return [sideStoreURLString].compactMap(validatedServerURL)
        default:
            return [value].compactMap(validatedServerURL)
        }
    }

    public static func resolvedURL(forSelection selection: String?) -> URL? {
        serverURLs(forSelection: selection).first
    }

    public static func validatedServerURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else { return nil }
        return components.url
    }
}

/// Live result of a successful Anisette server probe.
public struct AnisetteServerHealth: Sendable, Equatable {
    public let serverURL: URL
    public let protocolVersion: String
    public let clientInfo: String
    public let userAgent: String
    public let checkedAt: Date
    public let hasMachineHeaders: Bool
    public let isProvisioned: Bool

    public init(
        serverURL: URL,
        protocolVersion: String,
        clientInfo: String,
        userAgent: String,
        checkedAt: Date = .now,
        hasMachineHeaders: Bool,
        isProvisioned: Bool
    ) {
        self.serverURL = serverURL
        self.protocolVersion = protocolVersion
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.checkedAt = checkedAt
        self.hasMachineHeaders = hasMachineHeaders
        self.isProvisioned = isProvisioned
    }
}

protocol AnisetteProvisioningSocket: Sendable {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        requestTimeout: TimeInterval,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data
}

struct URLSessionAnisetteProvisioningSocket: AnisetteProvisioningSocket {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        requestTimeout: TimeInterval,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let socketTask = session.webSocketTask(with: socketURL)
        socketTask.resume()
        defer { socketTask.cancel(with: .normalClosure, reason: nil) }

        while true {
            let message = try await AnisetteGenerator.receiveJSON(from: socketTask)
            switch (message["result"] as? String) ?? "" {
            case "GiveIdentifier":
                try await AnisetteGenerator.sendJSON(["identifier": identifierBase64], to: socketTask)
            case "GiveStartProvisioningData":
                try await AnisetteGenerator.sendJSON(["spim": startProvisioningData], to: socketTask)
            case "GiveEndProvisioningData":
                guard let cpim = message["cpim"] as? String else {
                    throw KagiError.unavailable("Anisette server omitted cpim during provisioning.")
                }
                let result = try await finishProvisioning(cpim)
                try await AnisetteGenerator.sendJSON(["ptm": result.ptm, "tk": result.tk], to: socketTask)
            case "ProvisioningSuccess":
                guard let encoded = message["adi_pb"] as? String,
                      let data = Data(base64Encoded: encoded),
                      !data.isEmpty else {
                    throw AnisetteGenerator.GenerationError.provisioningStateMissing
                }
                return data
            default:
                let detail = (message["message"] as? String) ?? (message["result"] as? String) ?? "unknown"
                throw KagiError.unavailable("Anisette v3 provisioning failed: \(detail)")
            }
        }
    }
}
