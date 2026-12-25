//
//  HTTPClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The minimal HTTP surface KagiStoreKit needs, injectable for tests.
public protocol HTTPClient: Sendable {
    /// Performs a request and returns the body plus response metadata.
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Performs a request while refusing bodies larger than `maximumSize`.
    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse)
    /// Performs a request and returns only the response metadata.
    func metadata(for request: URLRequest) async throws -> HTTPURLResponse
    /// Opens a byte range download, used by the resumable download queue.
    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse
}

public extension HTTPClient {
    /// Compatibility implementation for test and custom clients. The
    /// production URLSession client enforces the limit while receiving bytes.
    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        guard maximumSize >= 0 else {
            throw StoreError.preconditionFailed("response size limit cannot be negative")
        }
        let (data, response) = try await data(for: request)
        guard Int64(data.count) <= maximumSize else {
            throw StoreError.responseTooLarge(limit: maximumSize)
        }
        return (data, response)
    }

    /// Streams a body without a size guard.
    func bytes(
        for request: URLRequest,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        try await bytes(for: request, limit: nil, onChunk: onChunk)
    }
}

public extension HTTPClient {
    /// Convenience for simple GET requests.
    func get(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw StoreError.httpStatus(code: response.statusCode, url: url.absoluteString)
        }
        return data
    }
}

/// Shared production HTTP client. Public requests use the pinned transport;
/// URLSession is retained only behind the internal URLProtocol test seam.
/// Requests carry a stable User-Agent and bounded timeouts.
public final class URLSessionHTTPClient: HTTPClient, @unchecked Sendable {
    public static let defaultUserAgent = "KagiStore/1.0 (iOS; on-device storefront)"

    private let session: URLSession
    private let pinnedClient: SSRFProtectedHTTPClient?

    public convenience init(
        timeout: TimeInterval = 30,
        userAgent: String = URLSessionHTTPClient.defaultUserAgent
    ) {
        self.init(
            timeout: timeout, userAgent: userAgent,
            configuration: nil, usePinnedTransport: true)
    }

    /// Internal URLProtocol seam for deterministic tests only. Production code
    /// has no initializer that can select the unpinned URLSession transport.
    convenience init(configuration: URLSessionConfiguration) {
        self.init(
            timeout: 30, userAgent: Self.defaultUserAgent,
            configuration: configuration, usePinnedTransport: false)
    }

