// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
@preconcurrency import Network
import KagiStoreNetwork

/// In-app Profile Service that binds only to loopback and returns Apple Settings to KagiStore.
actor UDIDEnrollmentServer {
    typealias UDIDHandler = @Sendable (String) async throws -> Void

    private let queue = DispatchQueue(label: "com.kagistore.udid-enrollment")
    private let onUDID: UDIDHandler
    private var listener: NWListener?
    private var readyContinuation: CheckedContinuation<UInt16, any Error>?
    private var listenerPort: UInt16?

    init(onUDID: @escaping UDIDHandler) {
        self.onUDID = onUDID
    }

    func start() async throws -> URL {
        if let listenerPort, let url = URL(string: "http://localhost:\(listenerPort)/udid.mobileconfig") {
            return url
        }
        var parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: .any
        )
        let createdListener = try NWListener(using: parameters, on: .any)
        listener = createdListener
        createdListener.newConnectionHandler = { [weak self] connection in
            Task { await self?.serve(connection) }
        }
        createdListener.stateUpdateHandler = { [weak self] state in
            Task { await self?.listenerStateChanged(state) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            readyContinuation = continuation
            createdListener.start(queue: queue)
        }
        guard listener === createdListener,
              let profileURL = URL(string: "http://localhost:\(port)/udid.mobileconfig") else {
            await stop()
            throw KagiError.unavailable("The local UDID Profile Service did not start correctly.")
        }
        return profileURL
    }

    func stop() {
        readyContinuation?.resume(throwing: KagiError.unavailable("UDID enrollment was stopped."))
        readyContinuation = nil
        listener?.cancel()
        listener = nil
        listenerPort = nil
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
            let line = request.header.components(separatedBy: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else {
                try await send(status: "400 Bad Request", headers: [:], body: Data(), on: connection)
                return
            }
            switch (parts[0], parts[1]) {
            case ("GET", "/udid.mobileconfig"):
                let profile = try Self.profileServicePayload(port: listenerPort ?? 0)
                try await send(
                    status: "200 OK",
                    headers: [
                        "Content-Type": "application/x-apple-aspen-config",
                        "Content-Disposition": "attachment; filename=udid.mobileconfig",
                        "Cache-Control": "no-store"
                    ],
                    body: profile,
                    on: connection
                )
            case ("POST", "/enroll"):
                guard let udid = UDIDEnrollmentPayloadParser.udid(from: request.body) else {
                    try await send(
                        status: "400 Bad Request",
                        headers: [:],
                        body: Data("Missing or invalid UDID".utf8),
                        on: connection
                    )
                    return
                }
                try await onUDID(udid)
                let callback = "kagistore://udid?udid=\(udid)"
                try await send(
                    status: "301 Moved Permanently",
                    headers: ["Location": callback, "Cache-Control": "no-store"],
                    body: Data(),
                    on: connection
                )
            default:
                try await send(status: "404 Not Found", headers: [:], body: Data(), on: connection)
            }
        } catch {
            try? await send(status: "400 Bad Request", headers: [:], body: Data(), on: connection)
        }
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
        var response = Data("HTTP/1.1 \(status)\r\n".utf8)
        response.append(Data("Content-Length: \(body.count)\r\nConnection: close\r\n".utf8))
        for (name, value) in headers { response.append(Data("\(name): \(value)\r\n".utf8)) }
        response.append(Data("\r\n".utf8))
        response.append(body)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: response, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            })
        }
    }

    private static func profileServicePayload(port: UInt16) throws -> Data {
        let payloadID = UUID().uuidString
        let service: [String: Any] = [
            "PayloadDescription": "Enroll this device with KagiStore to retrieve its UDID.",
            "PayloadDisplayName": "KagiStore Device Identification",
            "PayloadIdentifier": "com.kagistore.udid.enrollment.\(payloadID)",
            "PayloadOrganization": "KagiStore",
            "PayloadType": "Profile Service",
            "PayloadUUID": payloadID,
            "PayloadVersion": 1,
            "URL": "http://localhost:\(port)/enroll",
            "DeviceAttributes": ["UDID", "PRODUCT", "VERSION", "SERIAL"]
        ]
        let profile: [String: Any] = [
            "PayloadContent": service,
            "PayloadDescription": "Temporarily identify this device for KagiStore.",
            "PayloadDisplayName": "KagiStore UDID Detection",
            "PayloadIdentifier": "com.kagistore.udid.profile.\(payloadID)",
            "PayloadOrganization": "KagiStore",
            "PayloadRemovalDisallowed": false,
            "PayloadType": "Configuration",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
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
        let headerLines = header.components(separatedBy: "\r\n")
        let contentLength = headerLines.dropFirst().first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") }
            ?? 0
        guard contentLength >= 0, contentLength <= 1_000_000 else { return nil }
        let bodyStart = boundary.upperBound
        let availableBody = bytes.count - bodyStart
        let bodyCount = min(contentLength, availableBody)
        let body = bytes.subdata(in: bodyStart..<(bodyStart + bodyCount))
        return HTTPRequest(header: header, body: body, isComplete: availableBody >= contentLength)
    }
}
