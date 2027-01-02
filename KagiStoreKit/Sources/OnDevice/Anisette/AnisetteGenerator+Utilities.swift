//
//  AnisetteGenerator+Utilities.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

extension AnisetteGenerator {
    // MARK: - Deterministic helpers

    static func endpointURL(_ relativePath: String, under baseURL: URL) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let suffix = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + [basePath, suffix].filter { !$0.isEmpty }.joined(separator: "/")
        return components.url
    }

    static func normalizedBaseURL(_ url: URL) -> URL? {
        let selectedString = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        let concreteURL: URL
        if ["", "auto", "default"].contains(selectedString.lowercased()) {
            guard let resolved = AnisetteServerCatalog.resolvedURL(forSelection: selectedString) else { return nil }
            concreteURL = resolved
        } else {
            concreteURL = url
        }
        guard AnisetteServerCatalog.validatedServerURL(concreteURL.absoluteString) != nil,
            var components = URLComponents(url: concreteURL, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(),
            let host = components.host, !host.isEmpty,
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil
        else {
            return nil
        }
        components.scheme = scheme
        components.host = host.lowercased()
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = path.isEmpty ? "" : "/\(path)"
        return components.url
    }

    static func secureHTTPSURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https",
            let host = components.host?.lowercased(),
            host == "apple.com" || host.hasSuffix(".apple.com"),
            components.port == nil || components.port == 443,
            components.user == nil,
            components.password == nil
        else {
            return nil
        }
        return url
    }

    /// 16-byte identifier used as the machine's Anisette identity.
    public static func randomIdentifierBytes() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
    }

    /// Formats the identifier as an uppercase UUID-shaped device identifier.
    public static func deviceIdentifier(from identifier: Data) -> String {
        let bytes = [UInt8](identifier)
        guard bytes.count >= 16 else { return UUID().uuidString }
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            )
        ).uuidString.lowercased()
    }

    /// SHA-256 of the identifier, rendered as lowercase hex for `X-Apple-I-MD-LU`.
    public static func localUserID(from identifier: Data) -> String {
        CryptoKit.SHA256.hash(data: identifier).map { String(format: "%02x", $0) }.joined()
    }

    /// RFC 3339 timestamp used in `X-Apple-I-Client-Time`.
    public static func iso8601UTC(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    /// Normalizes the routing info field, which v3 servers send as a number.
    public static func routingInfo(from values: [String: Any]) -> String {
        (values["X-Apple-I-MD-RINFO"] as? String)
            ?? (values["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue
            ?? defaultRoutingInfo
    }

    static func jsonObject(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func propertyList(from data: Data) throws -> [String: Any] {
        let trimmed =
            String(bytes: data.prefix(64), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var candidate = data
        if trimmed.hasPrefix("<dict") {
            var wrapped = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\">".utf8)
            wrapped.append(data)
            wrapped.append(Data("</plist>".utf8))
            candidate = wrapped
        }
        if let plist = try? PropertyListSerialization.propertyList(from: candidate, format: nil) as? [String: Any] {
            return plist
        }
        if let json = jsonObject(from: data) {
            return json
        }
        throw AppleIDServiceError.unavailable("Received an unreadable response payload from Apple.")
    }

    static func sendJSON(_ values: [String: String], to task: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: values)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AppleIDServiceError.invalidInput("Unable to serialize WebSocket JSON frame.")
        }
        try await task.send(.string(text))
    }

    static func receiveData(from task: URLSessionWebSocketTask) async throws -> Data {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return Data(text.utf8)
        case .data(let raw):
            return raw
        @unknown default:
            return Data()
        }
    }

    static func receiveJSON(from task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let data = try await receiveData(from: task)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AppleIDServiceError.unavailable("Received malformed JSON from the Anisette WebSocket.")
        }
        return json
    }
}
