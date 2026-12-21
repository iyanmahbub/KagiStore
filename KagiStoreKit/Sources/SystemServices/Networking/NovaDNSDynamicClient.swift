//
//  NovaDNSDynamicClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Requests NovaDNS Dynamic's PPQ endpoint for an active install.
/// Failures are surfaced to the caller so it can log the outcome while
/// leaving the ordinary install path available as a safe fallback.
public struct NovaDNSDynamicClient: Sendable {
    public enum ClientError: Error, Equatable, Sendable {
        case invalidResponse
        case httpStatus(Int)
    }

    private let http: any HTTPClient
    private let endpoint = URL(string: "https://api.novadev.vip/api/novadns-dynamic/enablePPQ")!

    public init(http: any HTTPClient = URLSessionHTTPClient(timeout: 5)) {
        self.http = http
    }

    @discardableResult
    public func enablePPQ() async throws -> Int {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        let (_, response) = try await http.data(for: request)
        guard response.url?.host == endpoint.host else {
            throw ClientError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw ClientError.httpStatus(response.statusCode)
        }
        return response.statusCode
    }
}
