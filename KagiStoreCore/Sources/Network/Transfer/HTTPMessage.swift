// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Synchronization

/// One parsed HTTP/1.1 request line and its headers.
public struct HTTPRequestHead: Sendable, Equatable {
    public let method: String
    public let target: String
    public let headers: [String: String]

    public init(method: String, target: String, headers: [String: String]) {
        self.method = method
        self.target = target
        self.headers = headers
    }

    /// Parses a header block terminated by a blank line.
    public static func parse(_ source: String) -> HTTPRequestHead? {
        let lines = source.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let fields = requestLine.split(separator: " ")
        guard fields.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return HTTPRequestHead(method: String(fields[0]).uppercased(), target: String(fields[1]), headers: headers)
    }

    /// Case-insensitive header lookup used by the transfer consoles.
    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

/// A response status and body carried through `throw` for the local listeners.
public struct HTTPFailure: Error, Equatable, Sendable {
    public let status: Int
    public let message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }
}

/// Serializes an HTTP/1.1 response with a fixed-length body.
public enum HTTPResponseWriter {
    public static func data(
        status: Int,
        headers: [String: String] = [:],
        body: Data,
        contentLength: Int? = nil
    ) -> Data {
        var lines = ["HTTP/1.1 \(status) \(reasonPhrase(status))",
                                                        "Content-Length: \(contentLength ?? body.count)",
                                                        "Connection: close"]
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            lines.append("\(name): \(value)")
        }
        lines.append("\r\n")
        var output = Data(lines.joined(separator: "\r\n").utf8)
        if !body.isEmpty { output.append(body) }
        return output
    }

    public static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 207: "Multi-Status"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 412: "Precondition Failed"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 431: "Request Header Fields Too Large"
        default: "Internal Server Error"
        }
    }
}

/// Resolves request targets inside one transfer root without allowing traversal.
public struct TransferPathGuard: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    public struct ResolvedTarget: Sendable {
        public let url: URL
        public let relativePath: String
        public let components: [String]
    }

    /// Decodes a request target (absolute or origin-form) into a guarded file URL.
    public func resolve(_ target: String) throws -> ResolvedTarget {
        let decodedPath: String
        if let url = URL(string: target), url.scheme != nil {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw HTTPFailure(status: 400, message: "Invalid request target")
            }
            decodedPath = components.percentEncodedPath.removingPercentEncoding ?? components.path
        } else {
            guard let components = URLComponents(string: target) else {
                throw HTTPFailure(status: 400, message: "Invalid request path")
            }
            decodedPath = components.percentEncodedPath.removingPercentEncoding ?? components.path
        }
        guard !decodedPath.contains("\\"), !decodedPath.contains("\0") else {
            throw HTTPFailure(status: 400, message: "Invalid request path")
        }
        let parts = decodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else {
            throw HTTPFailure(status: 403, message: "Path traversal is not allowed")
        }
        let resolved = parts.reduce(root) { directory, component in
            directory.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else {
            throw HTTPFailure(status: 403, message: "Path is outside the transfer directory")
        }
        return ResolvedTarget(url: resolved, relativePath: parts.joined(separator: "/"), components: parts)
    }
}

/// Compares two byte strings without leaking their first differing index.
public enum ConstantTimeComparison {
    public static func equal(_ lhs: Data, _ rhs: Data) -> Bool {
        var difference = UInt8(lhs.count == rhs.count ? 0 : 1)
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            difference |= left ^ right
        }
        return difference == 0
    }
}

/// Tracks keys whose foreground work must not overlap.
/// All access to the key set is guarded by `lock`.
public final class SingleFlightRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var running = Set<String>()

    public init() {}

    /// Attempts to claim `key`; returns false when work is already in flight.
    public func begin(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running.insert(key).inserted
    }

    public func end(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        _ = running.remove(key)
    }

    public func isRunning(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running.contains(key)
    }

    /// Claims `key` for the duration of `operation`, returning nil when it is busy.
    public func run<T>(_ key: String, operation: () async throws -> T) async rethrows -> T? {
        guard begin(key) else { return nil }
        defer { end(key) }
        return try await operation()
    }
}
