//
//  LocalWebDAVServer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Darwin
import Foundation
import Network
import Security

/// Authenticated HTTPS WebDAV inbox for local-network file management.
///
/// The listener is intentionally separate from the loopback OTA install server:
/// it binds to the device's network interfaces, exposes only a dedicated inbox,
/// and requires a password on every request. The existing LocalInstallCA trust
/// profile is required on clients that do not already trust the leaf chain.
public final class LocalWebDAVServer: @unchecked Sendable {
    public static let port: UInt16 = 47618
    public static let maximumHeaderBytes = 16 * 1_024
    public static let maximumUploadBytes: Int64 = 8_589_934_592
    public static let maximumInboxBytes: Int64 = 17_179_869_184
    public static let maximumControlBodyBytes = 1 * 1_024 * 1_024
    public static let maximumDirectoryEntries = 256
    public static let maximumConnections = 8
    public static let maximumLocks = 128

    public enum ServerError: Error, Equatable {
        case invalidConfiguration
        case listenerUnavailable
        case unsafeRoot
        case notRunning
    }

    public struct Event: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let date: Date
        public let method: String
        public let path: String
        public let status: Int
        public let byteCount: Int64

        public init(
            id: UUID = UUID(), date: Date = Date(), method: String, path: String,
            status: Int, byteCount: Int64 = 0
        ) {
            self.id = id
            self.date = date
            self.method = method
            self.path = String(path.prefix(180))
            self.status = status
            self.byteCount = max(0, byteCount)
        }
    }

    private struct Request {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    private struct RequestHead {
        let method: String
        let target: String
        let headers: [String: String]
        let contentLength: Int64
    }

    /// Per-connection parser state. PUT bodies are written incrementally to a
    /// temporary file instead of being accumulated in process memory.
    private final class InboundState: @unchecked Sendable {
        var buffer = Data()
        var head: RequestHead?
        var targetURL: URL?
        var temporaryURL: URL?
        var fileHandle: FileHandle?
        var receivedBytes: Int64 = 0
        var reservedBytes: Int64 = 0
        var timeoutWork: DispatchWorkItem?
    }

    /// FileHandle is confined to the server's serial queue; this wrapper allows
    /// the NWConnection completion callbacks to carry that confinement safely.
    private final class OutboundFileHandle: @unchecked Sendable {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
    }

    private let queue = DispatchQueue(label: "app.kagistore.webdav", qos: .utility)
    private var listener: NWListener?
    private var listenerReady = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var inbound: [ObjectIdentifier: InboundState] = [:]
    private var rootURL: URL?
    private var username = ""
    private var password = ""
    private var onUpload: (@Sendable (URL) -> Void)?
    private var events: [Event] = []
    private var pendingUploads: [String: DispatchWorkItem] = [:]
    private var uploadTargets: Set<String> = []
    private var reservedUploadBytes: Int64 = 0
    private var authWindowStartedAt = Date()
    private var failedAuthAttempts = 0
    private var locks: [String: (token: String, expiresAt: Date)] = [:]
    private var lastFailure: String?

    public init() {}

    public var isRunning: Bool { queue.sync { listenerReady } }
    public var recentEvents: [Event] { queue.sync { Array(events.suffix(100)) } }
    public var failureDescription: String? { queue.sync { lastFailure } }

    /// Starts an HTTPS listener on all local interfaces. Credentials are held
    /// only in memory; callers must keep the password in the Keychain.
    public func start(
        identity: LocalInstallCA.ServerIdentity,
        username: String,
        password: String,
        rootDirectory: URL,
        onUpload: (@Sendable (URL) -> Void)? = nil
    ) throws {
        try queue.sync {
            guard listener == nil else { return }
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (3...64).contains(cleanUser.utf8.count), !cleanUser.contains(":"),
                cleanUser.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                (16...256).contains(password.utf8.count),
                !password.contains("\r"), !password.contains("\n"),
                rootDirectory.isFileURL
            else { throw ServerError.invalidConfiguration }

            let root = rootDirectory.standardizedFileURL
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
                throw ServerError.unsafeRoot
            }
            try cleanupOrphanedUploads(root: root)

            guard let secIdentity = sec_identity_create(identity.identity) else {
                throw ServerError.listenerUnavailable
            }
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            let parameters = NWParameters.tcp
            // Keep the authenticated file service on the local Wi-Fi link;
            // never expose it through a cellular interface.
            parameters.requiredInterfaceType = .wifi
            parameters.defaultProtocolStack.applicationProtocols.insert(tls, at: 0)
            guard let port = NWEndpoint.Port(rawValue: Self.port) else {
                throw ServerError.listenerUnavailable
            }
            let newListener = try NWListener(using: parameters, on: port)
            newListener.service = NWListener.Service(
                name: "KagiStore WebDAV", type: "_webdav._tcp",
                domain: nil, txtRecord: nil)
            self.rootURL = root
            self.username = cleanUser
            self.password = password
            self.onUpload = onUpload
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listenerReady = true
                    self.lastFailure = nil
                case .failed(let error):
                    self.listenerReady = false
                    self.lastFailure = String(describing: error)
                    self.listener = nil
                    for connection in self.connections.values { connection.cancel() }
                case .cancelled:
                    self.listenerReady = false
                default:
                    break
                }
            }
            listenerReady = false
            newListener.start(queue: queue)
            listener = newListener
            lastFailure = nil
        }
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            listenerReady = false
            for key in Array(inbound.keys) { cleanupInbound(key) }
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
            inbound.removeAll()
            rootURL = nil
            username = ""
            password = ""
            pendingUploads.values.forEach { $0.cancel() }
            pendingUploads.removeAll()
            uploadTargets.removeAll()
            reservedUploadBytes = 0
            locks.removeAll()
            onUpload = nil
        }
    }

    deinit { stop() }

    /// Best-effort local IPv4 address for the connection card. The URL is only
    /// a convenience; it does not imply that the peer has trusted the CA.
    public static func localIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        var fallback: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let item = cursor {
            let interface = item.pointee
            defer { cursor = interface.ifa_next }
            guard let address = interface.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET),
                (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else { continue }
            let interfaceName = String(cString: interface.ifa_name)
            guard !interfaceName.hasPrefix("pdp_ip"),
                !interfaceName.hasPrefix("utun"),
                interfaceName != "awdl0"
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(address.pointee.sa_len)
            if getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                guard !value.hasPrefix("169.254.") else { continue }
                if interfaceName == "en0" { return value }
                if fallback == nil { fallback = value }
            }
        }
        return fallback
    }

    public static func serverURL(address: String?) -> URL? {
        guard let address, !address.isEmpty else { return nil }
        return URL(string: "https://\(address):\(port)/")
    }

    /// Decodes and validates a WebDAV path before any filesystem resolution.
    /// Dot segments, backslashes, NULs, oversized names and absolute URLs fail closed.
    public static func safePathComponents(for path: String) -> [String]? {
        guard path.utf8.count <= 2_048,
            let decoded = path.removingPercentEncoding,
            !decoded.contains("\0"), !decoded.contains("\\"),
            !decoded.contains("://")
        else { return nil }
        let components = decoded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count <= 64,
            components.allSatisfy({
                $0 != "." && $0 != ".." && !$0.isEmpty && $0.utf8.count <= 255
            })
        else { return nil }
        return components
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maximumConnections else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        let state = InboundState()
        inbound[key] = state
        armRequestTimeout(connection, state: state)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            if case .cancelled = state, let connection {
                let key = ObjectIdentifier(connection)
                self?.connections.removeValue(forKey: key)
                self?.cleanupInbound(key)
            }
        }
        connection.start(queue: queue)
        receive(connection)
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) {
            [weak self, weak connection] data, _, complete, error in
            guard let self, let connection else { return }
            self.queue.async {
                let key = ObjectIdentifier(connection)
                guard let state = self.inbound[key] else { return }
                self.armRequestTimeout(connection, state: state)
                let chunk = data ?? Data()
                if state.head == nil {
                    state.buffer.append(chunk)
                    guard state.buffer.count <= Self.maximumHeaderBytes + Self.maximumControlBodyBytes else {
                        self.respond(connection, method: "?", path: "/", status: 413, body: Data("Request too large".utf8))
                        return
                    }
                    guard let boundary = state.buffer.range(of: Data("\r\n\r\n".utf8)) else {
                        if state.buffer.count > Self.maximumHeaderBytes || complete || error != nil {
                            self.respond(connection, method: "?", path: "/", status: 400, body: Data("Bad Request".utf8))
                        } else {
                            self.receive(connection)
                        }
                        return
                    }
                    let headerData = Data(state.buffer[..<boundary.lowerBound])
                    guard let headerText = String(data: headerData, encoding: .utf8),
                        let head = self.parseHead(headerText)
                    else {
                        self.respond(connection, method: "?", path: "/", status: 400, body: Data("Bad Request".utf8))
                        return
                    }
                    state.head = head
                    let body = Data(state.buffer[boundary.upperBound...])
                    state.buffer.removeAll(keepingCapacity: false)
                    if head.method == "PUT" {
                        guard self.prepareUpload(connection, head: head, state: state) else { return }
                        if !body.isEmpty, !self.writeUploadChunk(body, connection: connection, state: state) {
                            return
                        }
                        if state.receivedBytes == head.contentLength {
                            self.finishUpload(connection, state: state)
                        } else if complete || error != nil {
                            self.respond(
                                connection, method: head.method, path: head.target, status: 400, body: Data("Incomplete upload".utf8))
                        } else if body.isEmpty,
                            head.headers["expect"]?.lowercased() == "100-continue"
                        {
                            connection.send(
                                content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                                completion: .contentProcessed { [weak self, weak connection] sendError in
                                    guard let self, let connection else { return }
                                    if sendError != nil {
                                        self.respond(
                                            connection, method: head.method, path: head.target, status: 400,
                                            body: Data("Upload connection failed".utf8))
                                    } else {
                                        self.queue.async { self.receive(connection) }
                                    }
                                })
                        } else {
                            self.receive(connection)
                        }
                    } else {
                        guard head.contentLength <= Int64(Self.maximumControlBodyBytes),
                            Int64(body.count) <= head.contentLength
                        else {
                            self.respond(
                                connection, method: head.method, path: head.target, status: 413, body: Data("Request too large".utf8))
                            return
                        }
                        state.buffer = body
                        if Int64(state.buffer.count) == head.contentLength {
                            self.handle(
                                connection,
                                request: Request(
                                    method: head.method, target: head.target,
                                    headers: head.headers, body: state.buffer))
                        } else if complete || error != nil {
                            self.respond(
                                connection, method: head.method, path: head.target, status: 400, body: Data("Incomplete request body".utf8))
                        } else {
                            self.receive(connection)
                        }
                    }
                } else if let head = state.head, head.method == "PUT" {
                    guard self.writeUploadChunk(chunk, connection: connection, state: state) else { return }
                    if state.receivedBytes == head.contentLength {
                        self.finishUpload(connection, state: state)
                    } else if complete || error != nil {
                        self.respond(connection, method: head.method, path: head.target, status: 400, body: Data("Incomplete upload".utf8))
                    } else {
                        self.receive(connection)
                    }
                } else if let head = state.head {
                    state.buffer.append(chunk)
                    if Int64(state.buffer.count) > head.contentLength {
                        self.respond(
                            connection, method: head.method, path: head.target, status: 400, body: Data("Unexpected request bytes".utf8))
                    } else if Int64(state.buffer.count) == head.contentLength {
                        self.handle(
                            connection,
                            request: Request(
                                method: head.method, target: head.target,
                                headers: head.headers, body: state.buffer))
                    } else if complete || error != nil {
                        self.respond(
                            connection, method: head.method, path: head.target, status: 400, body: Data("Incomplete request body".utf8))
                    } else {
                        self.receive(connection)
                    }
                }
            }
        }
    }

    private func parseHead(_ text: String) -> RequestHead? {
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        if lines.dropFirst().contains(where: {
            $0.lowercased().hasPrefix("transfer-encoding:")
        }) {
            return nil
        }
        let parts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, headers[name] == nil else { return nil }
            headers[name] = value
        }
        let rawLength = headers["content-length"] ?? "0"
        guard let length = Int64(rawLength), length >= 0,
            length <= Self.maximumUploadBytes
        else { return nil }
        return RequestHead(
            method: String(parts[0]).uppercased(),
            target: String(parts[1]),
            headers: headers,
            contentLength: length)
    }

    private func prepareUpload(
        _ connection: NWConnection, head: RequestHead, state: InboundState
    ) -> Bool {
        let path = head.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        guard authorized(head.headers["authorization"]) else {
            respond(
                connection, method: head.method, path: path, status: 401,
                body: Data("Authentication required".utf8),
                extra: ["WWW-Authenticate: Basic realm=\"KagiStore WebDAV\""])
            return false
        }
        guard let rootURL else {
            respond(connection, method: head.method, path: path, status: 503, body: Data("Unavailable".utf8))
            return false
        }
        do {
            let target = try resolve(path, root: rootURL, allowRoot: false)
            let request = Request(method: head.method, target: head.target, headers: head.headers, body: Data())
            guard !isLocked(target, request: request),
                (target.deletingLastPathComponent().standardizedFileURL == rootURL
                    || isSafeDirectory(target.deletingLastPathComponent(), root: rootURL))
            else {
                respond(connection, method: head.method, path: path, status: 423, body: Data("Locked or unsafe destination".utf8))
                return false
            }
            if isDirectory(target) {
                respond(connection, method: head.method, path: path, status: 409, body: Data("Destination is a directory".utf8))
                return false
            }
            guard !uploadTargets.contains(target.path) else {
                respond(connection, method: head.method, path: path, status: 423, body: Data("Another upload targets this path".utf8))
                return false
            }
            let existingSize: Int64
            if let values = try? target.resourceValues(forKeys: [.fileSizeKey]),
                let size = values.fileSize
            {
                existingSize = Int64(size)
            } else {
                existingSize = 0
            }
            let currentUsage = max(0, inboxUsage(rootURL) - existingSize)
            guard currentUsage + reservedUploadBytes + head.contentLength <= Self.maximumInboxBytes else {
                respond(connection, method: head.method, path: path, status: 507, body: Data("Remote inbox storage limit reached".utf8))
                return false
            }
            let temporary = target.deletingLastPathComponent()
                .appendingPathComponent(".webdav-\(UUID().uuidString).upload")
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
                respond(connection, method: head.method, path: path, status: 500, body: Data("Cannot stage upload".utf8))
                return false
            }
            state.targetURL = target
            state.temporaryURL = temporary
            state.fileHandle = try FileHandle(forWritingTo: temporary)
            state.reservedBytes = head.contentLength
            reservedUploadBytes += head.contentLength
            uploadTargets.insert(target.path)
            return true
        } catch {
            respond(connection, method: head.method, path: path, status: 403, body: Data("Upload path rejected".utf8))
            return false
        }
    }

    private func writeUploadChunk(
        _ data: Data, connection: NWConnection, state: InboundState
    ) -> Bool {
        guard let head = state.head, let handle = state.fileHandle,
            Int64(data.count) <= head.contentLength - state.receivedBytes
        else {
            respond(connection, method: "PUT", path: state.head?.target ?? "/", status: 400, body: Data("Invalid upload length".utf8))
            return false
        }
        do {
            try handle.write(contentsOf: data)
            state.receivedBytes += Int64(data.count)
            return true
        } catch {
            respond(connection, method: "PUT", path: head.target, status: 500, body: Data("Upload write failed".utf8))
            return false
        }
    }

    private func finishUpload(_ connection: NWConnection, state: InboundState) {
        guard let head = state.head, let target = state.targetURL,
            let temporary = state.temporaryURL, let handle = state.fileHandle,
            state.receivedBytes == head.contentLength
        else {
            respond(connection, method: "PUT", path: state.head?.target ?? "/", status: 400, body: Data("Incomplete upload".utf8))
            return
        }
        do {
            try handle.close()
            state.fileHandle = nil
            let fm = FileManager.default
            let existed = fm.fileExists(atPath: target.path)
            let backup = target.deletingLastPathComponent()
                .appendingPathComponent(".webdav-\(UUID().uuidString).backup")
            if existed { try fm.moveItem(at: target, to: backup) }
            do {
                try fm.moveItem(at: temporary, to: target)
                state.temporaryURL = nil
                if existed { try? fm.removeItem(at: backup) }
            } catch {
                if existed { try? fm.moveItem(at: backup, to: target) }
                throw error
            }
            if state.receivedBytes > 0 { scheduleUpload(target) }
            respond(
                connection, method: "PUT", path: head.target, status: existed ? 204 : 201,
                body: Data(), eventByteCount: state.receivedBytes)
        } catch {
            respond(connection, method: "PUT", path: head.target, status: 500, body: Data("Upload commit failed".utf8))
        }
    }

    private func armRequestTimeout(_ connection: NWConnection, state: InboundState) {
        state.timeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.respond(
                connection, method: state.head?.method ?? "?",
                path: state.head?.target ?? "/", status: 408,
                body: Data("Request timed out".utf8))
        }
        state.timeoutWork = work
        queue.asyncAfter(deadline: .now() + 120, execute: work)
    }

    private func cleanupInbound(_ key: ObjectIdentifier) {
        guard let state = inbound.removeValue(forKey: key) else { return }
        state.timeoutWork?.cancel()
        try? state.fileHandle?.close()
        if let temporary = state.temporaryURL {
            try? FileManager.default.removeItem(at: temporary)
        }
        if let target = state.targetURL {
            uploadTargets.remove(target.path)
        }
        reservedUploadBytes = max(0, reservedUploadBytes - state.reservedBytes)
    }

    /// Returns the byte size of a regular file or a safe directory tree.
    /// A symlink or an excessively large tree is rejected rather than copied.
    private func fileTreeSize(at url: URL) -> Int64? {
        guard
            let rootValues = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]),
            rootValues.isSymbolicLink != true
        else { return nil }
        if rootValues.isRegularFile == true {
            guard let size = rootValues.fileSize else { return nil }
            return Int64(size)
        }
        guard rootValues.isDirectory == true,
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [])
        else { return nil }
        var total: Int64 = 0
        var inspected = 0
        while let item = enumerator.nextObject() as? URL {
            inspected += 1
            if inspected > 10_000 { return nil }
            if isServerTemporaryFile(item.lastPathComponent) { return nil }
            guard
                let values = try? item.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isSymbolicLink != true
            else { return nil }
            if values.isRegularFile == true, let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Interrupted PUTs leave only incomplete staging bytes, never a
    /// committed destination. They can be safely discarded at next startup.
    private func cleanupOrphanedUploads(root: URL) throws {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [])
        else { throw ServerError.unsafeRoot }
        while let item = enumerator.nextObject() as? URL {
            guard isServerTemporaryFile(item.lastPathComponent),
                item.lastPathComponent.hasSuffix(".upload")
            else { continue }
            let values = try item.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else {
                continue
            }
            try FileManager.default.removeItem(at: item)
        }
    }

    private func isServerTemporaryFile(_ name: String) -> Bool {
        guard name.hasPrefix(".webdav-") else { return false }
        let suffix: String
        if name.hasSuffix(".upload") { suffix = ".upload" } else if name.hasSuffix(".backup") { suffix = ".backup" } else { return false }
        let identifier = name.dropFirst(".webdav-".count).dropLast(suffix.count)
        return UUID(uuidString: String(identifier)) != nil
    }

    private func inboxUsage(_ root: URL) -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [])
        else { return Self.maximumInboxBytes }
        var total: Int64 = 0
        var inspected = 0
        while let item = enumerator.nextObject() as? URL {
            inspected += 1
            if inspected > 10_000 { return Self.maximumInboxBytes }
            if isServerTemporaryFile(item.lastPathComponent),
                item.lastPathComponent.hasSuffix(".upload")
            {
                continue
            }
            guard
                let values = try? item.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            else { return Self.maximumInboxBytes }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true {
                guard let size = values.fileSize else { return Self.maximumInboxBytes }
                total += Int64(size)
                if total > Self.maximumInboxBytes { return total }
            }
        }
        return total
    }

    private func handle(_ connection: NWConnection, request: Request) {
        let path = request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        guard authorized(request.headers["authorization"]) else {
            respond(
                connection, method: request.method, path: path, status: 401,
                body: Data("Authentication required".utf8),
                extra: ["WWW-Authenticate: Basic realm=\"KagiStore WebDAV\""])
            return
        }
        guard let rootURL else {
            respond(connection, method: request.method, path: path, status: 503, body: Data("Unavailable".utf8))
            return
        }
        do {
            switch request.method {
            case "OPTIONS":
                respond(
                    connection, method: request.method, path: path, status: 200, body: Data(),
                    extra: [
                        "DAV: 1, 2", "MS-Author-Via: DAV",
                        "Allow: OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, MKCOL, MOVE, COPY, LOCK, UNLOCK",
                    ])
            case "GET", "HEAD":
                let target = try resolve(path, root: rootURL, allowRoot: true)
                if target == rootURL || isDirectory(target) {
                    let html = Data(try directoryHTML(at: target).utf8)
                    respond(
                        connection, method: request.method, path: path, status: 200,
                        body: request.method == "HEAD" ? Data() : html,
                        contentType: "text/html; charset=utf-8",
                        declaredLength: Int64(html.count))
                } else {
                    let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true,
                        let size = values.fileSize, Int64(size) <= Self.maximumUploadBytes
                    else {
                        respond(connection, method: request.method, path: path, status: 413, body: Data("File is too large or unsafe".utf8))
                        return
                    }
                    if request.method == "HEAD" {
                        respond(
                            connection, method: request.method, path: path, status: 200,
                            body: Data(), contentType: Self.mimeType(for: target.pathExtension),
                            declaredLength: Int64(size))
                    } else {
                        sendFileResponse(
                            connection, path: path, fileURL: target,
                            contentType: Self.mimeType(for: target.pathExtension),
                            size: Int64(size))
                    }
                    return
                }
            case "PROPFIND":
                let target = try resolve(path, root: rootURL, allowRoot: true)
                let depth = request.headers["depth"] ?? "1"
                guard depth == "0" || depth == "1" else {
                    respond(connection, method: request.method, path: path, status: 403, body: Data("Depth not supported".utf8))
                    return
                }
                let xml = try propfindXML(target: target, href: path, depth: depth)
                respond(
                    connection, method: request.method, path: path, status: 207,
                    body: Data(xml.utf8), contentType: "application/xml; charset=utf-8")
            case "PUT":
                let target = try resolve(path, root: rootURL, allowRoot: false)
                guard !isLocked(target, request: request) else {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Locked".utf8))
                    return
                }
                guard
                    target.deletingLastPathComponent().standardizedFileURL == rootURL
                        || isSafeDirectory(target.deletingLastPathComponent(), root: rootURL)
                else { throw ServerError.unsafeRoot }
                try request.body.write(to: target, options: .atomic)
                record(method: request.method, path: path, status: 201, bytes: request.body.count)
                if !request.body.isEmpty { scheduleUpload(target) }
                respond(connection, method: request.method, path: path, status: 201, body: Data())
                return
            case "MKCOL":
                let target = try resolve(path, root: rootURL, allowRoot: false)
                guard !isLocked(target, request: request) else {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Locked".utf8))
                    return
                }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                respond(connection, method: request.method, path: path, status: 201, body: Data())
            case "DELETE":
                let target = try resolve(path, root: rootURL, allowRoot: false)
                guard !isLocked(target, request: request),
                    !hasActiveUpload(under: target)
                else {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Locked or upload in progress".utf8))
                    return
                }
                guard FileManager.default.fileExists(atPath: target.path) else {
                    respond(connection, method: request.method, path: path, status: 404, body: Data("Not Found".utf8))
                    return
                }
                try FileManager.default.removeItem(at: target)
                respond(connection, method: request.method, path: path, status: 204, body: Data())
            case "MOVE", "COPY":
                let source = try resolve(path, root: rootURL, allowRoot: false)
                guard let destinationHeader = request.headers["destination"],
                    let destinationPath = Self.destinationPath(
                        destinationHeader, requestHost: request.headers["host"])
                else {
                    respond(
                        connection, method: request.method, path: path, status: 400,
                        body: Data("Destination must be a same-origin HTTPS URL or an absolute inbox path".utf8))
                    return
                }
                let destination = try resolve(destinationPath, root: rootURL, allowRoot: false)
                guard !isLocked(source, request: request), !isLocked(destination, request: request),
                    !hasActiveUpload(under: source), !hasActiveUpload(under: destination)
                else {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Locked or upload in progress".utf8))
                    return
                }
                guard source != destination,
                    !destination.path.hasPrefix(source.path + "/"),
                    !source.path.hasPrefix(destination.path + "/")
                else {
                    respond(connection, method: request.method, path: path, status: 409, body: Data("Invalid source and destination".utf8))
                    return
                }
                guard let sourceSize = fileTreeSize(at: source) else {
                    respond(connection, method: request.method, path: path, status: 403, body: Data("Unsafe source tree".utf8))
                    return
                }
                let fm = FileManager.default
                let overwriteValue = (request.headers["overwrite"] ?? "T").uppercased()
                guard overwriteValue == "T" || overwriteValue == "F" else {
                    respond(connection, method: request.method, path: path, status: 400, body: Data("Invalid Overwrite header".utf8))
                    return
                }
                let overwrite = overwriteValue == "T"
                let existed = fm.fileExists(atPath: destination.path)
                if existed && !overwrite {
                    respond(connection, method: request.method, path: path, status: 412, body: Data("Destination exists".utf8))
                    return
                }
                if request.method == "COPY" {
                    let replacedSize: Int64
                    if existed {
                        guard let measured = fileTreeSize(at: destination) else {
                            respond(connection, method: request.method, path: path, status: 403, body: Data("Unsafe destination tree".utf8))
                            return
                        }
                        replacedSize = measured
                    } else {
                        replacedSize = 0
                    }
                    let projected =
                        max(0, inboxUsage(rootURL) - replacedSize)
                        + reservedUploadBytes + sourceSize
                    guard projected <= Self.maximumInboxBytes else {
                        respond(
                            connection, method: request.method, path: path, status: 507,
                            body: Data("Remote inbox storage limit reached".utf8))
                        return
                    }
                }
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let backup = destination.deletingLastPathComponent()
                    .appendingPathComponent(".webdav-\(UUID().uuidString).backup")
                if existed { try fm.moveItem(at: destination, to: backup) }
                do {
                    if request.method == "MOVE" {
                        try fm.moveItem(at: source, to: destination)
                    } else {
                        try fm.copyItem(at: source, to: destination)
                    }
                    if existed { try? fm.removeItem(at: backup) }
                } catch {
                    if existed { try? fm.moveItem(at: backup, to: destination) }
                    throw error
                }
                if !isDirectory(destination) { scheduleUpload(destination) }
                respond(connection, method: request.method, path: path, status: existed ? 204 : 201, body: Data())
            case "PROPPATCH":
                // Metadata is read-only in the remote inbox; do not claim a
                // property update succeeded when no property store exists.
                respond(connection, method: request.method, path: path, status: 403, body: Data("Properties are read-only".utf8))
            case "LOCK":
                let target = try resolve(path, root: rootURL, allowRoot: true)
                locks = locks.filter { $0.value.expiresAt > Date() }
                guard !hasActiveUpload(under: target) else {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Upload in progress".utf8))
                    return
                }
                guard locks.count < Self.maximumLocks || locks[target.path] != nil else {
                    respond(connection, method: request.method, path: path, status: 503, body: Data("Lock capacity reached".utf8))
                    return
                }
                if let existing = locks[target.path], existing.expiresAt > Date() {
                    respond(connection, method: request.method, path: path, status: 423, body: Data("Locked".utf8))
                    return
                }
                let token = "opaquelocktoken:\(UUID().uuidString)"
                locks[target.path] = (token, Date().addingTimeInterval(60 * 60))
                let xml =
                    "<?xml version=\"1.0\"?><D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock><D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>0</D:depth><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>\(token)</D:href></D:locktoken></D:activelock></D:lockdiscovery></D:prop>"
                respond(
                    connection, method: request.method, path: path, status: 200, body: Data(xml.utf8),
                    contentType: "application/xml", extra: ["Lock-Token: <\(token)>"])
            case "UNLOCK":
                let target = try resolve(path, root: rootURL, allowRoot: true)
                let supplied = (request.headers["lock-token"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                guard let existing = locks[target.path], existing.expiresAt > Date(),
                    supplied == existing.token
                else {
                    respond(connection, method: request.method, path: path, status: 409, body: Data("Lock token mismatch".utf8))
                    return
                }
                locks.removeValue(forKey: target.path)
                respond(connection, method: request.method, path: path, status: 204, body: Data())
            default:
                respond(
                    connection, method: request.method, path: path, status: 405, body: Data("Method Not Allowed".utf8),
                    extra: ["Allow: OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, PROPPATCH, MKCOL, MOVE, COPY, LOCK, UNLOCK"])
            }
        } catch {
            let status: Int
            if let serverError = error as? ServerError, serverError == .unsafeRoot {
                status = 403
            } else if let cocoaError = error as? CocoaError {
                switch cocoaError.code {
                case .fileReadNoSuchFile: status = 404
                case .fileWriteFileExists: status = 409
                case .fileWriteNoPermission: status = 403
                default: status = 400
                }
            } else {
                status = 400
            }
            respond(connection, method: request.method, path: path, status: status, body: Data("Request rejected".utf8))
        }
    }

    private func hasActiveUpload(under url: URL) -> Bool {
        uploadTargets.contains { target in
            target == url.path || target.hasPrefix(url.path + "/")
                || url.path.hasPrefix(target + "/")
        }
    }

    private func isLocked(_ url: URL, request: Request) -> Bool {
        guard let lock = locks[url.standardizedFileURL.path] else { return false }
        guard lock.expiresAt > Date() else {
            locks.removeValue(forKey: url.standardizedFileURL.path)
            return false
        }
        let supplied = request.headers["lock-token"] ?? request.headers["if"] ?? ""
        return !supplied.contains(lock.token)
    }

    /// Coalesces staged/zero-byte writes and MOVE-based uploads. Import only
    /// the final regular file after the client has finished its write sequence.
    private func scheduleUpload(_ url: URL) {
        let key = url.standardizedFileURL.path
        pendingUploads[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingUploads[key] = nil
            guard
                let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size > 0,
                Int64(size) <= Self.maximumUploadBytes
            else { return }
            self.onUpload?(url)
        }
        pendingUploads[key] = work
        queue.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func authorized(_ value: String?) -> Bool {
        let now = Date()
        if now.timeIntervalSince(authWindowStartedAt) >= 60 {
            authWindowStartedAt = now
            failedAuthAttempts = 0
        }
        guard failedAuthAttempts < 20,
            let value, value.hasPrefix("Basic "),
            let data = Data(base64Encoded: String(value.dropFirst(6))),
            let pair = String(data: data, encoding: .utf8),
            let separator = pair.firstIndex(of: ":")
        else {
            failedAuthAttempts += 1
            return false
        }
        let suppliedUser = String(pair[..<separator])
        let suppliedPassword = String(pair[pair.index(after: separator)...])
        let matches =
            Self.constantTimeEquals(suppliedUser, username)
            && Self.constantTimeEquals(suppliedPassword, password)
        if matches {
            failedAuthAttempts = 0
        } else {
            failedAuthAttempts += 1
        }
        return matches
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        var difference = a.count ^ b.count
        for index in 0..<max(a.count, b.count) {
            difference |= Int(index < a.count ? a[index] : 0) ^ Int(index < b.count ? b[index] : 0)
        }
        return difference == 0
    }

    private func resolve(_ path: String, root: URL, allowRoot: Bool) throws -> URL {
        guard let components = Self.safePathComponents(for: path),
            !components.contains(where: { isServerTemporaryFile($0) })
        else {
            throw ServerError.unsafeRoot
        }
        let target = components.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/"),
            allowRoot || target != root
        else { throw ServerError.unsafeRoot }
        var cursor = root
        for component in components {
            cursor.appendPathComponent(component)
            if FileManager.default.fileExists(atPath: cursor.path) {
                let values = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw ServerError.unsafeRoot }
            }
        }
        return target
    }

    private func isSafeDirectory(_ url: URL, root: URL) -> Bool {
        guard url.path.hasPrefix(root.path + "/") else { return false }
        var cursor = root
        let suffix = String(url.path.dropFirst(root.path.count))
        for component in suffix.split(separator: "/") {
            cursor.appendPathComponent(String(component))
            guard isDirectory(cursor),
                (try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            else { return false }
        }
        return true
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func directoryHTML(at directory: URL) throws -> String {
        let items = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ).prefix(Self.maximumDirectoryEntries)
        let rows = items.map { item -> String in
            let name = item.lastPathComponent
            let href = Self.urlEncode(name)
            let isDir = isDirectory(item)
            let label = Self.htmlEscape(name + (isDir ? "/" : ""))
            let action = isDir ? "" : "<button data-delete=\"\(href)\">Delete</button>"
            return "<li><a href=\"\(href)\">\(label)</a> \(action)</li>"
        }.joined()
        return """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>KagiStore WebDAV</title><style>body{font:16px -apple-system,sans-serif;max-width:760px;margin:2rem auto;padding:0 1rem;color:#222}li{padding:.5rem 0}button{margin-left:1rem}small{color:#666}</style></head>
            <body><h1>KagiStore Remote Inbox</h1><p>Authenticated HTTPS file access. Uploads are staged in this inbox; import or install still requires the KagiStore app's normal review and signing flow.</p>
            <form id="upload"><input id="file" type="file" required><button>Upload</button></form><p id="status" role="status"></p><ul>\(rows)</ul>
            <small>Maximum upload: \(Self.maximumUploadBytes / 1_073_741_824) GiB. Inbox storage cap: \(Self.maximumInboxBytes / 1_073_741_824) GiB. Do not share this address or password.</small>
            <script>
            document.getElementById('upload').addEventListener('submit',async e=>{e.preventDefault();const f=document.getElementById('file').files[0];if(!f)return;const r=await fetch('/'+encodeURIComponent(f.name),{method:'PUT',body:f});document.getElementById('status').textContent=r.ok?'Uploaded. Refresh the page to see the file.':'Upload failed: '+r.status;});
            document.querySelectorAll('[data-delete]').forEach(b=>b.addEventListener('click',async()=>{if(confirm('Delete this file?')){const r=await fetch('/'+b.dataset.delete,{method:'DELETE'});if(r.ok)location.reload();}}));
            </script></body></html>
            """
    }

    private func propfindXML(target: URL, href: String, depth: String) throws -> String {
        var items = [target]
        if depth == "1", isDirectory(target) {
            items += try FileManager.default.contentsOfDirectory(
                at: target, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ).prefix(Self.maximumDirectoryEntries)
        }
        let entries = items.map { item -> String in
            let directory = isDirectory(item)
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let modified =
                (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date(timeIntervalSince1970: 0)
            let suffix = directory ? "/" : ""
            let path =
                item == target
                ? href
                : href.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + Self.urlEncode(item.lastPathComponent) + suffix
            return
                "<D:response><D:href>\(Self.xmlEscape(path))</D:href><D:propstat><D:prop><D:displayname>\(Self.xmlEscape(item.lastPathComponent))</D:displayname><D:getcontentlength>\(size)</D:getcontentlength><D:getlastmodified>\(Self.httpDate(modified))</D:getlastmodified><D:resourcetype>\(directory ? "<D:collection/>" : "")</D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">\(entries)</D:multistatus>"
    }

    /// Streams large files to the peer without building a second in-memory
    /// copy of an IPA or archive.
    private func sendFileResponse(
        _ connection: NWConnection, path: String, fileURL: URL,
        contentType: String, size: Int64
    ) {
        cleanupInbound(ObjectIdentifier(connection))
        do {
            let handle = OutboundFileHandle(try FileHandle(forReadingFrom: fileURL))
            let headers = [
                "HTTP/1.1 200 OK",
                "Content-Type: \(contentType)",
                "Content-Length: \(size)",
                "Connection: close",
                "Cache-Control: no-store",
                "X-Content-Type-Options: nosniff",
                "\r\n",
            ]
            record(method: "GET", path: path, status: 200, bytes: Int(min(size, Int64(Int.max))))
            connection.send(
                content: Data(headers.joined(separator: "\r\n").utf8),
                completion: .contentProcessed { [weak self, weak connection] error in
                    guard let self, let connection else {
                        try? handle.handle.close()
                        return
                    }
                    if error != nil {
                        try? handle.handle.close()
                        connection.cancel()
                    } else {
                        self.queue.async {
                            self.sendNextFileChunk(
                                connection, handle: handle, remaining: size, path: path)
                        }
                    }
                })
        } catch {
            respond(connection, method: "GET", path: path, status: 500, body: Data("File read failed".utf8))
        }
    }

    private func sendNextFileChunk(
        _ connection: NWConnection, handle: OutboundFileHandle,
        remaining: Int64, path: String
    ) {
        guard remaining > 0 else {
            try? handle.handle.close()
            connection.cancel()
            return
        }
        do {
            let chunk = try handle.handle.read(upToCount: min(64 * 1_024, Int(remaining))) ?? Data()
            guard !chunk.isEmpty else {
                try? handle.handle.close()
                record(method: "GET", path: path, status: 500, bytes: 0)
                connection.cancel()
                return
            }
            connection.send(
                content: chunk,
                completion: .contentProcessed { [weak self, weak connection] error in
                    guard let self, let connection else {
                        try? handle.handle.close()
                        return
                    }
                    if error != nil {
                        try? handle.handle.close()
                        connection.cancel()
                    } else {
                        self.queue.async {
                            self.sendNextFileChunk(
                                connection, handle: handle,
                                remaining: remaining - Int64(chunk.count), path: path)
                        }
                    }
                })
        } catch {
            try? handle.handle.close()
            record(method: "GET", path: path, status: 500, bytes: 0)
            connection.cancel()
        }
    }

    private func respond(
        _ connection: NWConnection, method: String, path: String, status: Int,
        body: Data, contentType: String = "application/octet-stream",
        declaredLength: Int64? = nil, eventByteCount: Int64? = nil,
        extra: [String] = []
    ) {
        cleanupInbound(ObjectIdentifier(connection))
        let reason = Self.reason(status)
        let length = declaredLength ?? Int64(body.count)
        var headers = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(length)",
            "Connection: close",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff",
        ]
        headers.append(contentsOf: extra)
        headers.append("\r\n")
        let head = Data(headers.joined(separator: "\r\n").utf8)
        var response = head
        if method != "HEAD" { response.append(body) }
        let eventBytes = eventByteCount.map { Int(min($0, Int64(Int.max))) } ?? body.count
        record(method: method, path: path, status: status, bytes: eventBytes)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func record(method: String, path: String, status: Int, bytes: Int) {
        events.append(Event(method: method, path: path, status: status, byteCount: Int64(bytes)))
        events = Array(events.suffix(100))
    }

    /// Accepts an absolute Destination only when it targets this exact HTTPS
    /// authority. WebDAV clients commonly send absolute URLs; silently discarding
    /// a foreign authority would turn a cross-origin request into a local write.
    static func destinationPath(_ header: String, requestHost: String?) -> String? {
        if let components = URLComponents(string: header), components.scheme != nil {
            guard components.scheme?.lowercased() == "https",
                let destinationHost = components.host?.lowercased(),
                let requestHost,
                let requestAuthority = URLComponents(string: "https://\\(requestHost)"),
                requestAuthority.host?.lowercased() == destinationHost,
                components.port == Int(port),
                components.user == nil, components.password == nil,
                components.query == nil, components.fragment == nil
            else { return nil }
            return components.percentEncodedPath
        }
        guard header.hasPrefix("/"), !header.contains("?"), !header.contains("#") else {
            return nil
        }
        return header
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "ipa", "tipa": "application/octet-stream"
        case "plist": "application/x-plist"
        case "zip": "application/zip"
        case "json": "application/json"
        case "txt": "text/plain; charset=utf-8"
        default: "application/octet-stream"
        }
    }

    private static func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    private static func htmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func xmlEscape(_ value: String) -> String {
        htmlEscape(value)
    }

    private static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 207: "Multi-Status"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 408: "Request Timeout"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 412: "Precondition Failed"
        case 413: "Payload Too Large"
        case 423: "Locked"
        case 503: "Service Unavailable"
        case 507: "Insufficient Storage"
        default: "Internal Server Error"
        }
    }
}
