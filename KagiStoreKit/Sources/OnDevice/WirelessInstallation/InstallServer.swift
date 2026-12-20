import Foundation
import Network
import Security

/// Loopback server that hands a signed package to the system installer.
///
/// Over-the-air installs fetch the manifest and package over HTTPS; with
/// no public host involved, this listener serves both from the device
/// itself. A per-install token gates every request, the TLS listener
/// presents the certificate `LocalInstallCA` issues, and a plain sibling
/// listener keeps loopback diagnostics possible without the trust step.
public final class InstallServer: @unchecked Sendable {
    /// TLS port the system installer is pointed at.
    public static let tlsPort: UInt16 = 47616
    /// Plain port for local diagnostics only.
    public static let plainPort: UInt16 = 47617

    public enum ServerError: Error, Equatable {
        case tlsUnavailable
    }

    /// What the server is offering during one install.
    public struct ServedPackage: Sendable {
        public let packageURL: URL
        public let manifestData: Data
        public let token: String

        public init(packageURL: URL, manifestData: Data,
                    token: String = ServedPackage.newToken()) {
            self.packageURL = packageURL
            self.manifestData = manifestData
            self.token = token
        }

        /// An unguessable token for a single install.
        public static func newToken() -> String {
            UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }

    /// One recorded request, newest last.
    public struct Event: Equatable, Sendable {
        public let date: Date
        public let path: String
        public let status: Int
    }

    private let queue = DispatchQueue(label: "com.kagistore.install-server")
    private var tlsListener: NWListener?
    private var plainListener: NWListener?
    private var connections: [NWConnection] = []
    private var package: ServedPackage?
    private var eventLog: [Event] = []

    public init() {}

    public var isRunning: Bool {
        queue.sync { tlsListener != nil || plainListener != nil }
    }

    public var servedPackage: ServedPackage? {
        queue.sync { package }
    }

    /// Recent request log, for the diagnostics export.
    public var recentEvents: [Event] {
        Array(queue.sync { eventLog.suffix(50) })
    }

    /// The manifest URL to hand to `itms-services` for a token.
    public static func manifestURL(token: String) -> URL? {
        URL(string: "https://127.0.0.1:\(tlsPort)/manifest.plist?token=\(token)")
    }

    /// The package URL the manifest should name for a token.
    public static func packageURL(token: String) -> URL? {
        URL(string: "https://127.0.0.1:\(tlsPort)/app.ipa?token=\(token)")
    }

    /// Starts both listeners. Safe to call again; a running server is
    /// left as-is so an install in flight is not disturbed.
    public func start(identity: SecIdentity) throws {
        try queue.sync {
            if tlsListener != nil { return }
            guard let secIdentity = sec_identity_create(identity) else {
                throw ServerError.tlsUnavailable
            }
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(
                tlsOptions.securityProtocolOptions, secIdentity)
            tlsListener = try makeListener(port: Self.tlsPort, tls: tlsOptions)
            plainListener = try? makeListener(port: Self.plainPort, tls: nil)
        }
    }

    /// Publishes the package for the next install requests.
    public func serve(_ served: ServedPackage) {
        queue.sync { package = served }
    }

    /// Stops serving and closes every connection.
    public func stop() {
        queue.sync { stopLocked() }
    }

    private func stopLocked() {
        tlsListener?.cancel()
        tlsListener = nil
        plainListener?.cancel()
        plainListener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        package = nil
    }

    private func makeListener(port: UInt16,
                              tls: NWProtocolTLS.Options?) throws -> NWListener {
        let parameters = NWParameters.tcp
        if let tls {
            parameters.defaultProtocolStack.applicationProtocols.insert(tls,
                                                                        at: 0)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let listener = try? NWListener(using: parameters, on: nwPort) else {
            throw ServerError.tlsUnavailable
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.record(path: "listener:\(port)", status: 0)
                self?.logLine("listener on \(port) failed: \(error)")
            }
        }
        listener.start(queue: queue)
        return listener
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 32 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            self.queue.async {
                var buffer = buffer
                if let data { buffer.append(data) }
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = Data(buffer[..<range.lowerBound])
                    self.handle(connection, request: head)
                } else if complete || error != nil || buffer.count > 16_384 {
                    self.respond(connection, path: "-", status: 400,
                                 body: Data("Bad Request".utf8),
                                 contentType: "text/plain")
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    /// The response the server owes for a request target: the whole
    /// token and routing decision, without a live connection, so the
    /// rules that guard the loopback can be tested on their own.
    public struct RoutedResponse: Equatable, Sendable {
        /// Path without the query, as recorded in the event log.
        public let path: String
        public let status: Int
        public let body: Data
        public let contentType: String
    }

    /// Routes a request target against the package currently served.
    /// The token is checked first: without it — or with the wrong one
    /// — nothing, not even the manifest, is revealed.
    public static func route(target: String,
                             served: ServedPackage?) -> RoutedResponse {
        let segments = target.split(separator: "?", maxSplits: 1)
        let path = String(segments[0])
        let query = segments.count > 1 ? String(segments[1]) : ""
        let token = query.split(separator: "&").compactMap { item -> String? in
            let pair = item.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0] == "token" else { return nil }
            return String(pair[1])
        }.first
        guard let served, let token, token == served.token else {
            return RoutedResponse(path: path, status: 403,
                                  body: Data("Forbidden".utf8),
                                  contentType: "text/plain")
        }
        switch path {
        case "/manifest.plist":
            return RoutedResponse(path: path, status: 200,
                                  body: served.manifestData,
                                  contentType: "application/x-plist")
        case "/app.ipa":
            // Loopback only: one package read per request keeps the
            // implementation small at the cost of a transient buffer.
            guard let body = try? Data(contentsOf: served.packageURL) else {
                return RoutedResponse(path: path, status: 500,
                                      body: Data("Package Unavailable".utf8),
                                      contentType: "text/plain")
            }
            return RoutedResponse(path: path, status: 200, body: body,
                                  contentType: "application/octet-stream")
        default:
            return RoutedResponse(path: path, status: 404,
                                  body: Data("Not Found".utf8),
                                  contentType: "text/plain")
        }
    }

    private func handle(_ connection: NWConnection, request: Data) {
        guard let firstLine = String(data: request, encoding: .utf8)?
            .components(separatedBy: "\r\n").first else {
            respond(connection, path: "-", status: 400,
                    body: Data("Bad Request".utf8), contentType: "text/plain")
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            respond(connection, path: "-", status: 405,
                    body: Data("Method Not Allowed".utf8),
                    contentType: "text/plain")
            return
        }
        let routed = Self.route(target: String(parts[1]), served: package)
        respond(connection, path: routed.path, status: routed.status,
                body: routed.body, contentType: routed.contentType)
    }

    private func respond(_ connection: NWConnection, path: String,
                         status: Int, body: Data, contentType: String) {
        record(path: path, status: status)
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        default: reason = "Error"
        }
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        var message = Data(head.utf8)
        message.append(body)
        connection.send(content: message,
                        completion: .contentProcessed { _ in
                            connection.cancel()
                        })
    }

    private func record(path: String, status: Int) {
        queue.async {
            self.eventLog.append(Event(date: Date(), path: path, status: status))
            if self.eventLog.count > 200 {
                self.eventLog.removeFirst(self.eventLog.count - 200)
            }
        }
    }

    private func logLine(_ message: String) {
        StoreLog.shared.info("install-server", message)
    }
}
