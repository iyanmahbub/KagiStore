// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Signing

/// A compact HTTP response used by the local profile-enrollment protocol and its tests.
public struct UDIDEnrollmentHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let reason: String
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, reason: String, headers: [String: String], body: Data = Data()) {
        self.statusCode = statusCode
        self.reason = reason
        self.headers = headers
        self.body = body
    }
}

/// Temporary loopback server for Apple's iOS Profile Service UDID enrollment flow.
public final class UDIDEnrollmentServer: @unchecked Sendable {
    fileprivate static let maximumRequestSize = 1_048_576
    private let queue = DispatchQueue(label: "com.kagistore.udid-enrollment")
    private let onUDID: @Sendable (String) -> Void
    private var listener: NWListener?
    private var profileData: Data?
    private var startupContinuation: CheckedContinuation<URL, any Error>?

    public init(onUDID: @escaping @Sendable (String) -> Void) {
        self.onUDID = onUDID
    }

    /// Starts listening only on IPv4 loopback and returns the profile download URL.
    public func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.listener == nil else {
                    continuation.resume(throwing: UDIDEnrollmentServerError.alreadyStarted)
                    return
                }
                self.startupContinuation = continuation
                do {
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                        host: NWEndpoint.Host("127.0.0.1"),
                        port: NWEndpoint.Port.any
                    )
                    let listener = try NWListener(using: parameters)
                    listener.newConnectionHandler = { [weak self] connection in
                        guard let self else {
                            connection.cancel()
                            return
                        }
                        self.handle(connection)
                    }
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        self.handleListenerState(state, listener: listener)
                    }
                    self.listener = listener
                    listener.start(queue: self.queue)
                } catch {
                    self.finishStartup(.failure(error))
                }
            }
        }
    }

    /// Stops accepting new requests and releases the temporary listener.
    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.profileData = nil
        }
    }

    /// Builds the Profile Service configuration downloaded by Safari.
    public static func configurationProfile(enrollmentURL: URL) throws -> Data {
        let payload: [String: Any] = [
            "PayloadContent": [
                "URL": enrollmentURL.absoluteString,
                "DeviceAttributes": ["UDID", "PRODUCT", "VERSION", "SERIAL"]
            ],
            "PayloadDisplayName": "KagiStore Device UDID",
            "PayloadIdentifier": "com.kagistore.udid",
            "PayloadType": "Profile Service",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1
        ]
        return try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
    }

    /// Extracts and validates the device identifier from an Apple profile-service plist.
    public static func udid(fromEnrollmentRequest body: Data) -> String? {
        guard let payload = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil),
              let dictionary = payload as? [String: Any],
              let rawUDID = dictionary["UDID"] as? String,
              let normalized = UDIDMatcher.normalizeUDID(rawUDID),
              UDIDMatcher.isSupportedUDID(normalized) else {
            return nil
        }
        return normalized
    }

    /// Creates the app deep link used by HTTPS or local enrollment responders.
    public static func appCallbackURL(for udid: String) -> URL? {
        guard let normalized = UDIDMatcher.normalizeUDID(udid),
              UDIDMatcher.isSupportedUDID(normalized),
              var components = URLComponents(string: "kagistore://udid") else { return nil }
        components.queryItems = [URLQueryItem(name: "udid", value: normalized)]
        return components.url
    }

    /// Creates the 301 handoff to the app for a valid enrollment plist.
    public static func enrollmentResponse(for body: Data) -> UDIDEnrollmentHTTPResponse {
        guard let udid = udid(fromEnrollmentRequest: body),
              let callbackURL = appCallbackURL(for: udid) else {
            return UDIDEnrollmentHTTPResponse(
                statusCode: 400,
                reason: "Bad Request",
                headers: ["Content-Length": "0", "Connection": "close"]
            )
        }
        let location = callbackURL.absoluteString
        return UDIDEnrollmentHTTPResponse(
            statusCode: 301,
            reason: "Moved Permanently",
            headers: ["Location": location, "Content-Length": "0", "Connection": "close"]
        )
    }

    private func handleListenerState(_ state: NWListener.State, listener: NWListener) {
        switch state {
        case .ready:
            guard let port = listener.port else {
                finishStartup(.failure(UDIDEnrollmentServerError.missingPort))
                listener.cancel()
                return
            }
            guard let enrollmentURL = URL(string: "http://127.0.0.1:\(port.rawValue)/enroll"),
                  let profileURL = URL(string: "http://127.0.0.1:\(port.rawValue)/udid.mobileconfig") else {
                listener.cancel()
                finishStartup(.failure(UDIDEnrollmentServerError.invalidURL))
                return
            }
            do {
                profileData = try Self.configurationProfile(enrollmentURL: enrollmentURL)
                finishStartup(.success(profileURL))
            } catch {
                listener.cancel()
                finishStartup(.failure(error))
            }
        case .failed(let error):
            finishStartup(.failure(error))
            listener.cancel()
        case .cancelled:
            finishStartup(.failure(UDIDEnrollmentServerError.cancelled))
        default:
            break
        }
    }

    private func finishStartup(_ result: Result<URL, any Error>) {
        guard let continuation = startupContinuation else { return }
        startupContinuation = nil
        continuation.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        UDIDEnrollmentConnection(connection: connection, queue: queue) { [weak self] request in
            guard let self else { return Self.errorResponse(status: 503, reason: "Service Unavailable") }
            return self.response(for: request)
        }.start()
    }

    private func response(for request: UDIDEnrollmentRequest) -> UDIDEnrollmentHTTPResponse {
        if request.method == "GET", request.path == "/udid.mobileconfig", let profileData {
            return UDIDEnrollmentHTTPResponse(
                statusCode: 200,
                reason: "OK",
                headers: [
                    "Content-Type": "application/x-apple-aspen-config",
                    "Content-Length": String(profileData.count),
                    "Cache-Control": "no-store",
                    "Connection": "close"
                ],
                body: profileData
            )
        }
        if request.method == "POST", request.path == "/enroll" {
            let result = Self.enrollmentResponse(for: request.body)
            if result.statusCode == 301, let udid = Self.udid(fromEnrollmentRequest: request.body) {
                onUDID(udid)
                listener?.cancel()
                listener = nil
                profileData = nil
            }
            return result
        }
        return Self.errorResponse(status: 404, reason: "Not Found")
    }

    private static func errorResponse(status: Int, reason: String) -> UDIDEnrollmentHTTPResponse {
        UDIDEnrollmentHTTPResponse(
            statusCode: status,
            reason: reason,
            headers: ["Content-Length": "0", "Connection": "close"]
        )
    }
}

