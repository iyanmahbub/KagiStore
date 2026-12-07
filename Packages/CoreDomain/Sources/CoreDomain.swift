// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Domain errors with user-facing recovery guidance.
public enum KagiError: LocalizedError, Sendable, Equatable {
    case unavailable(String)
    case invalidInput(String)
    case storage(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail), .invalidInput(let detail), .storage(let detail): detail
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .unavailable: "Check the configuration and try again."
        case .invalidInput: "Check the supplied file or settings and try again."
        case .storage: "Check available storage and permissions, then try again."
        }
    }
}

/// Asynchronous lifecycle contract shared by app services.
public protocol AppService: Sendable {
    func start() async throws
}
