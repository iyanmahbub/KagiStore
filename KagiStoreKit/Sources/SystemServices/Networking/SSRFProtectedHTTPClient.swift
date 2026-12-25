//
//  SSRFProtectedHTTPClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Security)
    import Security
#endif
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
#if canImport(Network)
    import Network
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A numeric endpoint selected from one DNS answer set. The connection layer
/// receives this value directly; it never resolves the URL hostname again.
public struct PinnedIPAddress: Hashable, Sendable, CustomStringConvertible {
    public enum Family: Hashable, Sendable { case ipv4, ipv6 }

    public let family: Family
    public let bytes: [UInt8]
    public let description: String

    public init(numericAddress: String) throws {
        if let bytes = Self.parseIPv4(numericAddress) {
            family = .ipv4
            self.bytes = bytes
            description = numericAddress
        } else if let (bytes, canonical) = Self.parseIPv6(numericAddress) {
            family = .ipv6
            self.bytes = bytes
            description = canonical
        } else {
            throw SSRFNetworkError.invalidAddress
        }
    }

    /// Rejects all special-use, non-global, transition, and mapped forms that
    /// could route to a private or local destination.
    public var isPublicInternetAddress: Bool {
        switch family {
        case .ipv4:
            return Self.isPublicIPv4(bytes)
        case .ipv6:
            if bytes.count != 16 { return false }
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return Self.isPublicIPv4(Array(bytes[12..<16]))
            }
            if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xff, bytes[3] == 0x9b,
                bytes[4..<12].allSatisfy({ $0 == 0 })
            {
                return Self.isPublicIPv4(Array(bytes[12..<16]))
            }
            guard bytes[0] & 0xe0 == 0x20 else { return false } // Global unicast 2000::/3 only.
            if bytes[0] == 0x20, bytes[1] == 0x01 {
                let secondNetworkByte = bytes[2] & 0xfe
                if secondNetworkByte == 0x00 { return false } // IETF protocol assignments (2001::/23).
                if bytes[2] == 0x0d, bytes[3] == 0xb8 { return false } // Documentation.
            }
            if bytes[0] == 0x20, bytes[1] == 0x02 { return false } // 6to4 embeds IPv4.
            if bytes[0] == 0x3f, bytes[1] == 0xff, bytes[2] & 0xf0 == 0 {
                return false // Documentation (3fff::/20).
            }
            if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xff, bytes[3] == 0x9b,
                bytes[4] == 0x00, bytes[5] == 0x01
            {
                return false // Local-use NAT64 prefix.
            }
            return true
        }
    }

    private static func isPublicIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        let a = Int(bytes[0]), b = Int(bytes[1]), c = Int(bytes[2]), d = Int(bytes[3])
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) { return false } // Shared address space.
        if a == 169 && b == 254 { return false } // Link-local and cloud metadata.
        if a == 172 && (16...31).contains(b) { return false }
        if a == 192 && b == 168 { return false }
        if a == 192 && b == 0 { return false }
        if a == 192 && b == 2 { return false } // Documentation.
        if a == 192 && b == 88 && c == 99 { return false } // Deprecated 6to4 relay.
        if a == 198 && (18...19).contains(b) { return false } // Benchmarking.
        if a == 198 && b == 51 && c == 100 { return false }
        if a == 203 && b == 0 && c == 113 { return false }
        if a == 168 && b == 63 && c == 129 && d == 16 { return false } // Azure platform endpoint.
        if a == 255 && b == 255 && c == 255 && d == 255 { return false }
        return true
    }

    private static func parseIPv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                let value = UInt8(part)
            else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    private static func parseIPv6(_ text: String) -> ([UInt8], String)? {
        var address = in6_addr()
        let result = text.withCString { inet_pton(AF_INET6, $0, &address) }
        guard result == 1 else { return nil }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        return (bytes, text)
    }
}

