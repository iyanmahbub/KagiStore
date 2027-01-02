//
//  AnisetteHeaderBundle.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Generated Anisette headers and client metadata for GrandSlam/portal requests.
public struct AnisetteHeaderBundle: Codable, Equatable, Sendable {
    public var clientInfo: String
    public var userAgent: String
    public var headers: [String: String]
    /// The endpoint that produced this identity. Persisting it with an Apple
    /// session prevents later refreshes from silently switching ADI identities.
    public var serverURL: URL?

    public init(
        clientInfo: String,
        userAgent: String,
        headers: [String: String],
        serverURL: URL? = nil
    ) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.headers = headers
        self.serverURL = serverURL
    }
}