    private init(
        timeout: TimeInterval,
        userAgent: String,
        configuration: URLSessionConfiguration?,
        usePinnedTransport: Bool
    ) {
        let config = configuration ?? URLSessionConfiguration.ephemeral
        let boundedTimeout = timeout.isFinite ? min(max(timeout, 0.05), 120) : 30
        config.timeoutIntervalForRequest = boundedTimeout
        config.timeoutIntervalForResource = boundedTimeout * 10
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        config.waitsForConnectivity = false
        let pinnedTimeout = Duration.milliseconds(Int64(boundedTimeout * 1_000))
        self.pinnedClient = usePinnedTransport
            ? SSRFProtectedHTTPClient(timeout: pinnedTimeout, userAgent: userAgent)
            : nil
        self.session = URLSession(
            configuration: config,
            delegate: URLSessionRedirectDelegate(),
            delegateQueue: nil)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let pinnedClient { return try await pinnedClient.data(for: request) }
        #if canImport(FoundationNetworking)
            // The Linux Foundation shim has no async URLSession entry points;
            // bridge the callback API so the package still builds for CI.
            return try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: StoreError.networkUnavailable(error.localizedDescription))
                    } else if let http = response as? HTTPURLResponse, let data {
                        continuation.resume(returning: (data, http))
                    } else {
                        continuation.resume(throwing: StoreError.networkUnavailable("Malformed response"))
                    }
                }
                task.resume()
            }
        #else
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw StoreError.networkUnavailable("Non-HTTP response")
                }
                return (data, http)
            } catch let error as StoreError {
                throw error
            } catch {
                throw StoreError.networkUnavailable(error.localizedDescription)
            }
        #endif
    }

    public func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        if let pinnedClient { return try await pinnedClient.data(for: request, maximumSize: maximumSize) }
        guard maximumSize >= 0 else {
            throw StoreError.preconditionFailed("response size limit cannot be negative")
        }
        #if canImport(FoundationNetworking)
            let (data, response) = try await data(for: request)
            guard Int64(data.count) <= maximumSize else {
                throw StoreError.responseTooLarge(limit: maximumSize)
            }
            return (data, response)
        #else
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw StoreError.networkUnavailable("Non-HTTP response")
                }
                let expected = http.expectedContentLength
                if expected >= 0, expected > maximumSize {
                    throw StoreError.responseTooLarge(limit: maximumSize)
                }
                var data = Data()
                let initialCapacity = min(expected >= 0 ? expected : 64 * 1024, 256 * 1024)
                data.reserveCapacity(Int(initialCapacity))
                for try await byte in bytes {
                    guard Int64(data.count) < maximumSize else {
                        throw StoreError.responseTooLarge(limit: maximumSize)
                    }
                    data.append(byte)
                }
                return (data, http)
            } catch let error as StoreError {
                throw error
            } catch {
                throw StoreError.networkUnavailable(error.localizedDescription)
            }
        #endif
    }

    public func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        if let pinnedClient { return try await pinnedClient.metadata(for: request) }
        #if canImport(FoundationNetworking)
            var head = request
            head.httpMethod = "HEAD"
            return try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: head) { _, response, error in
                    if let error {
                        continuation.resume(throwing: StoreError.networkUnavailable(error.localizedDescription))
                    } else if let http = response as? HTTPURLResponse {
                        continuation.resume(returning: http)
                    } else {
                        continuation.resume(throwing: StoreError.networkUnavailable("Malformed response"))
                    }
                }
                task.resume()
            }
        #else
            do {
                let (_, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw StoreError.networkUnavailable("Non-HTTP response")
                }
                return http
            } catch let error as StoreError {
                throw error
            } catch {
                throw StoreError.networkUnavailable(error.localizedDescription)
            }
        #endif
    }

    public func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        if let pinnedClient {
            return try await pinnedClient.bytes(for: request, limit: limit, onChunk: onChunk)
        }
        #if canImport(FoundationNetworking)
            // The Linux Foundation shim has no byte-stream API; deliver the body
            // in one chunk so behaviour stays correct, if less granular.
            let (data, http) = try await data(for: request)
            guard (200..<300).contains(http.statusCode) || http.statusCode == 206 else {
                throw StoreError.httpStatus(
                    code: http.statusCode,
                    url: request.url?.absoluteString ?? "")
            }
            if !data.isEmpty {
                let total =
                    http.expectedContentLength >= 0
                    ? http.expectedContentLength
                    : Int64(data.count)
                if let limit, total > limit {
                    throw StoreError.downloadTooLarge(limit: limit)
                }
                onChunk(data, Int64(data.count), total)
            }
            return http
        #else
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw StoreError.networkUnavailable("Non-HTTP response")
                }
                guard (200..<300).contains(http.statusCode) || http.statusCode == 206 else {
                    // Drain so the connection can be reused, then fail.
                    for try await _ in bytes {}
                    throw StoreError.httpStatus(
                        code: http.statusCode,
                        url: request.url?.absoluteString ?? "")
                }
                let expected = http.expectedContentLength >= 0 ? http.expectedContentLength : nil
                if let limit, let expected, expected > limit {
                    // An advertised oversized response is refused before a
                    // single body byte is consumed.
                    throw StoreError.downloadTooLarge(limit: limit)
                }
                var received: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(64 * 1024)
                for try await chunk in bytes {
                    buffer.append(chunk)
                    received += 1  // URLSession.AsyncBytes yields single bytes
                    if let limit, received > limit {
                        // Abandon the transfer; the connection drops with the
                        // throwing iteration.
                        throw StoreError.downloadTooLarge(limit: limit)
                    }
                    if buffer.count >= 64 * 1024 {
                        onChunk(buffer, received, expected)
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
                if !buffer.isEmpty {
                    onChunk(buffer, received, expected)
                }
                return http
            } catch let error as StoreError {
                throw error
            } catch {
                throw StoreError.networkUnavailable(error.localizedDescription)
            }
        #endif
    }
}