public enum SSRFNetworkError: Error, Equatable, Sendable {
    case invalidAddress
    case noPublicAddress
    case mixedPublicAndProhibitedAnswers
    case prohibitedAddress
    case resolverFailure
    case resolverTimedOut
    case tooManyResolutions
    case connectionFailure
    case connectionTimedOut
    case malformedHTTPResponse
    case responseTooLarge
    case redirectRejected
    case redirectLoop
    case tooManyRedirects
    case unsupportedRequest
    case cancelled
}

/// Injectable resolver seam used by the request policy and deterministic tests.
public protocol PublicDNSResolving: Sendable {
    func resolve(host: String) async throws -> [PinnedIPAddress]
}

/// Injectable socket seam. `address` is the exact numeric DNS result the
/// policy checked; implementations must connect to it without another lookup.
public protocol PinnedHTTPRequestTransacting: Sendable {
    func execute(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse
}

/// Security policy around an address-pinned transport. Each redirect is
/// canonicalized, DNS-resolved once, checked in full, and connected to one of
/// those exact addresses. A mixed public/private answer set is rejected.
public final class SSRFProtectedHTTPClient: HTTPClient, @unchecked Sendable {
    private let resolver: any PublicDNSResolving
    private let transactor: any PinnedHTTPRequestTransacting
    private let maximumRedirects: Int
    private let timeout: Duration
    private let userAgent: String

    public init(
        resolver: any PublicDNSResolving = SystemPublicDNSResolver(),
        transactor: any PinnedHTTPRequestTransacting = SystemPinnedHTTPRequestTransactor(),
        maximumRedirects: Int = 8,
        timeout: Duration = .seconds(25),
        userAgent: String = URLSessionHTTPClient.defaultUserAgent
    ) {
        self.resolver = resolver
        self.transactor = transactor
        self.maximumRedirects = min(max(0, maximumRedirects), 8)
        self.timeout = min(max(timeout, .milliseconds(1)), .seconds(120))
        self.userAgent = userAgent
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await data(for: request, maximumSize: Int64.max)
    }

    public func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        guard maximumSize >= 0 else { throw StoreError.preconditionFailed("response limit cannot be negative") }
        let body = PinnedResponseBody(maximumSize: maximumSize)
        let response: HTTPURLResponse
        do {
            response = try await perform(request) { chunk, received, _ in
                body.append(chunk, received: received)
            }
        } catch SSRFNetworkError.responseTooLarge {
            throw StoreError.responseTooLarge(limit: maximumSize)
        }
        return (try body.value(), response)
    }