private enum UDIDEnrollmentServerError: Error {
    case alreadyStarted
    case cancelled
    case missingPort
    case invalidURL
}

private struct UDIDEnrollmentRequest {
    let method: String
    let path: String
    let body: Data
}

private enum UDIDEnrollmentRequestParseResult {
    case incomplete
    case invalid
    case request(UDIDEnrollmentRequest)
}

/// Reads one bounded HTTP request; this temporary endpoint accepts standard Content-Length requests.
private final class UDIDEnrollmentConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handler: @Sendable (UDIDEnrollmentRequest) -> UDIDEnrollmentHTTPResponse
    private var buffer = Data()
    private var finished = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        handler: @escaping @Sendable (UDIDEnrollmentRequest) -> UDIDEnrollmentHTTPResponse
    ) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        receiveNext()
    }

    private func receiveNext() {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1_024
        ) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data { self.buffer.append(data) }
            switch Self.parse(self.buffer) {
            case .request(let request):
                self.send(self.handler(request))
            case .invalid:
                self.send(UDIDEnrollmentHTTPResponse(
                    statusCode: 400,
                    reason: "Bad Request",
                    headers: ["Content-Length": "0", "Connection": "close"]
                ))
            case .incomplete:
                if isComplete || error != nil {
                    self.send(UDIDEnrollmentHTTPResponse(
                        statusCode: 400,
                        reason: "Bad Request",
                        headers: ["Content-Length": "0", "Connection": "close"]
                    ))
                } else {
                    self.receiveNext()
                }
            }
        }
    }

    private func send(_ response: UDIDEnrollmentHTTPResponse) {
        guard !finished else { return }
        finished = true
        var header = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        for (name, value) in response.headers {
            header += "\(name): \(value)\r\n"
        }
        header += "\r\n"
        var data = Data(header.utf8)
        data.append(response.body)
        connection.send(content: data, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }

    private static func parse(_ data: Data) -> UDIDEnrollmentRequestParseResult {
        guard data.count <= UDIDEnrollmentServer.maximumRequestSize,
              let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > UDIDEnrollmentServer.maximumRequestSize ? .invalid : .incomplete
        }
        guard let headerText = String(data: data[..<boundary.lowerBound], encoding: .utf8) else { return .invalid }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count == 3, requestParts[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        guard headers["transfer-encoding"]?.lowercased() != "chunked" else { return .invalid }
        guard let contentLength = Int(headers["content-length"] ?? "0"),
              contentLength >= 0,
              contentLength <= UDIDEnrollmentServer.maximumRequestSize else { return .invalid }
        let bodyStart = boundary.upperBound
        let totalLength = bodyStart + contentLength
        guard data.count >= totalLength else { return .incomplete }
        let target = String(requestParts[1])
        let path = URLComponents(string: target)?.path ?? target
        let body = Data(data[bodyStart..<totalLength])
        return .request(UDIDEnrollmentRequest(method: String(requestParts[0]).uppercased(), path: path, body: body))
    }
}
