// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
@preconcurrency import Network
import Security

/// Serves Apple's Profile Service payload on loopback and persists the UDID returned by Settings.
public actor LocalUDIDProfileServer {
    public typealias UDIDHandler = @Sendable (String) async throws -> Void

    private let queue: DispatchQueue
    private let applicationScheme: String
    private let profileHost: String
    private let tlsIdentity: sec_identity_t
    private let applicationName: String
    private let applicationBundleIdentifier: String
    private let onUDID: UDIDHandler
    private var listener: NWListener?
    private var readyContinuation: CheckedContinuation<UInt16, any Error>?
    private var listenerPort: UInt16?

    public init(
        applicationScheme: String,
        profileHost: String,
        tlsIdentity: sec_identity_t,
        applicationName: String,
        applicationBundleIdentifier: String,
        onUDID: @escaping UDIDHandler
    ) {
        self.applicationScheme = applicationScheme
        self.profileHost = profileHost
        self.tlsIdentity = tlsIdentity
        self.applicationName = applicationName
        self.applicationBundleIdentifier = applicationBundleIdentifier
        queue = DispatchQueue(label: "\(applicationBundleIdentifier).udid-profile-service")
        self.onUDID = onUDID
    }

    public func start() async throws -> URL {
        if let listenerPort, let url = profileURL(port: listenerPort) { return url }
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(
            tlsOptions.securityProtocolOptions,
            .TLSv12
        )
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, tlsIdentity)
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        let createdListener = try NWListener(using: parameters, on: .any)
        listener = createdListener
        createdListener.newConnectionHandler = { [weak self] connection in
            Task { await self?.serve(connection) }
        }
        createdListener.stateUpdateHandler = { [weak self] state in
            Task { await self?.listenerStateChanged(state) }
        }
        let port = try await withCheckedThrowingContinuation { continuation in
            readyContinuation = continuation
            createdListener.start(queue: queue)
        }
        guard listener === createdListener, let url = profileURL(port: port) else {
            stop()
            throw KagiError.unavailable("The local UDID Profile Service did not start correctly.")
        }
        return url
    }

    public func stop() {
        readyContinuation?.resume(throwing: KagiError.unavailable("UDID profile enrollment was stopped."))
        readyContinuation = nil
        listener?.cancel()
        listener = nil
        listenerPort = nil
    }

    private func profileURL(port: UInt16) -> URL? {
        Self.endpoint(host: profileHost, port: port, path: "/udid.mobileconfig")
    }

    private static func endpoint(host: String, port: UInt16, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = Int(port)
        components.path = path
        return components.url
    }

    private func listenerStateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener?.port?.rawValue, let continuation = readyContinuation else { return }
            listenerPort = port
            readyContinuation = nil
            continuation.resume(returning: port)
        case .failed(let error):
            readyContinuation?.resume(throwing: error)
            readyContinuation = nil
            listenerPort = nil
            listener = nil
        case .cancelled:
            listenerPort = nil
        default:
            break
        }
    }

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }
        do {
            let request = try await receiveHTTPRequest(from: connection)
            let parts = (request.header.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            guard parts.count >= 2 else {
                try await send(status: "400 Bad Request", headers: [:], body: Data(), on: connection)
                return
            }
            let path = parts[1].split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            switch (String(parts[0]), path) {
            case ("GET", "/udid.mobileconfig"):
                try await serveProfile(on: connection)
            case ("POST", "/udid/callback"):
                try await serveEnrollment(request.body, on: connection)
            default:
                try await send(status: "404 Not Found", headers: [:], body: Data(), on: connection)
            }
        } catch {
            try? await send(status: "400 Bad Request", headers: [:], body: Data(), on: connection)
        }
    }

    private func serveProfile(on connection: NWConnection) async throws {
        guard let port = listenerPort,
              let serviceURL = Self.endpoint(host: profileHost, port: port, path: "/udid/callback") else {
            try await send(status: "503 Service Unavailable", headers: [:], body: Data(), on: connection)
            return
        }
        let profile = try Self.profileServicePayload(
            serviceURL: serviceURL,
            applicationName: applicationName,
            applicationBundleIdentifier: applicationBundleIdentifier
        )
        try await send(
            status: "200 OK",
            headers: Self.profileResponseHeaders,
            body: profile,
            on: connection
        )
    }

    private func serveEnrollment(_ body: Data, on connection: NWConnection) async throws {
        guard let udid = Self.udid(fromDeviceAttributes: body),
              let redirect = Self.redirectURL(forUDID: udid, applicationScheme: applicationScheme) else {
            try await send(
                status: "400 Bad Request",
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("Missing or invalid UDID".utf8),
                on: connection
            )
            return
        }
        try await send(
            status: "301 Moved Permanently",
            headers: Self.redirectResponseHeaders(for: redirect),
            body: Data(),
            on: connection
        )
        try await onUDID(udid)
        // The Settings callback is one-shot; release the loopback listener as soon as it returns.
        stop()
    }

    private func receiveHTTPRequest(from connection: NWConnection) async throws -> HTTPRequest {
        var bytes = Data()
        while bytes.count <= 1_048_576 {
            let chunk = try await receiveChunk(from: connection)
            guard !chunk.isEmpty else { throw KagiError.invalidInput("The Profile Service request was empty.") }
            bytes.append(chunk)
            if let request = Self.parseHTTPRequest(bytes), request.isComplete { return request }
        }
        throw KagiError.invalidInput("The Profile Service request exceeded its size limit.")
    }

    private func receiveChunk(from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if isComplete, data == nil {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: data ?? Data())
                }
            }
        }
    }

    private func send(status: String, headers: [String: String], body: Data, on connection: NWConnection) async throws {
        let response = Self.httpResponse(status: status, headers: headers, body: body)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: response, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: ()) }
            })
        }
    }

    static let profileResponseHeaders = [
        "Content-Type": "application/x-apple-aspen-config; charset=utf-8",
        "Content-Disposition": "attachment; filename=\"udid.mobileconfig\"",
        "Cache-Control": "no-store"
    ]

    static func redirectResponseHeaders(for redirect: URL) -> [String: String] {
        ["Location": redirect.absoluteString, "Cache-Control": "no-store"]
    }

    static func httpResponse(status: String, headers: [String: String], body: Data) -> Data {
        var response = Data("HTTP/1.1 \(status)\r\n".utf8)
        response.append(Data("Content-Length: \(body.count)\r\nConnection: close\r\n".utf8))
        for (name, value) in headers { response.append(Data("\(name): \(value)\r\n".utf8)) }
        response.append(Data("\r\n".utf8))
        response.append(body)
        return response
    }

    private struct HTTPRequest {
        let header: String
        let body: Data
        let isComplete: Bool
    }

    private static func parseHTTPRequest(_ bytes: Data) -> HTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let boundary = bytes.range(of: separator),
              let header = String(data: bytes[..<boundary.lowerBound], encoding: .utf8) else { return nil }
        let contentLength = header.components(separatedBy: "\r\n").dropFirst()
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") }
            ?? 0
        guard (0...1_000_000).contains(contentLength) else { return nil }
        let start = boundary.upperBound
        let available = bytes.count - start
        let count = min(contentLength, available)
        return HTTPRequest(
            header: header,
            body: bytes.subdata(in: start..<(start + count)),
            isComplete: available >= contentLength
        )
    }

    static func profileServicePayload(
        serviceURL: URL,
        applicationName: String,
        applicationBundleIdentifier: String
    ) throws -> Data {
        guard serviceURL.scheme?.lowercased() == "https", serviceURL.host != nil else {
            throw KagiError.invalidInput("The Profile Service callback must use a trusted HTTPS host.")
        }
        let payloadUUID = UUID().uuidString.uppercased()
        let profile: [String: Any] = [
            "PayloadType": "Profile Service",
            "PayloadVersion": 1,
            "PayloadUUID": payloadUUID,
            "PayloadIdentifier": "\(applicationBundleIdentifier).profile-service",
            "PayloadDisplayName": "\(applicationName) Device UDID",
            "PayloadOrganization": applicationName,
            "PayloadDescription": "Retrieves this device's UDID for provisioning profile registration.",
            "PayloadContent": [
                "URL": serviceURL.absoluteString,
                "DeviceAttributes": ["UDID", "PRODUCT", "VERSION", "SERIAL"]
            ] as [String: Any]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    static func udid(fromDeviceAttributes data: Data) -> String? {
        let xmlStart = data.range(of: Data("<?xml".utf8))?.lowerBound
            ?? data.range(of: Data("<plist".utf8))?.lowerBound
        guard let xmlStart else { return nil }
        let xmlRemainder = Data(data[xmlStart...])
        guard let plistEnd = xmlRemainder.range(of: Data("</plist>".utf8)) else { return nil }
        let plistData = Data(xmlRemainder[..<plistEnd.upperBound])
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let candidate = findUDID(in: plist),
              let normalized = UDIDMatcher.normalizeUDID(candidate),
              UDIDMatcher.isSupportedUDID(normalized) else { return nil }
        return normalized
    }

    private static func findUDID(in value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            if let value = dictionary.first(where: { ["udid", "uniquedeviceid"].contains($0.key.lowercased()) })?.value,
               let udid = value as? String { return udid }
            for nested in dictionary.values {
                if let udid = findUDID(in: nested) { return udid }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let udid = findUDID(in: nested) { return udid }
            }
        }
        return nil
    }

    static func redirectURL(forUDID udid: String, applicationScheme: String) -> URL? {
        guard let normalized = UDIDMatcher.normalizeUDID(udid),
              UDIDMatcher.isSupportedUDID(normalized) else { return nil }
        var components = URLComponents()
        components.scheme = applicationScheme
        components.host = "udid"
        components.queryItems = [URLQueryItem(name: "udid", value: normalized)]
        return components.url
    }
}