    public func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        var head = request
        head.httpMethod = "HEAD"
        return try await perform(head) { _, _, _ in }
    }

    public func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        let response: HTTPURLResponse
        do {
            response = try await perform(
                request, maximumSize: limit, requireSuccessStatus: true, onChunk: onChunk)
        } catch SSRFNetworkError.responseTooLarge {
            throw StoreError.downloadTooLarge(limit: limit ?? 0)
        }
        guard (200..<300).contains(response.statusCode) || response.statusCode == 206 else {
            throw StoreError.httpStatus(
                code: response.statusCode,
                url: request.url?.absoluteString ?? "")
        }
        return response
    }

    private func perform(
        _ originalRequest: URLRequest,
        maximumSize: Int64? = nil,
        requireSuccessStatus: Bool = false,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        var request = originalRequest
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if request.value(forHTTPHeaderField: "Accept-Encoding") == nil {
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        guard request.httpBodyStream == nil else { throw SSRFNetworkError.unsupportedRequest }
        var visited = Set<String>()
        var redirectCount = 0
        while true {
            try Task.checkCancellation()
            guard let url = request.url,
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
                let rawHost = components.host?.lowercased(), !rawHost.isEmpty,
                components.user == nil, components.password == nil
            else { throw SSRFNetworkError.unsupportedRequest }
            let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let port = components.port ?? (scheme == "https" ? 443 : 80)
            guard (1...65_535).contains(port) else { throw SSRFNetworkError.unsupportedRequest }
            let identity = Self.redirectIdentity(url)
            guard visited.insert(identity).inserted else { throw SSRFNetworkError.redirectLoop }
            let requestTimeout = request.timeoutInterval.isFinite
                ? min(max(request.timeoutInterval, 0.05), 120)
                : 30
            let hopTimeout = min(timeout, .milliseconds(Int64(requestTimeout * 1_000)))

            let addresses: [PinnedIPAddress]
            do {
                addresses = try await withTimeout(hopTimeout) {
                    try await self.resolver.resolve(host: host)
                }
            } catch is CancellationError {
                throw SSRFNetworkError.cancelled
            } catch let error as SSRFNetworkError {
                throw error
            } catch {
                throw SSRFNetworkError.resolverFailure
            }
            guard !addresses.isEmpty else { throw SSRFNetworkError.noPublicAddress }
            guard addresses.allSatisfy(\.isPublicInternetAddress) else {
                let hasPublicAddress = addresses.contains(where: \.isPublicInternetAddress)
                throw hasPublicAddress
                    ? SSRFNetworkError.mixedPublicAndProhibitedAnswers
                    : SSRFNetworkError.prohibitedAddress
            }

            let hopRequest = request
            let address = addresses[0]
            let response: HTTPURLResponse
            do {
                response = try await withTimeout(hopTimeout) {
                    try await self.transactor.execute(
                        request: hopRequest,
                        address: address,
                        maximumSize: maximumSize,
                        requireSuccessStatus: requireSuccessStatus,
                        onBodyChunk: onChunk)
                }
            } catch is CancellationError {
                throw SSRFNetworkError.cancelled
            }
            let code = response.statusCode
            guard [301, 302, 303, 307, 308].contains(code),
                let location = response.value(forHTTPHeaderField: "Location")
            else { return response }
            guard redirectCount < maximumRedirects,
                let baseURL = response.url,
                let destination = URL(string: location, relativeTo: baseURL)?.absoluteURL,
                let destinationComponents = URLComponents(
                    url: destination, resolvingAgainstBaseURL: false),
                let destinationScheme = destinationComponents.scheme?.lowercased(),
                destinationScheme == "https" || destinationScheme == "http",
                destinationComponents.user == nil, destinationComponents.password == nil,
                destinationComponents.host != nil,
                scheme != "https" || destinationScheme == "https"
            else { throw SSRFNetworkError.redirectRejected }

            if Self.origin(url) != Self.origin(destination) {
                for name in ["Authorization", "Proxy-Authorization", "Cookie", "Cookie2", "Referer"] {
                    request.setValue(nil, forHTTPHeaderField: name)
                }
            }
            if (code == 303 || ((code == 301 || code == 302) && request.httpMethod?.uppercased() == "POST")) {
                request.httpMethod = "GET"
                request.httpBody = nil
                request.setValue(nil, forHTTPHeaderField: "Content-Length")
                request.setValue(nil, forHTTPHeaderField: "Content-Type")
            }
            request.url = destination
            redirectCount += 1
        }
    }

    private static func origin(_ url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        let scheme = parts.scheme?.lowercased() ?? ""
        let host = parts.host?.lowercased() ?? ""
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    private static func redirectIdentity(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.fragment = nil
        if let scheme = parts.scheme?.lowercased(),
            (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80)
        {
            parts.port = nil
        }
        return parts.url?.absoluteString ?? url.absoluteString
    }
}

private final class PinnedResponseBody: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumSize: Int64
    private var storage = Data()
    private var failure: Error?

    init(maximumSize: Int64) { self.maximumSize = maximumSize }

    func append(_ chunk: Data, received: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return }
        guard received <= maximumSize else {
            failure = StoreError.responseTooLarge(limit: maximumSize)
            return
        }
        storage.append(chunk)
    }

    func value() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let failure { throw failure }
        return storage
    }
}

