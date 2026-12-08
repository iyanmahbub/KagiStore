// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Optional Basic Authentication credentials for browser uploads and WebDAV operations.
public struct TransferCredentials: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// LAN endpoint returned when the transfer listener becomes ready.
public struct TransferServerAddress: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }
}