private func withTimeout<T: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw SSRFNetworkError.connectionTimedOut
        }
        guard let result = try await group.next() else { throw SSRFNetworkError.connectionTimedOut }
        group.cancelAll()
        return result
    }
}

#if canImport(Darwin) || canImport(Glibc)
private final class DNSResolverCapacity: @unchecked Sendable {
    static let shared = DNSResolverCapacity(limit: 32)

    private let lock = NSLock()
    private let limit: Int
    private var outstanding = 0

    private init(limit: Int) { self.limit = limit }

    func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard outstanding < limit else { return false }
        outstanding += 1
        return true
    }

    func release() {
        lock.lock()
        outstanding = max(0, outstanding - 1)
        lock.unlock()
    }
}

private final class DNSCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[PinnedIPAddress], Error>?
    private var operation: Operation?
    private var timer: DispatchWorkItem?
    private var finished = false

    func install(_ continuation: CheckedContinuation<[PinnedIPAddress], Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func setOperation(_ operation: Operation) {
        lock.lock()
        self.operation = operation
        let shouldCancel = finished
        lock.unlock()
        if shouldCancel { operation.cancel() }
    }

    func setTimer(_ timer: DispatchWorkItem) {
        lock.lock()
        self.timer = timer
        let shouldCancel = finished
        lock.unlock()
        if shouldCancel { timer.cancel() }
    }

    func finish(_ result: Result<[PinnedIPAddress], Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let timer = self.timer
        self.timer = nil
        lock.unlock()
        timer?.cancel()
        continuation?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        let operation = self.operation
        lock.unlock()
        operation?.cancel()
        finish(.failure(CancellationError()))
    }

    func timeout() {
        lock.lock()
        let operation = self.operation
        lock.unlock()
        operation?.cancel()
        finish(.failure(SSRFNetworkError.resolverTimedOut))
    }
}

public actor SystemPublicDNSResolver: PublicDNSResolving {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "KagiStore.public-dns-resolution"
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 5) { self.timeout = timeout }

    public func resolve(host: String) async throws -> [PinnedIPAddress] {
        guard DNSResolverCapacity.shared.acquire() else {
            throw SSRFNetworkError.tooManyResolutions
        }
        let completion = DNSCompletion()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                let timer = DispatchWorkItem { completion.timeout() }
                completion.setTimer(timer)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let operation = BlockOperation {
                    do {
                        completion.finish(.success(try Self.lookup(host)))
                    } catch {
                        completion.finish(.failure(error))
                    }
                }
                operation.completionBlock = { DNSResolverCapacity.shared.release() }
                completion.setOperation(operation)
                Self.queue.addOperation(operation)
            }
        } onCancel: {
            completion.cancel()
        }
    }

    private static func lookup(_ host: String) throws -> [PinnedIPAddress] {
        var hints = addrinfo()
        hints.ai_flags = 0
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        let code = host.withCString { getaddrinfo($0, nil, &hints, &result) }
        guard code == 0, let first = result else { throw SSRFNetworkError.resolverFailure }
        defer { freeaddrinfo(first) }
        var addresses: [PinnedIPAddress] = []
        var seen = Set<PinnedIPAddress>()
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            let item = node.pointee
            var numeric = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = numeric.withUnsafeMutableBufferPointer { buffer in
                getnameinfo(
                    item.ai_addr, socklen_t(item.ai_addrlen),
                    buffer.baseAddress, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
            }
            if item.ai_family == AF_INET || item.ai_family == AF_INET6 {
                guard status == 0,
                    let address = try? PinnedIPAddress(numericAddress: String(cString: numeric))
                else { throw SSRFNetworkError.invalidAddress }
                if seen.insert(address).inserted { addresses.append(address) }
            }
            cursor = item.ai_next
        }
        guard !addresses.isEmpty else { throw SSRFNetworkError.noPublicAddress }
        return addresses
    }
}
#else
public actor SystemPublicDNSResolver: PublicDNSResolving {
    public init(timeout: TimeInterval = 5) {}
    public func resolve(host: String) async throws -> [PinnedIPAddress] {
        throw SSRFNetworkError.resolverFailure
    }
}
#endif

#if canImport(Network)
/// Network.framework transport whose endpoint is the already-validated IP.
/// TLS uses the original hostname for SNI and Apple's default certificate and
/// hostname validation; no URLSession hostname lookup occurs on this path.
public struct SystemPinnedHTTPRequestTransactor: PinnedHTTPRequestTransacting {
    private let timeout: Duration
    public init(timeout: Duration = .seconds(20)) { self.timeout = timeout }

    public func execute(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        let value = try await withTimeout(timeout) {
            try await Self.exchange(
                request: request, address: address,
                maximumSize: maximumSize, requireSuccessStatus: requireSuccessStatus,
                onBodyChunk: onBodyChunk)
        }
        return value
    }

    private static func exchange(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        guard let url = request.url,
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
            let rawHost = components.host
        else { throw SSRFNetworkError.unsupportedRequest }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let portValue = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65_535).contains(portValue),
            let port = NWEndpoint.Port(rawValue: UInt16(portValue))
        else { throw SSRFNetworkError.unsupportedRequest }

        let queue = DispatchQueue(label: "KagiStore.pinned-http-connection")
        let parameters: NWParameters
        if scheme == "https" {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, host as CFString)
                let policyStatus = SecTrustSetPolicies(secTrust, policy)
                complete(policyStatus == errSecSuccess && SecTrustEvaluateWithError(secTrust, nil))
            }, queue)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            parameters = NWParameters.tcp
        }
        parameters.requiredLocalEndpoint = nil
        let endpointHost: NWEndpoint.Host
        switch address.family {
        case .ipv4:
            guard let ip = IPv4Address(address.description) else { throw SSRFNetworkError.invalidAddress }
            endpointHost = .ipv4(ip)
        case .ipv6:
            guard let ip = IPv6Address(address.description) else { throw SSRFNetworkError.invalidAddress }
            endpointHost = .ipv6(ip)
        }
        let connection = NWConnection(host: endpointHost, port: port, using: parameters)
        defer { connection.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let gate = ContinuationGate<Void>(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: gate.finish(.success(()))
                    case .failed: gate.finish(.failure(SSRFNetworkError.connectionFailure))
                    case .cancelled: gate.finish(.failure(CancellationError()))
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }

        let target = (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath)
            + (components.percentEncodedQuery.map { "?\($0)" } ?? "")
        var method = request.httpMethod ?? "GET"
        method = method.uppercased()
        guard Self.isHTTPToken(method) else { throw SSRFNetworkError.unsupportedRequest }
        var lines = ["\(method) \(target) HTTP/1.1", "Host: \(hostHeader(host, port: UInt16(portValue), scheme: scheme))"]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            let lower = name.lowercased()
            guard Self.isHTTPToken(name),
                !["host", "connection", "content-length", "transfer-encoding", "proxy-authorization"].contains(lower),
                !value.contains("\r"), !value.contains("\n")
            else { continue }
            lines.append("\(name): \(value)")
        }
        if let body = request.httpBody {
            lines.append("Content-Length: \(body.count)")
        } else if ["POST", "PUT", "PATCH"].contains(method) {
            lines.append("Content-Length: 0")
        }
        lines.append("Connection: close")
        let header = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        try await send(header, body: request.httpBody, on: connection)

        let reader = NWResponseReader(connection: connection)
        var (statusCode, headers) = try await reader.readHeaders()
        var interimResponses = 0
        while (100...199).contains(statusCode), statusCode != 101 {
            interimResponses += 1
            guard interimResponses <= 3 else { throw SSRFNetworkError.malformedHTTPResponse }
            (statusCode, headers) = try await reader.readHeaders()
        }
        guard statusCode != 101 else { throw SSRFNetworkError.unsupportedRequest }
        guard let response = HTTPURLResponse(
            url: url, statusCode: statusCode, httpVersion: "HTTP/1.1",
            headerFields: headers)
        else { throw SSRFNetworkError.malformedHTTPResponse }
        if [301, 302, 303, 307, 308].contains(statusCode),
            headers.keys.contains(where: { $0.caseInsensitiveCompare("Location") == .orderedSame })
        {
            return response
        }
        if requireSuccessStatus,
            !((200..<300).contains(statusCode) || statusCode == 206)
        {
            return response
        }
        if method == "HEAD" || [204, 304].contains(statusCode) { return response }

        let rawLength = headers.first {
            $0.key.caseInsensitiveCompare("Content-Length") == .orderedSame
        }?.value
        let expected = rawLength.flatMap(Int64.init)
        if rawLength != nil, expected.map({ $0 >= 0 }) != true {
            throw SSRFNetworkError.malformedHTTPResponse
        }
        if let expected, let maximumSize, expected > maximumSize {
            throw SSRFNetworkError.responseTooLarge
        }
        let transferEncoding = headers.first {
            $0.key.caseInsensitiveCompare("Transfer-Encoding") == .orderedSame
        }?.value.lowercased().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        } ?? []
        guard transferEncoding.isEmpty || transferEncoding == ["chunked"],
            rawLength == nil || transferEncoding.isEmpty
        else { throw SSRFNetworkError.malformedHTTPResponse }
        let chunked = transferEncoding == ["chunked"]
        if let encoding = headers.first(where: { $0.key.caseInsensitiveCompare("Content-Encoding") == .orderedSame })?.value,
            encoding.lowercased() != "identity"
        {
            throw SSRFNetworkError.malformedHTTPResponse
        }
        try await reader.readBody(
            chunked: chunked, expected: expected, maximumSize: maximumSize,
            onChunk: onBodyChunk)
        return response
    }

    private static func isHTTPToken(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        let punctuation = "!#$%&'*+-.^_`|~".utf8
        return value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || punctuation.contains(byte)
        }
    }

    private static func hostHeader(_ host: String, port: UInt16, scheme: String) -> String {
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        if scheme == "https", port == 443 { return formattedHost }
        if scheme == "http", port == 80 { return formattedHost }
        return "\(formattedHost):\(port)"
    }

    private static func send(_ header: Data, body: Data?, on connection: NWConnection) async throws {
        var payload = header
        if let body { payload.append(body) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: payload, completion: .contentProcessed { error in
                    if error != nil { continuation.resume(throwing: SSRFNetworkError.connectionFailure) }
                    else { continuation.resume() }
                })
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

private final class NWResponseReader: @unchecked Sendable {
    private let connection: NWConnection
    private var buffer = Data()
    private var ended = false
    private let maxHeaderBytes = 64 * 1024

    init(connection: NWConnection) { self.connection = connection }

    func readHeaders() async throws -> (Int, [String: String]) {
        while true {
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return try Self.parseHeaders(headerData)
            }
            guard buffer.count < maxHeaderBytes, !ended else { throw SSRFNetworkError.malformedHTTPResponse }
            try await receive()
        }
    }

    func readBody(
        chunked: Bool,
        expected: Int64?,
        maximumSize: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws {
        if chunked {
            try await readChunked(maximumSize: maximumSize, onChunk: onChunk)
        } else {
            try await readFixedOrEOF(expected: expected, maximumSize: maximumSize, onChunk: onChunk)
        }
    }

    private func readFixedOrEOF(
        expected: Int64?, maximumSize: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws {
        var received: Int64 = 0
        if let expected {
            guard expected >= 0 else { throw SSRFNetworkError.malformedHTTPResponse }
            while received < expected {
                if buffer.isEmpty { try await receive() }
                guard !buffer.isEmpty else { throw SSRFNetworkError.malformedHTTPResponse }
                let count = min(Int64(buffer.count), expected - received)
                let part = buffer.prefix(Int(count))
                buffer.removeFirst(Int(count))
                received += count
                try checkLimit(received, maximumSize)
                onChunk(Data(part), received, expected)
            }
            return
        }
        while true {
            if !buffer.isEmpty {
                let part = buffer
                buffer.removeAll(keepingCapacity: true)
                received += Int64(part.count)
                try checkLimit(received, maximumSize)
                onChunk(part, received, nil)
            }
            if ended { return }
            try await receive()
        }
    }

    private func readChunked(
        maximumSize: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws {
        var received: Int64 = 0
        while true {
            let line = try await readLine(maximum: 128)
            guard let rawSize = line.split(separator: ";", maxSplits: 1).first,
                let size = Int64(rawSize.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0
            else { throw SSRFNetworkError.malformedHTTPResponse }
            if size == 0 {
                var trailerBytes = 0
                while true {
                    let trailer = try await readLine(maximum: maxHeaderBytes)
                    trailerBytes += trailer.utf8.count + 2
                    guard trailerBytes <= maxHeaderBytes else {
                        throw SSRFNetworkError.malformedHTTPResponse
                    }
                    if trailer.isEmpty { return }
                }
            }
            var remaining = size
            while remaining > 0 {
                if buffer.isEmpty { try await receive() }
                guard !buffer.isEmpty else { throw SSRFNetworkError.malformedHTTPResponse }
                let count = min(Int64(buffer.count), remaining)
                let part = buffer.prefix(Int(count))
                buffer.removeFirst(Int(count))
                remaining -= count
                received += count
                try checkLimit(received, maximumSize)
                onChunk(Data(part), received, nil)
            }
            guard try await readLine(maximum: 2).isEmpty else {
                throw SSRFNetworkError.malformedHTTPResponse
            }
        }
    }

    private func readLine(maximum: Int) async throws -> String {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let data = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                guard let line = String(data: data, encoding: .utf8) else {
                    throw SSRFNetworkError.malformedHTTPResponse
                }
                return line
            }
            guard buffer.count < maximum, !ended else { throw SSRFNetworkError.malformedHTTPResponse }
            try await receive()
        }
    }

    private func receive() async throws {
        guard !ended else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                    if let data, !data.isEmpty { self.buffer.append(data) }
                    if error != nil {
                        continuation.resume(throwing: SSRFNetworkError.connectionFailure)
                    } else {
                        if complete { self.ended = true }
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func parseHeaders(_ data: Data) throws -> (Int, [String: String]) {
        guard let raw = String(data: data, encoding: .isoLatin1) else {
            throw SSRFNetworkError.malformedHTTPResponse
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let status = lines.first,
            let codeText = status.split(separator: " ").dropFirst().first,
            let code = Int(codeText), (100...599).contains(code)
        else { throw SSRFNetworkError.malformedHTTPResponse }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw SSRFNetworkError.malformedHTTPResponse }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains("\r"), !name.contains("\n") else {
                throw SSRFNetworkError.malformedHTTPResponse
            }
            let normalized = name.lowercased()
            if let previous = headers[normalized] {
                guard !["content-length", "transfer-encoding", "location"].contains(normalized) else {
                    throw SSRFNetworkError.malformedHTTPResponse
                }
                headers[normalized] = "\(previous), \(value)"
            } else {
                headers[normalized] = value
            }
        }
        return (code, headers)
    }

    private func checkLimit(_ received: Int64, _ maximum: Int64?) throws {
        if let maximum, received > maximum { throw SSRFNetworkError.responseTooLarge }
    }
}

private final class ContinuationGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var resolved = false
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard !resolved else { lock.unlock(); return }
        resolved = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
#else
public struct SystemPinnedHTTPRequestTransactor: PinnedHTTPRequestTransacting {
    public init(timeout: Duration = .seconds(20)) {}
    public func execute(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        throw SSRFNetworkError.connectionFailure
    }
}
#endif
